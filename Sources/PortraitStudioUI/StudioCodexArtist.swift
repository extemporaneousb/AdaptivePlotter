import DrawingLibrary
import Foundation
import ImageIO
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary

/// Holds the verified source locally. Only the PNG derived from the retained
/// raster crosses the model boundary; the original is for local provenance.
struct StudioCodexPhoto: Sendable {
  let frozen: FrozenImageInputRecord
  let input: ArtistImageInput
  let raster: PortraitRaster
  let luminance: Data
  let field: Size2<FieldSpace>
  let png: Data

  static func load(_ reference: ImageInputRef, photo: PhotoRef?, from library: DrawingLibrary) async throws -> Self {
    let frozen = try await library.input(reference)
    guard frozen.record.supportsSourceProjection else { throw StudioCodexError.cropUnavailable }
    return try await verify(frozen, photo: photo)
  }

  /// Use the same verified grayscale projection for a draft crop and for a
  /// saved variant. A draft has no Library input link until Save succeeds.
  fileprivate static func verify(_ frozen: FrozenImageInputRecord, photo: PhotoRef?) async throws -> Self {
    try Task.checkCancellation()
    let work = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      guard photo == nil || photo == frozen.photo.reference,
        // A fresh transform comes from the native factory. Its in-memory
        // input has no carrier admission yet. Both paths require the original
        // Photo's carrier proof and independently reproduce both matrices.
        frozen.photo.record.supportsSourceProjection,
        let original = frozen.photo.assets.first(where: { $0.descriptor.asset == frozen.photo.record.original }),
        let asset = frozen.assets.first(where: { $0.descriptor.asset == frozen.record.raster }),
        asset.descriptor.asset.encoding == "array-float64",
        let preparation = try ExchangeJSON.validate(frozen.record.originalJSON)["preparation"] as? [String: Any],
        preparation["id"] as? String == "adaptiveplotter.portrait-preparation",
        let revision = preparation["version"] as? String,
        ["portrait-analysis-v1", "portrait-analysis-v2"].contains(revision),
        let object = preparation["record"] as? String,
        let evidence = frozen.assets.first(where: { $0.descriptor.asset.object.description == object }) else {
        throw StudioCodexError.cropUnavailable
      }
      let raster = try JSONDecoder().decode(PortraitRaster.self, from: evidence.bytes)
      let field = try PortraitVectorizer.fieldExtent(for: raster)
      guard raster.analysisGeometry?.preprocessingRevision == revision,
        case .image(let input) = try PortraitDrawingImages.artistInput(data: original.bytes,
        raster: raster, fieldExtent: field, reference: .present(frozen.reference)) else { throw StudioCodexError.cropUnavailable }
      guard input.geometry.encodedSourceToInput == frozen.record.sourceToInput,
        input.geometry.inputToField == frozen.record.inputToField,
        raster.width == frozen.record.preparedSize.width, raster.height == frozen.record.preparedSize.height,
        raster.luminance.count * 8 == asset.bytes.count else { throw StudioCodexError.cropGeometry }
      let matches = asset.bytes.withUnsafeBytes { bytes in
        raster.luminance.enumerated().allSatisfy { index, value in
          UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self)) == value.bitPattern
        }
      }
      guard matches else { throw StudioCodexError.cropPixels }
      let png = try DrawingLibraryThumbnail.displayPixels(asset)
      guard let image = CGImageSourceCreateWithData(png as CFData, nil),
        CGImageSourceGetType(image) as String? == "public.png" else { throw StudioCodexError.cropUnavailable }
      try Task.checkCancellation()
      return Self(frozen: frozen, input: input, raster: raster, luminance: asset.bytes, field: field, png: png)
    }
    return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
  }
}

extension PortraitAuthoringRenderer {
  func codexCrop(photo: FrozenPhotoRecord, data: Data, options: PortraitAnalysisOptions,
    displayedRaster: PortraitRaster?) async throws -> StudioCodexPhoto {
    let raster: PortraitRaster
    if let displayedRaster {
      raster = displayedRaster
    } else {
      let source = try await preparedSource(data: data)
      raster = try PortraitImageAnalyzer.analyze(preparedSource: source, options: options, maximumDimension: 320)
    }
    try Task.checkCancellation()
    let digest = ExchangeDigest.hash(try DrawingArtifactCoding.encoder().encode(raster))
    let revision = PortraitVectorizer.stableID("studio-codex-crop-v1|\(photo.reference.digest)|\(digest)")
    guard let frozen = try PortraitDrawingImages.input(raster: raster, field: PortraitVectorizer.fieldExtent(for: raster),
      data: data, photo: photo, identity: .init(issuer: photo.reference.issuer, revision: revision)) else {
      throw StudioCodexError.cropUnavailable
    }
    return try await StudioCodexPhoto.verify(frozen, photo: photo.reference)
  }
}

enum StudioCodexError: LocalizedError {
  case cropUnavailable, cropGeometry, cropPixels, identityMismatch, fieldMismatch

  var errorDescription: String? {
    switch self {
    case .cropUnavailable: "The selected photo variant does not have a supported, verifiable prepared crop."
    case .cropGeometry: "The crop dimensions or transforms differ from the photo preparation."
    case .cropPixels: "The pixels differ from the prepared crop."
    case .identityMismatch: "Codex returned an identity that differs from the configured model."
    case .fieldMismatch: "The previously prepared field does not match this authoring field."
    }
  }
}

struct StudioCodexRepair: Sendable {
  let attempt: UUID
  let raw: Data
  let diagnostics: [CorpusDiagnostic]
}

actor StudioCodexRaw {
  private(set) var bytes: Data?
  private(set) var cliVersion: String?

  func set(_ response: CodexModelResponse) {
    bytes = response.bytes
    cliVersion = response.cliVersion
  }
}

struct StudioCodexArtist: Artist {
  typealias Settings = CodexStrokeProfile.Settings
  let transport: any CodexModelTransport
  let remote: CodexModelRequest
  let approvedIdentity: CodexModelIdentity
  let raw: StudioCodexRaw

  func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) async throws -> StrokeDocument {
    let response = try await transport.invoke(remote)
    try Task.checkCancellation()
    guard response.identity == approvedIdentity else {
      throw StudioCodexError.identityMismatch
    }
    await raw.set(response)
    await request.capture?.record(.artifact(.rawOutput, response.bytes))
    try Task.checkCancellation()
    return try request.settings.parse(response.bytes)
  }

  static func submission(for request: ArtistRequest<Settings>, repair: StudioCodexRepair?,
    preparedPNG: Data?) throws -> CodexModelRequest {
    let text = try prompt(for: request, repair: repair)
    try CodexModelRequest.validatePrompt(text)
    return .init(purpose: repair == nil ? .drawing : .correction, prompt: text, images: preparedPNG.map { [$0] } ?? [])
  }

  static func prompt(for request: ArtistRequest<Settings>, repair: StudioCodexRepair?) throws -> String {
    // Public drawing constraints only. Drawing, Library, device and calibration
    // identifiers remain in local evidence.
    struct Target: Encodable {
      let widthMM: Double
      let heightMM: Double
      let xStepsPerMM: Double
      let yStepsPerMM: Double
      let wireIncrementMM: Double
      let usefulLengthMM: Double?
      let centerlineSpacingMM: Double?
      let nominalPenWidthMM: Double?
      let effectiveWidthMM: Double?
      let widthSource: String?
      let minimumClearGapMM: Double?
      let evidence: String
      init(_ target: DrawingTarget, style: StrokeStyle) {
        widthMM = target.intendedSize.width; heightMM = target.intendedSize.height
        xStepsPerMM = target.axisResolution.xStepsPerMM; yStepsPerMM = target.axisResolution.yStepsPerMM
        wireIncrementMM = target.wireIncrementMM
        usefulLengthMM = target.material.minimumUsefulLengthMM
        centerlineSpacingMM = target.material.minimumCenterlineSpacingMM
        nominalPenWidthMM = target.material.nominalWidthMM
        let appearance = DrawingStrokeAppearance.placed(style, targetMaterial: target.material, unknownAuthoredWidth: true)
        effectiveWidthMM = appearance.widthMM; widthSource = appearance.source.rawValue
        minimumClearGapMM = target.material.minimumClearGapMM
        evidence = target.resolutionEvidence.source.rawValue
      }
    }
    struct Submission: Encodable {
      let instructions: String
      let cropAttached: Bool
      let fieldWidth: Double
      let fieldHeight: Double
      let requestedWidthMM: Double?
      let requestedHeightMM: Double?
      let target: Target?
      let maximumStrokes: Int
      let maximumPoints: Int
      let seed: UInt64?
      let refusedStroke: String?
      let observations: [CorpusDiagnostic]?
    }
    let photo: Bool
    if case .image = request.input { photo = true } else { photo = false }
    let payload = try DrawingArtifactCoding.encoder().encode(Submission(instructions: request.instructions ?? "",
      cropAttached: photo, fieldWidth: request.settings.field.width, fieldHeight: request.settings.field.height,
      requestedWidthMM: request.requestedSize?.width, requestedHeightMM: request.requestedSize?.height,
      target: request.target.map { Target($0, style: request.settings.style) },
      maximumStrokes: min(request.budget.maximumStrokes, request.target?.budget.maximumStrokes ?? .max),
      maximumPoints: min(request.budget.maximumPoints, request.target?.budget.maximumPoints ?? .max),
      seed: request.seed, refusedStroke: repair.map { String(decoding: $0.raw, as: UTF8.self) },
      observations: repair?.diagnostics))
    return """
      Return the required JSON object with a single stroke string. Put only ASCII Stroke v1 drawing text
      inside that string, with no markdown, comments, tools or prose.
      Write VERSION 1, then FIELD width height matching the exact supplied field, then one or more lines
      STROKE x1 y1 x2 y2 ... in drawing order. Each stroke is one ordered pen-down polyline with at least
      two points and a nonzero segment. Use finite decimal numbers, lower-left origin, X positive right,
      Y positive up, and coordinates inside the field. Repeat the first pair to close a path. One pen.
      Keep within both budgets. There are no device commands. An absent target means unknown device facts.
      Draw according to the supplied instructions and optional prepared raster. If refusedStroke is provided,
      use the included mechanical observations to return one complete corrected drawing.
      The following JSON carries the operator request and quoted input data:
      \(String(decoding: payload, as: UTF8.self))
      """
  }

  struct Receipt: Encodable {
    let profile = CodexStrokeProfile.producer + "/" + CodexStrokeProfile.revision
    let model: String
    let modelRevision: String
    let cliVersion: String?
  }
}
