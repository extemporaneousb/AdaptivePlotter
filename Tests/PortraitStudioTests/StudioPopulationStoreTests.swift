import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

private extension DrawingLibrary {
  // Only a disposable test catalog can lose the fresh-catalog marker.
  func simulatePriorPopulationCatalog() throws {
    let db = try libraryDatabase()
    try db.transaction { try db.setState("record_catalog_origin", nil) }
    refreshOwnership()
  }
}

@Suite("Studio population ownership")
struct StudioPopulationStoreTests {
  private func seed(_ library: DrawingLibrary) async throws -> PopulationRecord {
    let data = FlowAuthoringFixture.image(3)
    let photo = try PortraitDrawingImages.photo(data: data, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: Date())
    try await library.commitRecords([], closure: .init(photo: photo))
    let renderer = PortraitAuthoringRenderer()
    return try await renderer.population(photo: photo.reference, data: data,
      options: .init(cropToFace: false, removeBackground: false), study: .styles, rounds: 0,
       parent: nil, store: StudioPopulationStore(library: library), seed: 47, width: 0.4).record
  }

  private func branch(_ seed: PopulationRecord, id: UUID = UUID(), title: String = "Child",
    date: Date = Date(), decisions: [UUID] = []) -> PopulationRecord {
    let summary = PopulationSummary(id: id, photo: seed.summary.photo, title: title, previous: seed.summary.id,
      createdAt: date, options: seed.summary.options, depth: 1, root: seed.summary.id)
    return .init(summary: summary, pool: seed.pool, index: seed.index, poolDigest: seed.poolDigest,
      search: seed.search, decisionIDs: decisions, review: .init(round: id, search: seed.search, previous: seed.review))
  }

  @Test("Index oversized old manifests across restart and new births, preserving ties and exact old bytes")
  func mixedIndex() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let store = StudioPopulationStore(library: library)
    let initial = try await seed(library)
    let photo = initial.summary.photo
    let tie = initial.summary.createdAt.addingTimeInterval(1)
    let left = branch(initial, id: UUID(uuidString: "AAAAAAAA-1000-4000-9000-000000000001")!, date: tie,
      decisions: (0..<1_600).map { _ in UUID() })
    let right = branch(initial, id: UUID(uuidString: "BBBBBBBB-1000-4000-9000-000000000001")!, date: tie)
    // A live publisher must refuse invented decision IDs. Simulate the
    // oversized, pre-cutover manifest directly on this disposable catalog.
    await #expect(throws: StudioDecisionError.stalePredecessor) {
      try await store.publishPopulation(left, newPool: nil)
    }
    try await store.publishPopulation(branch(initial, id: left.summary.id, date: tie), newPool: nil)
    let key = DrawingLibraryRecordKey(kind: StudioPopulationStore.populationKind, id: left.summary.id)
    let current = try #require(try await library.record(key))
    let basis = try StudioPopulationStore.manifest(current)
    let historical = PopulationManifest(summary: basis.summary, pool: basis.pool, search: basis.search,
      decisionIDs: left.decisionIDs, reserveBlocks: basis.reserveBlocks, review: nil)
    let oversized = DrawingLibraryRecord(kind: current.kind, id: current.id,
      payload: try DrawingArtifactCoding.encoder().encode(historical), photos: current.photos, assets: current.assets)
    try #require(oversized.payload.count > 60_000)
    try await library.commitRecords([oversized])
    try await store.publishPopulation(right, newPool: nil)
    let early = branch(initial, date: Date(timeIntervalSinceReferenceDate: -1))
    try await store.publishPopulation(early, newPool: nil)
    let old = try await library.records(kind: StudioPopulationStore.populationKind, for: photo,
      limit: 4, maximumPayloadBytes: 16 << 20).entries
    let projections = try await library.records(kind: StudioPopulationStore.summaryKind, for: photo).entries
    try #require(old.count == 4 && projections.count == 4)
    try await library.commitRecords([], removing: projections.map(\.key))
    try await library.simulatePriorPopulationCatalog()
    await #expect(throws: StudioPopulationHistoryError.indexRequired) {
      try await store.populationHistory(for: photo)
    }
    #expect(try await store.indexPopulationHistory(for: photo, limit: 1) == false)
    await library.closeLibrary()

    let reopened = DrawingLibrary(directoryURL: directory)
    try await reopened.open()
    let fresh = StudioPopulationStore(library: reopened)
    let newest = branch(initial, id: UUID(uuidString: "00000000-0000-4000-9000-000000000001")!, date: tie.addingTimeInterval(1))
    try await fresh.publishPopulation(newest, newPool: nil)
    await #expect(throws: StudioPopulationHistoryError.indexRequired) {
      try await fresh.populationHistory(for: photo, limit: 1)
    }
    var complete = false
    for _ in 0..<4 {
      complete = try await fresh.indexPopulationHistory(for: photo, limit: 1)
      if complete { break }
    }
    try #require(complete)
    let revision = try await reopened.recordRevision()
    #expect(try await fresh.indexPopulationHistory(for: photo))
    #expect(try await reopened.recordRevision() == revision)
    var cursor: DrawingLibraryRecordCursor?
    var history = [PopulationSummary]()
    repeat {
      let page = try await fresh.populationHistory(for: photo, limit: 1, after: cursor)
      try #require(page.summaries.count == 1 && page.unavailable == 0)
      history += page.summaries
      cursor = page.next
    } while cursor != nil && history.count <= 5
    #expect(history.count == 5 && history.first == newest.summary && history.last == early.summary)
    #expect(Set(history.dropFirst().dropLast(2).map(\.id)) == [left.summary.id, right.summary.id])
    for row in old { #expect(try await reopened.record(row.key) == row) }
    #expect(try await fresh.population(left.summary).decisionIDs == left.decisionIDs)
    #expect(try await fresh.populationSummary(id: right.summary.id, photo: photo) == right.summary)
    let stale = try #require(try await fresh.populationHistory(for: photo, limit: 2).next)
    try await reopened.updatePhotoMetadata(photo, patch: .init(title: .set("New title")))
    await #expect(throws: DrawingLibraryError.self) { try await fresh.populationHistory(for: photo, after: stale) }
    await reopened.closeLibrary()
  }

  @Test("Two windows cannot replace a birth or lose a review, unrelated broken reviews remain isolated")
  func scopedWriters() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let first = StudioPopulationStore(library: library), second = StudioPopulationStore(library: library)
    let seed = try await seed(library)
    let selected = seed.summary.photo
    let other = try PortraitDrawingImages.photo(data: FlowAuthoringFixture.image(4), issuer: UUID(),
      captureID: UUID(), capturedAt: nil, importedAt: Date())
    let broken = DrawingLibraryRecord(kind: StudioPopulationStore.reviewKind, id: UUID(),
      payload: Data("{}".utf8), photos: [other.reference])
    try await library.commitRecords([broken], closure: .init(photo: other))
    let a = branch(seed)
    let b = branch(seed, id: a.summary.id, title: "Conflicting history", date: a.summary.createdAt)
    async let writerA: Void? = try? first.publishPopulation(a, newPool: nil)
    async let writerB: Void? = try? second.publishPopulation(b, newPool: nil)
    let successes = await [writerA, writerB]
    try #require(successes.compactMap { $0 }.count == 1)
    let winner = try await first.populationSummary(id: a.summary.id, photo: selected)
    let record = try await second.population(winner)
    let pair = Array(record.review.offered.prefix(2))
    let earlier = PopulationDecision(.preferFirst, pair, date: Date(timeIntervalSince1970: 100))
    let later = PopulationDecision(.reject, [record.review.offered[2]], date: earlier.date)
    async let left = first.recordDecision(earlier, in: record)
    async let right = second.recordDecision(later, in: record)
    _ = try await (left, right)
    try await first.publishPopulation(record, newPool: nil)
    let restored = try await second.population(winner)
    #expect(Set(restored.review.events.map(\.id)) == [earlier.id, later.id])
    #expect(restored.review.killed == [later.targets[0]])
    #expect(try await first.reviewedPairs(for: selected) == [Set(pair)])
    await #expect(throws: PopulationError.self) { try await first.reviewedPairs(for: other.reference) }
    await #expect(throws: PopulationError.self) {
      try await first.populationSummary(id: winner.id, photo: other.reference)
    }
    let wrong = PopulationSummary(id: UUID(), photo: other.reference, title: "Mismatched photo",
      previous: nil, createdAt: Date(), options: seed.summary.options)
    let forged = PopulationRecord(summary: wrong, pool: seed.pool, index: seed.index, poolDigest: seed.poolDigest,
      search: seed.search, decisionIDs: [], review: .init(round: wrong.id, search: seed.search, previous: nil))
    await #expect(throws: PopulationError.self) { try await first.publishPopulation(forged, newPool: nil) }
    #expect(try await first.populationHistory(for: other.reference).summaries.isEmpty)
    await library.closeLibrary()
  }

  @Test("A stale panel, changed retry or stale Undo cannot overwrite a newer decision")
  func scopedIntent() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let store = StudioPopulationStore(library: library)
    var parent = try await seed(library)
    let ids = parent.review.offered
    let now = Date(timeIntervalSince1970: 7)
    let killed = PopulationDecision(.reject, [ids[0]], date: now)
    parent.review = try await store.recordDecision(killed, in: parent)
    let child = branch(parent, decisions: [killed.id])
    var forgedChild = child
    forgedChild.review = .init(round: child.summary.id, members: child.search.members)
    await #expect(throws: StudioDecisionError.stalePredecessor) {
      try await store.publishPopulation(forgedChild, newPool: nil)
    }
    try await store.publishPopulation(child, newPool: nil)
    let frozenKey = DrawingLibraryRecordKey(kind: StudioPopulationStore.reviewKind, id: child.summary.id)
    let frozen = try #require(try await library.record(frozenKey))
    let undo = PopulationDecision(.clear, [ids[0]], date: now, undoKill: true)
    var next = child
    next.review = try await store.recordDecision(undo, in: child)
    #expect(next.review.killed.isEmpty)
    let replacement = PopulationDecision(.reject, [ids[0]], date: now)
    next.review = try await store.recordDecision(replacement, in: next)
    await #expect(throws: StudioDecisionError.stalePredecessor) {
      try await store.recordDecision(.init(.clear, [ids[0]], date: now, undoKill: true), in: child)
    }
    let before = try await library.recordRevision()
    await #expect(throws: StudioDecisionError.reusedID) {
      try await store.recordDecision(.init(.parent, [ids[1]], id: replacement.id, date: now), in: next)
    }
    #expect(try await store.recordDecision(undo, in: child).killed == [ids[0]])
    #expect(try await library.recordRevision() == before)
    let pair = PopulationDecision(.preferFirst, [ids[1], ids[2]], date: now)
    _ = try await store.recordDecision(pair, in: next)
    let stale = PopulationDecision(.parent, [ids[2]], date: now)
    await #expect(throws: StudioDecisionError.stalePredecessor) {
      try await store.keepPanel([stale], in: next)
    }
    let confirmed = PopulationDecision(.parent, [ids[3]], date: now)
    _ = try await store.keepPanel([confirmed], in: next)
    let ledger = StudioDecisionStore(library: library)
    let history = try await ledger.history(for: parent.summary.photo, verifying: true)
    #expect(history.events.map(\.id) == [killed.id, undo.id, replacement.id, pair.id, confirmed.id])
    #expect(history.events[1].rejection == killed.id)
    #expect(history.events.last?.signal == .panel)
    #expect(history.eligible.isEmpty && history.reasons[pair.id] == .inspection)
    #expect(try await library.record(frozenKey) == frozen)
    await library.closeLibrary()

    let cold = DrawingLibrary(directoryURL: directory)
    let fresh = StudioPopulationStore(library: cold)
    let restored = try await fresh.population(child.summary)
    #expect(restored.review.events == [undo, replacement, pair, confirmed])
    #expect(restored.review.rejectionSource(for: ids[0]) == replacement.id)
    #expect(try await fresh.population(parent.summary).review.events == [killed])
    var changed = restored.search
    changed.additionalFounders = [restored.search.members[0]]
    let forged = PopulationRecord(summary: restored.summary, pool: restored.pool, index: restored.index,
      poolDigest: restored.poolDigest, search: changed, decisionIDs: restored.decisionIDs, review: restored.review)
    await #expect(throws: PopulationError.invalidHistory) {
      try await fresh.recordDecision(.init(.skip, pair.targets), in: forged)
    }
    var altered = child.review
    try altered.apply(.init(.parent, [ids[1]]))
    let injected = DrawingLibraryRecord(kind: frozen.kind, id: frozen.id,
      payload: try DrawingArtifactCoding.encoder().encode(altered), photos: frozen.photos, assets: frozen.assets)
    try await cold.commitRecords([injected])
    await #expect(throws: PopulationError.invalidHistory) { try await fresh.population(child.summary) }
    await cold.closeLibrary()
  }

  @Test("Generation and vote recover once on a closed Library with no Flow owner",
    arguments: [LibraryExchangeCatalogBoundary.beforeSQLPublication, .afterSQLCommit])
  func pendingBirth(_ boundary: LibraryExchangeCatalogBoundary) async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let first = StudioPopulationStore(library: library)
    let child = branch(try await seed(library))
    try await library.editFault(boundary)
    await #expect(throws: DrawingEditInjectedFailure.self) { try await first.publishPopulation(child, newPool: nil) }
    await library.closeLibrary()

    let reopened = DrawingLibrary(directoryURL: directory)
    try await reopened.open()
    let second = StudioPopulationStore(library: reopened)
    try await second.publishPopulation(child, newPool: nil)
    let record = try await second.population(child.summary)
    let vote = PopulationDecision(.preferFirst, Array(record.review.offered.prefix(2)))
    try await reopened.editFault(boundary)
    await #expect(throws: DrawingEditInjectedFailure.self) { try await second.recordDecision(vote, in: record) }
    await reopened.closeLibrary()

    let final = DrawingLibrary(directoryURL: directory)
    try await final.open()
    let last = StudioPopulationStore(library: final)
    #expect(try await last.recordDecision(vote, in: record).events == [vote])
    #expect(try await last.populationHistory(for: record.summary.photo).summaries.count == 2)
    #expect(try await last.population(record.summary).review.events == [vote])
    await final.closeLibrary()
  }
}
