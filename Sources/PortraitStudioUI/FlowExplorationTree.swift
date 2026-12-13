import Foundation
import DrawingLibrary
import PortraitCore
import PortraitLibrary

package struct FlowExplorationTree {
  package enum ID: Hashable {
    case day(Date?), photo(PhotoRef), population(UUID), round(UUID), drawing(UUID), saved(PhotoRef), retained(PhotoRef)
  }
  package struct Photo {
    package let reference: PhotoRef
    package let title: String
    package let date: Date?
  }
  package enum Value {
    case day(Date?), photo(Photo), population(PopulationSummary), round(FlowPortfolioRound)
    case drawing(FlowPortfolioCandidate), saved(PhotoRef), retained(PhotoRef)
  }
  package struct Node: Identifiable {
    package let id: ID
    package let value: Value
    package private(set) var children: [Node]
    package let ownDrawingCount: Int
    package private(set) var descendantDrawingCount: Int
    // Compute each edge once. Long playback branches otherwise re-traverse
    // every descendant for every visible ancestor and disclosure.
    package init(id: ID, value: Value, children: [Node] = [], ownDrawingCount: Int = 0) {
      self.id = id
      self.value = value
      self.children = children
      self.ownDrawingCount = ownDrawingCount
      descendantDrawingCount = children.reduce(0) { $0 + $1.drawingCount }
    }
    fileprivate mutating func appendPhoto(_ node: Node) {
      children.append(node)
      descendantDrawingCount += node.drawingCount
    }
    package var drawingCount: Int { ownDrawingCount + descendantDrawingCount }
    package var isGroup: Bool { if case .day = value { true } else { false } }
  }
  package struct Row: Identifiable {
    package let node: Node
    package let depth: Int
    package var id: ID { node.id }
  }
  package let roots: [Node]
  package let disclosures: Set<ID>
  private let parents: [ID: ID]

  package init(photos: [DrawingLibraryPhotoEntry], document: FlowPortfolioSnapshot?, groupByDate: Bool, hierarchical: Bool = false, includesRetainedDrawings: Bool = false,
    populations: [PopulationSummary] = [], populationMemberCounts: [UUID: Int] = [:],
    retainedDrawingCounts: [PhotoRef: Int] = [:], calendar: Calendar = .current) {
    let sources = document?.sources ?? [], rounds = document?.rounds ?? [], candidates = document?.candidates ?? []
    let entries = Dictionary(photos.map { ($0.reference, $0) }, uniquingKeysWith: { _, newest in newest })
    let sourceGroups = Dictionary(grouping: sources.compactMap { source in source.photo.map { ($0, source) } }, by: { $0.0 })
    let populationsByPhoto = Dictionary(grouping: populations, by: \.photo)
    let allPhotos = Set(entries.keys).union(sourceGroups.keys).union(populationsByPhoto.keys)
    let candidateIndex = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })
    let sourcePhotos = Dictionary(uniqueKeysWithValues: sources.compactMap { source in source.photo.map { (source.id, $0) } })
    let sourceNumbers = Dictionary(uniqueKeysWithValues: sources.enumerated().map { ($0.element.id, $0.offset + 1) })
    let roundsByPhoto = Dictionary(grouping: rounds.compactMap { round in
      sourcePhotos[round.sourceID].map { ($0, round) }
    }, by: \.0)
    let drawingsByPhoto = hierarchical ? [:] : Dictionary(grouping: candidates.compactMap { drawing in
      sourcePhotos[drawing.sourceID].map { ($0, drawing) }
    }, by: \.0)
    var photoNodes: [Node] = []
    for reference in allPhotos {
      let entry = entries[reference], photoSources = sourceGroups[reference]?.map(\.1) ?? []
      var children = hierarchical
        ? Self.populationHierarchy(populationsByPhoto[reference] ?? [], counts: populationMemberCounts)
          + Self.hierarchy((roundsByPhoto[reference] ?? []).map(\.1), candidates: candidateIndex)
        : (populationsByPhoto[reference] ?? []).sorted { $0.createdAt > $1.createdAt }.map {
          Node(id: .population($0.id), value: .population($0),
            ownDrawingCount: max(0, populationMemberCounts[$0.id] ?? $0.drawingCount ?? 0))
        } + (drawingsByPhoto[reference] ?? []).map {
          Node(id: .drawing($0.1.id), value: .drawing($0.1), ownDrawingCount: 1)
        }
      if includesRetainedDrawings, retainedDrawingCounts[reference, default: 0] > 0 {
        // Older revisions and independent drawings have no Flow parent. Give
        // them an explicit branch so they never look like children of a closed set.
        let rows = Node(id: .retained(reference), value: .retained(reference),
          ownDrawingCount: retainedDrawingCounts[reference, default: 0])
        children.append(hierarchical
          ? Node(id: .saved(reference), value: .saved(reference), children: [rows])
          : rows)
      }
      let rawTitle = entry.map { $0.metadata.title } ?? photoSources.first?.title
      let fallback = photoSources.first.map { "Photo \(sourceNumbers[$0.id] ?? 1)" } ?? "Photo"
      let title = PortraitPhotoDisplayName.title(rawTitle, date: entry?.sortDate, fallback: fallback)
      photoNodes.append(Node(id: .photo(reference), value: .photo(.init(reference: reference, title: title,
        date: entry?.sortDate)), children: children))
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
        if groups.last?.id == .day(day) { groups[groups.count - 1].appendPhoto(photo) }
        else { groups.append(Node(id: .day(day), value: .day(day), children: [photo])) }
      }
      roots = groups
    } else { roots = photoNodes }
    self.roots = roots
    var disclosures = Set<ID>(), parents: [ID: ID] = [:]
    var pending = roots
    while let node = pending.popLast() {
      if !node.isGroup, node.descendantDrawingCount > 0 { disclosures.insert(node.id) }
      for child in node.children { parents[child.id] = node.id }
      pending.append(contentsOf: node.children)
    }
    self.disclosures = disclosures
    self.parents = parents
  }

  /// A generation can have several successors. A missing predecessor, including
  /// one belonging to another photo, must never hide the available generation.
  private static func populationHierarchy(_ generations: [PopulationSummary], counts: [UUID: Int]) -> [Node] {
    let ids = Set(generations.map(\.id))
    let sorted = generations.sorted {
      $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt > $1.createdAt
    }
    let next = Dictionary(grouping: sorted, by: \.previous)
    let roots = sorted.filter { $0.previous.map(ids.contains) != true }
    var visited = Set<UUID>()
    func node(_ generation: PopulationSummary) -> Node? {
      guard visited.insert(generation.id).inserted else { return nil }
      return .init(id: .population(generation.id), value: .population(generation),
        children: (next[generation.id] ?? []).compactMap(node),
        ownDrawingCount: max(0, counts[generation.id] ?? generation.drawingCount ?? 0))
    }
    return (roots + sorted).compactMap(node)
  }

  private static func hierarchy(_ rounds: [FlowPortfolioRound], candidates: [UUID: FlowPortfolioCandidate]) -> [Node] {
    let roundIDs = Set(rounds.map(\.id))
    var refinements: [UUID: [FlowPortfolioRound]] = [:], broad: [FlowPortfolioRound] = []
    for round in rounds {
      if let parentID = round.parentCandidateID, let parent = candidates[parentID], roundIDs.contains(parent.roundID) {
        refinements[parentID, default: []].append(round)
      } else { broad.append(round) }
    }
    var visited = Set<UUID>()
    func setNode(_ round: FlowPortfolioRound) -> Node? {
      guard visited.insert(round.id).inserted else { return nil }
      let drawings = round.candidateIDs.compactMap { id -> Node? in
        guard let candidate = candidates[id] else { return nil }
        return Node(id: .drawing(id), value: .drawing(candidate),
          children: (refinements[id] ?? []).compactMap(setNode), ownDrawingCount: 1)
      }
      return Node(id: .round(round.id), value: .round(round), children: drawings)
    }
    return (broad + rounds).compactMap(setNode)
  }
  private static func key(_ ref: PhotoRef) -> String { ref.issuer.uuidString + ref.revision.uuidString + ref.digest.description }

  package func rows(expanded: Set<ID>) -> [Row] {
    var result: [Row] = []
    func append(_ node: Node, depth: Int) {
      result.append(Row(node: node, depth: depth))
      if node.isGroup || expanded.contains(node.id) {
        for child in node.children { append(child, depth: node.isGroup ? depth : depth + 1) }
      }
    }
    for root in roots { append(root, depth: 0) }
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
/// A manual collapse revokes both a pending reveal and its deferred scroll.
package struct FlowExplorationExpansion {
  package private(set) var expanded = Set<FlowExplorationTree.ID>()
  package private(set) var collapseRevision: UInt64 = 0
  private var collapsedIntent: UInt64?
  /// Nil suppresses the entire tree after Collapse all. A closed branch must
  /// leave other photos free to reveal their own selected paths.
  private var collapsedBranches: Set<FlowExplorationTree.ID>? = []
  package init() {}
  package mutating func toggle(_ node: FlowExplorationTree.Node, intent: UInt64) {
    guard node.descendantDrawingCount > 0, !node.isGroup else { return }
    if expanded.insert(node.id).inserted { return }
    var stack = [node]
    while let branch = stack.popLast() {
      expanded.remove(branch.id)
      stack.append(contentsOf: branch.children)
    }
    if collapsedIntent != intent { collapsedBranches = [] }
    collapsedIntent = intent
    collapsedBranches?.insert(node.id)
    collapseRevision &+= 1
  }
  package mutating func reconcile(in tree: FlowExplorationTree) {
    expanded.formIntersection(tree.disclosures)
  }
  package mutating func expandAll(in tree: FlowExplorationTree) {
    collapsedIntent = nil; collapsedBranches = []
    expanded = tree.disclosures
  }
  package mutating func collapseAll(intent: UInt64? = nil) {
    expanded.removeAll(); collapsedIntent = intent; collapsedBranches = nil; collapseRevision &+= 1
  }
  @discardableResult package mutating func reveal(_ id: FlowExplorationTree.ID?, in tree: FlowExplorationTree,
    automaticIntent: UInt64? = nil, afterCollapseRevision: UInt64? = nil) -> Bool {
    if let afterCollapseRevision, afterCollapseRevision != collapseRevision { return false }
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
