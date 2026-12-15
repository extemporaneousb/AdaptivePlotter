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
  case preparedInput, analysis, workerInput, workerPreview, workerProvenance, workerResponse, modelReceipt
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
  public let appearance: DrawingStrokeAppearance?

  public init(physicalHeightMM: Double, appearance: DrawingStrokeAppearance? = nil) {
    renderer = PortraitDrawingPreview.rendererRevision
    self.physicalHeightMM = physicalHeightMM
    self.appearance = appearance
  }

  public init(_ drawing: Drawing) {
    self.init(physicalHeightMM: drawing.units.intendedPhysicalFieldMM?.height ?? 100,
      appearance: drawing.units.nominalPenWidthMM == nil ? .unknown : nil)
  }

  public func render(_ program: DrawingProgram) throws -> Data {
    guard renderer == PortraitDrawingPreview.rendererRevision,
      physicalHeightMM.isFinite, physicalHeightMM > 0 else { throw CorpusError.invalid("Unsupported preview recipe.") }
    return try PortraitDrawingPreview.png(program, physicalHeightMM: physicalHeightMM, appearance: appearance)
  }
}

public struct CorpusAttemptCapture: Sendable {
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
      try sourceProof.verify(photo: photo, input: input, original: original, geometry: geometry)
    } else if sourceProof != nil { throw CorpusError.invalid("Source proof is outside Library custody.") }
    switch (custody, provenance?.input) {
    case (.blank, .blank), (.blank, nil): break
    case let (.library(_, input, digest), .image(expected, _, reference)):
      guard digest == expected else { throw CorpusError.invalid("Source original does not match artist input.") }
      if case .present(let exact) = reference, input != exact { throw CorpusError.invalid("Source input reference mismatch.") }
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
    if provenance?.identity.artist == HandAuthoredStroke.producer {
      try verifyHandAuthoredStroke()
    } else if let document, let rawOutput, document.locations != nil, let style = document.strokes.first?.style {
      guard try StrokeText.parse(rawOutput.bytes, id: document.id, source: document.source, style: style) == document.document else {
        throw CorpusError.invalid("Raw Stroke text differs from the typed candidate or source locations.")
      }
    }
    if let program, let document {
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
      guard let program, let preview, try previewRecipe.render(program) == preview.bytes else {
        throw CorpusError.invalid("Preview does not replay from its pinned render inputs.")
      }
    }
    if let rawOutput { try rawOutput.verify(allowEmpty: true) }
    for artifact in evidence {
      switch artifact.role {
      case .preparedInput, .workerInput, .workerPreview: try artifact.blob.verifyPNG()
      default: try artifact.blob.verify()
      }
    }
    try verifyModelArtifacts(facts: Set(facts))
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
