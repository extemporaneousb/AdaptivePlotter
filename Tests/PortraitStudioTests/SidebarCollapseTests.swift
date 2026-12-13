import Foundation
@testable import DrawingLibrary
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
import PortraitStudioUI
import Testing

@Suite("Sidebar generation and disclosure ownership")
struct SidebarCollapseTests {
  private func photo() -> PhotoRef {
    .init(issuer: UUID(), revision: UUID(), digest: .hash(Data("same pixels".utf8)))
  }

  private func generation(_ title: String, _ ref: PhotoRef, after parent: PopulationSummary? = nil) -> PopulationSummary {
    .init(id: UUID(), photo: ref, title: title, previous: parent?.id, createdAt: Date(), memberCount: 6)
  }

  @Test("Closing a branch retracts its descendants and revokes deferred reveals without closing siblings")
  func branchClosure() throws {
    let ref = photo()
    let first = generation("Initial", ref)
    let child = generation("Next", ref, after: first)
    let leaf = generation("Leaf", ref, after: child)
    let sibling = generation("Sibling", ref, after: first)
    let independent = generation("Other", ref)
    let summaries = [leaf, independent, sibling, first, child]
    let tree = FlowExplorationTree(photos: [], document: nil, groupByDate: false, hierarchical: true,
      includesRetainedDrawings: true, populations: summaries, retainedDrawingCounts: [ref: 2])
    let root = FlowExplorationTree.ID.population(first.id)
    let selected = FlowExplorationTree.ID.population(leaf.id)
    #expect(tree.path(to: selected) == [.photo(ref), root, .population(child.id), selected])
    #expect(tree.path(to: .population(sibling.id)) == [.photo(ref), root, .population(sibling.id)])
    #expect(tree.path(to: .retained(ref)) == [.photo(ref), .saved(ref), .retained(ref)])

    var expansion = FlowExplorationExpansion()
    expansion.expandAll(in: tree)
    let previous = expansion.collapseRevision
    let branch = try #require(tree.rows(expanded: expansion.expanded).first(where: { $0.id == root }))
    expansion.toggle(branch.node, intent: 3)
    #expect(expansion.expanded == [.photo(ref), .saved(ref)])
    let visible = Set(tree.rows(expanded: expansion.expanded).map(\.id))
    #expect(visible == [.photo(ref), root, .population(independent.id), .saved(ref), .retained(ref)])
    let delayed = expansion.reveal(selected, in: tree, afterCollapseRevision: previous)
    #expect(!delayed)

    let grouped = FlowExplorationTree(photos: [], document: nil, groupByDate: true, hierarchical: true,
      includesRetainedDrawings: true, populations: summaries, retainedDrawingCounts: [ref: 2])
    expansion.reconcile(in: grouped)
    let sameRequest = expansion.reveal(selected, in: grouped, automaticIntent: 3)
    #expect(!sameRequest)
    #expect(!expansion.expanded.contains(root))
    expansion.toggle(branch.node, intent: 3)
    #expect(!expansion.expanded.contains(.population(child.id)))
    #expect(!grouped.rows(expanded: expansion.expanded).contains { $0.id == selected })
    let nextRequest = expansion.reveal(selected, in: grouped, automaticIntent: 4)
    #expect(nextRequest)
    #expect(grouped.rows(expanded: expansion.expanded).contains { $0.id == selected })
  }

  @Test("Selecting a parent does not disclose it, and flat mode cannot leak hidden hierarchy state")
  func selectionAndRetention() throws {
    let ref = photo(), other = photo()
    let root = generation("First", ref)
    let child = generation("Next", ref, after: root)
    let foreign = generation("Other", other, after: root)
    let summaries = [foreign, child, root]
    let tree = FlowExplorationTree(photos: [], document: nil, groupByDate: false, hierarchical: true,
      includesRetainedDrawings: true, populations: summaries, retainedDrawingCounts: [ref: 2])
    #expect(tree.path(to: .population(foreign.id)) == [.photo(other), .population(foreign.id)])
    var expansion = FlowExplorationExpansion()
    expansion.reveal(.photo(ref), in: tree)
    #expect(expansion.expanded.isEmpty)
    expansion.reveal(.population(root.id), in: tree)
    #expect(expansion.expanded == [.photo(ref)])
    expansion.reveal(.retained(ref), in: tree)
    #expect(expansion.expanded == [.photo(ref), .saved(ref)])
    let photoRow = try #require(tree.roots.first { $0.id == .photo(ref) })
    expansion.toggle(photoRow, intent: 11)
    let delayed = expansion.reveal(.retained(ref), in: tree, automaticIntent: 11)
    #expect(!delayed)
    #expect(expansion.expanded.isEmpty)
    let unrelated = expansion.reveal(.population(foreign.id), in: tree, automaticIntent: 11)
    #expect(unrelated && expansion.expanded == [.photo(other)])
    expansion.expandAll(in: tree)
    let flat = FlowExplorationTree(photos: [], document: nil, groupByDate: false,
      includesRetainedDrawings: true, populations: summaries, retainedDrawingCounts: [ref: 2])
    expansion.reconcile(in: flat)
    #expect(expansion.expanded == [.photo(ref), .photo(other)])
    #expect(flat.path(to: .retained(ref)) == [.photo(ref), .retained(ref)])
    #expect(flat.path(to: .population(root.id)) == [.photo(ref), .population(root.id)])
    #expect(flat.path(to: .population(child.id)) == [.photo(ref), .population(child.id)])
  }

  @Test("New population counts include off-grid founders and never recount unchanged slots")
  func birthCounts() throws {
    let ref = photo()
    let seed = PopulationSummary(id: UUID(), photo: ref, title: "Flow", previous: nil, createdAt: Date(),
      memberCount: 6, createdCount: 11)
    let child = PopulationSummary(id: UUID(), photo: ref, title: "Birth", previous: seed.id, createdAt: Date(),
      memberCount: 6, createdCount: 1)
    for hierarchical in [false, true] {
      let tree = FlowExplorationTree(photos: [], document: nil, groupByDate: false, hierarchical: hierarchical,
        includesRetainedDrawings: true, populations: [seed, child])
      let node = try #require(tree.roots.first { $0.id == .photo(ref) })
      #expect(node.descendantDrawingCount == 12)
    }
  }

  @Test("Counts are actual drawings across generation ancestry, saved pages and legacy sets")
  func descendantCounts() throws {
    let ref = photo(), empty = photo()
    let first = generation("Initial", ref), next = generation("Next", ref, after: first)
    let unavailable = PopulationSummary(id: UUID(), photo: ref, title: "Older generation", previous: nil, createdAt: Date())
    let photos = [DrawingLibraryPhotoEntry(reference: empty, acquired: nil, imported: nil, sortDate: nil,
      unsupportedReasons: [], metadata: .init())]
    var document = FlowPortfolioSnapshot.empty(purpose: .validationFixture)
    let sourceID = UUID(), roundID = UUID(), candidateIDs = [UUID(), UUID()]
    let blob = FlowPortfolioBlob(sha256: String(repeating: "0", count: 64), byteCount: 0, mediaType: "image/png")
    document.sources = [.init(id: sourceID, createdAt: Date(), title: "Legacy", image: blob,
      subjectID: nil, sessionID: nil, photo: ref)]
    document.rounds = [.init(id: roundID, createdAt: Date(), sourceID: sourceID, parentCandidateID: nil,
      recipes: [.standard, .standard], analysisOptions: .init(), seed: 0, modelID: nil, status: .completed,
      candidateIDs: candidateIDs, displayedCandidateIDs: candidateIDs, recommendedCandidateID: nil, failures: [])]
    document.candidates = candidateIDs.enumerated().map { slot, id in
      .init(id: id, createdAt: Date(), sourceID: sourceID, roundID: roundID, slot: slot,
        parentCandidateID: nil, recipe: .standard, modelID: nil, raster: blob, preview: blob,
        programHash: String(repeating: "0", count: 64), strokeCount: 12)
    }
    for hierarchical in [false, true] {
      let tree = FlowExplorationTree(photos: photos, document: document, groupByDate: false,
        hierarchical: hierarchical, includesRetainedDrawings: true, populations: [first, next, unavailable],
        populationMemberCounts: [unavailable.id: 4], retainedDrawingCounts: [ref: 3, empty: 0])
      let photoNode = try #require(tree.roots.first { $0.id == .photo(ref) })
      #expect(photoNode.descendantDrawingCount == 21, "6 + 6 + 4 generation members, 2 legacy drawings, 3 distinct retained rows")
      #expect(tree.disclosures.contains(.photo(ref)))
      let emptyNode = try #require(tree.roots.first { $0.id == .photo(empty) })
      #expect(emptyNode.drawingCount == 0 && emptyNode.children.isEmpty)
      #expect(!tree.disclosures.contains(.photo(empty)))
      #expect(tree.path(to: .saved(empty)) == nil && tree.path(to: .retained(empty)) == nil)
      let rows = tree.rows(expanded: tree.disclosures)
      let initial = try #require(rows.first { $0.id == .population(first.id) })
      #expect(initial.node.descendantDrawingCount == (hierarchical ? 6 : 0))
      #expect(initial.node.ownDrawingCount == 6)
    }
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
