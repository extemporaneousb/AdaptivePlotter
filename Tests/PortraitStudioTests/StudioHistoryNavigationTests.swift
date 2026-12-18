import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@MainActor
struct StudioHistoryNavigationTests {
  @Test("History follows exact Photo occurrences even for equal originals and delayed A → B → A navigation")
  func isolation() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let photos = StudioPhotoStore(library: library)
    let bytes = FlowAuthoringFixture.image(3)
    let a = try await photos.addPhoto(data: bytes, title: "A")
    let b = try await photos.addPhoto(data: bytes, title: "B")
    try #require(a != b)
    let model = PortraitAuthoringModel(library: library)
    try #require(await model.selectPhoto(a) == nil)
    model.population.options = .init(cropToFace: false, removeBackground: false)
    model.population.fixedRounds = 0
    await model.generatePopulation(seed: 47)
    let generation = try #require(model.population.selectedID)
    let aRoute = model.beginPhotoAcquisition()
    try #require(await model.selectPhoto(b) == nil)
    #expect(model.population.rounds.isEmpty && model.population.selectedID == nil)
    #expect(!model.acquisitionIsCurrent(aRoute))
    let stale = model.beginPhotoAcquisition()
    try #require(await model.selectPhoto(a) == nil)
    #expect(model.population.rounds.map(\.id) == [generation])
    #expect(!model.acquisitionIsCurrent(aRoute))
    let lateA = await model.adoptRetainedPhoto(a, intent: aRoute)
    #expect(lateA.adopted == nil && model.currentPhotoRef == a)
    let result = await model.adoptRetainedPhoto(b, intent: stale)
    #expect(result.adopted == nil && model.currentPhotoRef == a)
    #expect(model.population.rounds.map(\.id) == [generation])
    #expect(await model.openPopulation(generation, photo: a))
    #expect(model.population.current?.summary.photo == a)
    #expect(await model.shutdown())
    await library.closeLibrary()
    let copy = DrawingLibrary(directoryURL: root)
    try await copy.open()
    let history = StudioPopulationStore(library: copy)
    let first = try await history.populationHistory(for: a)
    let other = try await history.populationHistory(for: b)
    try #require(first.summaries.map(\.id) == [generation] && other.summaries.isEmpty)
    #expect(try await history.population(first.summaries[0]).summary.photo == a)
    await copy.closeLibrary()
  }
}
