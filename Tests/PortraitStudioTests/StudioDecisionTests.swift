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
  func sample(_ library: DrawingLibrary) async throws -> (PopulationRecord, StrokeStyle) {
    let image = FlowAuthoringFixture.image(4)
    let photo = try await StudioPhotoStore(library: library).addPhoto(data: image, title: "Synthetic evidence")
    let prepared = try PortraitImageAnalyzer.prepareSource(data: image, faceAnalyzer: { image in
      PortraitFaceLandmarkAnalyzer.retain(observations: [], width: image.width, height: image.height)
    }, personMaskAnalyzer: { _ in .init(status: .notRequested, requestRevision: 0) })
    let raster = try PortraitImageAnalyzer.analyze(preparedSource: prepared,
      options: .init(cropToFace: false, removeBackground: false),
      maximumDimension: PortraitImageAnalyzer.analysisMaximumDimension(for: .flowEdges))
    let record = try PopulationNativeFixture.record(photo: photo, raster: raster, paths: [
      [CGPoint(x: 0.1, y: 0.15), CGPoint(x: 0.4, y: 0.65)],
      [CGPoint(x: 0.7, y: 0.65), CGPoint(x: 0.73, y: 0.45)]
    ])
    try await StudioPopulationStore(library: library).publishPopulation(record,
      newPool: StudioPopulationStore.populationAsset(record.pool))
    return (record, try .init(nominalLineWidth: 0.4, penProfileID: PenProfileID()))
  }

  func shown(_ pair: StudioComparison) throws -> StudioPresentation.Exposure {
    try pair.presentation.displayed(images: pair.images, reference: pair.referencePNG, epoch: pair.presentation.epoch)
  }

  @Test("An interrupted member versus Flow answer survives a cold start, correction, exclusion and private erasure")
  func history() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (record, style) = try await sample(library)
    let photo = record.summary.photo, member = record.search.members[0]
    let pair = try await StudioComparison.prepare(in: library, record: record, member: member,
      style: style, epoch: UUID(), flowFirst: false)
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
    let original = try await StudioComparison.replay(in: cold, presentation: pair.presentation)
    let first = try await reader.record(pair: original, exposure: exposure, vote: .preferFirst, predecessor: nil, id: id)
    #expect(first.winner == member.id && first.order == 1)
    await #expect(throws: StudioDecisionError.self) {
      try await reader.record(pair: original, exposure: exposure, vote: .preferSecond, predecessor: nil, id: id)
    }
    await #expect(throws: StudioDecisionError.self) {
      try await reader.record(pair: original, exposure: exposure, vote: .preferSecond, predecessor: id, id: UUID())
    }
    #expect(try await cold.corpusHistory().isEmpty)
    #expect(try await cold.drawings().entries.isEmpty)
    #expect(try await cold.inputs(for: photo).entries.isEmpty)
    let verified = try await reader.history(for: photo, verifying: true)
    #expect(verified.events == [first] && verified.eligible == [first])
    #expect(try verified.digest == first.digest)
    _ = try await cold.setCorpusRetentionEnabled(true)
    try await cold.eraseCorpus()
    let skipped = try original.renewed(epoch: UUID())
    _ = try await reader.record(pair: skipped, exposure: shown(skipped), vote: .skip, predecessor: nil, id: UUID())
    #expect(try await reader.predecessor(for: skipped) == id)
    let repeatPair = try original.reversed(exposure: exposure, epoch: UUID())
    let diagnostic = try await reader.record(pair: repeatPair, exposure: shown(repeatPair), vote: .preferSecond,
      predecessor: nil, id: UUID())
    let change = try original.renewed(epoch: UUID())
    let revised = try await reader.record(pair: change, exposure: shown(change), vote: .preferSecond,
      predecessor: id, id: UUID())
    try await cold.updatePhotoMetadata(photo, patch: .init(excluded: true))
    let excluded = try await reader.history(for: photo, verifying: true)
    #expect(excluded.eligible.isEmpty && excluded.reasons[revised.id] == .excluded)
    #expect(excluded.reasons[id] == .superseded && excluded.reasons[diagnostic.id] == .diagnostic)
    #expect(excluded.effective == [revised] && excluded.seenPairs.isEmpty)
    try await cold.updatePhotoMetadata(photo, patch: .init(excluded: false))
    #expect(try await reader.history(for: photo, verifying: true).eligible == [revised])
    let clear = try original.renewed(epoch: UUID())
    await #expect(throws: StudioDecisionError.self) {
      try await reader.record(pair: clear, exposure: shown(clear), vote: .clear, predecessor: id, id: UUID())
    }
    _ = try await reader.record(pair: clear, exposure: shown(clear), vote: .clear, predecessor: revised.id, id: UUID())
    let final = try await reader.history(for: photo, verifying: true)
    #expect(final.events.map(\.order) == [1, 2, 3, 4, 5])
    #expect(final.eligible.isEmpty && final.effective.isEmpty)
    await cold.closeLibrary()
  }

  @Test("Opposite sides contend on one relation, trial and fixture answers cannot steer it")
  func race() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (record, style) = try await sample(library)
    let photo = record.summary.photo, members = record.search.members
    let store = StudioDecisionStore(library: library)
    let a = try await StudioComparison.prepare(in: library, record: record, members: members, style: style, epoch: UUID())
    let b = try await StudioComparison.prepare(in: library, record: record, members: Array(members.reversed()),
      style: style, epoch: UUID())
    let silent = try a.renewed(epoch: UUID())
    _ = try await store.record(pair: silent, exposure: shown(silent), vote: .skip, predecessor: nil, id: UUID(),
      signal: .timeout)
    let trialID = UUID()
    let fixture = StudioDecisionStore(library: library, actor: .human, origin: .fixture)
    let fake = try a.renewed(epoch: UUID())
    let fakeAnswer = try await fixture.record(pair: fake, exposure: shown(fake), vote: .preferSecond,
      predecessor: nil, id: UUID())
    let trial = StudioDecisionStore(library: library, actor: .human, origin: .fixture, trial: trialID)
    let test = try a.renewed(epoch: UUID())
    let testAnswer = try await trial.record(pair: test, exposure: shown(test), vote: .preferFirst,
      predecessor: nil, id: UUID())
    let population = StudioPopulationStore(library: library)
    #expect(try await population.population(record.summary).review.events.isEmpty)
    #expect(try await population.reviewedPairs(for: photo).isEmpty)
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
    let projected = try await population.population(record.summary).review
    #expect(projected.killed.isEmpty && projected.preferences.count == 1)
    #expect(projected.preferences.first?.winner == members.first?.id)
    let eligible = try await store.history(for: photo, verifying: true, trial: trialID)
    #expect(eligible.eligible == [correction] && eligible.trialRows == [testAnswer])
    #expect(eligible.reasonCounts[.timeout] == 1 && eligible.reasons[fakeAnswer.id] == .nonOperator)
    #expect(eligible.seenPairs == [Set(winner.targets)])
    await library.closeLibrary()
  }

  @Test("Undo names the original Neither even when later comparison supersedes that pair")
  func revisedNeither() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (record, style) = try await sample(library)
    let population = StudioPopulationStore(library: library)
    let ledger = StudioDecisionStore(library: library)
    let pair = try await StudioComparison.prepare(in: library, record: record, members: record.search.members,
      style: style, epoch: UUID())
    let neither = try await ledger.record(pair: pair, exposure: shown(pair), vote: .neither, predecessor: nil, id: UUID())
    let changed = try pair.renewed(epoch: UUID())
    await #expect(throws: StudioDecisionError.stalePredecessor) {
      try await ledger.record(pair: changed, exposure: shown(changed), vote: .preferFirst, predecessor: neither.id, id: UUID())
    }
    var current = try await population.population(record.summary)
    for target in neither.targets {
      let undo = PopulationDecision(.clear, [target], undoKill: true)
      current.review = try await population.recordDecision(undo, in: current)
    }
    let revised = try await ledger.record(pair: changed, exposure: shown(changed), vote: .preferFirst,
      predecessor: neither.id, id: UUID())
    await library.closeLibrary()
    let cold = DrawingLibrary(directoryURL: root)
    let restored = try await StudioPopulationStore(library: cold).population(record.summary)
    #expect(restored.review.killed.isEmpty && restored.review.preferences.count == 1)
    let history = try await StudioDecisionStore(library: cold).history(for: record.summary.photo, verifying: true)
    #expect(history.events.compactMap(\.rejection) == [neither.id, neither.id])
    #expect(history.eligible == [revised])
    let writer = StudioPopulationStore(library: cold)
    let target = revised.targets[0]
    let kill = PopulationDecision(.reject, [target])
    _ = try await writer.recordDecision(kill, in: restored)
    let proof = try #require(revised.presentation)
    let repeatPair = try await StudioComparison.replay(in: cold, presentation: proof).renewed(epoch: UUID())
    _ = try await StudioDecisionStore(library: cold).record(pair: repeatPair, exposure: shown(repeatPair),
      vote: .clear, predecessor: revised.id, id: UUID())
    let killed = try await writer.population(record.summary)
    #expect(killed.review.rejectionSource(for: target) == kill.id)
    _ = try await writer.recordDecision(.init(.clear, [target], undoKill: true), in: killed)
    await cold.closeLibrary()
    let final = DrawingLibrary(directoryURL: root)
    let result = try await StudioPopulationStore(library: final).population(record.summary)
    #expect(result.review.killed.isEmpty && result.review.preferences.isEmpty)
    await final.closeLibrary()
  }

  @Test("Re-pinning the head cannot convert a fixture into operator evidence")
  func forgedOrigin() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (record, style) = try await sample(library)
    let photo = record.summary.photo
    let pair = try await StudioComparison.prepare(in: library, record: record, members: record.search.members,
      style: style, epoch: UUID())
    let store = StudioDecisionStore(library: library, actor: .human, origin: .fixture)
    _ = try await store.record(pair: pair, exposure: shown(pair), vote: .preferFirst, predecessor: nil, id: UUID())
    let row = try #require(try await library.records(kind: StudioDecisionStore.kind).first)
    let head = try #require(try await library.records(kind: "studio.decision.head/1").first)
    var object = try ExchangeJSON.validate(row.payload)
    object["origin"] = "operatorInput"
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
