import Foundation
import PortraitCore

extension DrawingLibrary {
  public func reserveCorpusSplit(for id: UUID, split: CorpusSplit) throws {
    guard let (store, prior) = try corpusState(), prior.records[id.corpusKey] != nil else {
      throw CorpusError.invalid("Cannot reserve a split for an unretained record.")
    }
    var state = prior
    guard let group = state.groups.group(for: state.groups.token("record", id.corpusKey)) else {
      throw CorpusError.invalid("Retained record has no grouping anchor.")
    }
    state.groups.reserve(split, group: group)
    try store.save(state)
  }

  /// A managed export can be copied to an offline inspection location by the
  /// operator. The Library can erase only the managed original it owns.
  public func freezeCorpus(includedAsOf: Date, excluding: [UUID: String] = [:]) throws -> CorpusExport {
    try Task.checkCancellation()
    guard let (store, prior) = try corpusState() else { throw CorpusError.disabled }
    guard includedAsOf.timeIntervalSince1970.isFinite, excluding.count <= CorpusLimits.count,
      excluding.allSatisfy({ prior.records[$0.key.corpusKey] != nil && CorpusLimits.text($0.value) }) else {
      throw CorpusError.invalid("Invalid extraction cutoff or exclusions.")
    }
    var state = prior
    var members: [CorpusExtractionMember] = []
    // Establish the full closure before applying as-of membership or caller
    // exclusions. Dynamic Photo grouping/exclusion metadata is sampled here.
    for (key, stored) in state.records.sorted(by: { $0.key < $1.key }) {
      try Task.checkCancellation()
      let member = try autoreleasepool {
        let record = try store.read(key, stored)
        return try CorpusExtractionMember(id: record.id, stored: stored, links: corpusLinks(record, groupIndex: state.groups))
      }
      try state.groups.join(member.links.anchors)
      members.append(member)
    }
    let selected = members.filter { $0.stored.retainedAt <= includedAsOf }
    let selectedIDs = Set(selected.map(\.id))
    guard excluding.keys.allSatisfy({ selectedIDs.contains($0) }) else {
      throw CorpusError.invalid("Exclusion is outside the specified extraction cutoff.")
    }
    let groupFor: (UUID) throws -> String = { id in
      guard let group = state.groups.group(for: state.groups.token("record", id.corpusKey)) else {
        throw CorpusError.invalid("Retained record has no grouping anchor.")
      }
      return group
    }
    let groupByID = try Dictionary(uniqueKeysWithValues: members.map { ($0.id, try groupFor($0.id)) })
    let excludedGroups = Set(members.filter(\.links.sourceExcluded).compactMap { groupByID[$0.id] })

    let resolved = CorpusExtractionMember.resolved(selected, omitting: Set(excluding.keys))
    let unresolvedGroups = Set(selected.filter { !resolved.contains($0.id) && excluding[$0.id] == nil }
      .compactMap { groupByID[$0.id] })
    var entries: [CorpusSnapshotEntry] = []
    for member in selected {
      let key = member.id
      guard let group = groupByID[key] else { throw CorpusError.invalid("Extraction lost a grouping root.") }
      let disposition: CorpusSnapshotDisposition
      if let reason = excluding[key] { disposition = .excluded(reason: reason) }
      else if excludedGroups.contains(group) { disposition = .excluded(reason: "Source curation excludes this group.") }
      else if state.groups.splits(in: group).count > 1 { disposition = .inspection(reason: "Prior training and held-out reservations collide after a lineage bridge.") }
      else if !resolved.contains(key) {
        disposition = .inspection(reason: member.links.unresolved.first ?? "A linked record is absent, excluded, past the cutoff or cyclic.")
      } else if unresolvedGroups.contains(group) {
        disposition = .inspection(reason: "A linked group member has unresolved lineage.")
      } else {
        let split = state.groups.splits(in: group).first ?? state.groups.defaultSplit(for: group)
        state.groups.reserve(split, group: group)
        disposition = .included(split)
      }
      let includesBytes: Bool
      if case .excluded = disposition { includesBytes = false }
      else { includesBytes = true }
      entries.append(.init(id: key, group: try ExchangeDigest(group), retainedAt: member.stored.retainedAt, disposition: disposition,
        declaredDependencies: member.stored.dependencies,
        digest: includesBytes ? member.stored.digest : nil, byteCount: includesBytes ? member.stored.count : nil))
    }
    var aliasBuckets: [String: [String]] = [:]
    for alias in state.groups.aliases.keys { aliasBuckets[state.groups.root(alias), default: []].append(alias) }
    let groups = try Set(entries.map(\.group.description)).sorted().map { id in
      try CorpusSnapshotGroup(id: ExchangeDigest(id), aliases: (aliasBuckets[id] ?? []).sorted().map(ExchangeDigest.init),
        reservations: state.groups.splits(in: id))
    }
    let manifest = CorpusSnapshotManifest(version: CorpusSnapshot.version, extractor: CorpusSnapshot.extractor,
      registry: .hash(state.groups.key), includedAsOf: includedAsOf, groups: groups, entries: entries)
    let manifestBytes = try DrawingArtifactCoding.encoder().encode(manifest), digest = ExchangeDigest.hash(manifestBytes)
    try Task.checkCancellation()
    try store.save(state)
    let location = try store.export(manifest: manifestBytes, digest: digest, entries: entries)
    return .init(directory: location, digest: digest, manifest: manifest)
  }

  public func eraseCorpusExport(_ digest: ExchangeDigest) throws {
    guard let (store, _) = try corpusState(metadataOnly: true) else { return }
    try store.removeExport(digest)
  }
}

private struct CorpusExtractionMember {
  let id: UUID
  let stored: CorpusStoredRecord
  let links: CorpusLinks

  static func resolved(_ members: [Self], omitting excluded: Set<UUID>) -> Set<UUID> {
    var pending: [UUID: Int] = [:], dependents: [UUID: [UUID]] = [:], queue: [UUID] = []
    for member in members where member.links.unresolved.isEmpty && !excluded.contains(member.id) {
      let id = member.id, requires = Set(member.links.requiredRecords)
      if requires.isEmpty { queue.append(id) }
      else {
        pending[id] = requires.count
        for parent in requires { dependents[parent, default: []].append(id) }
      }
    }
    var resolved = Set<UUID>()
    while let id = queue.popLast() {
      resolved.insert(id)
      for dependent in dependents[id, default: []] {
        guard let count = pending[dependent] else { continue }
        if count == 1 { pending.removeValue(forKey: dependent); queue.append(dependent) }
        else { pending[dependent] = count - 1 }
      }
    }
    return resolved
  }
}

extension CorpusRecord {
  var corpusDependencies: [UUID] {
    let dependencies: [UUID]
    switch self {
    case .attempt(let attempt): dependencies = attempt.parents + [attempt.targetBasisAttempt].compactMap { $0 }
    case .comparison(let basis): dependencies = basis.candidates.compactMap(\.attempt)
    case .assessment(let assessment):
      var linked = [assessment.supersedes].compactMap { $0 }
      switch assessment.target {
      case .comparison(let id), .attempt(let id): linked.append(id)
      case .drawing: break
      }
      if case .attempt = assessment.target, case .correction(let from, let to) = assessment.answer { linked += [from, to] }
      dependencies = linked
    }
    return Set(dependencies).sorted { $0.corpusKey < $1.corpusKey }
  }

  var corpusPortableIdentities: [String] {
    let own = ["record:\(id.corpusKey)"] + corpusDependencies.map { "record:\($0.corpusKey)" }
    switch self {
    case .attempt(let attempt):
      var identities = own + ["candidate:\(attempt.id.corpusKey)"]
      if let drawing = attempt.drawing { identities.append("drawing:\(drawing.digest)") }
      if let parent = attempt.drawingProof?.parent.reference { identities.append("drawing:\(parent.digest)") }
      if let input = attempt.drawingProof?.input.reference { identities.append("input:\(input.digest)") }
      if let program = attempt.program { identities.append("program:\(program.contentHash)") }
      if let observation = try? attempt.prepareObservation(), let basis = try? observation.verify() {
        identities += ["drawing:\(observation.drawing.digest)", "program:\(basis.programHash)"]
        if let parent = basis.parent.reference { identities.append("drawing:\(parent.digest)") }
        if let input = basis.input.reference { identities.append("input:\(input.digest)") }
      }
      switch attempt.custody {
      case let .library(photo, input, original):
        identities += ["photo:\(photo.digest)", "source:\(original)"]
        if let input { identities.append("input:\(input.digest)") }
      case .privateBytes(let blob): identities.append("source:\(blob.digest)")
      case .unavailable:
        if case .image(let digest, _, let input) = attempt.provenance?.input {
          identities.append("source:\(digest)")
          if let reference = input.reference { identities.append("input:\(reference.digest)") }
        }
      case .blank: break
      }
      return identities
    case .comparison(let comparison):
      var identities = own
      if let source = comparison.source { identities.append("photo:\(source.digest)") }
      for candidate in comparison.candidates {
        identities.append("candidate:\(candidate.id.corpusKey)")
        if let drawing = candidate.drawing { identities.append("drawing:\(drawing.digest)") }
        if let source = candidate.source { identities.append("photo:\(source.digest)") }
        if let program = candidate.program { identities.append("program:\(program.contentHash)") }
      }
      return identities
    case .assessment(let assessment):
      var identities = own
      if case .drawing(let drawing) = assessment.target { identities.append("drawing:\(drawing.digest)") }
      if let root = assessment.flowPruneProof?.root { identities.append("drawing:\(root.digest)") }
      if case .correction(let old, let next) = assessment.answer { identities += ["candidate:\(old.corpusKey)", "candidate:\(next.corpusKey)"] }
      return identities
    }
  }
}
