import DrawingLibrary
import Foundation
import PortraitCore
import Testing

private enum RecordWriteFault: Error { case interrupted }
private let kind = "example.photo-history/1"

private extension DrawingLibrary {
  func legacyRecordCatalog() throws {
    let db = try libraryDatabase()
    try db.transaction {
      try db.setState("record_catalog_origin", nil)
      try db.setState("record_catalog_uuid", nil)
    }
    refreshOwnership()
  }

  func interruptRecordPublication() throws {
    try commonCatalog().injectFault = { boundary in
      if boundary == .beforeSQLPublication { throw RecordWriteFault.interrupted }
    }
  }

  func checkRecordPlan(photo: PhotoRef?, after id: UUID) throws {
    let db = try #require(try commonReadDatabase())
    var bindings = ["65536"]
    if let photo {
      bindings += ["photo", photo.issuer.uuidString.lowercased(), photo.revision.uuidString.lowercased(),
        photo.digest.description]
    }
    bindings += [kind, id.uuidString.lowercased(), "6"]
    let sql = DrawingLibrary.recordPageSQL(scoped: photo != nil)
    let plan = try db.rows("EXPLAIN QUERY PLAN " + sql, bindings).compactMap { $0[3] }.joined(separator: "\n")
    #expect(!plan.contains("SCAN ") && !plan.contains("TEMP B-TREE"))
    if photo != nil { #expect(plan.contains("domain_reference_target")) }
    var steps = 0, scans = 0
    let rows = try db.rows(sql, bindings, work: { steps = $0; scans = $1 })
    #expect(rows.count == 6 && steps > 0 && steps < 500 && scans == 0)
  }
}

@Suite("Bounded Library record navigation and publication", .serialized)
struct DrawingLibraryRecordPageTests {
  private func row(_ ordinal: Int, photo: PhotoRef? = nil, payload: Data = Data("{}".utf8)) -> DrawingLibraryRecord {
    let id = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012llx", UInt64(ordinal)))!
    return .init(kind: kind, id: id, payload: payload, photos: photo.map { [$0] } ?? [])
  }

  @Test("Exact photo and global pages seek the target index, skip oversized rows only on request and reject stale cursors")
  func indexedPages() async throws {
    let root = DrawingLibraryPhotoFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let a = try DrawingLibraryPhotoFixture(), b = try DrawingLibraryPhotoFixture()
    try await a.publish(to: library)
    try await b.publish(to: library)
    let photo = a.photo.reference, other = b.photo.reference
    let large = try JSONEncoder().encode(["padding": String(repeating: "p", count: 72_000)])
    var rows = (0..<240).map { row($0, photo: $0.isMultiple(of: 4) ? photo : other) }
    rows[0] = row(0, photo: photo, payload: large)
    try await library.commitRecords(rows)
    try await library.checkRecordPlan(photo: photo, after: rows[196].id)
    try await library.checkRecordPlan(photo: nil, after: rows[228].id)
    await #expect(throws: DrawingLibraryError.self) { try await library.records(kind: kind, for: photo) }
    let page = try await library.records(kind: kind, for: photo, limit: 1, allowOversized: true)
    #expect(page.entries.isEmpty && page.oversizedIDs == [rows[0].id])
    let cursor = try #require(page.next)
    let encoded = try JSONEncoder().encode(cursor)
    let resumed = try JSONDecoder().decode(DrawingLibraryRecordCursor.self, from: encoded)
    let next = try await library.records(kind: kind, for: photo, limit: 2, after: resumed)
    #expect(next.entries == [rows[4], rows[8]])
    let scan = try await library.records(kind: kind, limit: 3, maximumPayloadBytes: 16 << 20)
    #expect(scan.entries == Array(rows.prefix(3)))
    await #expect(throws: DrawingLibraryError.self) { try await library.records(kind: kind, for: other, after: cursor) }
    await #expect(throws: DrawingLibraryError.self) { try await library.records(kind: kind, limit: 1, after: cursor) }
    await #expect(throws: DrawingLibraryError.self) { try await library.records(kind: kind, limit: 501) }
    await #expect(throws: DrawingLibraryError.self) { try await library.records(kind: kind, limit: 1, maximumPayloadBytes: 17 << 20) }
    let forged = PhotoRef(issuer: photo.issuer, revision: photo.revision, digest: .hash(Data()))
    await #expect(throws: DrawingExchangeError.self) { try await library.records(kind: kind, for: forged) }
    try await library.commitRecords([row(240, photo: photo)])
    do {
      _ = try await library.records(kind: kind, for: photo, after: resumed)
      Issue.record("Advanced generation must invalidate a snapshot cursor")
    } catch DrawingLibraryError.staleSelection {}
    let backfill = try await library.records(kind: kind, for: photo, limit: 2, resumingAfterID: resumed.id)
    #expect(backfill.entries == next.entries)
    let global = try await library.records(kind: kind, limit: 1, resumingAfterID: scan.next?.id)
    #expect(global.entries == [rows[3]])
    await library.closeLibrary()
  }

  @Test("Initial coverage survives cloning, upgraded and anonymous read-only catalogs never become fresh")
  func revisionBasis() async throws {
    let root = DrawingLibraryPhotoFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("original"), copy = root.appendingPathComponent("copy")
    let owner = DrawingLibrary(directoryURL: original)
    try await owner.open()
    let before = try await owner.recordRevision()
    #expect(before.isFresh && before.revision == 0)
    try await owner.commitRecords([row(0)], ifUnchanged: before)
    let after = try await owner.recordRevision()
    #expect(after.identity == before.identity && after.revision == 1 && after.isFresh)
    await owner.closeLibrary()
    try FileManager.default.copyItem(at: original, to: copy)
    let clone = DrawingLibrary(directoryURL: copy)
    #expect(try await clone.recordRevision() == after)
    try await clone.legacyRecordCatalog()
    await clone.closeLibrary()
    let anonymousCopy = root.appendingPathComponent("before-preparation")
    try FileManager.default.copyItem(at: copy, to: anonymousCopy)
    let reader = DrawingLibrary(directoryURL: anonymousCopy)
    #expect(try await reader.records(kind: kind, limit: 10).entries == [row(0)])
    await #expect(throws: DrawingLibraryError.self) { try await reader.recordRevision() }
    let upgraded = DrawingLibrary(directoryURL: copy)
    try await upgraded.open()
    let basis = try await upgraded.recordRevision()
    #expect(!basis.isFresh && basis.identity != after.identity && basis.revision == after.revision)
    await #expect(throws: DrawingLibraryError.self) { try await upgraded.commitRecords([row(1)], ifUnchanged: after) }
    await upgraded.closeLibrary()
    let preparedCopy = root.appendingPathComponent("after-preparation")
    try FileManager.default.copyItem(at: copy, to: preparedCopy)
    let preparedReader = DrawingLibrary(directoryURL: preparedCopy)
    #expect(try await preparedReader.recordRevision() == basis)
    #expect(try await preparedReader.records(kind: kind, limit: 10).entries == [row(0)])
    await #expect(throws: DrawingLibraryError.self) { try await reader.recordRevision() }
    await preparedReader.closeLibrary()
    await reader.closeLibrary()
  }

  @Test("Guarded receipts recover with their Photo, reject changes and allow idempotent stale-intent retries")
  func conditionalCommit() async throws {
    let root = DrawingLibraryPhotoFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let fixture = try DrawingLibraryPhotoFixture()
    let receipt = row(1, photo: fixture.photo.reference), intent = DrawingLibraryCommitIntent()
    try await library.open()
    let first = try await library.recordRevision()
    try await library.interruptRecordPublication()
    await #expect(throws: RecordWriteFault.self) {
      try await library.commitRecords([receipt], intent: intent, closure: .init(photo: fixture.photo),
        immutableKinds: [kind], ifUnchanged: first)
    }
    #expect(try await library.record(receipt.key) == nil)
    await library.closeLibrary()
    let writer = DrawingLibrary(directoryURL: root)
    try await writer.open()
    #expect(try await writer.photo(fixture.photo.reference).reference == fixture.photo.reference)
    #expect(try await writer.record(receipt.key) == receipt)
    let current = try await writer.recordRevision()
    try await writer.commitRecords([receipt], intent: intent, closure: .init(photo: fixture.photo),
      immutableKinds: [kind], ifUnchanged: first)
    await #expect(throws: DrawingLibraryError.self) { try await writer.commitRecords([row(2)], ifUnchanged: first) }
    await #expect(throws: DrawingLibraryError.self) {
      try await writer.commitRecords([row(1)], immutableKinds: [kind], ifUnchanged: current)
    }
    await #expect(throws: DrawingLibraryError.self) {
      let changed = row(1, photo: fixture.photo.reference, payload: Data("{ }".utf8))
      try await writer.commitRecords([changed, row(2)], immutableKinds: [kind], ifUnchanged: current)
    }
    #expect(try await writer.recordRevision() == current)
    #expect(try await writer.record(row(2).key) == nil)
    try await writer.commitRecords([receipt, row(2)], immutableKinds: [kind], ifUnchanged: current)
    #expect(try await writer.record(receipt.key) == receipt)
    await writer.closeLibrary()
  }

  @Test("A retention intent resolves only its exact live Drawing after reopen")
  func retainedIntent() async throws {
    let root = DrawingLibraryPhotoFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let fixture = try DrawingLibraryPhotoFixture(), intent = DrawingLibraryRetentionIntent()
    let retained = try await library.retain(fixture.drawing(), reason: "member", closure: .init(input: fixture.input),
      intent: intent)
    await library.closeLibrary()
    let reopened = DrawingLibrary(directoryURL: root)
    #expect(try await reopened.retainedDrawing(for: intent) == retained.reference)
    #expect(try await reopened.retainedDrawing(for: .init()) == nil)
    try await reopened.delete(retained.reference)
    await #expect(throws: DrawingLibraryError.self) { try await reopened.retainedDrawing(for: intent) }
    await reopened.closeLibrary()
  }
}
