@testable import DrawingLibrary
import Foundation
import PlotterModel
import PortraitCore
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Explicit Studio archive recovery", .serialized,
  .enabled(if: ProcessInfo.processInfo.environment["STUDIO_ARCHIVE_PIN"] != nil))
struct StudioArchiveRecoveryTests {
  @Test("The exact archived input, parent, producer and ordered geometry survive each selected recovery")
  func recoverAll() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let pins = try ArchiveControl.copy("clean", to: root)
    let library = DrawingLibrary(directoryURL: root)
    try await library.open()
    let reader = StudioFlowArchive(library: library)
    let id = try #require(try await reader.archiveID())
    try #require(id == pins.snapshot.id)
    let before = try await graph(library)
    var cursor: DrawingLibraryRecordCursor?, listed: [UUID] = []
    repeat {
      let page = try await reader.candidates(in: id, after: cursor)
      listed += page.entries.map(\.id)
      cursor = page.next
    } while cursor != nil
    #expect(listed.sorted() == pins.snapshot.candidates.map(\.id).sorted())
    var recovered = [UUID: DrawingRef]()
    let work = DrawingWorkDiagnostics.snapshot()
    let diagnostics = DrawingLibraryDiagnostics.shared
    let trace = diagnostics.snapshot()
    for c in pins.snapshot.candidates {
      let prior = try await library.recordRevision()
      let selected = try await reader.inspect(archive: id, candidate: c.id)
      #expect(try await library.recordRevision() == prior)
      let expected = try #require(pins.drawings[c.id.uuidString])
      let head = pins.snapshot.pruneRevisions.last { $0.candidateID == c.id }
      let original = selected.drawing
      #expect(selected.candidate == c && selected.head?.id == head?.id)
      #expect(selected.removedIndices == (head?.removedIndices ?? []))
      #expect(DrawingArtifactCoding.sha256(selected.data) == pins.photo)
      #expect(original.program.contentHash.description == expected.program)
      #expect(original.program.strokes.map(\.id) == expected.orderedIDs)
      #expect(DrawingArtifactCoding.sha256(original.producer.originalJSON) == expected.producer)
      #expect(original.input == expected.input && original.parent == expected.parent && original.reference == expected.reference)
      let mask = Set(selected.removedIndices)
      guard mask.count != c.strokeCount else {
        #expect(!selected.canRecover)
        await #expect(throws: (any Error).self) { try await reader.recover(selected) }
        #expect(try await library.recordRevision() == prior)
        continue
      }
      try #require(selected.canRecover)
      let ref = try await reader.recover(selected)
      if let existing = head?.drawing ?? c.drawing {
        #expect(existing == ref)
        #expect(try await library.recordRevision() == prior)
      }
      let saved = try await library.drawing(ref)
      let expectedStrokes = original.program.strokes.enumerated().compactMap { mask.contains($0.offset) ? nil : $0.element }
      #expect(saved.program.strokes.map(\.id) == expectedStrokes.map(\.id))
      #expect(saved.program.strokes.map(\.path) == expectedStrokes.map(\.path))
      #expect(saved.input == original.input)
      if !mask.isEmpty {
        guard case .present(let parent) = saved.parent else {
          Issue.record("Masked recovery lost its immutable parent")
          continue
        }
        let basis = try await library.drawing(parent)
        #expect(basis.program == original.program && basis.producer == original.producer)
      }
      let revision = try await library.recordRevision()
      #expect(try await reader.recover(selected) == ref)
      #expect(try await library.recordRevision() == revision)
      recovered[c.id] = ref
    }
    #expect(recovered.count == 5)
    let counters = DrawingWorkDiagnostics.snapshot()
    #expect(counters["archiveCandidateReads", default: 0] > work["archiveCandidateReads", default: 0])
    #expect(counters["archiveFitReads", default: 0] == work["archiveFitReads", default: 0])
    let forbidden = ["flow-fit/", "flow-training/", "flow-ranking/", "flow-activation/", "flow-features/"]
    #expect(!diagnostics.delta(since: trace).keys.contains { key in forbidden.contains { key.contains($0) } })
    #expect(try await graph(library) == before)
    await library.closeLibrary()
    let reopened = DrawingLibrary(directoryURL: root)
    try await reopened.open()
    let after = try await reopened.recordRevision()
    let cold = StudioFlowArchive(library: reopened)
    for (candidate, ref) in recovered {
      let inspected = try await cold.inspect(archive: id, candidate: candidate)
      #expect(try await cold.recover(inspected) == ref)
    }
    #expect(try await reopened.recordRevision() == after)
    await reopened.closeLibrary()
  }

  @Test("A broken fit is immaterial, missing selected geometry and uncertain masks refuse",
    arguments: ["missingFit", "missingCandidate", "duplicateSession", "staleSelection", "badPrune"])
  func damaged(_ variant: String) async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let pins = try ArchiveControl.copy(variant, to: root)
    let library = DrawingLibrary(directoryURL: root)
    try await library.open()
    let reader = StudioFlowArchive(library: library)
    let before = try await library.recordRevision()
    let id = pins.snapshot.id
    if variant == "missingFit" {
      let value = try await reader.inspect(archive: id, candidate: pins.snapshot.candidates[2].id)
      #expect(value.removedIndices == [1])
    } else {
      if variant == "duplicateSession" {
        await #expect(throws: (any Error).self) { try await reader.archiveID() }
      }
      let candidate = pins.snapshot.candidates[variant == "badPrune" ? 0 : 2]
      await #expect(throws: (any Error).self) { try await reader.inspect(archive: id, candidate: candidate.id) }
      if variant == "missingCandidate" {
        let unaffected = try await reader.inspect(archive: id, candidate: pins.snapshot.candidates[1].id)
        #expect(unaffected.removedIndices == [1])
      }
    }
    #expect(try await library.recordRevision() == before)
    await library.closeLibrary()
  }

  @Test("No damaged or changed edit can silently fall back to the root or a previous revision",
    arguments: ["gap", "duplicate", "missingReferenced", "changedOrdinal", "badMask", "newer", "missingEvidence"])
  func refusesStaleMask(_ damage: String) async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let pins = try ArchiveControl.copy("clean", to: root)
    let library = DrawingLibrary(directoryURL: root)
    try await library.open()
    let reader = StudioFlowArchive(library: library)
    let original = try await reader.inspect(archive: pins.snapshot.id, candidate: pins.snapshot.candidates[damage == "missingEvidence" ? 1 : 2].id)
    let kind = "adaptiveplotter.flow-prune/2"
    let key = DrawingLibraryRecordKey(kind: kind, id: pins.snapshot.pruneRevisions[damage == "missingEvidence" ? 3 : 2].id)
    if damage == "gap" || damage == "missingReferenced" {
      let index = damage == "gap" ? 0 : 2
      try await library.commitRecords([], removing: [.init(kind: kind, id: pins.snapshot.pruneRevisions[index].id)])
    } else {
      let row = try #require(try await library.record(key))
      var envelope = try ExchangeJSON.validate(row.payload)
      var body = try #require(envelope["value"] as? [String: Any])
      let id = damage == "newer" ? UUID() : row.id
      if damage == "duplicate" { envelope["ordinal"] = 1 }
      if damage == "changedOrdinal" { envelope["ordinal"] = 99 }
      if damage == "badMask" { body["removedIndices"] = [9999] }
      if damage == "missingEvidence" {
        body.removeValue(forKey: "inheritedFromRevisionID")
        body["historicalRecord"] = ["sha256": String(repeating: "0", count: 64), "byteCount": 42, "mediaType": "application/json"]
      }
      if damage == "newer" {
        envelope["ordinal"] = 5
        body["id"] = id.uuidString
        body["parentRevisionID"] = UUID().uuidString
      }
      envelope["value"] = body
      try await library.commitRecords([.init(kind: kind, id: id, payload: DrawingExchangeFeedbackFixture.json(envelope),
        drawings: row.drawings, photos: row.photos, inputs: row.inputs, assets: row.assets)])
    }
    let baseline = try await library.recordRevision()
    await #expect(throws: (any Error).self) { try await reader.recover(original) }
    await #expect(throws: (any Error).self) { try await reader.inspect(archive: original.archive, candidate: original.candidate.id) }
    #expect(try await library.recordRevision() == baseline)
    await library.closeLibrary()
  }

  @Test("Cancellation before admission writes nothing. Journal replay converges on one masked recovery",
    arguments: [LibraryExchangeCatalogBoundary.beforeSQLPublication, .afterSQLCommit])
  @MainActor func interrupted(_ boundary: LibraryExchangeCatalogBoundary) async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let pins = try ArchiveControl.copy("clean", to: root)
    let library = DrawingLibrary(directoryURL: root)
    let model = PortraitAuthoringModel(library: library)
    await model.open()
    let reader = StudioFlowArchive(library: library)
    let selection = try await reader.inspect(archive: pins.snapshot.id, candidate: pins.snapshot.candidates[1].id)
    let before = try await library.recordRevision()
    let priorCount = try await library.drawings().entries.count
    let cancelled = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await reader.recover(selection)
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(try await library.recordRevision() == before)
    try await library.editFault(boundary)
    let first = await model.recoverDrawing(selection, with: reader)
    try await library.editFault(nil)
    #expect(first == nil)
    if first == nil {
      try #require(model.needsRecovery)
      await model.recoverAutosave()
    }
    try #require(!model.needsRecovery)
    let recovered = try await reader.recover(selection)
    let child = try await library.drawing(recovered)
    #expect(await library.pendingEditResources().count == 0)
    #expect(child.program.strokes.count == 3)
    #expect(try await library.drawings().entries.count == priorCount + 2)
    #expect(await model.shutdown())
    await library.closeLibrary()
  }

  private func graph(_ library: DrawingLibrary) async throws -> [DrawingLibraryRecord] {
    var rows = [DrawingLibraryRecord]()
    for kind in ["session", "source", "round", "candidate", "prune", "ranking", "choice", "training", "fit", "activation"] {
      rows += try await library.records(kind: "adaptiveplotter.flow-" + kind + "/2")
    }
    return rows
  }
}
