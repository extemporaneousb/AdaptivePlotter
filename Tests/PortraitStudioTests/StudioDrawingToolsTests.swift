import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import SwiftUI
import Testing

@Suite("Drawing workspace authoring", .serialized)
@MainActor
struct StudioDrawingToolsTests {
  @Test("An unavailable crop offers a blank field and requires a new approval")
  func unavailableCrop() async {
    let draft = StudioCodexDraft(photoReference: nil, photoOwner: nil, observation: nil,
      model: DrawingToolsTransport().identity)
    draft.instruction = "Draw a triangle."
    draft.approval = true
    await draft.prepareCrop { throw StudioCodexError.cropUnavailable }.value
    #expect(!draft.approval && !draft.canGenerate && !draft.usePhoto)
    #expect(draft.message != nil && draft.photoReference == nil && draft.crop == nil)
    draft.approval = true
    #expect(draft.canGenerate)
  }

  @Test("A fresh crop needs no prior drawing and joins the Library only on Save", arguments: [false, true])
  func promptFromCrop(blank: Bool) async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let authoring = PortraitAuthoringModel(directory: root, library: library, purpose: .validationFixture)
    let source = FlowAuthoringFixture.image(3)
    await authoring.open(forFraming: true)
    await authoring.addPhoto(data: source, title: "Current crop")
    let photo = try #require(authoring.currentPhotoRef)
    var options = PortraitAnalysisOptions(cropToFace: false, removeBackground: false)
    options.manualRegion = .init(x: 0.1, y: 0.2, width: 0.6, height: 0.6)
    authoring.population.options = options
    let sketches = PortraitSketchCollection(library: library)
    let transport = DrawingToolsTransport(refuseFirst: !blank)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    route.workspace = .drawingStudio
    route.focusPhoto(photo)
    let navigation = Binding(get: { route }, set: { route = $0 })
    let abandoned = try #require(browser.beginCodexForDrawing(authoring, route: route))
    #expect(!abandoned.canGenerate)
    await browser.stopCodexWork()
    let draft = try #require(browser.beginCodexForDrawing(authoring, route: route))
    let deadline = ContinuousClock.now.advanced(by: .seconds(15))
    while draft.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    let crop = try #require(draft.crop, Comment(rawValue: draft.message ?? "Crop did not load"))
    #expect(draft.usePhoto && !draft.approval && !draft.canGenerate)
    #expect(crop.frozen.photo.reference == photo && crop.png != source)
    #expect(crop.raster.analysisGeometry?.crop.width == 24)
    #expect(crop.raster.analysisGeometry?.crop.height == 24)
    #expect(try await library.inputs(for: photo).entries.isEmpty)
    #expect(await transport.requests.isEmpty)
    if !blank { _ = try await library.setCorpusRetentionEnabled(true) }
    draft.usePhoto = !blank
    draft.instruction = "Draw a triangle."
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    if !blank {
      try #require(draft.canCorrect && !draft.approval, Comment(rawValue: draft.message ?? "Expected a geometry refusal"))
      let history = try await library.corpusHistory()
      let refused = try #require(history.compactMap { if case .attempt(let record) = $0 { return record }; return nil }.first)
      #expect(refused.outcome == .rejected && refused.sourceProof?.draftReference == crop.frozen.reference)
      #expect(try await library.inputs(for: photo).entries.isEmpty)
      draft.approval = true
      await browser.generateCodex(draft, correcting: true, route: navigation).value
      #expect(draft.candidate?.parents == [refused.id])
    }
    let candidate = try #require(draft.candidate, Comment(rawValue: draft.message ?? "No candidate"))
    let requests = await transport.requests
    #expect(requests.count == (blank ? 1 : 2) && requests.allSatisfy { $0.images == (blank ? [] : [crop.png]) })
    #expect(candidate.value.drawing.input == (blank ? .none : .present(crop.frozen.reference)))
    #expect(try await library.inputs(for: photo).entries.isEmpty)
    #expect(try await library.drawings(in: .all).entries.isEmpty)
    await browser.saveCodex(draft, route: navigation).value
    let saved = try #require(sketches.selected, Comment(rawValue: draft.message ?? "No selection"))
    #expect(saved.reference == route.drawing && route.photo == (blank ? nil : photo))
    #expect(try await library.inputs(for: photo).entries.count == (blank ? 0 : 1))
    #expect(try await library.drawings(in: .all).entries.count == 1)
    #expect(authoring.population.rounds.isEmpty && authoring.population.options == options)
    let attempts = try await library.corpusHistory().filter { if case .attempt = $0 { return true }; return false }
    #expect(attempts.count == (blank ? 0 : 2))
    #expect(browser.corpusCaptureStatus.issue == nil)
    let reference = try #require(saved.reference)
    browser.close()
    _ = await authoring.shutdown()
    await sketches.shutdown()
    await library.closeLibrary()
    let cold = DrawingLibrary(directoryURL: root)
    #expect(try await cold.drawing(reference).program == saved.program)
    if !blank {
      let restored = try await StudioCodexPhoto.load(crop.frozen.reference, photo: photo, from: cold)
      #expect(restored.png == crop.png && restored.field == crop.field)
      _ = try DrawingSourceOverlay(drawing: saved, input: restored.frozen)
    }
    await cold.closeLibrary()
  }
}

actor DrawingToolsTransport: CodexModelTransport {
  nonisolated let identity = CodexModelIdentity(model: "Fixture", revision: "local")
  let refuseFirst: Bool
  init(refuseFirst: Bool = false) { self.refuseFirst = refuseFirst }
  private(set) var requests: [CodexModelRequest] = []
  func invoke(_ request: CodexModelRequest) async throws -> CodexModelResponse {
    requests.append(request)
    if refuseFirst && requests.count == 1 {
      return .init(bytes: Data("FIELD 100 100\nSTROKE 10 10 50 101 90 10\n".utf8), identity: identity)
    }
    return .init(bytes: Data("FIELD 100 100\nSTROKE 10 10 50 85 90 10 10 10\n".utf8), identity: identity)
  }
}
