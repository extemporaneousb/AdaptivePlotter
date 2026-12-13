import DrawingLibrary
import Foundation
@testable import PortraitArtists
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Population feedback and saved history")
struct PopulationHistoryRegressionTests {
  private func member(_ count: Int, id: UUID = UUID()) -> PopulationMember {
    let metrics = PopulationMetrics(family: .flow, salience: 0.5, coverage: 0.5,
      featureCoverage: 0.5, faceInk: 0.5, crowding: 0, ink: 1, lifts: count, shares: [:])
    return PopulationMember(id: id, name: "Fixture", lines: Array(0..<count), parents: [], metrics: metrics)
  }

  @Test("Undoing a preference removes its structural vote, without erasing a separate label")
  func corrections() throws {
    let a = member(50), b = member(100)
    let search = PopulationSearch(seed: 1, study: .styles, steps: [[a, b]])
    var review = PopulationReview(round: UUID(), members: search.members)
    try review.apply(.init(.reject, [b.id]))
    try review.apply(.init(.preferFirst, [a.id, b.id]))
    #expect(review.sparseChoices(in: search) == 1)
    try review.apply(.init(.clear, [a.id]))
    #expect(review.sparseChoices(in: search) == 0)
    let observations = try review.observations()
    #expect(observations.count == 1)
    #expect(observations.first?.negative == b.metrics.features)
    try review.apply(.init(.preferSecond, [b.id, a.id]))
    try review.apply(.init(.reject, [a.id]))
    #expect(review.sparseChoices(in: search) == 0)
  }

  @Test("Ranking feature saturation cannot hide a 10 percent stroke difference")
  func exactCounts() throws {
    let a = member(4_500), b = member(5_000)
    let search = PopulationSearch(seed: 1, study: .styles, steps: [[a, b]])
    var review = PopulationReview(round: UUID(), members: search.members)
    try review.apply(.init(.preferSecond, [b.id, a.id]))
    #expect(review.sparseChoices(in: search) == 1)
  }

  @Test("A scored founder can still be compared with its source before the first birth")
  func scoredSource() throws {
    let a = member(10), b = member(12)
    var child = member(13)
    child.anchorIDs = [a.id]
    let search = PopulationSearch(seed: 1, study: .styles, steps: [[a, b], [child, b]])
    var review = PopulationReview(round: UUID(), members: search.members)
    #expect(search.reference(for: child)?.id == a.id)
    try review.apply(.init(.preferFirst, [a.id, child.id]), in: search)
    try review.validate(in: search)
    #expect(try review.observations().count == 1)
  }

  @Test("A refused comparison does not admit a partial sample into later feedback")
  func atomicSample() throws {
    let a = member(10), b = member(12), reserve = member(15)
    var search = PopulationSearch(seed: 1, study: .styles, steps: [[a, b]])
    search.additionalFounders = [reserve]
    var review = PopulationReview(round: UUID(), members: search.members)
    #expect(throws: PopulationError.self) {
      try review.apply(.init(.preferFirst, [reserve.id, UUID()]), in: search)
    }
    #expect(throws: PopulationError.self) { try review.apply(.init(.reject, [reserve.id])) }
    #expect(review.events.isEmpty)
  }

  @Test("Review identity is immutable across questions, snapshots and merges")
  func identity() throws {
    let a = member(10), b = member(20), changed = member(30, id: a.id)
    var first = PopulationReview(round: UUID(), members: [a, b])
    let vote = PopulationDecision(.preferFirst, [a.id, b.id])
    try first.apply(vote)
    #expect(throws: PopulationError.self) { try first.apply(vote) }
    var other = PopulationReview(round: UUID(), members: [changed, b])
    try other.apply(.init(.reject, [b.id]))
    #expect(throws: PopulationError.self) { try PopulationReview.observations(from: [first, other]) }
    var search = PopulationSearch(seed: 1, study: .styles, steps: [[a, b]])
    search.lineage = .init(slot: 0, anchors: [changed], eligibleIDs: [a.id], migrated: false, sparseChoices: 0)
    #expect(throws: PopulationError.self) { try first.validate(in: search) }
  }

  @Test("Stale displays and intent retries preserve labels, skips and photo exclusion")
  @MainActor func durableFeedback() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Concurrent feedback")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let store = try #require(model.store)
    let snapshot = try #require(model.population.current)
    let ids = snapshot.review.offered
    let first = PopulationDecision(.preferFirst, [ids[0], ids[1]])
    let skip = PopulationDecision(.skip, [ids[0], ids[2]])
    _ = try await store.recordDecision(first, in: snapshot)
    _ = try await store.recordDecision(skip, in: snapshot)
    let replay = try await store.recordDecision(first, in: snapshot)
    #expect(replay.events == [first, skip])
    #expect(try await store.population(snapshot.summary).review.events == [first, skip])
    let training = try await store.populationTraining()
    #expect(training.fit.count == 1)
    #expect(training.seen == [Set(first.targets), Set(skip.targets)])
    try await store.library.updatePhotoMetadata(snapshot.summary.photo, patch: .init(excluded: true))
    let excluded = try await store.populationTraining(for: snapshot.summary.photo)
    #expect(excluded.excluded)
    #expect(excluded.fit.count == 0)
    #expect(excluded.seen == training.seen)
    try await store.library.updatePhotoMetadata(snapshot.summary.photo, patch: .init(excluded: false))
    let reversed = PopulationDecision(.preferSecond, first.targets)
    _ = try await store.recordDecision(reversed, in: snapshot)
    let updated = try await store.populationPreference()
    #expect(updated.count == 1)
    #expect(training.fit.weights != updated.weights)
    #expect(await model.shutdown())
  }

  @Test("An earlier branch can save the same surviving member without rebinding its provenance")
  @MainActor func sharedSave() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Shared survivor")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let store = try #require(model.store)
    let root = try #require(model.population.current)
    let member = root.search.members[1]
    await model.generatePopulation(evolving: true, seed: 312)
    let branch = try #require(model.population.current)
    try #require(branch.summary.previous == root.summary.id)
    let ref = try #require(await model.savePopulationMember(member.id))
    try #require(await model.openPopulation(root.summary.id, photo: root.summary.photo))
    await #expect(throws: PopulationError.self) {
      try await store.recordDecision(.init(.save, [root.search.members[0].id], drawing: ref), in: root)
    }
    #expect(await model.savePopulationMember(member.id) == ref)
    #expect(try await store.population(root.summary).review.savedDrawing(for: member.id) == ref)
    #expect(try await store.library.drawings(in: .photo(root.summary.photo)).entries.count == 1)
    #expect(try await store.populationPreference().count == 0)
    #expect(await model.shutdown())
  }
}
