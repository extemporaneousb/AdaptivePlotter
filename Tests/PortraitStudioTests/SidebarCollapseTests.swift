import Foundation
@testable import DrawingLibrary
import PortraitCore
import PortraitStudioUI
import Testing

@Suite("Photo and drawing disclosures")
struct SidebarCollapseTests {
  private func photo() -> PhotoRef {
    .init(issuer: UUID(), revision: UUID(), digest: .hash(Data("same pixels".utf8)))
  }

  private func entry(_ ref: PhotoRef, _ date: Date?) -> DrawingLibraryPhotoEntry {
    .init(reference: ref, acquired: nil, imported: nil, sortDate: date, unsupportedReasons: [], metadata: .init())
  }

  @Test("Collapse all leaves dates, including days without drawings and the undated group")
  func datesOnly() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: -8 * 3600))
    let first = photo(), next = photo(), previous = photo(), undated = photo()
    let midnight = Date(timeIntervalSince1970: 8 * 3600)
    let yesterday = calendar.startOfDay(for: midnight.addingTimeInterval(-1))
    let entries = [entry(undated, nil), entry(first, midnight), entry(previous, midnight.addingTimeInterval(-1)),
      entry(next, midnight.addingTimeInterval(60))]
    let tree = FlowExplorationTree(photos: entries, sources: [], groupByDate: true,
      retainedDrawingCounts: [previous: 3], calendar: calendar)
    var expansion = FlowExplorationExpansion()
    expansion.expandAll(in: tree)
    #expect(tree.rows(expanded: expansion.expanded).map(\.id) == [.day(midnight), .photo(next), .photo(first),
      .day(yesterday), .photo(previous), .retained(previous), .day(nil), .photo(undated)])
    expansion.collapseAll(intent: 1)
    #expect(tree.rows(expanded: expansion.expanded).map(\.id) == [.day(midnight), .day(yesterday), .day(nil)])
    expansion.toggle(tree.roots[0], intent: 1)
    expansion.toggle(tree.roots[2], intent: 1)
    #expect(tree.rows(expanded: expansion.expanded).map(\.id) == [.day(midnight), .photo(next), .photo(first),
      .day(yesterday), .day(nil), .photo(undated)])
    #expect(!tree.disclosures.contains(.photo(next)))
    expansion.toggle(tree.roots[0], intent: 1)
    #expect(tree.rows(expanded: expansion.expanded).map(\.id) == [.day(midnight), .day(yesterday), .day(nil), .photo(undated)])
  }

  @Test("Closing one date hides its drawings, cancels stale reveals and preserves its siblings")
  func branchClosure() throws {
    let ref = photo(), other = photo()
    let date = Calendar.current.startOfDay(for: Date())
    let tree = FlowExplorationTree(photos: [entry(ref, date), entry(other, nil)], sources: [],
      groupByDate: true, retainedDrawingCounts: [ref: 3, other: 2])
    #expect(tree.path(to: .retained(ref)) == [.day(date), .photo(ref), .retained(ref)])
    var expansion = FlowExplorationExpansion()
    expansion.expandAll(in: tree)
    expansion.toggle(tree.roots[0], intent: 3)
    #expect(expansion.expanded == [.day(nil), .photo(other)])
    let sameRequest = expansion.reveal(.retained(ref), in: tree, automaticIntent: 3)
    #expect(!sameRequest)
    let unrelated = expansion.reveal(.retained(other), in: tree, automaticIntent: 3)
    #expect(unrelated)
    expansion.toggle(tree.roots[0], intent: 3)
    #expect(!expansion.expanded.contains(.photo(ref)))
    #expect(!tree.rows(expanded: expansion.expanded).contains { $0.id == .retained(ref) })
    let nextRequest = expansion.reveal(.retained(ref), in: tree, automaticIntent: 4)
    #expect(nextRequest)
    #expect(tree.rows(expanded: expansion.expanded).contains { $0.id == .retained(ref) })
  }

  @Test("A selected photo reveals just its day, and flat mode keeps only photo disclosures")
  func selectionAndRegrouping() throws {
    let ref = photo(), other = photo()
    let entries = [entry(ref, nil), entry(other, nil)]
    let grouped = FlowExplorationTree(photos: entries, sources: [], groupByDate: true,
      retainedDrawingCounts: [ref: 2])
    var expansion = FlowExplorationExpansion()
    expansion.reveal(.photo(ref), in: grouped)
    #expect(expansion.expanded == [.day(nil)])
    let row = try #require(grouped.roots.first?.children.first { $0.id == .photo(ref) })
    #expect(row.drawingCount == 2 && row.children.count == 1)
    #expect(!grouped.disclosures.contains(.photo(other)))
    expansion.toggle(row, intent: 3)
    #expect(expansion.expanded == [.day(nil), .photo(ref)])
    let flat = FlowExplorationTree(photos: entries, sources: [], groupByDate: false,
      retainedDrawingCounts: [ref: 2])
    expansion.reconcile(in: flat)
    #expect(expansion.expanded == [.photo(ref)])
    #expect(flat.path(to: .retained(ref)) == [.photo(ref), .retained(ref)])
    expansion.collapseAll(intent: 4)
    #expect(flat.rows(expanded: expansion.expanded).map(\.id) == flat.roots.map(\.id))
    expansion.reconcile(in: grouped)
    let stale = expansion.reveal(.photo(ref), in: grouped, automaticIntent: 4)
    #expect(!stale && expansion.expanded.isEmpty)
  }

  @Test("SQL totals honor exact identity, de-duplication, tombstones and excluded counterparts past a page")
  func projectedCounts() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let fixture = try await DrawingEditFixture.imported(in: library, directory: root, uncertainSource: true)
    let photo = try #require(fixture.photo), input = try #require(fixture.input)
    let original = fixture.original.reference
    let duplicate = root.appendingPathComponent("duplicate-publication")
    try DrawingEditFixture.write(fixture.sourceFiles, to: duplicate)
    _ = try await library.importDrawings(from: duplicate)
    #expect(try await library.drawingCountsByPhoto([photo, photo])[photo] == 1)
    try await library.delete(original)
    #expect(try await library.drawingCountsByPhoto([photo])[photo] == 0)
    try await library.restore(original)
    // Synthetic summary rows deliberately have no publication assets: counting
    // must stay on the projection and cannot decode one program per result.
    try await library.seedNavigatorCountProjection(template: original, input: input, count: 501)
    #expect(try await library.drawingCountsByPhoto([photo])[photo] == 502)
    #expect(try await library.drawingCountsByPhoto([photo], excluding: [original])[photo] == 501)
    let wrong = PhotoRef(issuer: photo.issuer, revision: photo.revision, digest: .hash(Data("wrong".utf8)))
    await #expect(throws: DrawingExchangeError.self) { try await library.drawingCountsByPhoto([wrong]) }
    await library.closeLibrary()
  }

}


private extension DrawingLibrary {
  func seedNavigatorCountProjection(template: DrawingRef, input: ImageInputRef, count: Int) throws {
    let db = try libraryDatabase()
    try db.transaction {
      for _ in 0..<count {
        let issuer = UUID().uuidString.lowercased(), revision = UUID().uuidString.lowercased()
        try db.execute("INSERT INTO dx_record(kind,namespace,identity,digest) VALUES('drawing',?,?,?)",
          [issuer, revision, template.digest.description])
        try db.execute("INSERT INTO dx_drawing_summary SELECT ?,?,digest,program_digest,created_at,stroke_count,point_count,min_x,min_y,max_x,max_y FROM dx_drawing_summary WHERE namespace=? AND identity=?",
          [issuer, revision, template.issuer.uuidString.lowercased(), template.revision.uuidString.lowercased()])
        try db.execute("INSERT INTO dx_link VALUES('drawing',?,?,'input',?,?,'input')",
          [issuer, revision, input.issuer.uuidString.lowercased(), input.revision.uuidString.lowercased()])
      }
      try db.bumpRevision()
    }
  }
}
