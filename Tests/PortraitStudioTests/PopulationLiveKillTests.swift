import Foundation
@testable import PortraitArtists
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@MainActor
@Suite("Live population rejection", .serialized)
struct PopulationLiveKillTests {
  private func fixture(_ directory: URL) async throws -> PortraitAuthoringModel {
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Live rejection")
    let state = model.population
    state.study = .styles
    state.fixedRounds = 0
    state.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    try #require(state.gallery.panel.count == PopulationStudy.panelSize && state.gallery.more.isEmpty)
    return model
  }

  private func until(_ predicate: () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now.advanced(by: .seconds(25))
    while !predicate(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    return predicate()
  }

  @Test("Live Kill backfills, wakes a sleeping clock for a vacancy and preserves the run and interval")
  func backfillAndContinue() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let state = model.population
    state.seconds = 10
    model.startEvolution { _ in try await Task.sleep(for: .seconds(90)) }
    let run = try #require(state.liveRun)
    try #require(try await until { state.runStep == 1 && !model.isBusy })
    let parent = try #require(state.current)
    let reserve = try #require(state.gallery.more.first)
    var expected = state.gallery.panel
    let a = expected[2].id
    await model.judgePopulation(.reject, targets: [a])
    expected[2] = reserve
    #expect(state.gallery.panel == expected && state.gallery.more.isEmpty)
    #expect(state.playback === run && state.selectedID == parent.summary.id && state.runStep == 1)
    #expect(!model.canRejectPopulationMember(a))
    let b = expected[4].id
    await model.judgePopulation(.reject, targets: [b])
    // The 90s fixture delay cannot elapse before this deadline.
    try #require(try await until { state.runStep == 2 && !model.isBusy })
    let child = try #require(state.current)
    try #require(state.gallery.panel.count == expected.count)
    #expect(state.playback === run && state.seconds == 10)
    #expect(child.summary.previous == parent.summary.id && child.summary.automatic == true)
    #expect(child.review.killed == Set([a, b]) && child.review.events.isEmpty)
    #expect(Set(child.summary.breeders ?? []).isDisjoint(with: [a, b]))
    #expect(state.gallery.panel[4].id == state.gallery.updated)
    for i in expected.indices where i != 4 { #expect(state.gallery.panel[i] == expected[i]) }
    let store = try #require(model.store)
    let previous = try await store.population(parent.summary)
    #expect(previous.review.events.map(\.targets) == [[a], [b]])
    let task = state.clock
    state.pause()
    await task?.value
    #expect(!state.playing && state.runStep == 2)
    #expect(await model.shutdown())
  }

  @Test("Killing a repeated A/B winner changes Adaptive scoring without shortening a live run")
  func adaptiveBudget() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let state = model.population
    state.adaptive = true
    let winner = try #require(state.gallery.panel.last)
    for opponent in state.gallery.panel.prefix(4) {
      await model.judgePopulation(.preferFirst, targets: [winner.id, opponent.id])
    }
    try #require(state.training?.comparisonCount == 4 && state.runLimit == 24)
    model.startEvolution { _ in try await Task.sleep(for: .seconds(90)) }
    let run = try #require(state.liveRun)
    try #require(try await until { state.runStep == 1 && !model.isBusy })
    try #require(state.gallery.more.count == 1 && state.gallery.panel.last?.id == winner.id)
    // Simulate a run already beyond the smaller budget the refit will suggest.
    state.runStep = 13
    await model.judgePopulation(.reject, targets: [winner.id])
    try #require(state.training?.comparisonCount == 0 && state.displayedRounds == 1)
    #expect(state.runLimit == 24 && state.playback === run)
    try #require(state.gallery.more.isEmpty)
    let victim = try #require(state.gallery.panel.first)
    await model.judgePopulation(.reject, targets: [victim.id])
    try #require(try await until { !model.isBusy && (state.runStep == 14 || !state.playing) })
    #expect(state.runStep == 14 && state.playback === run)
    #expect(state.current?.search.steps.count == 2)
    #expect(state.gallery.panel.count == PopulationStudy.panelSize)
    let task = state.clock
    state.pause()
    await task?.value
    #expect(state.runLimit == 12)
    #expect(await model.shutdown())
  }

  @Test("A Kill during a birth follows the displaced ID into the new review and never votes twice")
  func inFlight() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let state = model.population
    let first = try #require(state.current)
    let displaced = first.search.members[0]
    model.startEvolution { _ in try await Task.sleep(for: .seconds(90)) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while state.working == nil, state.runStep == 0, state.playing, ContinuousClock.now < deadline {
      await Task.yield()
    }
    try #require(model.isBusy && state.working != nil && model.canRejectPopulationMember(displaced.id))
    await model.judgePopulation(.reject, targets: [displaced.id])
    await model.judgePopulation(.reject, targets: [displaced.id])
    let child = try #require(state.current)
    #expect(child.summary.previous == first.summary.id && state.playing)
    #expect(child.review.events.map(\.targets) == [[displaced.id]])
    #expect(state.gallery.removed == [displaced])
    #expect(state.gallery.panel.count == PopulationStudy.panelSize)
    #expect(state.gallery.panel[0].id != displaced.id)
    let store = try #require(model.store)
    #expect(try await store.population(first.summary).review.events.isEmpty)
    #expect(try await store.population(child.summary).review.killed == [displaced.id])
    #expect(await model.shutdown())
    #expect(!state.playing)
  }

  @Test("A vacancy uses the last remaining tick without resetting the cap or restarting playback")
  func cap() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let state = model.population
    model.startEvolution(singleStep: true)
    await state.clock?.value
    try #require(state.canContinue)
    state.runStep = state.runLimit - 2
    model.startEvolution { _ in try await Task.sleep(for: .seconds(90)) }
    try #require(try await until { state.runStep == state.runLimit - 1 && !model.isBusy })
    let previous = state.selectedID
    for _ in 0...state.gallery.more.count {
      let victim = try #require(state.gallery.panel.last)
      await model.judgePopulation(.reject, targets: [victim.id])
    }
    try #require(try await until { !state.playing && !model.isBusy })
    #expect(state.runStep == state.runLimit && state.current?.summary.previous == previous)
    #expect(state.gallery.panel.count == PopulationStudy.panelSize)
    #expect(await model.shutdown())
  }

  @Test("A reserve backfill favors distinct mark families and stroke sets over a near duplicate")
  func contrast() {
    func member(_ family: PopulationArtist, _ lines: [Int]) -> PopulationMember {
      .init(id: UUID(), name: family.title, lines: lines, parents: [],
        metrics: .init(family: family, salience: 0.5, coverage: 0.5, featureCoverage: 0.5,
          faceInk: 0.5, crowding: 0, ink: 1, lifts: lines.count, shares: [:]))
    }
    let panel = (0..<6).map { member(.flow, [0, 1, 2 + $0]) }
    let contrast = member(.sketch, [50, 51, 52])
    var search = PopulationSearch(seed: 1, study: .styles, steps: [panel])
    search.additionalFounders = [member(.flow, [0, 1, 8]), member(.sketch, [0, 1, 9]), contrast]
    var gallery = PopulationGallery()
    gallery.display(search, killed: [], continuing: false)
    gallery.reconcile(killed: [panel[3].id])
    #expect(gallery.panel[3] == contrast && gallery.more.count == 2)
  }
}
