import Foundation
import PortraitArtists
import PortraitCore
import PortraitLibrary
import PortraitStudioUI
import Testing

/// Opt-in. Supply one local image, never a live Studio Library. Wall times
/// include asynchronous Library commits and construction of vector previews.
@MainActor struct PortraitPopulationBenchmark {
  @Test("Crop, vote, evolve, restore, score and save on a disposable local photo",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_POPULATION_IMAGE"] != nil))
  func trial() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["PORTRAIT_POPULATION_IMAGE"])
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: try Data(contentsOf: URL(fileURLWithPath: path)), title: "Benchmark")
    let photo = try #require(model.currentPhotoRef)
    let clock = ContinuousClock()
    var t = clock.now
    func report(_ step: String) {
      let now = clock.now
      print("Population \(step)  \(t.duration(to: now))")
      t = now
    }
    await model.generatePopulation(seed: 91471)
    report("first panel")
    let initial = try #require(model.population.selectedID)
    let members = model.population.members
    try #require(members.count == 6)
    await model.judgePopulation(.both, targets: members.prefix(2).map(\.id))
    report("vote")
    await model.generatePopulation(evolving: true, seed: 1337)
    report("evolve")
    try #require(model.population.selectedID != initial && model.error == nil)
    let loaded = await model.openPopulation(initial, photo: photo)
    report("restore")
    try #require(loaded && members == model.population.members)
    model.population.fixedRounds = 3
    model.population.usePreference = true
    t = clock.now
    await model.generatePopulation(evolving: true, seed: 1337)
    report("evolve + 3 automatic rounds")
    try #require(model.population.selectedID != initial && model.error == nil)
    let target = model.population.members[1]
    let saved = await model.savePopulationMember(target.id)
    report("retain \(target.lines.count) strokes")
    #expect(saved != nil)
    model.newPopulation()
    model.population.study = .linework
    await model.generatePopulation(seed: 91471)
    report("line variations on a warm crop")
    try #require(model.population.selectedID != nil && model.population.members.count >= 2 && model.error == nil)
    let variations = model.population.selectedID
    await model.generatePopulation(evolving: true, seed: 1337)
    report("line variation birth")
    #expect(model.population.selectedID != variations && model.error == nil)
    #expect(await model.shutdown())
  }
}
