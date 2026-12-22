import CoreGraphics
@testable import DrawingLibrary
import Foundation
import PlotterModel
@testable import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
import Testing

@Suite("Studio ordinary decision ledger")
struct StudioDecisionTests {
  func shown(_ pair: StudioComparison) throws -> StudioPresentation.Exposure {
    try pair.presentation.displayed(images: pair.images, reference: pair.referencePNG, epoch: pair.presentation.epoch)
  }

  @Test("An interrupted draft answer survives a cold start, correction, exclusion and private erasure")
  func history() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (crop, drafts) = try await StudioSavedComparisonTests().sample(library)
    let photo = crop.frozen.photo.reference
    let pair = try await StudioComparison.prepare(in: library, drafts: drafts, epoch: UUID())
    let exposure = try shown(pair), id = UUID()
    let store = StudioDecisionStore(library: library)
    await #expect(throws: CancellationError.self) {
      try await store.record(pair: pair, exposure: exposure, vote: .preferFirst, predecessor: nil, id: id, admit: { false })
    }
    #expect(try await store.history(for: photo).events.isEmpty)
    try await library.editFault(.afterSQLCommit)
    await #expect(throws: DrawingEditInjectedFailure.self) {
      try await store.record(pair: pair, exposure: exposure, vote: .preferFirst, predecessor: nil, id: id)
    }
    await library.closeLibrary()
    let cold = DrawingLibrary(directoryURL: root)
    try await cold.open()
    let reader = StudioDecisionStore(library: cold)
    let verified = try await reader.history(for: photo, verifying: true)
    let first = try #require(verified.events.first)
    #expect(first.id == id && first.winner == pair.presentation.candidates[0].attempt && first.order == 1)
    #expect(first.presentation == pair.presentation && first.exposure == exposure)
    #expect(verified.ballots.map(\.summary) == ["Preferred example.first over example.second"])
    #expect(verified.ballots.first?.crop == pair.presentation.context.preparation)
    #expect(verified.ballots.first?.attempts == pair.presentation.candidates.map(\.attempt))
    #expect(verified.reasons[first.id] == .witnessed)
    let original = try await StudioComparison.prepare(in: cold, drafts: drafts, epoch: UUID())
    let retry = try shown(original)
    await #expect(throws: StudioDecisionError.reusedID) {
      try await reader.record(pair: original, exposure: retry, vote: .preferSecond, predecessor: nil, id: id)
    }
    #expect(try await reader.predecessor(for: original) == id)
    #expect(try await cold.corpusHistory().isEmpty)
    #expect(try await cold.drawings().entries.isEmpty)
    #expect(try await cold.inputs(for: photo).entries.isEmpty)
    #expect(verified.events == [first] && verified.eligible.isEmpty)
    #expect(try verified.digest == first.digest)
    _ = try await cold.setCorpusRetentionEnabled(true)
    try await cold.eraseCorpus()
    let skipped = try original.renewed(epoch: UUID())
    _ = try await reader.record(pair: skipped, exposure: shown(skipped), vote: .skip, predecessor: nil, id: UUID())
    #expect(try await reader.predecessor(for: skipped) == id)
    let repeatPair = try original.reversed(exposure: retry, epoch: UUID())
    let diagnostic = try await reader.record(pair: repeatPair, exposure: shown(repeatPair), vote: .preferSecond,
      predecessor: nil, id: UUID())
    let change = try original.renewed(epoch: UUID())
    let revised = try await reader.record(pair: change, exposure: shown(change), vote: .preferSecond,
      predecessor: id, id: UUID())
    try await cold.updatePhotoMetadata(photo, patch: .init(excluded: true))
    let excluded = try await reader.history(for: photo, verifying: true)
    #expect(excluded.eligible.isEmpty && excluded.reasons[revised.id] == .excluded)
    #expect(excluded.reasons[id] == .superseded && excluded.reasons[diagnostic.id] == .diagnostic)
    #expect(excluded.effective == [revised])
    try await cold.updatePhotoMetadata(photo, patch: .init(excluded: false))
    #expect(try await reader.history(for: photo).ballots.map(\.id) == [revised.id])
    let clear = try original.renewed(epoch: UUID())
    await #expect(throws: StudioDecisionError.self) {
      try await reader.record(pair: clear, exposure: shown(clear), vote: .clear, predecessor: id, id: UUID())
    }
    _ = try await reader.record(pair: clear, exposure: shown(clear), vote: .clear, predecessor: revised.id, id: UUID())
    let final = try await reader.history(for: photo, verifying: true)
    #expect(final.events.map(\.order) == [1, 2, 3, 4, 5])
    #expect(final.eligible.isEmpty && final.effective.isEmpty && final.ballots.isEmpty)
    await cold.closeLibrary()
  }

  @Test("Opposite sides contend on one relation and one correction supersedes the winner")
  func race() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (crop, drafts) = try await StudioSavedComparisonTests().sample(library)
    let photo = crop.frozen.photo.reference
    let store = StudioDecisionStore(library: library)
    let a = try await StudioComparison.prepare(in: library, drafts: drafts, epoch: UUID())
    let b = try await StudioComparison.prepare(in: library, drafts: Array(drafts.reversed()), epoch: UUID())
    let first = try shown(a), second = try shown(b)
    async let left = try? store.record(pair: a, exposure: first, vote: .preferFirst, predecessor: nil, id: UUID())
    async let right = try? store.record(pair: b, exposure: second, vote: .preferFirst, predecessor: nil, id: UUID())
    let successes = await [left, right].compactMap { $0 }
    let winner = try #require(successes.first)
    #expect(successes.count == 1)
    #expect(try await store.predecessor(for: b) == winner.id)
    let revision = try b.renewed(epoch: UUID())
    let correction = try await store.record(pair: revision, exposure: shown(revision), vote: .preferSecond,
      predecessor: winner.id, id: UUID())
    let history = try await store.history(for: photo, verifying: true)
    #expect(history.ballots.map(\.id) == [correction.id])
    #expect(history.ballots.first?.summary == "Preferred example.first over example.second")
    #expect(history.eligible.isEmpty && history.reasons[correction.id] == .witnessed)
    #expect(history.reasons[winner.id] == .superseded)
    await library.closeLibrary()
  }

  @Test("Rejecting both and correcting to a tie leave both drawings available")
  func revisedNeither() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (crop, drafts) = try await StudioSavedComparisonTests().sample(library)
    let ledger = StudioDecisionStore(library: library)
    let pair = try await StudioComparison.prepare(in: library, drafts: drafts, epoch: UUID())
    let neither = try await ledger.record(pair: pair, exposure: shown(pair), vote: .neither, predecessor: nil, id: UUID())
    let changed = try pair.renewed(epoch: UUID())
    let tie = try await ledger.record(pair: changed, exposure: shown(changed), vote: .tie,
      predecessor: neither.id, id: UUID())
    let retry = try await ledger.record(pair: changed, exposure: shown(changed), vote: .tie,
      predecessor: neither.id, id: tie.id)
    #expect(retry == tie && tie.winner == nil)
    let history = try await ledger.history(for: crop.frozen.photo.reference)
    #expect(history.events == [neither, tie])
    #expect(history.ballots.map(\.vote) == [.tie])
    #expect(history.ballots.first?.summary == "Tie between example.first and example.second")
    #expect(try await library.drawings().entries.isEmpty)
    #expect(try await library.inputs(for: crop.frozen.photo.reference).entries.isEmpty)
    await library.closeLibrary()
  }

  @Test("A legacy decision remains byte-identical when a new draft choice extends its chain")
  func preserveEarlierActions() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (crop, drafts) = try await StudioSavedComparisonTests().sample(library)
    let photo = crop.frozen.photo.reference
    let oldID = UUID(), oldPrefix = ExchangeDigest.hash(Data()).description
    // Construct the earlier wire shape independently of the current response encoder.
    let fact: [String: Any] = [
      "version": 1, "order": 1, "actor": "human", "origin": "operatorInput",
      "photo": try JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(photo)),
      "purpose": ["ordinary": [String: String]()], "signal": "panel", "question": "population-roster/1",
      "basis": ["round": UUID().uuidString, "pool": oldPrefix, "manifest": oldPrefix, "prefix": oldPrefix],
      "response": ["id": oldID.uuidString, "date": 123, "targets": [UUID().uuidString], "vote": "parent"]
    ]
    func encode(_ object: [String: Any]) throws -> Data {
      try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    let row = try DrawingLibraryRecord(kind: "studio.decision/1", id: oldID, payload: encode(fact), photos: [photo])
    let digest = ExchangeDigest.hash(row.payload), key = StudioDecisionStore.key(photo)
    let head = try encode(["id": oldID.uuidString, "order": 1, "digest": digest.description])
    try await library.commitRecords([row, .init(kind: key.kind, id: key.id, payload: head, photos: [photo])])
    let pair = try await StudioComparison.prepare(in: library, drafts: drafts, epoch: UUID())
    let new = try await StudioDecisionStore(library: library).record(pair: pair, exposure: shown(pair),
      vote: .preferSecond, predecessor: nil, id: UUID())
    #expect(new.previous == digest && new.order == 2)
    await library.closeLibrary()

    let reopened = DrawingLibrary(directoryURL: root)
    try await reopened.open()
    let history = try await StudioDecisionStore(library: reopened).history(for: photo, verifying: true)
    #expect(history.events.map(\.id) == [oldID, new.id])
    #expect(history.ballots.map(\.id) == [new.id])
    #expect(history.reasons[oldID] == .selection && history.reasons[new.id] == .witnessed)
    #expect(try await reopened.record(row.key, maximumPayloadBytes: 4096) == row)
    #expect(try await reopened.drawings().entries.isEmpty)
    await reopened.closeLibrary()
  }

  @Test("Re-pinning the head cannot replace operator testimony with a fixture")
  func forgedOrigin() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (crop, drafts) = try await StudioSavedComparisonTests().sample(library)
    let photo = crop.frozen.photo.reference
    let pair = try await StudioComparison.prepare(in: library, drafts: drafts, epoch: UUID())
    let store = StudioDecisionStore(library: library)
    _ = try await store.record(pair: pair, exposure: shown(pair), vote: .preferFirst, predecessor: nil, id: UUID())
    let row = try #require(try await library.records(kind: StudioDecisionStore.kind).first)
    let head = try #require(try await library.records(kind: "studio.decision.head/1").first)
    var object = try ExchangeJSON.validate(row.payload)
    object["origin"] = "fixture"
    let forged = try JSONDecoder().decode(StudioDecision.self, from: JSONSerialization.data(withJSONObject: object))
    var pin = try ExchangeJSON.validate(head.payload)
    pin["digest"] = try forged.digest.description
    try await library.commitRecords([
      .init(kind: row.kind, id: row.id, payload: DrawingArtifactCoding.encoder().encode(forged), photos: [photo]),
      .init(kind: head.kind, id: head.id,
        payload: JSONSerialization.data(withJSONObject: pin, options: [.sortedKeys, .withoutEscapingSlashes]), photos: [photo])
    ])
    await #expect(throws: StudioDecisionError.self) { try await store.history(for: photo, verifying: true) }
    await library.closeLibrary()
  }
}
