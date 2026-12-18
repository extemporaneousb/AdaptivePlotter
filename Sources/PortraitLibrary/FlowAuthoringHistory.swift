import Foundation
import DrawingLibrary
import PlotterModel
import PortraitArtists
import PortraitCore

/// Explicit storage marker. Absence is the original private-v1 reader, never a
/// fallback from a corrupt Library-backed candidate.
package struct FlowPortfolioHistoryLocation: Codable, Equatable, Sendable {
  package let storage: String
  package let parts: [FlowPortfolioBlob]
  init(parts: [FlowPortfolioBlob]) { storage = "library-assets/1"; self.parts = parts }
}
private struct FlowHistoryIdentity: Codable, Equatable, Sendable {
  let id: UUID
  let createdAt: Date
  let sourceID: UUID
  let roundID: UUID
  let slot: Int
  let parent: UUID?
  let recipe: FlowArtistRecipe
  let model: String?
  let raster: FlowPortfolioBlob
  let preview: FlowPortfolioBlob
  let programHash: String
  let strokeCount: Int
  init(_ value: FlowPortfolioCandidate) {
    id = value.id; createdAt = value.createdAt; sourceID = value.sourceID
    roundID = value.roundID; slot = value.slot; parent = value.parentCandidateID
    recipe = value.recipe; model = value.modelID; raster = value.raster
    preview = value.preview; programHash = value.programHash; strokeCount = value.strokeCount
  }
}
private struct FlowHistoryPart: Codable, Sendable {
  let path: String
  let digest: ExchangeDigest
  let byteCount: Int
  var storagePath: String { digest.description + ".part" }
}
private struct FlowHistoryDrawingWire: Decodable, Sendable {
  struct Producer: Decodable, Sendable { let id: String; let version: String; let record: ExchangeDigest }
  struct Historical: Decodable, Sendable { let state: String; let units: String?; let producerReceipt: ExchangeDigest? }
  struct Representation: Decodable, Sendable {
    let kind: String; let object: ExchangeDigest; let programHash: ExchangeDigest?
    let nominalPenWidthMillimeters: Double?
    let intendedPhysicalFieldMillimeters: Size2<FieldSpace>?
    let historicalUnits: Historical?
  }
  let profile: String; let requiredFeatures: [String]; let ref: ExchangeIdentity
  let representation: Representation
  let input: SourceLink<ImageInputRef>; let parent: SourceLink<DrawingRef>
  let producer: Producer
}
private struct FlowHistoryUnits: Codable, Equatable, Sendable {
  let nominal: Double?
  let field: Size2<FieldSpace>?
  let historical: String?
  let historicalReceipt: ExchangeDigest?
  init(_ value: DrawingUnits) {
    nominal = value.nominalPenWidthMM; field = value.intendedPhysicalFieldMM
    historical = value.historical; historicalReceipt = value.historicalReceipt
  }
}
private struct FlowHistoryManifest: Codable, Sendable {
  let profile: String
  let identity: FlowHistoryIdentity
  let photo: PhotoRef?
  let sourceImage: FlowPortfolioBlob
  let options: PortraitAnalysisOptions
  let drawing: DrawingRef
  let originalReference: DrawingRef?
  let inputLink: SourceLink<ImageInputRef>
  let parentLink: SourceLink<DrawingRef>
  let units: FlowHistoryUnits
  let input: ImageInputRef?
  let producerID: String
  let producerVersion: String
  let producerObject: ExchangeDigest
  let producerVerified: Bool
  let parts: [FlowHistoryPart]
}
struct FlowHistoryMaterial: Sendable {
  let drawing: Drawing
  let input: FrozenImageInputRecord?
  let originalReference: DrawingRef?
}

/// Read only the selected closure. Never scan or modify the old private directory.
final class FlowAuthoringHistory: Sendable {
  let root: URL
  init(directory: URL) {
    root = directory.appendingPathComponent("flow-authoring-history-v1", isDirectory: true)
  }
  // Bound one verified selection independently of total lifetime history.
  static let maximumRehydrationBytes = 64 * 1024 * 1024

  func read(archive: UUID, candidate: FlowPortfolioCandidate, source: FlowPortfolioSource, round: FlowPortfolioRound,
    sourceBytes: Data, library: DrawingLibrary) async throws -> FlowHistoryMaterial {
    let (manifest, files) = try await verified(archive: archive, candidate: candidate, source: source, round: round, library: library)
    try files.verifyInventory()
    try Task.checkCancellation()
    let rasterBytes = try files.record(at: "history/raster.json", maximumBytes: Self.maximumRehydrationBytes)
    _ = try files.record(at: "history/preview.png", maximumBytes: Self.maximumRehydrationBytes)
    guard sourceBytes.count == source.image.byteCount, ExchangeDigest.hash(sourceBytes).description == source.image.sha256 else { throw DrawingExchangeError.mismatchedParent }
    let raster = try JSONDecoder().decode(PortraitRaster.self, from: rasterBytes)
    let input = try manifest.input.map { try DrawingImageRecords.admitInput($0, files: files) }
    if let input { guard input.photo.reference == source.photo,
      input.photo.record.original.object.description == source.image.sha256 else { throw DrawingExchangeError.mismatchedParent } }
    let drawingJSON = try files.record(at: Self.drawingPath(manifest.drawing))
    let receiptBytes = try files.record(manifest.producerObject, maximumBytes: Self.maximumRehydrationBytes)
    _ = try ExchangeJSON.validate(drawingJSON)
    let wire = try JSONDecoder().decode(FlowHistoryDrawingWire.self, from: drawingJSON)
    guard ExchangeDigest.hash(drawingJSON) == manifest.drawing.digest,
      wire.profile == DrawingExchangeCodec.drawingProfile, wire.requiredFeatures.isEmpty,
      wire.ref.issuer == manifest.drawing.issuer, wire.ref.revision == manifest.drawing.revision,
      wire.representation.kind == DrawingExchangeCodec.strokeProfile,
      wire.producer.id == manifest.producerID, wire.producer.version == manifest.producerVersion,
      wire.producer.record == manifest.producerObject, wire.input == manifest.inputLink,
      wire.parent == manifest.parentLink else { throw DrawingExchangeError.mismatchedParent }
    let program = try JSONDecoder().decode(DrawingProgram.self, from: files.record(wire.representation.object, maximumBytes: Self.maximumRehydrationBytes))
    guard wire.representation.programHash == ExchangeDigest(program.contentHash) else { throw DrawingExchangeError.digestMismatch("History program") }
    let historical = wire.representation.historicalUnits
    if let historical {
      guard ["known", "unknown"].contains(historical.state),
        historical.state == "known" ? historical.units != nil && historical.producerReceipt != nil : historical.units == nil && historical.producerReceipt == nil else { throw DrawingExchangeError.mismatchedParent }
    }
    let units = try DrawingUnits(nominalPenWidthMM: wire.representation.nominalPenWidthMillimeters,
      intendedPhysicalFieldMM: wire.representation.intendedPhysicalFieldMillimeters,
      historical: historical?.units, historicalReceipt: historical?.producerReceipt)
    guard FlowHistoryUnits(units) == manifest.units else { throw DrawingExchangeError.mismatchedParent }
    let receipt = try DrawingProducerReceipt(id: wire.producer.id, version: wire.producer.version, recordJSON: receiptBytes)
    var validator: DrawingProducerValidator?
    if manifest.producerID == PortraitFlowProducerClaim.producerID, manifest.producerVersion == PortraitFlowProducerClaim.version {
      let claim = try JSONDecoder().decode(PortraitFlowProducerClaim.self, from: receiptBytes)
      guard let origin = PortraitFlowDrawingProducer.ReceiptOrigin(rawValue: claim.origin),
        claim.settings.recipe == candidate.recipe, claim.settings.analysisOptions == round.analysisOptions else {
        throw FlowPortfolioError.invalid("Authoring history producer differs from its exact generation request.")
      }
      let result = PortraitRenderResult(raster: raster, program: program, warpManifest: claim.warpManifest)
      let original = PortraitFlowDrawingProducer.Input(data: sourceBytes, sourcePixelExtent: claim.sourcePixelExtent,
        input: claim.input, parent: claim.parent, photo: input?.photo)
      validator = try PortraitFlowDrawingProducer.validator(result: result, input: original, settings: claim.settings, expectedOrigin: origin)
    } else if manifest.producerVerified {
      throw FlowPortfolioError.unavailable("This authoring history producer requires its original semantic validator.")
    }
    if let reference = manifest.input {
      guard wire.input == .present(reference) else { throw DrawingExchangeError.mismatchedParent }
    } else if case .present = wire.input { throw DrawingExchangeError.mismatchedParent }
    guard program.contentHash.description == candidate.programHash, program.strokes.count == candidate.strokeCount,
      receipt.record == manifest.producerObject else { throw DrawingExchangeError.mismatchedParent }
    let drawing: Drawing
    if let validator {
      drawing = try DrawingAdmission.produced(program: program, input: wire.input, parent: wire.parent,
        producer: receipt, units: units, validator: validator)
    } else {
      drawing = try Drawing(program: program, input: wire.input, parent: wire.parent,
        producer: receipt, units: units)
    }
    guard drawing.capabilities.producerVerified == manifest.producerVerified else { throw DrawingExchangeError.mismatchedParent }
    try files.revalidateSelected()
    try Task.checkCancellation()
    return .init(drawing: drawing, input: input, originalReference: manifest.originalReference)
  }
  private func verified(archive: UUID, candidate: FlowPortfolioCandidate, source: FlowPortfolioSource,
    round: FlowPortfolioRound, library: DrawingLibrary) async throws -> (FlowHistoryManifest, VerifiedExchangeFiles) {
    DrawingWorkDiagnostics.record("archiveCandidateReads")
    try Task.checkCancellation()
    guard let reference = candidate.authoringClosure, (1...128 * 1024).contains(reference.byteCount) else {
      throw FlowPortfolioError.unavailable("This legacy drawing has no durable authoring history closure.")
    }
    let bytes: Data
    if let location = candidate.authoringClosureLocation {
      guard location.storage == "library-assets/1" else { throw FlowPortfolioError.invalid("Unknown authoring history storage.") }
      // A marked Library closure never falls back to the old directory on error.
      bytes = try await library.asset(ExchangeDigest(reference.sha256), maximumBytes: 128 * 1024)
    } else {
      try regularDirectory(root)
      let folder = entry(candidate.id); try regularDirectory(folder)
      let url = folder.appendingPathComponent("manifest.json")
      let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
      guard info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == reference.byteCount else {
        throw FlowPortfolioError.invalid("Authoring history manifest is missing or has changed size.")
      }
      bytes = try Data(contentsOf: url)
    }
    guard bytes.count == reference.byteCount else { throw DrawingExchangeError.mismatchedParent }
    guard ExchangeDigest.hash(bytes).description == reference.sha256 else { throw FlowPortfolioError.invalid("Authoring history manifest digest differs from its candidate.") }
    _ = try ExchangeJSON.validate(bytes)
    let manifest = try JSONDecoder().decode(FlowHistoryManifest.self, from: bytes)
    guard manifest.profile == "adaptiveplotter.flow-authoring-history/1", manifest.identity == FlowHistoryIdentity(candidate),
      manifest.drawing.issuer == archive, manifest.drawing.revision == candidate.id,
      manifest.photo == source.photo, manifest.sourceImage == source.image, manifest.options == round.analysisOptions,
      (1...32).contains(manifest.parts.count), Set(manifest.parts.map(\.path)).count == manifest.parts.count,
      manifest.parts.allSatisfy({ $0.byteCount > 0 && $0.byteCount <= Self.maximumRehydrationBytes }) else {
      throw FlowPortfolioError.invalid("Authoring history identity, source or region differs from its candidate.")
    }
    guard manifest.parts.first(where: { $0.path == "history/raster.json" }).map({ $0.digest.description == candidate.raster.sha256 && $0.byteCount == candidate.raster.byteCount }) == true,
      manifest.parts.first(where: { $0.path == "history/preview.png" }).map({ $0.digest.description == candidate.preview.sha256 && $0.byteCount == candidate.preview.byteCount }) == true,
      manifest.parts.first(where: { $0.path == Self.drawingPath(manifest.drawing) })?.digest == manifest.drawing.digest else { throw DrawingExchangeError.mismatchedParent }
    let total = try Dictionary(grouping: manifest.parts, by: \.digest).values.reduce(reference.byteCount) { try adding($0, $1[0].byteCount) }
    guard total <= Self.maximumRehydrationBytes else { throw FlowPortfolioError.invalid("Authoring history closure exceeds its materialization bound.") }
    var limits = ExchangeCarrierLimits(); limits.maximumEntries = 32
    limits.maximumEntryBytes = UInt64(Self.maximumRehydrationBytes); limits.maximumExpandedBytes = UInt64(Self.maximumRehydrationBytes) * 2
    limits.maximumMaterializedBytes = UInt64(Self.maximumRehydrationBytes) * 4
    let inventory = manifest.parts.map {
      ExchangeCatalogFile(path: $0.path, storagePath: $0.storagePath, digest: $0.digest, byteLength: UInt64($0.byteCount))
    }
    let files: VerifiedExchangeFiles
    if let location = candidate.authoringClosureLocation {
      let expected = Dictionary(grouping: manifest.parts, by: \.digest).mapValues { $0[0].byteCount }
      var declared: [ExchangeDigest: Int] = [:]
      for part in location.parts {
        let digest = try ExchangeDigest(part.sha256)
        guard declared[digest] == nil else { throw FlowPortfolioError.invalid("Duplicate Library history part reference.") }
        declared[digest] = part.byteCount
      }
      guard declared == expected else { throw FlowPortfolioError.invalid("Library history part references differ from the manifest.") }
      files = try await library.assetFiles(inventory, limits: limits)
    } else {
      files = try VerifiedExchangeFiles(catalogRoot: entry(candidate.id), inventory: inventory, limits: limits)
    }
    return (manifest, files)
  }
  private func entry(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true) }
  private static func drawingPath(_ r: DrawingRef) -> String { "data/drawings/" + r.issuer.uuidString.lowercased() + "/" + r.revision.uuidString.lowercased() + "/drawing.json" }
  private func adding(_ a: Int, _ b: Int) throws -> Int {
    guard b >= 0, a <= Int.max - b else { throw FlowPortfolioError.invalid("Authoring history byte count overflow.") }; return a + b
  }
  private func regularDirectory(_ url: URL) throws {
    let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    guard info.isDirectory == true, info.isSymbolicLink != true else { throw FlowPortfolioError.unavailable("Authoring history directory is missing or unsafe.") }
  }
}
