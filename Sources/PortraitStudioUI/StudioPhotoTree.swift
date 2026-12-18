import Foundation
import DrawingLibrary
import PortraitCore

/// A photo's single child loads its saved Library revisions in pages on disclosure.
package struct StudioPhotoTree {
  /// A stale route cannot replace the chronological page or poison its counts.
  /// Only add off-page references that the Library can resolve exactly.
  package static func firstPage(in library: DrawingLibrary, including selected: Set<PhotoRef>, limit: Int = 50) async throws
    -> (entries: [DrawingLibraryPhotoEntry], next: DrawingLibraryPhotoCursor?) {
    let page = try await library.photos(limit: limit)
    var entries = page.entries
    for ref in selected.subtracting(entries.map(\.reference)) {
      try Task.checkCancellation()
      do { entries += try await library.photoEntries([ref]) }
      catch DrawingLibraryError.unavailable { continue }
      catch DrawingExchangeError.digestMismatch { continue }
    }
    return (entries, page.next)
  }

  package enum ID: Hashable {
    case day(Date?), photo(PhotoRef), retained(PhotoRef)
  }
  package struct Photo {
    package let reference: PhotoRef
    package let title: String
    package let date: Date?
  }
  package enum Value {
    case day(Date?), photo(Photo), retained(PhotoRef)
  }
  package struct Node: Identifiable {
    package let value: Value
    package let drawingCount: Int
    package fileprivate(set) var children: [Node]
    package var id: ID {
      switch value {
      case .day(let day): .day(day)
      case .photo(let photo): .photo(photo.reference)
      case .retained(let reference): .retained(reference)
      }
    }
    fileprivate init(_ value: Value, drawingCount: Int = 0, children: [Node] = []) {
      self.value = value
      self.drawingCount = drawingCount
      self.children = children
    }
  }
  package let roots: [Node]
  package let disclosures: Set<ID>
  private let parents: [ID: ID]

  package init(photos: [DrawingLibraryPhotoEntry], groupByDate: Bool,
    retainedDrawingCounts: [PhotoRef: Int] = [:], calendar: Calendar = .current) {
    let entries = Dictionary(photos.map { ($0.reference, $0) }, uniquingKeysWith: { _, newest in newest })
    var photoNodes: [Node] = []
    for (reference, entry) in entries {
      let title = PortraitPhotoDisplayName.title(entry.metadata.title, date: entry.sortDate)
      let photo = Photo(reference: reference, title: title, date: entry.sortDate)
      let count = retainedDrawingCounts[reference, default: 0]
      photoNodes.append(Node(.photo(photo), drawingCount: count,
        children: count > 0 ? [Node(.retained(reference))] : []))
    }
    photoNodes.sort { a, b in
      guard case .photo(let lhs) = a.value, case .photo(let rhs) = b.value else { return false }
      switch (lhs.date, rhs.date) {
      case (.some, .none): return true
      case (.none, .some): return false
      case (.some(let left), .some(let right)) where left != right: return left > right
      default: break
      }
      return Self.key(lhs.reference) < Self.key(rhs.reference)
    }
    let roots: [Node]
    if groupByDate {
      var groups: [Node] = []
      for photo in photoNodes {
        guard case .photo(let value) = photo.value else { continue }
        let day = value.date.map { calendar.startOfDay(for: $0) }
        if groups.last?.id == .day(day) { groups[groups.count - 1].children.append(photo) }
        else { groups.append(Node(.day(day), children: [photo])) }
      }
      roots = groups
    } else { roots = photoNodes }
    self.roots = roots
    var disclosures = Set<ID>(), parents: [ID: ID] = [:]
    var pending = roots
    while let node = pending.popLast() {
      if !node.children.isEmpty { disclosures.insert(node.id) }
      for child in node.children { parents[child.id] = node.id }
      pending.append(contentsOf: node.children)
    }
    self.disclosures = disclosures
    self.parents = parents
  }

  private static func key(_ ref: PhotoRef) -> String { ref.issuer.uuidString + ref.revision.uuidString + ref.digest.description }

  package func rows(expanded: Set<ID>) -> [Node] {
    var result: [Node] = []
    func append(_ node: Node) {
      result.append(node)
      if expanded.contains(node.id) { node.children.forEach(append) }
    }
    roots.forEach(append)
    return result
  }
  package func path(to id: ID) -> [ID]? {
    guard parents[id] != nil || roots.contains(where: { $0.id == id }) else { return nil }
    var path = [id]
    while let parent = parents[path[path.count - 1]] { path.append(parent) }
    return path.reversed()
  }
}

/// Selection reveals ancestors only. Disclosure is an independent action.
/// A manual collapse blocks late reveals from the same navigation request.
package struct StudioPhotoExpansion {
  package private(set) var expanded = Set<StudioPhotoTree.ID>()
  private var collapsedIntent: UInt64?
  /// Nil suppresses the entire tree after Collapse all. A closed branch must
  /// leave other photos free to reveal their own selected paths.
  private var collapsedBranches: Set<StudioPhotoTree.ID>? = []
  package init() {}
  package mutating func toggle(_ node: StudioPhotoTree.Node, intent: UInt64) {
    guard !node.children.isEmpty else { return }
    if expanded.insert(node.id).inserted { return }
    var stack = [node]
    while let branch = stack.popLast() {
      expanded.remove(branch.id)
      stack.append(contentsOf: branch.children)
    }
    if collapsedIntent != intent { collapsedBranches = [] }
    collapsedIntent = intent
    collapsedBranches?.insert(node.id)
  }
  package mutating func reconcile(in tree: StudioPhotoTree) {
    expanded.formIntersection(tree.disclosures)
  }
  package mutating func expandAll(in tree: StudioPhotoTree) {
    collapsedIntent = nil; collapsedBranches = []
    expanded = tree.disclosures
  }
  package mutating func collapseAll(intent: UInt64? = nil) {
    expanded.removeAll(); collapsedIntent = intent; collapsedBranches = nil
  }
  @discardableResult package mutating func reveal(_ id: StudioPhotoTree.ID?, in tree: StudioPhotoTree,
    automaticIntent: UInt64? = nil) -> Bool {
    guard let id, let path = tree.path(to: id) else { return false }
    if let automaticIntent, collapsedIntent == automaticIntent,
      collapsedBranches?.isDisjoint(with: path) != true { return false }
    expanded.formUnion(path.dropLast().filter(tree.disclosures.contains))
    return true
  }
}

/// Remove only the exact date suffix used by automatic Photo N names. Genuine
/// custom titles and the retained metadata are left intact.
package enum PortraitPhotoDisplayName {
  package static func title(_ title: String?, date: Date?, fallback: String = "Photo") -> String {
    guard let title, !title.isEmpty else { return fallback }
    if title.range(of: #"^Frame [0-9]+(?:\.[0-9]+)?s$"#, options: .regularExpression) != nil { return fallback }
    guard let date, let separator = title.range(of: " · "), title.hasPrefix("Photo "),
      Int(title[..<separator.lowerBound].dropFirst(6)) != nil else { return title }
    let suffix = String(title[separator.upperBound...])
    let generated = [date.formatted(date: .abbreviated, time: .shortened), date.formatted(date: .abbreviated, time: .omitted)]
    return generated.contains(suffix) ? String(title[..<separator.lowerBound]) : title
  }
}
