#if DEBUG
import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudio
@testable import PortraitStudioUI
import SwiftUI
import Testing

@MainActor
struct CodexLivePortraitTests {
  // NASA's Eileen Collins portrait, distributed as astronaut.png by scikit-image v0.25.2.
  private static let sourceSHA256 = "88431cd9653ccd539741b555fb0a46b61558b301d4110412b5bc28b5e3ea6cb5"

  nonisolated private static var enabled: Bool {
    ProcessInfo.processInfo.environment["STUDIO_CODEX_LIVE_PORTRAIT"] == "1"
  }

  @Test("Existing Codex login draws and saves the public NASA portrait", .enabled(if: enabled))
  func livePortraitThroughStudio() async throws {
    let environment = ProcessInfo.processInfo.environment
    let sourceURL = try Self.absoluteURL(environment["STUDIO_CODEX_LIVE_PORTRAIT_SOURCE"],
      variable: "STUDIO_CODEX_LIVE_PORTRAIT_SOURCE")
    let output = try Self.absoluteURL(environment["STUDIO_CODEX_LIVE_PORTRAIT_OUTPUT"],
      variable: "STUDIO_CODEX_LIVE_PORTRAIT_OUTPUT")
    let original = try Data(contentsOf: sourceURL)
    try #require(ExchangeDigest.hash(original).description == Self.sourceSHA256,
      "The source must match the pinned public NASA PNG before Studio can submit anything.")
    let files = FileManager.default
    try files.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

    let root = files.temporaryDirectory.appendingPathComponent("studio-live-portrait-" + UUID().uuidString, isDirectory: true)
    try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let photo = try PortraitDrawingImages.photo(data: original, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: .now)
    let analysis = PortraitAnalysisOptions(cropToFace: false, removeBackground: false,
      manualRegion: .init(x: 95.0 / 512, y: 0, width: 256.0 / 512, height: 300.0 / 512))
    let local = try await StudioArtists.flow.make().draw(input: .init(data: original, photo: photo),
      settings: .init(recipe: .standard, analysisOptions: analysis, strokeStyle: PortraitAuthoringModel.defaultStrokeStyle))
    let input = try #require(local.pendingInput)
    _ = try await library.retain(local.drawing, reason: "Prepare public NASA photo variant", closure: .init(input: input))

    let sketches = PortraitSketchCollection(library: library)
    let transport = CodexArtistClient(report: { print("Studio transport:", $0) })
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    route.focusPhoto(photo.reference)
    route.input = input.reference
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    _ = try await library.setCorpusRetentionEnabled(true)
    let draft = try #require(browser.beginCodexAuthoring(route: route))
    await draft.loadModels()
    try #require(draft.modelReady && draft.model == transport.identity)
    try #require(draft.photoReference == input.reference)
    draft.usePhoto = true
    draft.instruction = """
      Draw a convincing, recognizable single-pen black ink portrait from the attached photograph. Preserve the
      sitter's apparent age, real pose and proportions, distinctive swept hair, attentive eyes, spontaneous smile,
      wide collar ring and a minimal suggestion of spacesuit shoulders. Let the actual hairline, face silhouette,
      eyes and smile carry the likeness. Keep the eye openings and teeth clear. Use selective, confident contour
      polylines, a few well-placed folds and short hatches where they clarify form. Aim for roughly 55–85 strokes
      and 350–650 points with open white space. Omit the flag, background, lettering and patches. Keep all points
      inside the drawing field and account for its lower-left origin.
      """
    if environment["STUDIO_CODEX_LIVE_PORTRAIT_MINIMAL"] == "1" {
      draft.instruction = """
        For this connection check, use the photograph only to choose the angle of one short line.
        Return a single two-point stroke between (5, 5) and (10, 7) or (10, 3), with the required
        Stroke version and field. Do not draw a complete portrait for this minimal check.
        """
    }
    let approvedCrop = try await StudioPreparedPhoto.load(input.reference, photo: photo.reference, from: library)
    try approvedCrop.png.write(to: output.appendingPathComponent("prepared-crop.png"), options: .withoutOverwriting)
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    if draft.canCorrect, environment["STUDIO_CODEX_LIVE_PORTRAIT_ALLOW_CORRECTION"] == "1" {
      draft.approval = true
      await browser.generateCodex(draft, correcting: true, route: navigation).value
    }
    let candidate = try #require(draft.candidate, Comment(rawValue:
      draft.message ?? "Portrait did not compile. Diagnostics: \(draft.diagnostics.map(\.code).joined(separator: ", "))"))
    try #require(draft.phase == .compiled)
    let submittedCrop = try #require(candidate.value.photo?.png)
    try #require(submittedCrop == approvedCrop.png)
    await browser.saveCodex(draft, route: navigation).value
    let reference = try #require(route.drawing, Comment(rawValue: draft.message ?? "Portrait did not save."))
    try #require(sketches.selected?.reference == reference)
    browser.close()
    await browser.stopCodexWork()
    await sketches.shutdown()
    await library.closeLibrary()

    let cold = DrawingLibrary(directoryURL: root)
    let reopened = try await cold.drawing(reference)
    let reloadedCrop = try await StudioPreparedPhoto.load(input.reference, photo: photo.reference, from: cold)
    let evidence = try #require(try await cold.corpusRecord(candidate.value.attempt))
    await cold.closeLibrary()
    guard case .attempt(let attempt) = evidence else {
      Issue.record("Missing the exact hosted Stroke receipt from the reopened Library.")
      return
    }
    let rawStroke = try #require(attempt.rawOutput?.bytes)
    try #require(attempt.drawing == reference && attempt.program == reopened.program)
    try #require(reopened.program == candidate.value.drawing.program)
    try #require(reopened.input == .present(input.reference) && reloadedCrop.png == submittedCrop)
    try #require(reopened.producer == candidate.value.drawing.producer)
    try #require(reopened.producer.id == CodexStrokeProfile.producer && reopened.producer.version == CodexStrokeProfile.revision)
    let receipt = try #require(JSONSerialization.jsonObject(with: reopened.producer.originalJSON) as? [String: String])
    try #require(receipt["model"] == transport.identity.model && receipt["modelRevision"] == transport.identity.revision)

    let program = reopened.program
    let strokeText = try StrokeText.writeCanonical(program).data
    let preview = try PortraitDrawingPreview.png(reopened)
    var measured: [String: Any] = [
      "sourceSHA256": Self.sourceSHA256,
      "preparedCropSHA256": ExchangeDigest.hash(submittedCrop).description,
      "model": transport.identity.model,
      "modelRevision": transport.identity.revision,
      "compilerCorrectionUsed": candidate.corrected,
      "strokes": program.strokes.count,
      "points": program.strokes.reduce(0) { $0 + $1.path.points.count },
      "fieldWidth": program.fieldExtent.width,
      "fieldHeight": program.fieldExtent.height,
    ]
    let cliVersion: String = try #require(receipt["cliVersion"])
    measured["cliVersion"] = cliVersion
    measured["rawStrokeSHA256"] = ExchangeDigest.hash(rawStroke).description
    measured["strokeSHA256"] = ExchangeDigest.hash(strokeText).description
    measured["previewSHA256"] = ExchangeDigest.hash(preview).description
    let metrics = try JSONSerialization.data(withJSONObject: measured, options: [.prettyPrinted, .sortedKeys])

    try strokeText.write(to: output.appendingPathComponent("portrait.stroke"), options: .withoutOverwriting)
    try preview.write(to: output.appendingPathComponent("portrait.png"), options: .withoutOverwriting)
    try rawStroke.write(to: output.appendingPathComponent("portrait-as-authored.stroke"), options: .withoutOverwriting)
    try metrics.write(to: output.appendingPathComponent("metrics.json"), options: .withoutOverwriting)
  }

  private static func absoluteURL(_ path: String?, variable: String) throws -> URL {
    let value = try #require(path, Comment(rawValue: "Set \(variable) for the live portrait test."))
    try #require(value.hasPrefix("/"), Comment(rawValue: "\(variable) requires an absolute path."))
    return URL(fileURLWithPath: value)
  }
}
#endif
