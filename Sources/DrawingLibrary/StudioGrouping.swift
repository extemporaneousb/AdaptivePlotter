import Darwin
import Foundation
import PortraitCore

/// The input to a cold grouping pass. Only keyed anchors leave the Library.
package struct StudioGroupingLinks: Sendable {
  package var sessions: [PhotoRef: Set<String>] = [:]
  package var pools: [PhotoRef: Set<ExchangeDigest>] = [:]
  package var pairs: [StudioPresentation] = []
  package var observed: Set<PhotoRef> = []
  package init() {}
}

package struct StudioGroupingEdge: Codable, Equatable, Sendable {
  package let anchors: [ExchangeDigest]
  package let group: ExchangeDigest
  package let excluded: Bool
}

package struct StudioGrouping: Sendable {
  package let registry: ExchangeDigest
  package let selected: [PhotoRef: ExchangeDigest]
  package let groups: [CorpusSnapshotGroup]
  package let edges: [StudioGroupingEdge]

  package init(registry: ExchangeDigest, selected: [PhotoRef: ExchangeDigest],
    groups: [CorpusSnapshotGroup], edges: [StudioGroupingEdge]) {
    self.registry = registry
    self.selected = selected
    self.groups = groups
    self.edges = edges
  }

  /// Share the portable closure used by private snapshots. Prior split
  /// reservations remain binding even across a later alias merge.
  @discardableResult
  package static func verifyCombined(_ items: [Self]) throws -> [ExchangeDigest: String] {
    guard !items.isEmpty, Set(items.map(\.registry)).count == 1 else {
      throw CorpusError.invalid("Independent Library registries cannot be combined.")
    }
    var graph = CorpusPortableClosure()
    for item in items {
      var names = Set<ExchangeDigest>()
      for group in item.groups {
        guard names.insert(group.id).inserted,
          group.aliases.allSatisfy({ $0.description > group.id.description && names.insert($0).inserted }),
          group.reservations == Array(Set(group.reservations)).sorted(by: { $0.rawValue < $1.rawValue })
        else { throw CorpusError.invalid("Invalid split or alias record.") }
        try graph.join(["group:\(group.id)"] + group.aliases.map { "group:\($0)" })
      }
      let declared = Set(item.groups.map(\.id))
      guard declared == Set(item.edges.map(\.group)), Set(item.selected.values).isSubset(of: declared) else {
        throw CorpusError.invalid("Missing grouping evidence.")
      }
      for edge in item.edges {
        guard !edge.anchors.isEmpty else { throw CorpusError.invalid("Empty grouping anchor.") }
        try graph.join(["group:\(edge.group)"] + edge.anchors.map { "anchor:\($0)" })
      }
    }
    var splits = [String: Set<CorpusSplit>](), excluded = Set<String>()
    for item in items {
      var components = Set<String>()
      for group in item.groups {
        let root = graph.root("group:\(group.id)")
        if items.count == 1, !components.insert(root).inserted { throw CorpusError.invalid("Broken split closure.") }
        splits[root, default: []].formUnion(group.reservations)
      }
      for edge in item.edges where edge.excluded { excluded.insert(graph.root("group:\(edge.group)")) }
    }
    var roots = [ExchangeDigest: String]()
    for item in items {
      for id in item.selected.values {
        let root = graph.root("group:\(id)")
        roots[id] = root
        guard splits[root]?.count == 1, !excluded.contains(root) else {
          throw CorpusError.invalid("Connected group is excluded or crosses prior reservations.")
        }
      }
    }
    return roots
  }

  package static func taskBytes(at url: URL) throws -> Data {
    let directory = try CorpusReadDirectory(url)
    try directory.verifyNames(["task.json"])
    let data = try directory.manifest(name: "task.json", maximumBytes: 128 << 20)
    try directory.assertCurrent(url)
    try directory.verifyNames(["task.json"])
    return data
  }
}

extension DrawingLibrary {
  /// An atomic replacement of the registry invalidates a cached policy.
  /// This fast path reads no record payloads or unrelated Photos.
  package func rankingRegistryStamp() throws -> ExchangeDigest {
    let path = directoryURL.appendingPathComponent(CorpusStorage.path).appendingPathComponent(CorpusStorage.stateName)
    var info = stat()
    guard lstat(path.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
      throw CorpusError.invalid("The grouping registry is unavailable.")
    }
    return .hash(Data("\(info.st_dev)|\(info.st_ino)|\(info.st_size)|\(info.st_ctimespec.tv_sec)|\(info.st_ctimespec.tv_nsec)".utf8))
  }

  package func rankingGroups(_ links: StudioGroupingLinks, selected: [PhotoRef], trial: UUID?,
    reserving: Bool, expected: DrawingLibraryRevision) throws -> StudioGrouping {
    try open()
    guard try recordRevision() == expected, let db = try commonReadDatabase(),
      let (storage, prior) = try corpusState(create: true, metadataOnly: true),
      !selected.isEmpty, Set(selected).count == selected.count else { throw DrawingLibraryError.staleSelection }
    var state = prior
    let token = prior.groups.token
    func photoKey(_ ref: PhotoRef) -> String {
      token("photo", ref.issuer.corpusKey + "/" + ref.revision.corpusKey + "/" + ref.digest.description)
    }
    var linksToJoin: [([String], Bool)] = []
    var declared = [PhotoRef: String]()
    var cursor: DrawingLibraryPhotoCursor?
    repeat {
      let page = try photos(limit: 64, after: cursor)
      for entry in page.entries {
        try Task.checkCancellation()
        let ref = entry.reference
        let meta = entry.metadata
        let original = try photo(ref).record.original.object
        var anchors = [photoKey(ref), token("source", original.description)]
        if let subject = meta.subjectID { anchors.append(token("subject", subject)) }
        if let session = meta.sessionID { anchors.append(token("session", session)) }
        if let trial, let subject = meta.subjectID, let session = meta.sessionID,
          !subject.isEmpty, !session.isEmpty {
          declared[ref] = token("study", "\(trial)|\(photoKey(ref))|\(token("subject", subject))|\(token("session", session))")
        }
        anchors += (links.sessions[ref] ?? []).map { token("session", $0) }
        anchors += (links.pools[ref] ?? []).map { token("pool", $0.description) }
        linksToJoin.append((anchors, meta.excluded))
      }
      cursor = page.next
      guard linksToJoin.count <= CorpusLimits.groupNodes else { throw CorpusError.limit("Studio photo graph.") }
    } while cursor != nil

    // Include all ancestry and derivative links, including tombstones and
    // unlabelled records. No private attempt or original prompt is opened.
    let paths = try db.rows("""
      SELECT a.kind,a.namespace,a.identity,a.digest,b.kind,b.namespace,b.identity,b.digest
      FROM dx_link l JOIN dx_record a ON (a.kind,a.namespace,a.identity)=(l.source_kind,l.source_namespace,l.source_identity)
      JOIN dx_record b ON (b.kind,b.namespace,b.identity)=(l.target_kind,l.target_namespace,l.target_identity)
      WHERE l.relation IN ('photo','parent','input') ORDER BY 1,2,3,5,6,7 LIMIT 32769
      """)
    guard paths.count <= CorpusLimits.groupNodes else { throw CorpusError.limit("Studio ancestry graph.") }
    for path in paths {
      guard path.allSatisfy({ $0 != nil }) else { throw DrawingLibraryError.invalidIdentity }
      linksToJoin.append(([token(path[0]!, path[1]! + "/" + path[2]! + "/" + path[3]!),
        token(path[4]!, path[5]! + "/" + path[6]! + "/" + path[7]!)], false))
    }
    for pair in links.pairs {
      var nodes = [photoKey(pair.context.photo), token("source", pair.context.original.description)]
      for (candidate, proof) in zip(pair.candidates, pair.commitments) {
        nodes += [token("candidate", candidate.id.corpusKey), token("program", proof.program.description),
          token("record", candidate.attempt.corpusKey)]
      }
      linksToJoin.append((nodes, false))
    }
    var edges: [([String], Bool)] = []
    for (nodes, excluded) in linksToJoin {
      try Task.checkCancellation()
      let unique = Set(nodes).sorted()
      try state.groups.join(unique)
      edges.append((unique, excluded))
    }
    // Remember newly discovered bridges even when the requested reservation
    // must be refused. Dropping the bridge later cannot separate the groups.
    if prior.groups.groups != state.groups.groups || prior.groups.aliases != state.groups.aliases {
      try storage.save(state)
    }
    let joined = state.groups
    let observed = Set(links.observed.compactMap { state.groups.group(for: photoKey($0)) })
      .union(prior.records.keys.compactMap { state.groups.group(for: token("record", $0)) })
      .union(prior.erased.keys.compactMap { state.groups.group(for: $0) })
    var selection = [PhotoRef: ExchangeDigest]()
    for ref in selected {
      let node = photoKey(ref)
      guard let group = state.groups.group(for: node), !selection.values.contains(where: { $0.description == group })
      else { throw CorpusError.invalid("Study Photos must belong to disconnected groups.") }
      let reservations = state.groups.splits(in: group)
      if trial != nil {
        guard let marker = declared[ref] else { throw CorpusError.invalid("Declare the study subject and session first.") }
        if reserving {
          guard !observed.contains(group), reservations.isEmpty else {
            throw CorpusError.invalid("The study group was already observed or reserved.")
          }
          try state.groups.join([node, marker])
          state.groups.reserve(.heldOut, group: group)
        } else {
          guard reservations == [.heldOut], state.groups.group(for: marker) == group,
            declared.values.filter({ state.groups.group(for: $0) == group }).count == 1 else {
            throw CorpusError.invalid("Study group or declaration changed since reservation.")
          }
        }
      } else {
        guard reservations.isEmpty || reservations == [.training] else {
          throw CorpusError.invalid("The selected group is reserved for held-out work or inspection.")
        }
        state.groups.reserve(.training, group: group)
      }
      selection[ref] = try ExchangeDigest(group)
    }
    let rows = try edges.map { edge in
      guard let group = state.groups.group(for: edge.0[0]) else { throw DrawingLibraryError.invalidIdentity }
      return try StudioGroupingEdge(anchors: edge.0.map(ExchangeDigest.init), group: ExchangeDigest(group), excluded: edge.1)
    }
    var aliases = [String: [String]]()
    for id in state.groups.aliases.keys { aliases[state.groups.root(id), default: []].append(id) }
    let groups = try Set(rows.map(\.group)).sorted { $0.description < $1.description }.map { id in
      try CorpusSnapshotGroup(id: id, aliases: (aliases[id.description] ?? []).sorted().map(ExchangeDigest.init),
        reservations: state.groups.splits(in: id.description))
    }
    let result = StudioGrouping(registry: .hash(state.groups.key), selected: selection, groups: groups, edges: rows)
    try StudioGrouping.verifyCombined([result])
    try Task.checkCancellation()
    if joined.groups != state.groups.groups || joined.reservations != state.groups.reservations {
      try storage.save(state)
    }
    return result
  }
}
