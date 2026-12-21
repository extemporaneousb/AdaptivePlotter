import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Population review and playback")
@MainActor struct PopulationInteractionRegressionTests {
  private func fixture(_ root: URL) async throws -> PortraitAuthoringModel {
    let model = PortraitAuthoringModel(directory: root)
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
    for source in PopulationMarkSource.catalog {
      for study in PopulationStudy.allCases {
        let available = source.isAlternative || PopulationMarkSource.sources(for: study).contains(source)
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
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: first.id)
    #expect(session.remaining == session.seconds)
    await session.countdown(model, ticket: first.id, wait: {})
    await session.sample(model, round: round)
    #expect(session.remaining == session.seconds)
    let second = try #require(session.shown)
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: second.id)
    #expect(Set(first.targets) != Set(second.targets))
    #expect(state.review?.events.isEmpty == true)
    #expect(state.fixedRounds == 0)
    #expect(state.rounds.count == 1)
    await session.answer(.preferFirst, ticket: first.id, model: model)
    #expect(state.review?.events.isEmpty == true)
    await session.restorePrevious(model)
    let recalled = try #require(session.shown)
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: recalled.id)
    #expect(recalled.targets == first.targets)
    #expect(session.held)
    await session.countdown(model, ticket: recalled.id, wait: {})
    #expect(session.shown?.id == recalled.id && !session.pending)
    await session.answer(.preferSecond, ticket: recalled.id, model: model)
    await session.sample(model, round: round)
    #expect(state.review?.events.last?.targets == first.targets)
    #expect(state.review?.events.map(\.vote) == [.preferSecond] && state.fixedRounds == 0)
    #expect(!session.held)
    let next = try #require(session.shown)
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: next.id)
    #expect(Set(next.targets) != Set(first.targets))
    await session.answer(.skip, ticket: next.id, model: model)
    #expect(state.review?.events.map(\.vote) == [.preferSecond, .skip])
    let store = try #require(model.populationStore)
    let photo = try #require(model.currentPhotoRef)
    #expect(try await store.reviewedPairs(for: photo) == Set([Set(next.targets), Set(first.targets)]))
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
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: first.id)
    await session.answer(.preferFirst, ticket: first.id, model: model)
    await session.sample(model, round: round)
    let old = try #require(state.review?.events.last)
    await session.restorePrevious(model)
    let previous = try #require(session.shown)
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: previous.id)
    #expect(session.held && previous.targets == first.targets && previous.choice == .preferFirst)
    await session.answer(.preferSecond, ticket: previous.id, model: model)
    await session.sample(model, round: round)
    let corrected = try #require(state.review?.events.last)
    #expect(!session.held && old.vote == .preferFirst && corrected.vote == .preferSecond)
    #expect(old.id != corrected.id && corrected.targets == old.targets)
    await session.restorePrevious(model)
    let second = try #require(session.shown)
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: second.id)
    #expect(second.choice == .preferSecond)
    await session.answer(.skip, ticket: second.id, model: model)
    let ledger = StudioDecisionStore(library: try #require(model.populationStore?.library))
    let photo = try #require(model.currentPhotoRef)
    let history = try await ledger.history(for: photo)
    #expect(history.events.map(\.vote) == [.preferFirst, .preferSecond, .skip])
    #expect(history.effective.map(\.id) == [corrected.id])
    #expect(state.review?.events.map(\.vote) == [.preferSecond, .skip])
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
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: first.id)
    await session.countdown(model, ticket: first.id, wait: {})
    session.hold(model)
    await session.sample(model, round: round)
    let held = try #require(session.shown)
    #expect(state.selectedID == round && held.targets == first.targets && held.id != first.id)
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: held.id)
    session.held = false
    await session.countdown(model, ticket: held.id, wait: {})
    await session.sample(model, round: round)
    let child = try #require(state.current)
    #expect(child.summary.previous == round && child.summary.automatic == true)
    #expect(child.review.events.isEmpty)
    await session.sample(model, round: child.summary.id)
    let current = try #require(session.shown)
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: current.id)
    #expect(Set(current.targets) != Set(first.targets))
    await session.restorePrevious(model)
    let recalled = try #require(session.shown)
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: recalled.id)
    #expect(recalled.round == child.summary.id && recalled.targets == first.targets)
    await session.answer(.preferFirst, ticket: recalled.id, model: model)
    #expect(state.review?.events.count == 1)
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
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: first.id)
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
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: held.id)
    await session.countdown(model, ticket: held.id, wait: {})
    await session.sample(model, round: round)
    #expect(!session.evolve && session.held && state.rounds.count == 1)
    let again = try #require(session.shown)
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: again.id)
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
    let choices = PopulationPairSampler(survivors: Array(panel.dropFirst()), controls: panel)
    let prior = Set([panel[2].id, panel[3].id])
    let remaining = Set([panel[4].id, panel[5].id])
    let matched = try #require(choices.next(excluding: [prior]))
    #expect(matched.controlled && Set([matched.a.id, matched.b.id]) == remaining)
    let free = try #require(choices.next(excluding: [prior, remaining]))
    #expect(!free.controlled && free.a.id != panel[0].id && free.b.id != panel[0].id)
    #expect(await model.shutdown())
  }

  @Test("Changing eligibility preserves reviewed-pair history without enabling adaptive scoring")
  func exclusion() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let photo = try #require(model.currentPhotoRef)
    let store = try #require(model.populationStore)
    let state = model.population
    try await store.library.updatePhotoMetadata(photo, patch: .init(excluded: true))
    let targets = state.members.prefix(2).map(\.id)
    await model.judgePopulation(.preferFirst, targets: targets)
    #expect(try await store.reviewedPairs(for: photo) == [Set(targets)])
    try await store.library.updatePhotoMetadata(photo, patch: .init(excluded: false))
    #expect(try await store.reviewedPairs(for: photo) == [Set(targets)])
    #expect(state.fixedRounds == 0 && state.runLimit == 12)
    state.fixedRounds = 2
    await model.generatePopulation(evolving: true, seed: 283)
    let next = try #require(state.current)
    #expect(next.search.steps.count == 3 && state.runLimit == 12)
    #expect(try LegacyPopulationScores(next.search).absent)
    #expect(await model.shutdown())
  }

  @Test("An uncertain birth retries the same publication and never adds a second generation",
    arguments: [LibraryExchangeCatalogBoundary.beforeSQLPublication, .afterSQLCommit])
  func recoverBirth(_ boundary: LibraryExchangeCatalogBoundary) async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let parent = try #require(model.population.current)
    let store = try #require(model.populationStore)
    try await store.library.editFault(boundary)
    model.startEvolution(singleStep: true)
    await model.population.clock?.value
    try #require(model.needsRecovery && model.population.selectedID == parent.summary.id)
    try await store.library.editFault(nil)
    await model.recoverAutosave()
    try #require(!model.needsRecovery && model.error == nil)
    let child = try #require(model.population.current)
    #expect(child.summary.previous == parent.summary.id && child.summary.automatic == false)
    #expect(!model.population.playing && model.population.runStep == 1)
    let history = try await store.populationHistory(for: parent.summary.photo)
    #expect(history.summaries == [child.summary, parent.summary])
    #expect(await model.shutdown())
    let reopened = PortraitAuthoringModel(directory: directory)
    await reopened.open()
    #expect(reopened.population.rounds == history.summaries)
    #expect(await reopened.openPopulation(child.summary.id, photo: child.summary.photo))
    #expect(reopened.population.members == child.search.members)
    #expect(await reopened.shutdown())
  }

  @Test("Recovering a comparison retires its ticket and a committed save refreshes drawing counts once")
  func recoverComparisonAndSave() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let record = try #require(model.population.current)
    let store = try #require(model.populationStore)
    let session = PopulationPairSession()
    await session.sample(model, round: record.summary.id)
    let pair = try #require(session.shown)
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: pair.id)
    try await store.library.editFault(.afterSQLCommit)
    await session.answer(.preferFirst, ticket: pair.id, model: model)
    try #require(model.needsRecovery && session.shown == nil)
    try await store.library.editFault(nil)
    await model.recoverAutosave()
    try #require(!model.needsRecovery && model.error == nil)
    await session.answer(.preferSecond, ticket: pair.id, model: model)
    #expect(model.population.review?.events.map(\.vote) == [.preferFirst])
    await session.sample(model, round: record.summary.id)
    let next = try #require(session.shown)
    await session.expose(model, sheet: try #require(model.population.sheet), ticket: next.id)
    #expect(Set(next.targets) != Set(pair.targets))
    session.dismiss(model)
    let revision = model.population.retentionRevision
    try await store.library.editFault(.afterSQLCommit)
    #expect(await model.savePopulationMember(pair.a.id) == nil)
    try #require(model.needsRecovery)
    try await store.library.editFault(nil)
    await model.recoverAutosave()
    try #require(!model.needsRecovery && model.error == nil)
    let saved = try #require(model.population.review?.savedDrawing(for: pair.a.id))
    #expect(model.population.retentionRevision == revision + 1)
    #expect(await model.savePopulationMember(pair.a.id) == saved)
    #expect(model.population.retentionRevision == revision + 1)
    #expect(try await store.population(record.summary).review.events.map(\.vote) == [.preferFirst, .save])
    #expect(try await store.library.drawings(in: .photo(record.summary.photo)).entries.map(\.reference) == [saved])
    #expect(await model.shutdown())
  }
}
