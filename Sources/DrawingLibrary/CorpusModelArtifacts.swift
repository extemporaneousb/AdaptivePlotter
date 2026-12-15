import Foundation
import PlotterModel
import PortraitCore

extension CorpusAttempt {
  func verifyModelArtifacts(facts: Set<CorpusMissing.Fact>) throws {
    let assets = Dictionary(uniqueKeysWithValues: evidence.map { ($0.role, $0.blob) })
    let roles: [(CorpusArtifactRole, CorpusMissing.Fact)] = [(.preparedInput, .preparedInput), (.analysis, .analysis),
      (.workerInput, .workerInput), (.workerPreview, .workerPreview), (.workerProvenance, .workerProvenance),
      (.workerResponse, .workerResponse), (.modelReceipt, .modelReceipt)]
    let invokedSwiftSketch = provenance?.identity.artist == "adaptiveplotter.swiftsketch"
    for (role, fact) in roles {
      guard assets[role] == nil || !facts.contains(fact), !invokedSwiftSketch || assets[role] != nil || facts.contains(fact) else {
        throw CorpusError.invalid("Model artifact and missing state disagree for \(fact.rawValue).")
      }
    }
    let workerRoles: Set<CorpusArtifactRole> = [.workerInput, .workerPreview, .workerProvenance, .workerResponse]
    let supplied = Set(assets.keys)
    let suppliedWorker = supplied.intersection(workerRoles)
    if !invokedSwiftSketch {
      guard supplied.isDisjoint(with: workerRoles.union([.modelReceipt])) else {
        throw CorpusError.invalid("Worker evidence requires a matching SwiftSketch invocation.")
      }
      return
    }
    if origin == .retainedMarkBankReuse {
      guard supplied == [.modelReceipt], rawOutput == nil, document == nil, program == nil else {
        throw CorpusError.invalid("A reused mark bank cannot claim a new worker response or geometry.")
      }
    } else if origin == .workerReplay, !suppliedWorker.isEmpty {
      throw CorpusError.invalid("The inference replay cache does not retain worker sidecars.")
    }
    let successful = outcome == .accepted || outcome == .corrected
    guard let receipt = try modelReceipt() else {
      if successful { throw CorpusError.invalid("Successful SwiftSketch attempt needs its invocation receipt.") }
      return
    }

    guard let provenance, provenance.identity.modelRevision == receipt.modelRevision,
      provenance.identity.revision == SwiftSketchCurves.revision + "/population-crop-v1",
      provenance.seed == receipt.requestedSeed, receipt.hasPinnedInvocation, receipt.runtimeIdentity != nil else {
      throw CorpusError.invalid("SwiftSketch receipt contradicts the request or stage facts.")
    }
    let matches: [(CorpusBlob?, ExchangeDigest)] = [(assets[.preparedInput], receipt.requestedInputSHA256),
      (assets[.workerInput], receipt.artistInputSHA256), (assets[.workerPreview], receipt.previewSHA256),
      (assets[.workerProvenance], receipt.workerProvenanceSHA256), (assets[.workerResponse], receipt.workerResponseSHA256),
      (rawOutput, receipt.rawCurvesSHA256)]
    guard matches.allSatisfy({ bytes, digest in bytes.map { $0.digest == digest } ?? true }) else {
      throw CorpusError.invalid("Exact model artifacts differ from the admitted invocation receipt.")
    }

    if origin == .retainedMarkBankReuse { return }
    if successful {
      guard ![.retainedEdit, .retainedBaseline].contains(origin), document != nil,
        supplied.isSuperset(of: [.preparedInput, .analysis, .modelReceipt]), rawOutput != nil,
        origin == .workerReplay || (origin == .workerJoin && suppliedWorker.isEmpty) || suppliedWorker == workerRoles,
        origin != .preparedComposite || program == nil else {
        throw CorpusError.invalid("Successful SwiftSketch attempt lacks evidence for its recorded execution route.")
      }
    }
    if let bytes = assets[.workerProvenance]?.bytes {
      do {
        let worker = try SwiftSketchWorkerFacts.read(bytes, requestID: receipt.requestID,
          inputDigest: receipt.requestedInputSHA256)
        try receipt.verifyWorkerFacts(worker)
      } catch {
        throw CorpusError.invalid("SwiftSketch receipt differs from the exact worker provenance.")
      }
    }
    if let response = assets[.workerResponse] {
      do { try receipt.verifyWorkerResponse(response.bytes) }
      catch { throw CorpusError.invalid("SwiftSketch receipt differs from the exact worker response.") }
    }
    let analysis = assets[.analysis]
    if document != nil && (analysis == nil || rawOutput == nil) {
      throw CorpusError.invalid("SwiftSketch geometry has no exact analyzed crop and raw curves.")
    }
    if let analysis {
      struct Settings: Decodable { let style: StrokeStyle }
      let raster = try JSONDecoder().decode(SwiftSketchAnalyzedCrop.self, from: analysis.bytes)
      let settings = try JSONDecoder().decode(Settings.self, from: provenance.settingsJSON)
      if case .image(let source, let geometry, _) = provenance.input {
        guard raster.provenance.hasPrefix("image=\(source)|") else {
          throw CorpusError.invalid("SwiftSketch analysis does not bind the retained original.")
        }
        try verifyModelGeometry(geometry, analysis: analysis.bytes, raster: raster)
      }
      guard ExchangeDigest.hash(try raster.inputPNG()) == receipt.requestedInputSHA256 else {
        throw CorpusError.invalid("SwiftSketch analysis does not reproduce the exact prepared input.")
      }
      if let document, let rawOutput {
        let converted = try raster.document(raw: rawOutput.bytes, style: settings.style)
        guard converted == document.document else {
          throw CorpusError.invalid("SwiftSketch raw curves and crop do not reproduce the exact typed document.")
        }
      }
    }
  }

  private func verifyModelGeometry(_ offered: ArtistImageGeometry, analysis: Data, raster: SwiftSketchAnalyzedCrop) throws {
    struct Analysis: Decodable {
      struct Geometry: Decodable {
        struct Crop: Decodable { let x, y, width, height: Double }
        let schemaVersion, decodedWidth, decodedHeight, rasterWidth, rasterHeight: Int
        let sourcePixelExtent: SwiftSketchAnalyzedCrop.Extent
        let crop: Crop
      }
      let analysisGeometry: Geometry
    }
    let geometry = try JSONDecoder().decode(Analysis.self, from: analysis).analysisGeometry
    let original = geometry.sourcePixelExtent, crop = geometry.crop
    guard let exif = offered.encodedEXIFOrientation, geometry.schemaVersion == 1,
      geometry.rasterWidth == raster.width, geometry.rasterHeight == raster.height,
      let orientedWidth = Int(exactly: original.widthPixels), let orientedHeight = Int(exactly: original.heightPixels),
      let metrics = raster.sourceCropExtent,
      metrics.widthPixels == original.widthPixels * (crop.width / Double(geometry.decodedWidth)),
      metrics.heightPixels == original.heightPixels * (crop.height / Double(geometry.decodedHeight)) else {
      throw CorpusError.invalid("SwiftSketch request does not match its exact analyzed crop and transforms.")
    }
    let field = try Size2<FieldSpace>(width: 100 * raster.aspect(), height: 100)
    let reconstructed = try ArtistImageGeometry.sampledCrop(width: exif >= 5 ? orientedHeight : orientedWidth,
      height: exif >= 5 ? orientedWidth : orientedHeight, orientation: exif,
      decoded: (geometry.decodedWidth, geometry.decodedHeight), raster: (raster.width, raster.height),
      crop: (crop.x, crop.y, crop.width, crop.height), field: field)
    guard offered == reconstructed else {
      throw CorpusError.invalid("SwiftSketch request does not match its exact analyzed crop and transforms.")
    }
  }

  /// The saved population producer freezes its actual membership and bank
  /// receipt. Link the founding round even when the member was saved later.
  func verifyPopulationModelRoot(resolve: (UUID) throws -> CorpusRecord?) throws {
    guard let proof = drawingProof, let program, origin != .retainedBaseline,
      program.source.sourceIdentifier.hasPrefix("population-v1|") else { return }
    struct DrawingWire: Decodable {
      struct Producer: Decodable { let id: String }
      let producer: Producer
    }
    let wire = try JSONDecoder().decode(DrawingWire.self, from: proof.record.bytes)
    guard wire.producer.id == "adaptiveplotter.population" else { return }
    struct Selection: Decodable {
      struct Round: Decodable { let id, root: UUID; let previous: UUID?; let photo: PhotoRef }
      struct Member: Decodable { let id: UUID; let lines: [Int] }
      let round: Round
      let member: Member
      let swiftSketch: SwiftSketchInferenceReceipt?
      let swiftSketchEvidence: String?
    }
    struct Settings: Decodable { let candidateID: UUID; let provenance: Data }
    let selection = try JSONDecoder().decode(Selection.self, from: proof.producer.bytes)
    let hasModel = selection.swiftSketch != nil || selection.swiftSketchEvidence != nil
    guard hasModel else { return }
    guard let provenance, provenance.identity.artist == "adaptiveplotter.population",
      case .library(let photo, _, let original) = custody, photo == selection.round.photo,
      selection.member.id == program.id.rawValue, selection.member.lines.count == program.strokes.count,
      Set(selection.member.lines).count == selection.member.lines.count,
      program.source.sourceIdentifier.hasSuffix("|recipe=\(proof.producer.digest)") else {
      throw CorpusError.invalid("The saved model selection differs from its admitted population membership.")
    }
    let settings = try JSONDecoder().decode(Settings.self, from: provenance.settingsJSON)
    guard settings.candidateID == selection.member.id, settings.provenance == proof.producer.bytes else {
      throw CorpusError.invalid("The saved model selection differs from its native authoring request.")
    }
    let isFounder = selection.round.previous == nil
    let lineageMissing = missing.contains { $0.fact == .lineage }
    guard isFounder == (selection.round.id == selection.round.root) else {
      throw CorpusError.invalid("Invalid founding round for the saved model selection.")
    }
    guard let receipt = selection.swiftSketch else {
      guard selection.swiftSketchEvidence == "unknown", lineageMissing, parents.isEmpty else {
        throw CorpusError.invalid("Unavailable model ancestry must be recorded explicitly.")
      }
      return
    }
    guard receipt.hasPinnedInvocation, selection.swiftSketchEvidence == (isFounder ? "recordedForBank" : "inheritedFromBank") else {
      throw CorpusError.invalid("Population model receipt is incompatible with its retained round.")
    }
    guard parents == [selection.round.root] else {
      guard parents.isEmpty, lineageMissing else {
        throw CorpusError.invalid("The model selection does not reference its founding round.")
      }
      return
    }
    guard !lineageMissing else { throw CorpusError.invalid("The model selection both asserts and disclaims its founding round.") }
    if let ancestor = try resolve(selection.round.root) {
      guard case .attempt(let root) = ancestor, root.outcome == .accepted,
        root.provenance?.identity.artist == "adaptiveplotter.swiftsketch",
        case .library(let source, _, let originalSource) = root.custody, source == photo, originalSource == original,
        try root.modelReceipt() == receipt else {
        throw CorpusError.invalid("The model selection and its founding bank use different admitted inference.")
      }
    }
  }

  private func modelReceipt() throws -> SwiftSketchInferenceReceipt? {
    guard let blob = evidence.first(where: { $0.role == .modelReceipt })?.blob else { return nil }
    _ = try ExchangeJSON.validate(blob.bytes)
    return try JSONDecoder().decode(SwiftSketchInferenceReceipt.self, from: blob.bytes)
  }
}
