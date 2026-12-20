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

  @Test("Restoring a choice keeps provider scope, checks capabilities and never restores consent")
  func preferredModel() async throws {
    let provider = DrawingToolsTransport(selectable: true)
    func draft() -> StudioCodexDraft {
      StudioCodexDraft(photoReference: nil, photoOwner: nil, observation: nil,
        model: provider.identity, catalog: provider.catalog)
    }
    let original = draft()
    original.instruction = "Draw a line."
    original.approval = true
    #expect(!original.canGenerate)
    await original.loadModels()
    #expect(original.model.model == "Fixture" && original.model.effort == .high && !original.approval)
    original.selectModel("Second")
    original.selectEffort(.medium)
    let data = try JSONEncoder().encode(original.preference)
    let restored = draft()
    await restored.loadModels(preferred: try JSONDecoder().decode(StudioCodexDraft.Preference.self, from: data))
    #expect(restored.model == original.model && !restored.approval && restored.instruction.isEmpty)
    #expect(restored.modelNotice == nil)
    let stale = draft()
    await stale.loadModels(preferred: .init(provider: "Fixture", model: "Second", effort: "high"))
    #expect(stale.model.effort == .low && stale.modelNotice != nil)
    let other = draft()
    await other.loadModels(preferred: .init(provider: "Other", model: "Second", effort: "medium"))
    #expect(other.model.model == "Fixture" && other.modelNotice == nil)
    #expect(await provider.requests.isEmpty)
  }

  @Test("An unavailable model leaves an editable prompt and requires a fresh approval")
  func unavailableModel() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let sketches = PortraitSketchCollection(library: library)
    let transport = DrawingToolsTransport(selectable: true, failFirst: true)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    let draft = try #require(browser.beginCodexAuthoring(route: route))
    await draft.loadModels()
    draft.instruction = "Draw a triangle."
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    try #require(draft.canEditFailedRequest && !draft.approval)
    draft.editFailedRequest()
    draft.selectModel("Second")
    #expect(draft.instruction == "Draw a triangle." && !draft.canGenerate && draft.message == nil)
    #expect(await transport.requests.count == 1)
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    #expect(draft.candidate != nil && !draft.canEditFailedRequest)
    #expect(await transport.requests.map { $0.selection?.model } == ["Fixture", "Second"])
    browser.close()
    await browser.stopCodexWork()
    await sketches.shutdown()
    await library.closeLibrary()
  }

  @Test("A fresh crop needs no prior drawing and joins the Library only on Save", arguments: [false, true])
  func promptFromCrop(blank: Bool) async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let authoring = PortraitAuthoringModel(directory: root, library: library)
    let source = FlowAuthoringFixture.image(3)
    await authoring.open(forFraming: true)
    await authoring.addPhoto(data: source, title: "Current crop")
    let photo = try #require(authoring.currentPhotoRef)
    var options = PortraitAnalysisOptions(cropToFace: false, removeBackground: false)
    options.manualRegion = .init(x: 0.1, y: 0.2, width: 0.6, height: 0.6)
    authoring.population.options = options
    let sketches = PortraitSketchCollection(library: library)
    let transport = DrawingToolsTransport(refuseFirst: !blank, selectable: true)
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
    await draft.loadModels()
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
    draft.selectModel("Second")
    #expect(draft.model.effort == .low && !draft.canGenerate && !draft.approval)
    draft.approval = true
    draft.selectEffort(.medium)
    #expect(!draft.approval)
    draft.selectEffort(.high)
    draft.selectModel("unknown")
    let choice = DrawingModelIdentity(model: "Second", revision: "local", effort: .medium)
    #expect(draft.model == choice)
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    if !blank {
      try #require(draft.canCorrect && !draft.approval, Comment(rawValue: draft.message ?? "Expected a geometry refusal"))
      draft.selectModel("Fixture")
      draft.selectEffort(.low)
      #expect(draft.model == choice)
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
    #expect(requests.allSatisfy { $0.selection == choice })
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
    let reopened = try await cold.drawing(reference)
    #expect(reopened.program == saved.program)
    let receipt = try #require(JSONSerialization.jsonObject(with: reopened.producer.originalJSON) as? [String: Any])
    #expect(receipt["model"] as? String == "Second" && receipt["reasoningEffort"] as? String == "medium")
    if !blank {
      let restored = try await StudioCodexPhoto.load(crop.frozen.reference, photo: photo, from: cold)
      #expect(restored.png == crop.png && restored.field == crop.field)
      _ = try DrawingSourceOverlay(drawing: saved, input: restored.frozen)
    }
    await cold.closeLibrary()
  }
}

actor DrawingToolsTransport: DrawingModelProvider, DrawingModelCatalog {
  nonisolated let providerName = "Fixture"
  nonisolated let selectable: Bool
  nonisolated var catalog: (any DrawingModelCatalog)? { selectable ? self : nil }
  func availableModels() -> [DrawingModelOption] {
    [.init(id: "Fixture", title: "Fixture", efforts: [.high, .xhigh], defaultEffort: .high),
     .init(id: "Second", title: "Second", efforts: [.low, .medium], defaultEffort: .low)]
  }

  nonisolated let identity = CodexModelIdentity(model: "Fixture", revision: "local")
  let refuseFirst: Bool
  let failFirst: Bool
  init(refuseFirst: Bool = false, selectable: Bool = false, failFirst: Bool = false) {
    self.failFirst = failFirst
    self.refuseFirst = refuseFirst
    self.selectable = selectable
  }
  private(set) var requests: [CodexModelRequest] = []
  func invoke(_ request: CodexModelRequest) async throws -> CodexModelResponse {
    requests.append(request)
    if failFirst && requests.count == 1 { throw CodexModelError.unavailable }
    let identity = request.selection ?? self.identity
    if refuseFirst && requests.count == 1 {
      return .init(bytes: Data("FIELD 100 100\nSTROKE 10 10 50 101 90 10\n".utf8), identity: identity)
    }
    return .init(bytes: Data("FIELD 100 100\nSTROKE 10 10 50 85 90 10 10 10\n".utf8), identity: identity)
  }
}
