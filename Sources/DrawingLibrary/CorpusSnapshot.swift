import Darwin
import Foundation
import PortraitCore

public enum CorpusSnapshotDisposition: Codable, Equatable, Sendable {
  case included(CorpusSplit)
  case inspection(reason: String)
  case excluded(reason: String)
}

public struct CorpusSnapshotEntry: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public let group: ExchangeDigest
  public let retainedAt: Date
  public let disposition: CorpusSnapshotDisposition
  public let declaredDependencies: [UUID]
  public let digest: ExchangeDigest?
  public let byteCount: Int?
}

public struct CorpusSnapshotGroup: Codable, Equatable, Sendable {
  public let id: ExchangeDigest
  public let aliases: [ExchangeDigest]
  public let reservations: [CorpusSplit]
}

public struct CorpusSnapshotManifest: Codable, Equatable, Sendable {
  public let version: Int
  public let extractor: String
  public let registry: ExchangeDigest
  public let includedAsOf: Date
  public let groups: [CorpusSnapshotGroup]
  public let entries: [CorpusSnapshotEntry]
}

public struct CorpusExport: Sendable {
  public let directory: URL
  public let digest: ExchangeDigest
  public let manifest: CorpusSnapshotManifest
}

public struct CorpusManagedExport: Sendable {
  public let directory: URL
  public let digest: ExchangeDigest
  public let manifest: CorpusSnapshotManifest?
}

public struct CorpusVerifiedSnapshot: Sendable {
  public let digest: ExchangeDigest
  public let manifest: CorpusSnapshotManifest
  /// Empty when verification was requested without materializing records.
  public let records: [CorpusRecord]
  public let recordCount: Int
  fileprivate let portableGroups: [String: ExchangeDigest]
}

public enum CorpusSnapshot {
  static let manifestName = "manifest.json"
  static let version = 1
  static let extractor = "adaptiveplotter.stroke-corpus/1"

  /// Verifies a closed directory independently of any live Library. The
  /// expected digest must come from the freeze receipt, out of band.
  public static func verify(directory: URL, expected: ExchangeDigest,
    materializeRecords: Bool = true) throws -> CorpusVerifiedSnapshot {
    try Task.checkCancellation()
    let root = try CorpusReadDirectory(directory)
    let manifestBytes = try root.manifest(), manifest = try decodeManifest(manifestBytes, expected: expected)
    let descriptors = try inventory(manifest)
    let expectedNames = Set(descriptors.map(\.path)).union([manifestName])
    try root.verifyNames(expectedNames)
    var limits = ExchangeCarrierLimits()
    limits.maximumEntries = CorpusLimits.count
    limits.maximumEntryBytes = UInt64(CorpusLimits.recordBytes)
    limits.maximumExpandedBytes = UInt64(CorpusLimits.totalBytes)
    let verified = try VerifiedExchangeFiles(catalogRoot: directory, inventory: descriptors, limits: limits)
    let entriesByID = Dictionary(uniqueKeysWithValues: manifest.entries.map { ($0.id, $0) })
    func load(_ id: UUID, reproduce: Bool) throws -> CorpusRecord? {
      guard let entry = entriesByID[id], let count = entry.byteCount else { return nil }
      let bytes = try verified.record(at: CorpusStorage.recordName(id.corpusKey), maximumBytes: count)
      let record = try CorpusStorage.decode(bytes, reproduce: reproduce)
      guard record.id == id, record.corpusDependencies == entry.declaredDependencies else {
        throw CorpusError.invalid("A record differs from its manifest identity or dependencies.")
      }
      return record
    }
    var records: [CorpusRecord] = [], portableGroups: [String: ExchangeDigest] = [:]
    var unresolvedGroups = Set<ExchangeDigest>()
    for entry in manifest.entries where entry.digest != nil {
      try Task.checkCancellation()
      try autoreleasepool {
        guard let record = try load(entry.id, reproduce: true) else { throw CorpusError.invalid("Missing indexed corpus payload.") }
        let selected: Bool
        if case .included = entry.disposition { selected = true } else { selected = false }
        if record.independentlyUnresolved { unresolvedGroups.insert(entry.group) }
        try record.verifyRelationships(requireComplete: selected) { try load($0, reproduce: false) }
        for identity in record.corpusPortableIdentities {
          if let previous = portableGroups[identity], previous != entry.group {
            throw CorpusError.invalid("Known connected records declare different corpus groups.")
          }
          portableGroups[identity] = entry.group
        }
        guard portableGroups.count <= CorpusLimits.groupNodes * 4 else { throw CorpusError.limit("Portable grouping anchors.") }
        if materializeRecords { records.append(record) }
      }
    }
    guard !manifest.entries.contains(where: { entry in
      if case .included = entry.disposition { return unresolvedGroups.contains(entry.group) }
      return false
    }) else { throw CorpusError.invalid("Unresolved source or lineage was declared eligible.") }
    try verified.revalidateSelected()
    try root.assertCurrent(directory)
    try root.verifyNames(expectedNames)
    guard try root.manifest() == manifestBytes else { throw CorpusError.invalid("Snapshot changed during inspection.") }
    let result = CorpusVerifiedSnapshot(digest: expected, manifest: manifest, records: records,
      recordCount: descriptors.count, portableGroups: portableGroups)
    try verifyCombined([result])
    return result
  }

  static func readManifest(directory: URL, expected: ExchangeDigest) throws -> CorpusSnapshotManifest {
    let manifest = try decodeManifest(CorpusReadDirectory(directory).manifest(), expected: expected)
    _ = try inventory(manifest)
    return manifest
  }

  private static func decodeManifest(_ data: Data, expected: ExchangeDigest) throws -> CorpusSnapshotManifest {
    guard ExchangeDigest.hash(data) == expected else { throw CorpusError.invalid("Manifest differs from the supplied freeze pin.") }
    let object = try ExchangeJSON.validate(data, maximumBytes: CorpusStorage.maximumStateBytes)
    guard let version = object["version"] as? Int else { throw CorpusError.invalid("Missing snapshot schema version.") }
    guard version == Self.version else { throw CorpusError.unsupportedVersion(version) }
    let manifest = try JSONDecoder().decode(CorpusSnapshotManifest.self, from: data)
    guard try DrawingArtifactCoding.encoder().encode(manifest) == data else {
      throw CorpusError.invalid("Snapshot manifest schema or canonical encoding differs.")
    }
    return manifest
  }

  /// Separately created Library registries have independent split assignments.
  /// A combined extraction requires one common registry and compatible pins.
  public static func verifyCombined(_ snapshots: [CorpusVerifiedSnapshot]) throws {
    guard snapshots.count <= CorpusLimits.exportCount else { throw CorpusError.limit("Combined snapshots.") }
    guard Set(snapshots.map(\.manifest.registry)).count <= 1 else {
      throw CorpusError.invalid("Snapshots from independent Library registries cannot form one split.")
    }
    var closure = CorpusPortableClosure()
    var retainedPins: [UUID: (ExchangeDigest, Date)] = [:]
    for snapshot in snapshots {
      try Task.checkCancellation()
      for group in snapshot.manifest.groups {
        try closure.join(["group:\(group.id)"] + group.aliases.map { "group:\($0)" })
      }
      for entry in snapshot.manifest.entries {
        if let digest = entry.digest {
          if let prior = retainedPins[entry.id], prior.0 != digest || prior.1 != entry.retainedAt {
            throw CorpusError.invalid("An exact retained occurrence changed between snapshots.")
          }
          retainedPins[entry.id] = (digest, entry.retainedAt)
        }
        try closure.join(["group:\(entry.group)", "record:\(entry.id.corpusKey)"] +
          entry.declaredDependencies.map { "record:\($0.corpusKey)" })
      }
      for (identity, group) in snapshot.portableGroups { try closure.join([identity, "group:\(group)"]) }
    }
    var historicalSplits: [String: Set<CorpusSplit>] = [:]
    for snapshot in snapshots {
      for group in snapshot.manifest.groups {
        historicalSplits[closure.root("group:\(group.id)"), default: []].formUnion(group.reservations)
      }
    }
    for snapshot in snapshots {
      let lookup = Dictionary(uniqueKeysWithValues: snapshot.manifest.entries.map { ($0.id, $0) })
      let included = snapshot.manifest.entries.filter { if case .included = $0.disposition { return true }; return false }
      try verifyDependencies(included)
      for entry in included {
        guard case .included(let split) = entry.disposition else { continue }
        for dependency in entry.declaredDependencies {
          guard let link = lookup[dependency], link.group == entry.group,
            link.disposition == .included(split) else { throw CorpusError.invalid("Unresolved or cross-split dependency.") }
        }
        if historicalSplits[closure.root("group:\(entry.group)"), default: []].contains(where: { $0 != split }) {
          throw CorpusError.invalid("Connected source, Drawing or presentation crosses reserved splits.")
        }
      }
    }
  }

  private static func verifyDependencies(_ entries: [CorpusSnapshotEntry]) throws {
    var outstanding: [UUID: Int] = [:], children: [UUID: [UUID]] = [:], queue: [UUID] = []
    for entry in entries {
      if entry.declaredDependencies.isEmpty { queue.append(entry.id) }
      else {
        outstanding[entry.id] = entry.declaredDependencies.count
        for parent in entry.declaredDependencies { children[parent, default: []].append(entry.id) }
      }
    }
    while let id = queue.popLast() {
      for child in children[id, default: []] {
        if let count = outstanding[child], count > 1 { outstanding[child] = count - 1 }
        else { outstanding.removeValue(forKey: child); queue.append(child) }
      }
    }
    guard outstanding.isEmpty else { throw CorpusError.invalid("Selected dependencies contain missing records or a cycle.") }
  }

  private static func inventory(_ manifest: CorpusSnapshotManifest) throws -> [ExchangeCatalogFile] {
    let ids = manifest.entries.map(\.id)
    let groupIDs = manifest.groups.map(\.id)
    let aliasIDs = manifest.groups.flatMap(\.aliases)
    guard manifest.extractor == extractor, manifest.includedAsOf.timeIntervalSince1970.isFinite,
      ids.count <= CorpusLimits.count, Set(ids).count == ids.count, ids.map(\.corpusKey) == ids.map(\.corpusKey).sorted(),
      groupIDs.count <= CorpusLimits.count, groupIDs.map(\.description) == groupIDs.map(\.description).sorted(),
      Set(groupIDs + aliasIDs).count == groupIDs.count + aliasIDs.count, aliasIDs.count <= CorpusLimits.groupNodes,
      manifest.groups.allSatisfy({ group in
        group.aliases.map(\.description) == group.aliases.map(\.description).sorted() &&
          group.aliases.allSatisfy({ $0.description > group.id.description }) && group.reservations.count <= 2 &&
          group.reservations.map(\.rawValue) == Array(Set(group.reservations.map(\.rawValue))).sorted()
      }) else { throw CorpusError.invalid("Invalid snapshot membership or group log.") }
    let groups = Dictionary(uniqueKeysWithValues: manifest.groups.map { ($0.id, $0) })
    guard Set(manifest.entries.map(\.group)) == Set(groups.keys) else { throw CorpusError.invalid("Unreferenced or missing group.") }
    var total = 0
    return try manifest.entries.compactMap { entry in
      guard let group = groups[entry.group], entry.retainedAt.timeIntervalSince1970.isFinite,
        entry.retainedAt <= manifest.includedAsOf, entry.declaredDependencies.count <= CorpusLimits.links,
        !entry.declaredDependencies.contains(entry.id), entry.declaredDependencies.map(\.corpusKey) ==
          Array(Set(entry.declaredDependencies.map(\.corpusKey))).sorted() else {
        throw CorpusError.invalid("Invalid manifest record dependencies.")
      }
      switch entry.disposition {
      case .excluded(let reason):
        guard CorpusLimits.text(reason), entry.digest == nil, entry.byteCount == nil else {
          throw CorpusError.invalid("An excluded record cannot claim a private payload.")
        }
        return nil
      case .inspection(let reason):
        guard CorpusLimits.text(reason) else { throw CorpusError.invalid("Inspection-only record lacks a reason.") }
      case .included(let split):
        guard group.reservations == [split] else { throw CorpusError.invalid("Record does not follow its group's reserved split.") }
      }
      guard let digest = entry.digest, let count = entry.byteCount, (1...CorpusLimits.recordBytes).contains(count),
        count <= CorpusLimits.totalBytes - total else { throw CorpusError.invalid("Invalid selected payload length or checksum.") }
      total += count
      let name = CorpusStorage.recordName(entry.id.corpusKey)
      return .init(path: name, storagePath: name, digest: digest, byteLength: UInt64(count))
    }
  }
}

final class CorpusReadDirectory {
  private let fd: Int32

  init(_ url: URL) throws {
    fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw CorpusError.invalid("Snapshot directory is unavailable or linked.") }
  }

  deinit { Darwin.close(fd) }

  func assertCurrent(_ directory: URL) throws {
    var selected = stat(), retained = stat()
    guard lstat(directory.path, &selected) == 0, fstat(fd, &retained) == 0,
      selected.st_mode & S_IFMT == S_IFDIR, selected.st_dev == retained.st_dev, selected.st_ino == retained.st_ino else {
      throw CorpusError.invalid("Snapshot directory changed during inspection.")
    }
  }

  func manifest(name: String = CorpusSnapshot.manifestName, maximumBytes: Int = CorpusStorage.maximumStateBytes) throws -> Data {
    let reader = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard reader >= 0 else { throw CorpusError.invalid("Snapshot manifest is unavailable or linked.") }
    defer { Darwin.close(reader) }
    var info = stat()
    guard fstat(reader, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
      (1...Int64(maximumBytes)).contains(info.st_size) else {
      throw CorpusError.invalid("Manifest file type or size is invalid.")
    }
    let data = try FileHandle(fileDescriptor: reader, closeOnDealloc: false).read(upToCount: Int(info.st_size) + 1)
    guard let data, data.count == Int(info.st_size) else { throw CorpusError.invalid("Manifest file changed during inspection.") }
    return data
  }

  func verifyNames(_ expected: Set<String>) throws {
    let reader = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard reader >= 0 else { throw CorpusError.invalid("Cannot inspect the closed snapshot.") }
    guard let directory = fdopendir(reader) else { Darwin.close(reader); throw CorpusError.invalid("Cannot enumerate the snapshot.") }
    defer { closedir(directory) }
    var present = Set<String>()
    errno = 0
    while let entry = readdir(directory) {
      let name = withUnsafeBytes(of: entry.pointee.d_name) { bytes -> String? in
        String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8)
      }
      guard let name else { throw CorpusError.invalid("Non-UTF-8 snapshot path.") }
      if name == "." || name == ".." { continue }
      var info = stat()
      guard expected.contains(name), present.insert(name).inserted,
        fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
        info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
        throw CorpusError.invalid("Unexpected or linked snapshot entry.")
      }
    }
    guard errno == 0, expected == present else { throw CorpusError.invalid("Snapshot is missing an enumerated payload.") }
  }
}

struct CorpusPortableClosure {
  private var parents: [String: String] = [:]
  private var unique = Set<String>()

  mutating func root(_ node: String) -> String {
    var terminal = node
    while let parent = parents[terminal] { terminal = parent }
    var cursor = node
    while let parent = parents[cursor], parent != terminal {
      parents[cursor] = terminal
      cursor = parent
    }
    return terminal
  }

  mutating func join(_ nodes: [String]) throws {
    unique.formUnion(nodes)
    guard unique.count <= CorpusLimits.groupNodes * CorpusLimits.exportCount else { throw CorpusError.limit("Combined grouping graph.") }
    guard let initial = nodes.first else { return }
    let destination = root(initial)
    for node in nodes.dropFirst() {
      let other = root(node)
      if other != destination { parents[other] = destination }
    }
  }
}
