import DrawingLibrary
import Foundation
import PortraitCore
@testable import PortraitArtists
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@MainActor
struct StudioDrawingSetTests {
  @Test("Reframing for a prompt uses the new crop. Returning to the gallery restores the original.")
  func promptCrop() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root)
    await model.open()
    await model.addPhoto(data: try PopulationAuditionTests.source(), title: "Draft crop")
    let photo = try #require(model.currentPhotoRef)
    let library = try #require(model.drawingLibrary)
    let sketches = PortraitSketchCollection(library: library)
    let transport = DrawingToolsTransport()
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    route.focusPhoto(photo)
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.drawStyles(seed: 133)
    let sheet = try #require(model.population.current)
    model.population.editCrop()
    model.population.options.manualRegion = .init(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    for width in [48, 96] {
      let draft = try #require(browser.beginCodexForDrawing(model, route: route))
      let deadline = ContinuousClock.now.advanced(by: .seconds(15))
      while draft.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
      let crop = try #require(draft.crop, Comment(rawValue: draft.message ?? "Missing crop"))
      #expect(crop.raster.analysisGeometry?.crop.width == Double(width))
      #expect(!draft.approval && draft.usePhoto && !draft.canGenerate)
      browser.dismissCodexAuthoring()
      model.population.returnToDrawings()
    }
    #expect(model.population.current?.summary == sheet.summary)
    #expect(await transport.requests.isEmpty)
    #expect(try await library.inputs(for: photo).entries.isEmpty)
    browser.close()
    await sketches.shutdown()
    #expect(await model.shutdown())
  }

  @Test("Preview is transient. A chosen artist and its exact strokes survive refinement and reopening.")
  func chooseArtist() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root)
    await model.open()
    await model.addPhoto(data: try PopulationAuditionTests.source(), title: "Artist range")
    let photo = try #require(model.currentPhotoRef)
    let store = try #require(model.populationStore)
    let state = model.population
    state.options = .init(cropToFace: false, removeBackground: false)
    let first = try await model.previewArtist(.flow)
    let panel = try await model.previewArtist(.smooth)
    let members = panel.record.search.members
    #expect(first.record.poolDigest == panel.record.poolDigest)
    #expect(state.current == nil && state.rounds.isEmpty)
    #expect(members.count == 5 && Set(members.map(\.lines)).count == 5)
    #expect(panel.record.search.reserve.isEmpty && panel.record.review.events.isEmpty)
    let picked = try #require(members.first { $0.name == "Balanced" })
    let options = state.options
    state.options.manualRegion = .init(x: 0.1, y: 0.1, width: 0.6, height: 0.6)
    #expect(await !model.useArtist(panel, selection: picked.id))
    state.options = options
    #expect(await !model.useArtist(panel, selection: UUID()))
    try #require(await model.useArtist(panel, selection: picked.id))
    #expect(state.rounds.count == 1 && state.gallery.panel == members)
    let original = try await store.population(panel.record.summary)
    #expect(original.search.selectedArtist == .smooth && original.search.members == members)
    state.drawingCount = 3
    await model.drawVariations(of: picked.id, seed: 71)
    let next = try #require(state.current)
    try #require(next.summary.previous == original.summary.id, Comment(rawValue: model.error ?? "No variations"))
    let reopened = try await store.population(next.summary)
    #expect(reopened.summary.breeders == [picked.id] && reopened.search.selectedArtist == .smooth)
    #expect(reopened.search.members.allSatisfy { $0.parents == [picked.id] })
    #expect(reopened.search.members.flatMap(\.lines).allSatisfy { reopened.index.lines[$0].artist == .smooth })
    #expect(try await store.library.drawings(in: .photo(photo)).entries.isEmpty)
    #expect(await model.shutdown())
  }

  @Test("Counted sets and repeated single-source variations survive reopening without implicit saves")
  func refine() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root)
    await model.open()
    await model.addPhoto(data: try PopulationAuditionTests.source(), title: "Style set")
    let photo = try #require(model.currentPhotoRef)
    let store = try #require(model.populationStore)
    let state = model.population
    state.options = .init(cropToFace: false, removeBackground: false)
    state.drawingCount = 4
    await model.drawStyles(seed: 414)
    let first = try #require(state.current, Comment(rawValue: model.error ?? "No drawings"))
    #expect(first.search.study == .audition && first.search.population.count == 4)
    #expect(Set(first.search.members.map(\.metrics.family)).count >= 3)
    #expect(first.review.events.isEmpty)
    await model.drawStyles(seed: 414)
    let second = try #require(state.current)
    #expect(Set(first.search.population.map(\.lines)).isDisjoint(with: second.search.population.map(\.lines)))
    #expect(second.search.population.count == 4)
    try #require(await model.openPopulation(first.summary.id, photo: photo))
    let source = first.search.members[0]
    state.editCrop()
    state.options.manualRegion = .init(x: 0.2, y: 0.1, width: 0.4, height: 0.8)
    await model.drawVariations(of: source.id)
    #expect(state.rounds.count == 2 && state.editingCrop)
    state.returnToDrawings()
    #expect(state.options == first.summary.options && state.selectedID == first.summary.id)
    await model.drawVariations(of: UUID())
    #expect(state.selectedID == first.summary.id)
    state.drawingCount = 3
    await model.drawVariations(of: source.id, seed: 52)
    let set = try #require(state.current, Comment(rawValue: model.error ?? "No variations"))
    try #require(set.summary.previous == first.summary.id, Comment(rawValue: model.error ?? "Wrong previous set"))
    #expect(set.summary.breeders == [source.id] && set.summary.createdCount == 3)
    #expect(state.gallery.panel == set.search.members && state.gallery.panel.count == 3)
    #expect(set.search.members.allSatisfy { $0.parents == [source.id] && $0.lines != source.lines })
    #expect(set.search.members.allSatisfy { set.search.reference(for: $0) == source })
    #expect(set.poolDigest == first.poolDigest && set.review.events.isEmpty && !state.playing)
    let next = set.search.members[1]
    state.drawingCount = 2
    await model.drawVariations(of: next.id, seed: 76)
    let refined = try #require(state.current)
    #expect(refined.summary.root == first.summary.id && refined.summary.previous == set.summary.id)
    #expect(state.gallery.panel.count == 2 && state.gallery.panel.allSatisfy { $0.parents == [next.id] })
    #expect(Set(refined.search.population.map(\.lines)).count == refined.search.population.count)
    #expect(try await store.library.drawings(in: .photo(photo)).entries.isEmpty)
    let selected = refined.search.members[0]
    let saved = try #require(await model.savePopulationMember(selected.id))
    #expect(await model.shutdown())
    let reopened = PortraitAuthoringModel(directory: root)
    await reopened.open()
    try #require(await reopened.openPopulation(refined.summary.id, photo: photo))
    #expect(reopened.population.gallery.panel == refined.search.members)
    #expect(reopened.population.current?.search.reference(for: selected) == next)
    #expect(await reopened.savePopulationMember(selected.id) == saved)
    #expect(try await reopened.drawingLibrary?.drawings(in: .photo(photo)).entries.count == 1)
    try #require(await reopened.openPopulation(first.summary.id, photo: photo))
    #expect(reopened.population.gallery.panel == first.search.members)
    #expect(reopened.population.review?.events.isEmpty == true)
    #expect(await reopened.shutdown())
  }
}
