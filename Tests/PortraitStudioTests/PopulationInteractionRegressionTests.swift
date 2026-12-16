import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Population review and playback")
@MainActor struct PopulationInteractionRegressionTests {
  private func fixture(_ root: URL) async throws -> PortraitAuthoringModel {
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Pairs")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    try #require(model.population.members.count >= 3)
    return model
  }

  @Test("Artist actions admit only supported studies and preserve the crop and previous generation")
  func artistSelection() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let workspace = model.population
    let existing = try #require(workspace.selectedID)
    let photo = try #require(model.currentPhotoRef)
    let options = workspace.options, history = workspace.rounds
    #expect(!model.setUpStudy(.styles, using: .swiftSketch))
    #expect(!model.setUpStudy(.models, using: .stipple))
    #expect(workspace.selectedID == existing)
    for source in PopulationArtist.catalog {
      for study in PopulationStudy.allCases {
        let available = source.isAlternative || PopulationArtist.sources(for: study).contains(source)
        #expect(model.setUpStudy(study, using: source) == available)
        if available { #expect(workspace.study == study) }
      }
    }
    #expect(workspace.selectedID == nil && workspace.options == options && workspace.rounds == history)
    #expect(await model.openPopulation(existing, photo: photo))
    #expect(workspace.review?.events.isEmpty == true)
    #expect(await model.shutdown())
  }

  @Test("Timed questions rotate without votes, can be recalled and reject stale input")
  func timedReview() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let state = model.population
    let round = try #require(state.selectedID)
    let session = PopulationPairSession()
    await session.sample(model, round: round)
    let first = try #require(session.shown)
    #expect(session.remaining == session.seconds)
    await session.countdown(model, ticket: first.id, wait: {})
    await session.sample(model, round: round)
    #expect(session.remaining == session.seconds)
    let second = try #require(session.shown)
    #expect(Set(first.targets) != Set(second.targets))
    #expect(state.review?.events.isEmpty == true)
    #expect(state.training?.count == 0)
    #expect(state.rounds.count == 1)
    await session.answer(.preferFirst, ticket: first.id, model: model)
    #expect(state.review?.events.isEmpty == true)
    session.restorePrevious(model)
    let recalled = try #require(session.shown)
    #expect(recalled.targets == first.targets)
    #expect(session.held)
    await session.countdown(model, ticket: recalled.id, wait: {})
    #expect(session.shown?.id == recalled.id && !session.pending)
    await session.answer(.preferSecond, ticket: recalled.id, model: model)
    await session.sample(model, round: round)
    #expect(state.review?.events.last?.targets == first.targets)
    #expect(state.training?.count == 1)
    #expect(state.training?.comparisonCount == 1)
    #expect(state.displayedRounds == 1)
    #expect(!session.held)
    let next = try #require(session.shown)
    #expect(Set(next.targets) != Set(first.targets))
    await session.answer(.skip, ticket: next.id, model: model)
    #expect(state.training?.count == 1)
    #expect(state.reviewedPairs == Set([Set(next.targets), Set(first.targets)]))
    #expect(await model.shutdown())
  }

  @Test("Previous recalls the actual order, replaces a choice and does not use Skip as undo")
  func correctAnswer() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let state = model.population
    let round = try #require(state.selectedID)
    let session = PopulationPairSession()
    await session.sample(model, round: round)
    let first = try #require(session.shown)
    await session.answer(.preferFirst, ticket: first.id, model: model)
    await session.sample(model, round: round)
    let old = try #require(state.training)
    session.restorePrevious(model)
    let previous = try #require(session.shown)
    #expect(session.held && previous.targets == first.targets && previous.choice == .preferFirst)
    await session.answer(.preferSecond, ticket: previous.id, model: model)
    await session.sample(model, round: round)
    let corrected = try #require(state.training)
    #expect(!session.held && corrected.count == 1 && corrected.weights != old.weights)
    session.restorePrevious(model)
    let second = try #require(session.shown)
    #expect(second.choice == .preferSecond)
    await session.answer(.skip, ticket: second.id, model: model)
    #expect(state.training?.weights == corrected.weights && state.training?.count == 1)
    #expect(session.previous?.choice == .preferSecond)
    #expect(await model.shutdown())
  }

  @Test("A timeout can breed one real descendant, retain both unjudged targets and allow a late choice")
  func timedBirth() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let state = model.population
    let round = try #require(state.selectedID)
    let session = PopulationPairSession()
    session.evolve = true
    await session.sample(model, round: round)
    let first = try #require(session.shown)
    await session.countdown(model, ticket: first.id, wait: {})
    session.hold(model)
    await session.sample(model, round: round)
    #expect(state.selectedID == round && session.shown?.id == first.id)
    session.held = false
    await session.countdown(model, ticket: first.id, wait: {})
    await session.sample(model, round: round)
    let child = try #require(state.current)
    #expect(child.summary.previous == round && child.summary.automatic == true)
    #expect(child.review.events.isEmpty && state.training?.count == 0)
    await session.sample(model, round: child.summary.id)
    let current = try #require(session.shown)
    #expect(Set(current.targets) != Set(first.targets))
    session.restorePrevious(model)
    let recalled = try #require(session.shown)
    #expect(recalled.round == child.summary.id && recalled.targets == first.targets)
    await session.answer(.preferFirst, ticket: recalled.id, model: model)
    #expect(state.training?.count == 1)
    #expect(state.review?.events.last?.targets == first.targets)
    #expect(await model.shutdown())
  }

  @Test("Opening an earlier branch stops the old clock and Step is manual after restoration")
  func reopenDuringPlayback() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let state = model.population
    let root = try #require(state.current)
    let ids = root.search.members.map(\.id)
    await model.judgePopulation(.preferFirst, targets: [])
    await model.judgePopulation(.preferFirst, targets: [ids[0], ids[0]])
    #expect(!model.needsRecovery && state.review?.events.isEmpty == true)
    model.startEvolution(singleStep: true)
    await state.clock?.value
    let child = try #require(state.current)
    #expect(child.summary.automatic == false)
    model.startEvolution { _ in try await Task.sleep(for: .seconds(60)) }
    let clock = try #require(state.clock)
    let deadline = ContinuousClock.now.advanced(by: .seconds(20))
    while state.playing && state.runStep < 2 && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(state.playing && state.runStep == 2)
    state.study = .models
    try #require(await model.openPopulation(child.summary.id, photo: child.summary.photo))
    #expect(!state.playing && state.runStep == 0)
    #expect(state.study == child.search.study)
    state.pause()
    await clock.value
    model.startEvolution(singleStep: true)
    await state.clock?.value
    let next = try #require(state.current)
    #expect(next.summary.previous == child.summary.id && next.summary.automatic == false)
    #expect(next.search.lineage?.slot == 1)
    #expect(await model.shutdown())
  }

  @Test("A sole unanswered comparison holds without a silent birth or vote, including at the run limit")
  func onePair() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let state = model.population
    let round = try #require(state.selectedID)
    for member in state.members.dropFirst(2) { await model.judgePopulation(.reject, targets: [member.id]) }
    let before = state.review?.events
    let session = PopulationPairSession()
    await session.sample(model, round: round)
    let first = try #require(session.shown)
    state.guidePresented = true
    await session.countdown(model, ticket: first.id, wait: {})
    #expect(!session.pending && session.previous == nil)
    state.guidePresented = false
    await session.countdown(model, ticket: first.id, wait: {})
    await session.sample(model, round: round)
    #expect(session.held && session.shown?.targets == first.targets)
    #expect(state.review?.events == before && state.rounds.count == 1)
    state.runStep = state.runLimit
    session.evolve = true
    session.held = false
    let held = try #require(session.shown)
    await session.countdown(model, ticket: held.id, wait: {})
    await session.sample(model, round: round)
    #expect(!session.evolve && session.held && state.rounds.count == 1)
    let again = try #require(session.shown)
    await session.answer(.skip, ticket: again.id, model: model)
    await session.sample(model, round: round)
    #expect(session.shown == nil && state.rounds.count == 1)
    #expect(await model.shutdown())
  }

  @Test("Controlled questions preserve adjacent slots through kills and prior reviews, then permit free comparisons")
  func controlledPairing() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let panel = model.population.members
    try #require(panel.count == 6)
    let choices = PopulationPairSampler(survivors: Array(panel.dropFirst()), controls: panel, preference: nil)
    let prior = Set([panel[2].id, panel[3].id])
    let remaining = Set([panel[4].id, panel[5].id])
    let matched = try #require(choices.next(excluding: [prior]))
    #expect(matched.controlled && Set([matched.a.id, matched.b.id]) == remaining)
    let free = try #require(choices.next(excluding: [prior, remaining]))
    #expect(!free.controlled && free.a.id != panel[0].id && free.b.id != panel[0].id)
    #expect(await model.shutdown())
  }

  @Test("Current photo metadata controls live training even when the Studio snapshot is unchanged")
  func exclusion() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let photo = try #require(model.currentPhotoRef)
    let store = try #require(model.store)
    let state = model.population
    try await store.library.updatePhotoMetadata(photo, patch: .init(excluded: true))
    let targets = state.members.prefix(2).map(\.id)
    await model.judgePopulation(.preferFirst, targets: targets)
    #expect(state.trainingExcluded && state.training?.count == 0)
    #expect(state.reviewedPairs.contains(Set(targets)))
    try await store.library.updatePhotoMetadata(photo, patch: .init(excluded: false))
    await state.refreshTraining(from: store, photo: photo)
    #expect(!state.trainingExcluded && state.training?.comparisonCount == 1)
    #expect(await model.shutdown())
  }

  @Test("Adaptive effort follows current training and manual override remains exact")
  func effort() throws {
    let state = PopulationWorkspace(worker: PortraitAuthoringRenderer())
    let example = PortraitPreference.Observation(positive: ["a": 0.8], negative: ["a": 0.2])
    state.training = try PortraitPreference([])
    #expect(state.requestedRounds == nil && state.displayedRounds == 0 && state.runLimit == 12)
    state.training = try PortraitPreference(Array(repeating: example, count: 12))
    #expect(state.displayedRounds == 3 && state.runLimit == 36)
    state.fixedRounds = 2
    #expect(!state.adaptive && state.requestedRounds == 2 && state.displayedRounds == 2 && state.runLimit == 12)
  }
}
