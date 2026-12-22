import Foundation
import ImageIO
import PlotterModel
import PortraitCore

public struct CorpusConsent: Equatable, Sendable {
  let id: UUID
}

public enum CorpusError: Error, LocalizedError, Sendable {
  case disabled, staleConsent, erased(UUID), conflict(UUID), invalid(String), unsupportedVersion(Int), limit(String)

  public var errorDescription: String? {
    switch self {
    case .disabled: "Private corpus retention is disabled."
    case .staleConsent: "Corpus retention changed since this action started."
    case .erased(let id): "Corpus record \(id) was erased."
    case .conflict(let id): "Corpus record \(id) already contains different evidence."
    case .invalid(let detail): "Corpus verification failed. \(detail)"
    case .unsupportedVersion(let version): "Corpus schema \(version) requires an explicit supported reader."
    case .limit(let detail): "Corpus limit exceeded. \(detail)"
    }
  }
}

public enum CorpusAttemptOutcome: String, Codable, Sendable {
  case accepted, rejected, corrected, failed, cancelled
}

public enum CorpusAttemptOrigin: String, Codable, Sendable {
  case executed, compilerReplay, preparedComposite, workerReplay, workerJoin, retainedMarkBankReuse, retainedEdit, retainedBaseline
}

public enum CorpusArtifactRole: String, Codable, Sendable, CaseIterable {
  case preparedInput, analysis, workerInput, workerPreview, workerProvenance, workerResponse, modelReceipt, targetObservation
}

public struct CorpusArtifactCapture: Sendable {
  public let role: CorpusArtifactRole
  public let bytes: Data
  public init(_ role: CorpusArtifactRole, bytes: Data) { self.role = role; self.bytes = bytes }
}

public struct CorpusMissing: Codable, Equatable, Sendable {
  public enum Fact: String, Codable, Sendable {
    case provenance, input, document, program, preview, previewReplay, rawOutput, drawing, target, diagnostics, lineage, canonicalStroke
    case preparedInput, analysis, workerInput, workerPreview, workerProvenance, workerResponse, modelReceipt
  }
  public let fact: Fact
  public let reason: String
  public init(_ fact: Fact, reason: String) { self.fact = fact; self.reason = reason }
}

public struct CorpusDiagnostic: Codable, Equatable, Sendable {
  public let code: String
  public let detail: String
  public let strokeID: StrokeID?
  public let pointIndex: Int?
  public let line: Int?
  public let column: Int?
  public let byteOffset: Int?
  public let maximum: Int?

  public init(code: String, detail: String) {
    self.init(code: code, detail: detail, strokeID: nil, pointIndex: nil, location: nil, maximum: nil)
  }

  public init(_ diagnostic: ArtistDiagnostic) {
    let detail = diagnostic.localizedDescription
    switch diagnostic {
    case .stroke(let error):
      self.init(code: error.code.rawValue, detail: detail, strokeID: error.strokeID,
        pointIndex: error.pointIndex, location: error.location, maximum: nil)
    case .strokeBudget(let maximum):
      self.init(code: "strokeBudget", detail: detail, strokeID: nil, pointIndex: nil, location: nil, maximum: maximum)
    case .pointBudget(let maximum):
      self.init(code: "pointBudget", detail: detail, strokeID: nil, pointIndex: nil, location: nil, maximum: maximum)
    }
  }

  private init(code: String, detail: String, strokeID: StrokeID?, pointIndex: Int?,
    location: StrokeSourceLocation?, maximum: Int?) {
    self.code = code; self.detail = detail; self.strokeID = strokeID; self.pointIndex = pointIndex
    line = location?.line; column = location?.column; byteOffset = location?.byteOffset
    self.maximum = maximum
  }
}

public struct CorpusPreviewRecipe: Codable, Equatable, Sendable {
  public let renderer: String
  public let physicalHeightMM: Double
  // Historical recipes captured only the height. Preserve both axes when declared.
  public let physicalWidthMM: Double?
  public let appearance: DrawingStrokeAppearance?

  public init(physicalHeightMM: Double, physicalWidthMM: Double? = nil, appearance: DrawingStrokeAppearance? = nil) {
    renderer = PortraitDrawingPreview.artworkRenderer
    self.physicalHeightMM = physicalHeightMM
    self.physicalWidthMM = physicalWidthMM
    self.appearance = appearance
  }

  public init(_ drawing: Drawing) {
    self.init(physicalHeightMM: drawing.units.intendedPhysicalFieldMM?.height ?? 100,
      physicalWidthMM: drawing.units.intendedPhysicalFieldMM?.width,
      appearance: drawing.units.nominalPenWidthMM.map { DrawingStrokeAppearance(source: .nominal, widthMM: $0) })
  }

  public func render(_ program: DrawingProgram) throws -> Data {
    try artwork(program).referencePNG()
  }

  package func artwork(_ program: DrawingProgram, target: DrawingTarget? = nil) throws -> ArtistArtwork {
    guard [PortraitDrawingPreview.artworkRenderer, PortraitDrawingPreview.rendererRevision,
      PortraitDrawingPreview.comparisonRenderer].contains(renderer) else {
      throw CorpusError.invalid("Unsupported preview recipe.")
    }
    if let physicalWidthMM {
      let size = try Size2<FieldSpace>(width: physicalWidthMM, height: physicalHeightMM)
      guard program.fieldExtent.preservesAspect(at: size) else { throw ArtistArtwork.Refusal.scale }
    }
    // A recipe records how the ink looked. It cannot override the authored
    // pen. Only the admitted target can establish a different material width.
    let artwork = try ArtistArtwork(program, heightMM: physicalHeightMM, target: target)
    if let width = appearance?.widthMM, width != artwork.estimate.policy.penWidthMM {
      throw ArtistArtwork.Refusal.penOrRole
    }
    return artwork
  }

  /// A forensic replay may need the exact bytes of a discontinued renderer.
  /// These bytes do not represent permission to display the archived image.
  func verifyPixels(_ program: DrawingProgram, bytes: Data, target: DrawingTarget? = nil) throws -> Bool {
    if renderer == PortraitDrawingPreview.comparisonRenderer, physicalHeightMM == 100, appearance == nil {
      let extent = program.fieldExtent
      let field = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0, maxX: extent.width, maxY: extent.height)
      let geometry = DrawingRenderGeometry.authored(program, physicalHeightMM: 100)
      return try PortraitDrawingPreview.verifiesReference(bytes, field: field, geometry: geometry)
    }
    if renderer == PortraitDrawingPreview.rendererRevision, physicalHeightMM.isFinite, physicalHeightMM > 0 {
      return try PortraitDrawingPreview.verifiesLegacy(bytes, program: program, physicalHeightMM: physicalHeightMM, appearance: appearance)
    }
    guard renderer == PortraitDrawingPreview.artworkRenderer else { return false }
    return try artwork(program, target: target).referencePNG() == bytes
  }
}

public struct CorpusAttemptCapture: Sendable {
  package var draftInput: FrozenImageInputRecord?
  public let id: UUID
  public let provenance: ArtistProvenance?
  public let document: StrokeDocument?
  public let program: DrawingProgram?
  public let diagnostics: [CorpusDiagnostic]
  public let compilerDiagnostics: [CorpusDiagnostic]?
  public let outcome: CorpusAttemptOutcome
  public let drawing: DrawingRef?
  public let parents: [UUID]
  public let inputBytes: Data?
  public let rawOutput: Data?
  public let previewPNG: Data?
  public let previewRecipe: CorpusPreviewRecipe?
  public let missing: [CorpusMissing]
  public let source: PhotoRef?
  public let origin: CorpusAttemptOrigin
  public let evidence: [CorpusArtifactCapture]
  public let createdAt: Date?

  public init(id: UUID, provenance: ArtistProvenance?, document: StrokeDocument?, program: DrawingProgram?,
    diagnostics: [CorpusDiagnostic], outcome: CorpusAttemptOutcome, drawing: DrawingRef? = nil,
    parents: [UUID] = [], inputBytes: Data? = nil, rawOutput: Data? = nil, previewPNG: Data? = nil,
    previewRecipe: CorpusPreviewRecipe? = nil, missing: [CorpusMissing] = [], source: PhotoRef? = nil,
    origin: CorpusAttemptOrigin = .executed, evidence: [CorpusArtifactCapture] = [], createdAt: Date? = nil,
    compilerDiagnostics: [CorpusDiagnostic]? = nil) {
    self.id = id; self.provenance = provenance; self.document = document; self.program = program
    self.diagnostics = diagnostics; self.compilerDiagnostics = compilerDiagnostics
    self.outcome = outcome; self.drawing = drawing; self.parents = parents
    self.inputBytes = inputBytes; self.rawOutput = rawOutput; self.previewPNG = previewPNG
    self.previewRecipe = previewRecipe; self.missing = missing; self.source = source
    self.origin = origin; self.evidence = evidence; self.createdAt = createdAt
  }
}

public struct CorpusBlob: Codable, Equatable, Sendable {
  public let digest: ExchangeDigest
  public let bytes: Data
  init(_ bytes: Data) { self.bytes = bytes; digest = .hash(bytes) }

  func verify(allowEmpty: Bool = false) throws {
    guard allowEmpty || !bytes.isEmpty, bytes.count <= CorpusLimits.blobBytes, digest == .hash(bytes) else {
      throw CorpusError.invalid("An artifact is empty, oversized or has the wrong checksum.")
    }
  }

  func verifyPNG() throws {
    try verify()
    guard let image = CGImageSourceCreateWithData(bytes as CFData, nil), CGImageSourceGetCount(image) == 1,
      CGImageSourceGetType(image) as String? == "public.png",
      let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= 4096, height <= 4096,
      CGImageSourceCreateImageAtIndex(image, 0, nil) != nil else { throw CorpusError.invalid("Preview PNG is not decodable.") }
  }
}

public struct CorpusDocument: Codable, Equatable, Sendable {
  public let id: ProgramID
  public let fieldExtent: Size2<FieldSpace>
  public let strokes: [LogicalStroke]
  public let source: DrawingSourceProvenance
  let locations: [StrokeLocations]?

  init(_ document: StrokeDocument) {
    id = document.id; fieldExtent = document.fieldExtent; strokes = document.strokes; source = document.source
    locations = document.locations
  }

  public var document: StrokeDocument {
    .init(id: id, fieldExtent: fieldExtent, strokes: strokes, source: source, locations: locations)
  }
}

public enum CorpusInputCustody: Codable, Equatable, Sendable {
  case blank
  case library(photo: PhotoRef, input: ImageInputRef?, original: ExchangeDigest)
  case privateBytes(CorpusBlob)
  case unavailable(reason: String)
}

public struct CorpusArtifact: Codable, Equatable, Sendable {
  public let role: CorpusArtifactRole
  public let blob: CorpusBlob
}

public struct CorpusAttempt: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public let outcome: CorpusAttemptOutcome
  public let origin: CorpusAttemptOrigin
  public let provenance: ArtistProvenance?
  public let custody: CorpusInputCustody
  public let sourceProof: CorpusSourceProof?
  public let drawing: DrawingRef?
  public let drawingProof: CorpusDrawingProof?
  public let targetBasisAttempt: UUID?
  public let parents: [UUID]
  public let document: CorpusDocument?
  public let program: DrawingProgram?
  public let canonicalStroke: CorpusBlob?
  public let preview: CorpusBlob?
  public let previewRecipe: CorpusPreviewRecipe?
  public let rawOutput: CorpusBlob?
  public let diagnostics: [CorpusDiagnostic]
  public let compilerDiagnostics: [CorpusDiagnostic]?
  public let evidence: [CorpusArtifact]
  public let createdAt: Date?
  public let missing: [CorpusMissing]

  func verify() throws {
    let facts = missing.map(\.fact)
    guard Set(facts).count == facts.count, missing.allSatisfy({ CorpusLimits.text($0.reason) }),
      parents.count <= CorpusLimits.links, !parents.contains(id), Set(parents).count == parents.count,
      evidence.count <= CorpusArtifactRole.allCases.count, Set(evidence.map(\.role)).count == evidence.count,
      diagnostics.count <= CorpusLimits.links,
      diagnostics.allSatisfy({ CorpusLimits.text($0.code) && CorpusLimits.text($0.detail) }) else {
      throw CorpusError.invalid("Invalid attempt observations.")
    }
    let sourceUnavailable: Bool
    if case .unavailable = custody { sourceUnavailable = true } else { sourceUnavailable = false }
    for (absent, fact) in [(provenance == nil, CorpusMissing.Fact.provenance), (sourceUnavailable, .input),
      (document == nil, .document), (program == nil, .program), (preview == nil, .preview),
      (preview != nil && previewRecipe == nil, .previewReplay), (rawOutput == nil, .rawOutput),
      (drawing == nil, .drawing), (provenance?.target == nil, .target), (canonicalStroke == nil, .canonicalStroke),
      (diagnostics.isEmpty, .diagnostics)] where absent != facts.contains(fact) {
      throw CorpusError.invalid("Missing-state declaration disagrees for \(fact.rawValue).")
    }
    guard createdAt?.timeIntervalSince1970.isFinite ?? true else { throw CorpusError.invalid("Invalid attempt time.") }
    if let compilerDiagnostics {
      let lifecycleCodes = ["artist-invocation", "studio-operation"]
      guard document != nil, compilerDiagnostics == diagnostics.filter({ !lifecycleCodes.contains($0.code) }) else {
        throw CorpusError.invalid("Compiler evaluation differs from the attempt's mechanical diagnostics.")
      }
    }
    let prepared = origin == .preparedComposite || origin == .workerReplay || origin == .workerJoin
    switch outcome {
    case .accepted:
      let reused = origin == .retainedMarkBankReuse && document == nil && evidence.contains { $0.role == .modelReceipt }
      guard diagnostics.isEmpty, program != nil || (prepared && document != nil) || reused else {
        throw CorpusError.invalid("Accepted evidence needs a compiled program or a verified prepared/reused model artifact.")
      }
    case .corrected:
      guard program != nil, !parents.isEmpty else { throw CorpusError.invalid("Correction needs a compiled successor and predecessor.") }
    case .rejected:
      guard !diagnostics.isEmpty, program == nil, drawing == nil else { throw CorpusError.invalid("Compiler rejection has incompatible outcome evidence.") }
    case .failed:
      guard !diagnostics.isEmpty else { throw CorpusError.invalid("Failed invocation is missing its diagnostic.") }
    case .cancelled: break
    }
    if case let .library(photo, input, original) = custody {
      guard let sourceProof else { throw CorpusError.invalid("Verified Library custody needs exact source records.") }
      let geometry: ArtistImageGeometry?
      if case .image(_, let exact, _) = provenance?.input { geometry = exact } else { geometry = nil }
      if let draft = sourceProof.draftReference {
        guard input == nil, drawing == nil, provenance?.identity.artist == CodexStrokeProfile.producer,
          case .image(_, _, .present(let exact)) = provenance?.input, draft == exact else {
          throw CorpusError.invalid("A draft crop must belong to the exact unsaved Codex attempt.")
        }
      }
      try sourceProof.verify(photo: photo, input: input ?? sourceProof.draftReference, original: original, geometry: geometry)
    } else if sourceProof != nil { throw CorpusError.invalid("Source proof is outside Library custody.") }
    switch (custody, provenance?.input) {
    case (.blank, .blank), (.blank, nil): break
    case let (.library(_, input, digest), .image(expected, _, reference)):
      guard digest == expected else { throw CorpusError.invalid("Source original does not match artist input.") }
      if case .present(let exact) = reference, (input ?? sourceProof?.draftReference) != exact {
        throw CorpusError.invalid("Source input reference mismatch.")
      }
    case (.library, nil): break
    case let (.privateBytes(blob), .image(digest, _, _)):
      try blob.verify()
      guard blob.digest == digest else { throw CorpusError.invalid("Private source bytes do not match artist input.") }
    case let (.unavailable(reason), _):
      guard CorpusLimits.text(reason), facts.contains(.input) else { throw CorpusError.invalid("Missing source custody reason.") }
    default: throw CorpusError.invalid("Source custody contradicts artist input.")
    }
    if let provenance {
      guard CorpusLimits.text(provenance.identity.artist), CorpusLimits.text(provenance.identity.revision),
        provenance.identity.modelRevision.map(CorpusLimits.text) ?? true,
        provenance.instructions?.utf8.count ?? 0 <= CorpusLimits.blobBytes else { throw CorpusError.invalid("Invalid producer identity or instructions.") }
      _ = try JSONSerialization.jsonObject(with: provenance.settingsJSON, options: .fragmentsAllowed)
    }
    if let proof = drawingProof {
      guard let drawing else { throw CorpusError.invalid("Drawing proof has no exact reference.") }
      let proved = try proof.verify(reference: drawing)
      switch custody {
      case .blank:
        guard proof.input == .none else { throw CorpusError.invalid("A blank request cannot bind an image-input Drawing.") }
      case .library(_, .some(let input), _):
        guard proof.input == .present(input) else { throw CorpusError.invalid("Drawing and custody declare different prepared inputs.") }
      case .library(_, nil, _), .privateBytes, .unavailable: break
      }
      guard program == nil || program == proved else { throw CorpusError.invalid("The Drawing proof binds a different compiled program.") }
    } else if drawing != nil, !facts.contains(.lineage) {
      throw CorpusError.invalid("Linked Drawing needs proof or a missing-lineage reason.")
    }
    if let document, let locations = document.locations {
      guard locations.count == document.strokes.count, zip(locations, document.strokes).allSatisfy({ locations, stroke in
        locations.points.count == stroke.path.points.count && ([locations.statement] + locations.points).allSatisfy {
          $0.line > 0 && $0.column > 0 && $0.byteOffset >= 0 && $0.byteOffset < StrokeText.maximumBytes
        }
      }) else { throw CorpusError.invalid("Stroke location map does not cover the captured candidate.") }
    }
    let hasObservation = evidence.contains { $0.role == .targetObservation }
    if hasObservation || targetBasisAttempt != nil {
      guard hasObservation, targetBasisAttempt != id, provenance?.identity.artist == CodexStrokeProfile.producer else {
        throw CorpusError.invalid("Prepare basis needs observed Codex target evidence.")
      }
    }
    if provenance?.identity.artist == HandAuthoredStroke.producer {
      try verifyHandAuthoredStroke()
    } else if provenance?.identity.artist == CodexStrokeProfile.producer {
      try verifyCodexStroke()
    } else if let document, let rawOutput, document.locations != nil, let style = document.strokes.first?.style {
      guard try StrokeText.parse(rawOutput.bytes, id: document.id, source: document.source, style: style) == document.document else {
        throw CorpusError.invalid("Raw Stroke text differs from the typed candidate or source locations.")
      }
    }
    if let document, let provenance, provenance.identity.artist == CodexStrokeProfile.producer {
      try verifyCodexCompilation(document.document, provenance: provenance)
    } else if let program, let document {
      if let provenance {
        do { try ArtistHost.validateBudget(document.document, budget: provenance.budget, target: provenance.target) }
        catch is ArtistDiagnostic { throw CorpusError.invalid("Typed Stroke exceeds its admitted artist budget.") }
      }
      guard try StrokeCompiler.compile(document.document) == program else {
        throw CorpusError.invalid("Typed Stroke does not compile to the exact program.")
      }
    } else if let document, program == nil {
      // Budget refusals can leave compileable geometry. Semantic refusals must
      // reproduce the compiler's own code and available point/stroke identity.
      do { _ = try StrokeCompiler.compile(document.document) }
      catch let error as StrokeDiagnostic {
        guard diagnostics.contains(where: { $0.code == error.code.rawValue && $0.strokeID == error.strokeID && $0.pointIndex == error.pointIndex &&
          $0.line == error.location?.line && $0.column == error.location?.column && $0.byteOffset == error.location?.byteOffset }) else {
          throw CorpusError.invalid("Retained diagnostic differs from the Stroke compiler.")
        }
      }
    }
    if let canonicalStroke {
      try canonicalStroke.verify()
      guard let program, try StrokeText.writeCanonical(program).data == canonicalStroke.bytes else {
        throw CorpusError.invalid("Canonical Stroke text differs from the program.")
      }
    } else if let program, (try? StrokeText.writeCanonical(program)) != nil {
      throw CorpusError.invalid("Supported canonical Stroke text was omitted.")
    }
    if let preview { try preview.verifyPNG() }
    if let previewRecipe {
      guard let program, let preview, try previewRecipe.verifyPixels(program, bytes: preview.bytes, target: provenance?.target) else {
        throw CorpusError.invalid("Preview does not replay from its pinned render inputs.")
      }
    }
    if let rawOutput { try rawOutput.verify(allowEmpty: true) }
    for artifact in evidence {
      switch artifact.role {
      case .preparedInput, .workerInput, .workerPreview: try artifact.blob.verifyPNG()
      case .targetObservation:
        guard provenance?.identity.artist == CodexStrokeProfile.producer else {
          throw CorpusError.invalid("A target observation requires its matching Codex request profile.")
        }
        try artifact.blob.verify()
      default: try artifact.blob.verify()
      }
    }
    try verifyModelArtifacts(facts: Set(facts))
  }

  private func verifyCodexCompilation(_ document: StrokeDocument, provenance: ArtistProvenance) throws {
    // A stopped invocation may have returned a typed candidate before evaluation.
    if program == nil && compilerDiagnostics == nil && (outcome == .cancelled || outcome == .failed) { return }
    let replayed: DrawingProgram?
    let diagnostic: ArtistDiagnostic?
    do {
      try ArtistHost.validateBudget(document, budget: provenance.budget, target: provenance.target)
      replayed = try StrokeCompiler.compile(document)
      diagnostic = nil
    } catch let refusal as ArtistDiagnostic {
      if program != nil { throw CorpusError.invalid("Typed Stroke exceeds its admitted artist budget.") }
      replayed = nil
      diagnostic = refusal
    } catch let refusal as StrokeDiagnostic {
      replayed = nil
      diagnostic = .stroke(refusal)
    }
    let observations = diagnostic.map { [CorpusDiagnostic($0)] } ?? []
    guard program == replayed, compilerDiagnostics == observations else {
      throw CorpusError.invalid("Retained Codex evaluation differs from the ArtistHost admission order and diagnostic.")
    }
  }

  func prepareObservation() throws -> DrawingDestinationAuthoringTarget? {
    guard let blob = evidence.first(where: { $0.role == .targetObservation })?.blob else { return nil }
    let witness = try JSONDecoder().decode(DrawingDestinationAuthoringTarget.self, from: blob.bytes)
    guard try DrawingArtifactCoding.encoder().encode(witness) == blob.bytes else {
      throw CorpusError.invalid("Prepare evidence differs from its exact typed encoding.")
    }
    return witness
  }

  private func verifyCodexStroke() throws {
    guard let provenance, provenance.identity.revision == CodexStrokeProfile.revision,
      let modelRevision = provenance.identity.modelRevision, case .sample(let sample) = provenance.attempt,
      sample == id else { throw CorpusError.invalid("Codex attempt identity or profile differs.") }
    let settings = try JSONDecoder().decode(CodexStrokeProfile.Settings.self, from: provenance.settingsJSON)
    guard (settings.guideKind == nil) == (settings.guidePNG == nil),
      (settings.guideKind == nil) == (settings.guideGeometry == nil),
      settings.guideKind?.requiresPhoto != true || settings.preparedPNG != nil else {
      throw CorpusError.invalid("Codex guide lacks its declared inputs.")
    }
    if let corrected = settings.correctionOf {
      guard corrected != id, settings.refusedRaw != nil, settings.refusedDiagnostics != nil,
        parents == [corrected] || (parents.isEmpty && missing.contains { $0.fact == .lineage }) else {
        throw CorpusError.invalid("Codex correction does not bind its refused input.")
      }
    } else if !parents.isEmpty || settings.refusedRaw != nil || settings.refusedDiagnostics != nil {
      throw CorpusError.invalid("Codex first pass has correction inputs.")
    }
    let png = evidence.first { $0.role == .preparedInput }?.blob
    let luminance = evidence.first { $0.role == .analysis }?.blob
    switch provenance.input {
    case .blank:
      guard png == nil, luminance == nil, settings.preparedPNG == nil else {
        throw CorpusError.invalid("Blank Codex request has photo evidence.")
      }
    case .image:
      struct Prepared: Decodable { let raster: ExchangeAssetDescriptor }
      guard let png, let luminance, let proof = sourceProof?.input, png.digest == settings.preparedPNG else {
        throw CorpusError.invalid("Codex photo request lacks its exact prepared raster.")
      }
      let raster = try JSONDecoder().decode(Prepared.self, from: proof.bytes).raster
      guard raster.asset.encoding == "array-float64", raster.asset.object == luminance.digest,
        try DrawingPreparedRaster.pngOrEncodedOriginal(.init(descriptor: raster, bytes: luminance.bytes)) == png.bytes else {
        throw CorpusError.invalid("Codex request pixels differ from its retained ImageInput.")
      }
    case .unavailable:
      throw CorpusError.invalid("Codex cannot submit an unavailable input.")
    }

    let observed = evidence.first { $0.role == .targetObservation }?.blob
    let observation = try prepareObservation()
    guard settings.targetObservation == observed?.digest, observation?.target == provenance.target,
      observation.map({ $0.sourceField == settings.field && $0.target.intendedSize == provenance.requestedSize }) ?? true else {
      throw CorpusError.invalid("Codex target does not match the observed Prepare evidence.")
    }
    if let observation { _ = try observation.verify() }
    if let document {
      guard let rawOutput, try settings.parse(rawOutput.bytes) == document.document else {
        throw CorpusError.invalid("Codex raw Stroke differs from its typed candidate.")
      }
    } else if outcome == .rejected {
      guard let rawOutput, compilerDiagnostics == nil else {
        throw CorpusError.invalid("Codex parser refusal does not bind an exact response.")
      }
      do { _ = try settings.parse(rawOutput.bytes) }
      catch let diagnostic as StrokeDiagnostic {
        guard diagnostics == [CorpusDiagnostic(.stroke(diagnostic))] else {
          throw CorpusError.invalid("Codex parser diagnostics do not replay.")
        }
        return
      }
      throw CorpusError.invalid("Codex response does not replay its parser refusal.")
    }
    if let drawingProof {
      struct Receipt: Decodable {
        let profile: String
        let model: String
        let modelRevision: String
        let reasoningEffort: String?
      }
      let receipt = try JSONDecoder().decode(Receipt.self, from: drawingProof.producer.bytes)
      guard receipt.profile == CodexStrokeProfile.producer + "/" + CodexStrokeProfile.revision,
        receipt.model + "/" + receipt.modelRevision == modelRevision,
        receipt.reasoningEffort == settings.reasoningEffort else {
        throw CorpusError.invalid("Codex model identity differs from the bound Drawing receipt.")
      }
    }
  }

  private func verifyHandAuthoredStroke() throws {
    guard let provenance, provenance.identity.revision == "1", provenance.input == .blank, let rawOutput else {
      throw CorpusError.invalid("Hand-authored Stroke lacks the exact input or parser profile.")
    }
    let settings = try JSONDecoder().decode(HandAuthoredStroke.Settings.self, from: provenance.settingsJSON)
    if let document {
      guard try settings.parse(rawOutput.bytes) == document.document else {
        throw CorpusError.invalid("Raw Stroke text differs from the typed candidate or source locations.")
      }
    } else if outcome == .rejected {
      do { _ = try settings.parse(rawOutput.bytes) }
      catch let diagnostic as StrokeDiagnostic {
        guard diagnostics == [CorpusDiagnostic(.stroke(diagnostic))] else {
          throw CorpusError.invalid("Raw Stroke text does not replay the exact parser refusal.")
        }
        return
      }
      throw CorpusError.invalid("Raw Stroke text does not replay the exact parser refusal.")
    }
    if let drawingProof {
      struct Receipt: Decodable { let profile: String; let originalUTF8: Data }
      let receipt = try JSONDecoder().decode(Receipt.self, from: drawingProof.producer.bytes)
      guard receipt.profile == HandAuthoredStroke.producer + "/1", receipt.originalUTF8 == rawOutput.bytes else {
        throw CorpusError.invalid("Raw Stroke text differs from the bound hand-authored Drawing.")
      }
    }
  }
}


enum CorpusLimits {
  static let blobBytes = 16 * 1024 * 1024
  static let recordBytes = 48 * 1024 * 1024
  static let totalBytes = 512 * 1024 * 1024
  static let count = 2048
  static let links = 256
  static let textBytes = 8192
  static func text(_ value: String) -> Bool {
    !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= textBytes
  }
}
