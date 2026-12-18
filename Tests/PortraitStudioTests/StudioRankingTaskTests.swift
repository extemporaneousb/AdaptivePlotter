@testable import DrawingLibrary
import Foundation
import PlotterModel
@testable import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
import Testing

@Suite("Frozen local ranking evidence")
struct StudioRankingTaskTests {
  @Test("A correction expires activation without rewriting an earlier production task")
  func activation() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let fixture = StudioDecisionTests()
    let (record, style) = try await fixture.sample(library)
    let pair = try await StudioComparison.prepare(in: library, record: record, members: record.search.members,
      style: style, epoch: UUID())
    let ledger = StudioDecisionStore(library: library)
    let first = try await ledger.record(pair: pair, exposure: fixture.shown(pair), vote: .preferFirst,
      predecessor: nil, id: UUID())
    let service = StudioRankingService(library: library)
    let policy = try await service.fit(in: record, style: style)
    let activated = try await library.recordRevision()
    let same = try await service.fit(in: record, style: style)
    #expect(same.task == policy.task)
    #expect(try await library.recordRevision() == activated)
    #expect(try await library.corpusConsent() == nil)
    let next = try pair.renewed(epoch: UUID())
    _ = try await ledger.record(pair: next, exposure: fixture.shown(next), vote: .preferSecond,
      predecessor: first.id, id: UUID())
    await #expect(throws: StudioRankingError.stale) {
      try await service.validate(policy, in: record, style: style)
    }
    let fresh = try await service.fit(in: record, style: style)
    #expect(fresh.task != policy.task && fresh.policy != policy.policy)
    try await library.updatePhotoMetadata(record.summary.photo, patch: .init(excluded: true))
    await #expect(throws: StudioRankingError.stale) {
      try await service.validate(fresh, in: record, style: style)
    }
    await #expect(throws: StudioRankingError.self) {
      try await service.fit(in: record, style: style)
    }
    await library.closeLibrary()
    let cold = DrawingLibrary(directoryURL: root)
    try await cold.open()
    let old = try await StudioRankingService(library: cold).retainedTask(policy.task)
    #expect(old.events == [first])
    #expect(try old.operatorModel() == policy.model)
    await cold.closeLibrary()
  }

  @Test("A transient bridge between training and held-out reservations survives erasure")
  func bridge() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let intake = StudioPhotoStore(library: library)
    let a = try await intake.addPhoto(data: FlowAuthoringFixture.image(4), title: "A")
    let b = try await intake.addPhoto(data: FlowAuthoringFixture.image(6), title: "B")
    let c = try await intake.addPhoto(data: FlowAuthoringFixture.image(8), title: "C")
    try await library.updatePhotoMetadata(a, patch: .init(subjectID: .set("a"), sessionID: .set("first")))
    try await library.updatePhotoMetadata(b, patch: .init(subjectID: .set("b"), sessionID: .set("second")))
    let service = StudioRankingService(library: library)
    let trial = UUID()
    let reserved = try await service.reserveTrial(trial, photos: [b])
    _ = try await library.rankingGroups(.init(), selected: [a], trial: nil, reserving: false,
      expected: library.recordRevision())
    try await service.confirmTrial(trial, reservations: reserved)
    try await library.updatePhotoMetadata(c,
      patch: .init(subjectID: .set("a"), sessionID: .set("second"), excluded: true))
    await #expect(throws: CorpusError.self) {
      try await service.confirmTrial(trial, reservations: reserved)
    }
    try await library.updatePhotoMetadata(c,
      patch: .init(subjectID: .set(nil), sessionID: .set(nil), excluded: false))
    _ = try await library.setCorpusRetentionEnabled(true)
    try await library.eraseCorpus()
    await #expect(throws: CorpusError.self) {
      try await service.confirmTrial(trial, reservations: reserved)
    }
    await #expect(throws: CorpusError.self) {
      try await library.rankingGroups(.init(), selected: [a], trial: nil, reserving: false,
        expected: library.recordRevision())
    }
    await library.closeLibrary()
  }
}
