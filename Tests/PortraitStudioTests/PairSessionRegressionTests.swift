import DrawingLibrary
import Foundation
@testable import PortraitArtists
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Live A/B eligibility and automatic advances")
@MainActor struct PairSessionRegressionTests {
  private func fixture(_ directory: URL) async throws -> PortraitAuthoringModel {
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Live review")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    try #require(model.population.members.count == 6)
    return model
  }

  @Test("An already exhausted panel opens read-only, while an explicit final answer can request one birth")
  func exhaustedEntry() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let state = model.population
    let round = try #require(state.selectedID)
    let members = state.members
    for m in members.dropFirst(2) { await model.judgePopulation(.reject, targets: [m.id]) }
    let first = PopulationPairSession()
    await first.sample(model, round: round)
    let question = try #require(first.shown)
    await first.answer(.skip, ticket: question.id, model: model)
    first.dismiss(model)
    let reopened = PopulationPairSession()
    await reopened.sample(model, round: round)
    #expect(reopened.shown == nil && !reopened.pending)
    #expect(state.selectedID == round && state.runStep == 0 && state.rounds.count == 1)
    await model.judgePopulation(.clear, targets: [members[2].id])
    for _ in 0..<2 {
      await reopened.sample(model, round: round)
      let next = try #require(reopened.shown)
      await reopened.answer(.skip, ticket: next.id, model: model)
    }
    await reopened.sample(model, round: round)
    #expect(state.current?.summary.previous == round && state.rounds.count == 2)
    #expect(await model.shutdown())
  }

  @Test("Kill invalidates both visible and recallable questions in the same generation")
  func killedDuringReview() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let state = model.population
    let round = try #require(state.selectedID)
    let session = PopulationPairSession()
    await session.sample(model, round: round)
    let first = try #require(session.shown)
    await session.countdown(model, ticket: first.id, wait: {})
    await session.sample(model, round: round)
    let second = try #require(session.shown)
    let retired = try #require(first.targets.first { !second.targets.contains($0) })
    await model.judgePopulation(.reject, targets: [retired])
    #expect(!session.canRecall(model))
    await session.sample(model, round: round)
    #expect(session.previous == nil && session.shown?.id == second.id)
    await model.judgePopulation(.reject, targets: [second.a.id])
    let events = state.review?.events
    session.evolve = true
    await session.countdown(model, ticket: second.id, wait: {})
    #expect(!session.pending && session.previous == nil)
    await session.sample(model, round: round)
    let fresh = try #require(session.shown)
    #expect(fresh.id != second.id && Set(fresh.targets).isDisjoint(with: [retired, second.a.id]))
    #expect(state.selectedID == round && state.review?.events == events)
    #expect(await model.shutdown())
  }

  @Test("A cancelled timeout cannot start an independent birth and queued input dies with its view")
  func cancelledAdvance() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let state = model.population
    let round = try #require(state.selectedID)
    let session = PopulationPairSession()
    await session.sample(model, round: round)
    let first = try #require(session.shown)
    session.evolve = true
    await session.countdown(model, ticket: first.id, wait: {})
    await Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      await session.sample(model, round: round)
    }.value
    #expect(state.selectedID == round && state.rounds.count == 1 && state.runStep == 0)
    session.hold(model)
    session.dismiss(model)
    await session.answer(.preferFirst, ticket: first.id, model: model)
    #expect(state.review?.events.isEmpty == true)
    #expect(await model.shutdown())
  }

  @Test("Every third presentation seeks a match even after skipped and recycled questions")
  func matchedCadence() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await fixture(directory)
    let state = model.population
    let round = try #require(state.selectedID)
    let members = state.members
    for m in members.dropFirst(3) { await model.judgePopulation(.reject, targets: [m.id]) }
    await model.judgePopulation(.skip, targets: [members[0].id, members[1].id])
    let session = PopulationPairSession()
    var last: Set<UUID>?
    for n in 1...7 {
      #expect(session.seeksMatch == n.isMultiple(of: 3))
      await session.sample(model, round: round)
      let pair = try #require(session.shown)
      #expect(last != Set(pair.targets))
      last = Set(pair.targets)
      await session.countdown(model, ticket: pair.id, wait: {})
    }
    #expect(state.reviewedPairs.count == 1 && state.rounds.count == 1)
    #expect(await model.shutdown())
  }

  @Test("Controlled panels honor earlier judgments on identical line sets under different IDs")
  func controlledAliases() throws {
    func member(_ line: Int) -> PopulationMember {
      .init(id: UUID(), name: "Fixture", lines: [line], parents: [],
        metrics: .init(family: .flow, salience: 0.6, coverage: 0.5, featureCoverage: 0.4,
          faceInk: 0, crowding: 0, ink: 1, lifts: 1, shares: [:]))
    }
    let a = member(1), b = member(2), alias = member(1), c = member(3)
    let seen = Set([Set([alias.id, b.id])])
    let exhausted = PopulationPairSampler(survivors: [a, b, alias], controls: [a, b], preference: nil)
    #expect(exhausted.next(excluding: seen) == nil)
    let panel = [a, b, alias, c]
    let sampler = PopulationPairSampler(survivors: panel, controls: panel, preference: nil)
    let selected = try #require(sampler.next(excluding: seen))
    #expect(selected.controlled && Set([selected.a.id, selected.b.id]) == [alias.id, c.id])
  }
}
