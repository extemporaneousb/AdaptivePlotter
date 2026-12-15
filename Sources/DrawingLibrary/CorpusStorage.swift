import Darwin
import Foundation
import PortraitCore

struct CorpusStoredRecord: Codable, Equatable {
  let digest: ExchangeDigest
  let count: Int
  let retainedAt: Date
  let drawing: DrawingRef?
  let dependencies: [UUID]
  let kind: CorpusSummaryKind
  let candidateIDs: [UUID]
}

struct CorpusState: Codable {
  var version = 1
  var consent: UUID?
  var records: [String: CorpusStoredRecord] = [:]
  var erased: [String: Bool] = [:]
  var groups = CorpusGroupIndex()
  var invalidateExports = false

  func verify() throws {
    guard version == 1 else { throw CorpusError.unsupportedVersion(version) }
    guard records.count <= CorpusLimits.count, erased.count <= CorpusLimits.groupNodes,
      erased.allSatisfy({ (try? ExchangeDigest($0.key)) != nil && $0.value }),
      records.allSatisfy({ key, value in
        UUID(uuidString: key)?.uuidString.lowercased() == key && (1...CorpusLimits.recordBytes).contains(value.count) &&
          value.retainedAt.timeIntervalSince1970.isFinite && erased[groups.token("record", key)] == nil &&
          value.dependencies.count <= CorpusLimits.links && Set(value.dependencies).count == value.dependencies.count &&
          !value.dependencies.contains(where: { $0.corpusKey == key }) &&
          value.candidateIDs.count <= CorpusLimits.links && Set(value.candidateIDs).count == value.candidateIDs.count
      }), records.values.reduce(0, { $0 + $1.count }) <= CorpusLimits.totalBytes else {
      throw CorpusError.invalid("Invalid private state inventory.")
    }
    try groups.verify()
  }
}

/// Private state uses the selected Library writer lease and its durable file
/// operations. Neither evidence nor its staged bytes enter DX, SQLite or CAS.
struct CorpusStorage {
  static let path = "private-corpus"
  static let stateName = "state.json"
  static let maximumStateBytes = 32 * 1024 * 1024
  let files: LibraryExchangeStorage

  private var recordsPath: String { Self.path + "/records" }
  private var exportsPath: String { Self.path + "/exports" }

  func exists() throws -> Bool {
    var info = stat()
    if fstatat(files.rootFD, Self.path, &info, AT_SYMLINK_NOFOLLOW) != 0 {
      if errno == ENOENT { return false }
      throw LibraryExchangeStorageError.io(Self.path, errno)
    }
    guard info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else {
      throw CorpusError.invalid("Corpus directory is not private.")
    }
    return true
  }

  func loadState(create: Bool = false) throws -> CorpusState? {
    if try !exists(), !create { return nil }
    let root = try files.directory(Self.path, create: create); defer { Darwin.close(root) }
    try removeTemps(root)
    do {
      let state: CorpusState = try files.readEnvelope(directory: root, name: Self.stateName, maximumBytes: Self.maximumStateBytes)
      try state.verify()
      return state
    } catch LibraryExchangeStorageError.missingObject {
      // Recovery can initialize a just-created root which has no indexed data.
      guard try files.names(root).isEmpty else { throw CorpusError.invalid("Corpus state is missing.") }
      let state = CorpusState()
      try save(state)
      return state
    }
  }

  func load(create: Bool = false, erasing: Bool = false) throws -> CorpusState? {
    guard var state = try loadState(create: create) else { return nil }
    let records = try files.directory(recordsPath, create: true); defer { Darwin.close(records) }
    let exports = try files.directory(exportsPath, create: true); defer { Darwin.close(exports) }
    try requirePrivate(records)
    try requirePrivate(exports)
    let expected = Set(state.records.keys.map(Self.recordName))
    let actual = Set(try files.names(records))
    // The record is staged first, then indexed by an atomic state replacement.
    // A crash leaves a recoverable orphan rather than a partial visible record.
    var unrecognized = false
    for name in actual.subtracting(expected) {
      guard Self.isMetadataStage(name) || Self.recordKey(name) != nil else { unrecognized = true; continue }
      try removeFile(name, at: records)
    }
    for name in try files.names(exports) {
      if state.invalidateExports || name.hasPrefix(".export-") {
        let valid = (try? ExchangeDigest(name)) != nil || (name.hasPrefix(".export-") && UUID(uuidString: String(name.dropFirst(8))) != nil)
        guard valid else { unrecognized = true; continue }
        try files.removeTree(parent: exports, name: name)
        try files.sync(exports, name)
      }
    }
    if state.invalidateExports {
      state.invalidateExports = false
      try save(state)
    }
    guard erasing || !unrecognized else { throw CorpusError.invalid("Unrecognized file in private corpus storage.") }
    guard expected.isSubset(of: actual) else { throw CorpusError.invalid("An indexed corpus record is missing.") }
    return state
  }

  func save(_ state: CorpusState) throws {
    try state.verify()
    let root = try files.directory(Self.path); defer { Darwin.close(root) }
    try files.writeEnvelope(state, directory: root, name: Self.stateName, maximumBytes: Self.maximumStateBytes)
  }

  func read(_ key: String, _ entry: CorpusStoredRecord) throws -> CorpusRecord {
    let data = try recordBytes(key, size: entry.count, digest: entry.digest)
    let record = try Self.decode(data, reproduce: false)
    guard record.id.corpusKey == key, record.corpusDrawing == entry.drawing, record.corpusDependencies == entry.dependencies,
      record.corpusSummaryKind == entry.kind, record.corpusCandidateIDs == entry.candidateIDs else {
      throw CorpusError.invalid("Record projection differs from its inventory.")
    }
    return record
  }

  private func recordBytes(_ key: String, size: Int, digest: ExchangeDigest) throws -> Data {
    let folder = try files.directory(recordsPath); defer { Darwin.close(folder) }
    try requirePrivate(folder)
    let data = try files.boundedRead(directory: folder, path: Self.recordName(key), maximumBytes: size)
    guard data.count == size, digest == .hash(data) else { throw CorpusError.invalid("Record length or checksum differs.") }
    return data
  }

  func write(_ data: Data, key: String) throws {
    let folder = try files.directory(recordsPath); defer { Darwin.close(folder) }
    try files.atomicWrite(data, directory: folder, name: Self.recordName(key))
  }

  func managedExports() throws -> [CorpusManagedExport] {
    let parent = try files.directory(exportsPath); defer { Darwin.close(parent) }
    let root = try files.currentURL(parent)
    return try files.names(parent).compactMap { name -> CorpusManagedExport? in
      var info = stat()
      guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR, let digest = try? ExchangeDigest(name) else { return nil }
      let directory = root.appendingPathComponent(name, isDirectory: true)
      let manifest = try? CorpusSnapshot.readManifest(directory: directory, expected: digest)
      return .init(directory: directory, digest: digest, manifest: manifest)
    }.sorted {
      let lhs = $0.manifest?.includedAsOf ?? .distantPast, rhs = $1.manifest?.includedAsOf ?? .distantPast
      if lhs != rhs { return lhs > rhs }
      return $0.digest.description < $1.digest.description
    }
  }

  func export(manifest: Data, digest: ExchangeDigest, entries: [CorpusSnapshotEntry]) throws -> URL {
    let parent = try files.directory(exportsPath); defer { Darwin.close(parent) }
    let target = try files.currentURL(parent).appendingPathComponent(digest.description, isDirectory: true)
    if FileManager.default.fileExists(atPath: target.path) {
      _ = try CorpusSnapshot.verify(directory: target, expected: digest, materializeRecords: false)
      return target
    }
    guard try files.names(parent).count < CorpusLimits.exportCount else { throw CorpusError.limit("Managed snapshots.") }
    let stageName = ".export-" + UUID().uuidString.lowercased()
    let stage = try files.directory(exportsPath + "/" + stageName, create: true); defer { Darwin.close(stage) }
    var published = false
    defer { if !published { try? files.removeTree(parent: parent, name: stageName) } }
    for entry in entries {
      try Task.checkCancellation()
      guard let size = entry.byteCount, let hash = entry.digest else { continue }
      try autoreleasepool {
        let data = try recordBytes(entry.id.corpusKey, size: size, digest: hash)
        try files.atomicWrite(data, directory: stage, name: Self.recordName(entry.id.corpusKey))
      }
    }
    try files.atomicWrite(manifest, directory: stage, name: CorpusSnapshot.manifestName)
    _ = try CorpusSnapshot.verify(directory: files.currentURL(stage), expected: digest, materializeRecords: false)
    try Task.checkCancellation()
    guard renameatx_np(parent, stageName, parent, digest.description, UInt32(RENAME_EXCL)) == 0 else {
      throw LibraryExchangeStorageError.io("publish corpus snapshot", errno)
    }
    published = true
    try files.sync(parent, "corpus snapshots")
    return target
  }

  func removeExport(_ digest: ExchangeDigest) throws {
    let parent = try files.directory(exportsPath); defer { Darwin.close(parent) }
    if try files.names(parent).contains(digest.description) {
      try files.removeTree(parent: parent, name: digest.description)
      try files.sync(parent, digest.description)
    }
  }

  static func decode(_ data: Data, reproduce: Bool) throws -> CorpusRecord {
    _ = try ExchangeJSON.validate(data, maximumBytes: CorpusLimits.recordBytes)
    let record = try JSONDecoder().decode(CorpusRecord.self, from: data)
    guard try DrawingArtifactCoding.encoder().encode(record) == data else { throw CorpusError.invalid("Record schema or canonical encoding differs.") }
    if reproduce { try record.verify() }
    return record
  }

  static func recordName(_ key: String) -> String { "record-" + key + ".json" }

  private static func recordKey(_ name: String) -> String? {
    guard name.hasPrefix("record-"), name.hasSuffix(".json") else { return nil }
    let key = String(name.dropFirst(7).dropLast(5))
    return UUID(uuidString: key)?.uuidString.lowercased() == key ? key : nil
  }

  private func requirePrivate(_ fd: Int32) throws {
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & 0o077 == 0 else { throw CorpusError.invalid("Corpus subdirectory is not private.") }
  }

  private static func isMetadataStage(_ name: String) -> Bool {
    name.hasPrefix(".metadata-") && UUID(uuidString: String(name.dropFirst(10)))?.corpusKey == String(name.dropFirst(10))
  }

  private func removeTemps(_ fd: Int32) throws {
    for name in try files.names(fd) where Self.isMetadataStage(name) { try removeFile(name, at: fd) }
  }

  private func removeFile(_ name: String, at fd: Int32) throws {
    var info = stat()
    guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_nlink == 1, unlinkat(fd, name, 0) == 0 else { throw CorpusError.invalid("Cannot safely remove private corpus file.") }
    try files.sync(fd, name)
  }
}

extension CorpusLimits {
  static let exportCount = 8
}
