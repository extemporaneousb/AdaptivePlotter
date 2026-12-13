import Foundation
@testable import PortraitArtists
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Live population gallery")
struct PopulationGalleryTests {
  private func search(_ count: Int) -> PopulationSearch {
    let members = (1...count).map { ordinal in
      PopulationMember(id: UUID(), name: "Study \(ordinal)", lines: [ordinal], parents: [],
        metrics: .init(family: .flow, salience: 0.5, coverage: 0.5, featureCoverage: 0.5,
          faceInk: 0.5, crowding: 0, ink: 1, lifts: ordinal, shares: [:]))
    }
    var result = PopulationSearch(seed: 1, study: .styles, steps: [Array(members.prefix(6))])
    result.additionalFounders = Array(members.dropFirst(6))
    return result
  }

  @Test("Kills remove the exact card, backfill from survivors only and compact an exhausted gallery")
  func backfill() throws {
    let original = search(9), cards = original.population
    var gallery = PopulationGallery()
    gallery.display(original, killed: [cards[6].id], continuing: false)
    gallery.reconcile(killed: [cards[2].id, cards[6].id])
    var visible = original.members
    visible[2] = cards[7]
    #expect(gallery.panel == visible)
    #expect(gallery.more == [cards[8]])
    #expect(gallery.removed == [cards[2], cards[6]])
    gallery.reconcile(killed: [cards[2].id, cards[6].id, cards[8].id])
    #expect(gallery.panel == visible && gallery.more.isEmpty)
    gallery.reconcile(killed: Set(cards.dropFirst().map(\.id)))
    #expect(gallery.panel == [cards[0]] && gallery.count == 1)
    gallery.reconcile(killed: Set(cards.map(\.id)))
    #expect(gallery.panel.isEmpty && gallery.count == 0)
    gallery.reconcile(killed: Set(cards.dropFirst().map(\.id)))
    #expect(gallery.panel == [cards[0]] && gallery.removed.count == 8)
    #expect(original.members == Array(cards.prefix(6)))
  }

  @Test("Resampling covers an uneven reserve and preserves the sample across births")
  func rotation() {
    var original = search(16)
    let cards = original.population
    let rejected: Set<UUID> = [cards[2].id, cards[8].id]
    var gallery = PopulationGallery()
    gallery.display(original, killed: rejected, continuing: false)
    var seen = Set<UUID>()
    for _ in 0..<3 {
      seen.formUnion(gallery.panel.map(\.id))
      #expect(gallery.panel.count == 6 && gallery.count == 14)
      #expect(Set((gallery.panel + gallery.more).map(\.id)).count == 14)
      gallery.resample()
    }
    #expect(seen == Set(cards.map(\.id)).subtracting(rejected))
    let previous = gallery.panel
    let child = search(2).members[0]
    var next = original.members
    next[0] = child
    original = PopulationSearch(seed: 2, study: .styles, steps: [next])
    original.lineage = .init(slot: 0, anchors: [], eligibleIDs: Array(seen) + [child.id],
      migrated: false, sparseChoices: 0, reserve: Array(cards.dropFirst(6)) + [cards[0]])
    gallery.display(original, killed: rejected, continuing: true)
    #expect(gallery.panel == [child] + previous.dropFirst())
    #expect(gallery.updated == child.id && gallery.count == 15)
    gallery.reconcile(killed: [cards[8].id])
    #expect(gallery.panel.contains(cards[2]) && gallery.count == 16)
    #expect(gallery.removed == [cards[8]])
  }

  @Test("Undoing a kill revives the earlier pair preference, even after a new round and reload")
  func undoAcrossRounds() throws {
    let original = search(6)
    var prior = PopulationReview(round: UUID(), members: original.members)
    let ids = Array(original.members.prefix(2).map(\.id))
    try prior.apply(.init(.preferFirst, ids, date: Date(timeIntervalSince1970: 1)))
    try prior.apply(.init(.reject, [ids[0]], date: Date(timeIntervalSince1970: 2)))
    let rejection = try prior.observations()
    #expect(rejection.count == 1 && rejection.first?.positive.isEmpty == true)
    #expect(rejection.first?.negative == original.members[0].metrics.features)
    var next = PopulationReview(round: UUID(), search: original, previous: prior)
    try next.apply(.init(.clear, [ids[0]], date: Date(timeIntervalSince1970: 3), undoKill: true))
    let restored = try JSONDecoder().decode(PopulationReview.self, from: JSONEncoder().encode(next))
    let observations = try PopulationReview.observations(from: [restored, prior])
    #expect(restored.killed.isEmpty && observations.count == 1)
    #expect(observations.first?.positive == original.members[0].metrics.features)
    #expect(observations.first?.negative == original.members[1].metrics.features)
  }

  @Test("Displaced kills remain hidden and reversible after reload, resampling cannot mutate the record")
  @MainActor func savedGallery() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Gallery")
    let state = model.population
    state.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let initial = try #require(state.current)
    let dead = initial.search.members[0]
    await model.judgePopulation(.reject, targets: [dead.id])
    #expect(!state.gallery.panel.contains(dead))
    #expect(await model.savePopulationMember(dead.id) == nil)
    await model.judgePopulation(.preferFirst, targets: [dead.id, initial.search.members[1].id])
    #expect(state.review?.events.count == 1)
    await model.generatePopulation(evolving: true, seed: 71)
    let first = try #require(state.current)
    try #require(first.summary.previous == initial.summary.id)
    try #require(await model.openPopulation(first.summary.id, photo: first.summary.photo))
    #expect(state.gallery.removed == [dead] && state.gallery.panel.count == 6)
    #expect(!state.gallery.panel.contains(dead) && !state.gallery.more.contains(dead))
    await model.judgePopulation(.clear, targets: [dead.id])
    try #require(state.gallery.panel.contains(dead) && !state.gallery.more.isEmpty)
    let events = state.review?.events
    let before = state.gallery.panel
    state.resample()
    #expect(state.gallery.panel != before)
    #expect(state.selectedID == first.summary.id && state.members == first.search.members)
    #expect(state.review?.events == events && state.rounds.count == 2)
    #expect(state.training?.count == 0)
    #expect(await model.shutdown())
  }
}
