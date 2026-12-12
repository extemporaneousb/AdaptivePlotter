import Foundation
import PortraitCore
import PortraitLibrary
import PortraitStudioUI
import Testing

@Suite("Sidebar generation and disclosure ownership")
struct SidebarCollapseTests {
  private func photo() -> PhotoRef {
    .init(issuer: UUID(), revision: UUID(), digest: .hash(Data("same pixels".utf8)))
  }

  private func generation(_ title: String, _ ref: PhotoRef, after parent: PopulationSummary? = nil) -> PopulationSummary {
    .init(id: UUID(), photo: ref, title: title, previous: parent?.id, createdAt: Date())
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
      includesRetainedDrawings: true, populations: summaries)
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
      includesRetainedDrawings: true, populations: summaries)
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
      includesRetainedDrawings: true, populations: summaries)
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
      includesRetainedDrawings: true, populations: summaries)
    expansion.reconcile(in: flat)
    #expect(expansion.expanded == [.photo(ref), .photo(other)])
    #expect(flat.path(to: .retained(ref)) == [.photo(ref), .retained(ref)])
    #expect(flat.path(to: .population(root.id)) == nil)
  }
}
