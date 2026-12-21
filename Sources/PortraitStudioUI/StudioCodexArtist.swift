import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary

extension PortraitAuthoringRenderer {
  func preparedCrop(photo: FrozenPhotoRecord, data: Data, options: PortraitAnalysisOptions,
    displayedRaster: PortraitRaster?) async throws -> StudioPreparedPhoto {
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
      throw StudioCropError.cropUnavailable
    }
    return try await StudioPreparedPhoto.verify(frozen, photo: photo.reference)
  }
}

extension CodexStrokeProfile.Guide {
  var direction: String {
    switch self {
    case .grid:
      "Use the grid only to locate observed shapes. Check the spacing of landmarks and negative spaces against image 1. Never draw grid lines, numbers or ticks."
    case .flow:
      "Keep the Flow Edge gesture, line rhythm, open shapes and selective detail. Check the contours against the photo. Repair likeness, remove accidental fragments and reconnect meaningful curves. Avoid a wholesale restyle."
    case .revision:
      "Review the previous drawing at its actual proportions. Look for lost likeness, invented expression, tangles and needlessly expensive strokes. Keep what works, fix what fails and apply the new brief."
    }
  }
}

struct StudioArtistGuide: Sendable {
  typealias Kind = CodexStrokeProfile.Guide
  let kind: Kind
  let reference: StudioFlowGuide
  let feedback: String?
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
  let transport: any DrawingModelProvider
  let remote: DrawingModelRequest
  let raw: StudioCodexRaw

  func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) async throws -> StrokeDocument {
    DrawingWorkDiagnostics.record("codexTransportRequests")
    guard let approvedIdentity = remote.selection else { throw StudioCodexError.identityMismatch }
    let response = try await transport.invoke(remote)
    try Task.checkCancellation()
    guard response.identity == approvedIdentity else {
      throw StudioCodexError.identityMismatch
    }
    remote.progress.update(.checking)
    await raw.set(response)
    await request.capture?.record(.artifact(.rawOutput, response.bytes))
    try Task.checkCancellation()
    return try request.settings.parse(response.bytes)
  }

  static func submission(for request: ArtistRequest<Settings>, repair: StudioCodexRepair?,
    preparedPNG: Data?, selection: DrawingModelIdentity, guide: StudioArtistGuide? = nil) throws -> DrawingModelRequest {
    let text = try prompt(for: request, repair: repair, guide: guide)
    try CodexModelRequest.validatePrompt(text)
    return .init(purpose: repair == nil ? .drawing : .correction, prompt: text, images: preparedPNG.map { [$0] } ?? [],
      guidePNG: guide?.reference.png, selection: selection)
  }

  static func prompt(for request: ArtistRequest<Settings>, repair: StudioCodexRepair?,
    guide: StudioArtistGuide? = nil) throws -> String {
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
    struct Observation: Encodable {
      let code: String
      let detail: String
      let pointIndex: Int?
      let line: Int?
      let column: Int?
      let byteOffset: Int?
      let maximum: Int?

      init(_ diagnostic: CorpusDiagnostic) {
        code = diagnostic.code
        detail = diagnostic.detail
        pointIndex = diagnostic.pointIndex
        line = diagnostic.line
        column = diagnostic.column
        byteOffset = diagnostic.byteOffset
        maximum = diagnostic.maximum
      }
    }
    struct Submission: Encodable {
      let instructions: String
      let cropAttached: Bool
      let guideGeometry: String?
      let previousPlotEstimate: String?
      let fieldWidth: Double
      let fieldHeight: Double
      let requestedWidthMM: Double?
      let requestedHeightMM: Double?
      let target: Target?
      let maximumStrokes: Int
      let maximumPoints: Int
      let seed: UInt64?
      let refusedStroke: String?
      let observations: [Observation]?
    }
    let photo: Bool
    if case .image = request.input { photo = true } else { photo = false }
    let payload = try DrawingArtifactCoding.encoder().encode(Submission(instructions: request.instructions ?? "",
      cropAttached: photo, guideGeometry: guide?.reference.geometry, previousPlotEstimate: guide?.feedback,
      fieldWidth: request.settings.field.width, fieldHeight: request.settings.field.height,
      requestedWidthMM: request.requestedSize?.width, requestedHeightMM: request.requestedSize?.height,
      target: request.target.map { Target($0, style: request.settings.style) },
      maximumStrokes: min(request.budget.maximumStrokes, request.target?.budget.maximumStrokes ?? .max),
      maximumPoints: min(request.budget.maximumPoints, request.target?.budget.maximumPoints ?? .max),
      seed: request.seed, refusedStroke: repair.map { String(decoding: $0.raw, as: UTF8.self) },
      observations: repair?.diagnostics.map(Observation.init)))
    guard let policy = PortraitPlotEstimate.Policy(target: request.target,
      requestedHeightMM: request.requestedSize?.height, requestedWidthMM: request.requestedSize?.width,
      referencePenWidthMM: request.settings.style.nominalLineWidth) else {
      throw StudioCropError.fieldMismatch
    }
    let mmPerY = policy.heightMM / request.settings.field.height
    let mmPerX = request.requestedSize.map { $0.width / request.settings.field.width } ?? mmPerY
    let field = request.settings.field
    var images = photo ? """
      Image 1 is the prepared photograph. Use its entire frame as the drawing field. Left, middle and right
      are X = 0, \(field.width / 2), \(field.width). Top, middle and bottom are Y = \(field.height), \(field.height / 2), 0.
      Before drawing, locate the silhouette turns, eye line, mouth corners and chin in these coordinates.
      Check spacing and the shapes of the white gaps. Keep the sitter's actual asymmetries and expression
      unless the brief asks for a change. Leave a contour open where light or neighboring marks explain it.
      """ : "No photograph is attached."
    if let guide {
      images += " Image \(photo ? 2 : 1) is the \(guide.kind.rawValue) in the same field. \(guide.kind.direction)"
    }
    return """
      Make a finished single-pen drawing on white paper following the submission's instructions.
      \(images)
      Plan the whole composition. Each pair of successive points draws a straight segment. Use enough
      points to follow a curve through its changes of direction. Lift the pen across intentional gaps.
      \(policy.prompt)
      Omit or redesign details below the physical limits. Avoid retracing, tiny disconnected flecks
      and needless travel across the field. Visit neighboring marks together instead of jumping across the
      page. Each field unit spans \(mmPerX) mm horizontally and \(mmPerY) mm vertically.
      Return the required JSON object with a single stroke string. Put only ASCII Stroke v1 drawing text
      inside that string, with no markdown, comments, tools or prose.
      Begin that string with these exact two lines:
      VERSION 1
      FIELD \(field.width) \(field.height)
      Then write one or more lines of STROKE x1 y1 x2 y2 ... in drawing order.
      Each stroke is one ordered pen-down polyline with at least
      two points and a nonzero segment. Use finite decimal numbers, lower-left origin, X positive right,
      Y positive up, and coordinates inside the field. Repeat the first pair to close a path. One pen.
      Keep within both budgets. There are no device commands. An absent target means unknown device facts.
      Follow the instructions in the submission. If refusedStroke is provided,
      use the included mechanical observations to return one complete corrected drawing.
      The following JSON carries the operator request and quoted input data:
      \(String(decoding: payload, as: UTF8.self))
      """
  }
}
