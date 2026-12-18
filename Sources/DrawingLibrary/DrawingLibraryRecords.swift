import Foundation
import PortraitCore

/// Domain owners validate payload schemas. The Library validates closed typed
/// dependencies and commits each bounded entity record with its assets atomically.
public struct DrawingLibraryCommitIntent: Hashable, Sendable {
  public let id: UUID
  public init(id:UUID=UUID()) { self.id=id }
}
public struct DrawingLibraryRecordKey: Hashable, Codable, Sendable {
  public let kind: String
  public let id: UUID
  public init(kind: String, id: UUID) { self.kind = kind; self.id = id }
}
public struct DrawingLibraryRecord: Codable, Equatable, Sendable {
  public let kind: String
  public let id: UUID
  public let payload: Data
  public let drawings: [DrawingRef]
  public let photos: [PhotoRef]
  public let inputs: [ImageInputRef]
  public let assets: [ExchangeDigest]
  public var key: DrawingLibraryRecordKey { .init(kind:kind,id:id) }
  public init(kind: String, id: UUID, payload: Data, drawings: [DrawingRef] = [], photos: [PhotoRef] = [], inputs: [ImageInputRef] = [], assets: [ExchangeDigest] = []) {
    self.kind=kind;self.id=id;self.payload=payload;self.drawings=drawings;self.photos=photos;self.inputs=inputs;self.assets=assets
  }
}
package struct DrawingLibraryExistingRetention: Codable, Sendable {
  let metadata:LibraryExchangeMetadata
  let intent:UUID
  let request:ExchangeDigest
}
package struct DrawingLibraryDomainCommit: Codable, Sendable {
  let intent:UUID
  let request:ExchangeDigest
  let batch:DrawingLibraryRecordBatch
  let retained:[DrawingLibraryExistingRetention]
}
package struct DrawingLibraryRecordBatch: Codable, Sendable {
  let records:[DrawingLibraryRecord]
  let removing:[DrawingLibraryRecordKey]
  let photoMetadata:[DrawingLibraryPhotoMetadataUpdate]?
  let drawingRetention:[DrawingLibraryRetentionMutation]?
  let expectedRevision: DrawingLibraryRevision?
  let immutableKinds: [String]?
  init(records:[DrawingLibraryRecord],removing:[DrawingLibraryRecordKey],photoMetadata:[DrawingLibraryPhotoMetadataUpdate]=[],
    drawingRetention:[DrawingLibraryRetentionMutation]=[], expectedRevision: DrawingLibraryRevision? = nil,
    immutableKinds: Set<String> = []) {
    self.records=records;self.removing=removing;self.photoMetadata=photoMetadata;self.drawingRetention=drawingRetention
    self.expectedRevision = expectedRevision
    self.immutableKinds = immutableKinds.isEmpty ? nil : immutableKinds.sorted()
  }
}

extension DrawingLibrary {
  public func record(_ key:DrawingLibraryRecordKey)throws->DrawingLibraryRecord? {
    try record(key, maximumPayloadBytes: nil)
  }
  /// Bound the SQL envelope before copying it into Swift. A present, oversized
  /// row must fail closed rather than be interpreted as an absent dependency.
  package func record(_ key: DrawingLibraryRecordKey, maximumPayloadBytes: Int?) throws -> DrawingLibraryRecord? {
    DrawingLibraryDiagnostics.shared.trace("domainQueries." + key.kind)
    guard let db=try commonReadDatabase(),try tableExists("domain_record",in:db) else { return nil }
    return try db.readSnapshot { db in
      let raw: String
      let args = [key.kind, key.id.uuidString.lowercased()]
      if let maximumPayloadBytes {
        guard maximumPayloadBytes > 0 else { throw DrawingLibraryError.invalidQuery }
        let sql = "SELECT CASE WHEN length(CAST(payload AS BLOB))<=CAST(? AS INTEGER) THEN payload END FROM domain_record WHERE kind=? AND id=?"
        guard let row = try db.rows(sql, [String(maximumPayloadBytes)] + args).first else { return nil }
        guard let value = row[0] else { throw DrawingExchangeError.limit("Library record size") }
        raw = value
      } else {
        guard let value = try db.scalar("SELECT payload FROM domain_record WHERE kind=? AND id=?",args) else { return nil }
        raw = value
      }
      let value=try db.decode(DrawingLibraryRecord.self,raw)
      DrawingLibraryDiagnostics.shared.trace("domainRows." + key.kind)
      guard value.key==key else { throw DrawingLibraryError.invalidIdentity };return value
    }
  }
  public func records(kind:String) throws -> [DrawingLibraryRecord] {
    DrawingLibraryDiagnostics.shared.trace("domainQueries." + kind)
    guard let db=try commonReadDatabase(),try tableExists("domain_record",in:db) else { return [] }
    return try db.readSnapshot { db in
      try db.rows("SELECT payload FROM domain_record WHERE kind=? ORDER BY id",[kind]).map { row in
        let value = try db.decode(DrawingLibraryRecord.self, row[0])
        DrawingLibraryDiagnostics.shared.trace("domainRows." + kind)
        return value
      }
    }
  }
  public func asset(_ digest:ExchangeDigest,maximumBytes:Int=DrawingExchangeLimits.maximumProgramBytes)throws->Data {
    guard let db=try commonReadDatabase(),try tableExists("dx_object",in:db),let raw=try db.scalar("SELECT byte_length FROM dx_object WHERE digest=?",[digest.description]),let length=UInt64(raw),length<=UInt64(max(0,maximumBytes)) else { throw DrawingLibraryError.corruptAsset(digest) }
    return try db.readSnapshot { db in
      let path="objects/sha256/"+digest.description
      let data = try VerifiedExchangeFiles(catalogRoot:directoryURL,inventory:[.init(path:path,storagePath:path,digest:digest,byteLength:length)]).record(digest,maximumBytes:maximumBytes)
      DrawingLibraryDiagnostics.shared.trace("assetReads")
      DrawingLibraryDiagnostics.shared.trace("assetReadBytes", count: data.count)
      return data
    }
  }
  /// Preconditions are checked before staging and during recovery in the
  /// writer transaction. A retry of the identical committed intent is a no-op.
  public func commitRecords(_ records: [DrawingLibraryRecord], removing: [DrawingLibraryRecordKey] = [],
    assets: [DrawingLibraryClosureAsset] = [], intent: DrawingLibraryCommitIntent = .init(),
    closure: DrawingLibraryRetainedClosure = .empty, photoMetadata: [DrawingLibraryPhotoMetadataUpdate] = [],
    immutableKinds: Set<String> = [], ifUnchanged expected: DrawingLibraryRevision? = nil) throws {
    let catalog=try commonCatalog()
    defer { refreshOwnership() }
    let batch = DrawingLibraryRecordBatch(records: records, removing: removing, photoMetadata: photoMetadata,
      expectedRevision: expected, immutableKinds: immutableKinds)
    guard photoMetadata.count <= 10_000 else { throw DrawingLibraryError.invalidQuery }
    for update in photoMetadata { try catalog.validatePhotoPatch(update.patch) }
    let request=try domainRequest(batch,assets:assets+closure.assets,closureRecords:closure.records)
    if try catalog.domainReceipt(intent.id,request:request) != nil { return }
    let prepared=try prepareDomainPublication(assets:assets+closure.assets,publicationID:intent.id,records:closure.records)
    defer { try? FileManager.default.removeItem(at:prepared.temporaryRoot) }
    let commit=DrawingLibraryDomainCommit(intent:intent.id,request:request,batch:batch,retained:[])
    _ = try catalog.publish(prepared.package,domainCommit:commit)
  }
  /// Authenticate a records-only receipt against its original immutable
  /// transaction. Replacing both a record and its current head is insufficient.
  package func committedRecords(_ records: [DrawingLibraryRecord], intent: UUID) throws -> Bool {
    guard let db = try commonReadDatabase(),
      let digest = try db.scalar("SELECT request_digest FROM domain_commit WHERE id=?", [intent.uuidString.lowercased()])
      else { return false }
    return try domainRequest(.init(records: records, removing: []), assets: []).description == digest
  }

  package func domainRequest(_ batch:DrawingLibraryRecordBatch,assets:[DrawingLibraryClosureAsset],retentionRequest:ExchangeDigest?=nil,closureRecords:[DrawingLibraryClosureRecord]=[])throws->ExchangeDigest {
    let recordCount: Int = batch.records.count + batch.removing.count
    let mutationCount: Int = (batch.photoMetadata?.count ?? 0) + (batch.drawingRetention?.count ?? 0)
    let closureCount: Int = closureRecords.count + assets.count
    let totalCount: Int = recordCount + mutationCount + closureCount
    guard totalCount <= 10_000 else { throw DrawingExchangeError.limit("Commit count") }
    var total=0
    for record in batch.records {
      guard record.payload.count<=ExchangeJSON.maximumRecordBytes,record.payload.count<=16*1024*1024-total,record.drawings.count+record.photos.count+record.inputs.count+record.assets.count<=10_000 else { throw DrawingExchangeError.limit("Commit record bytes/references") };total += record.payload.count
    }
    total=0
    for size in assets.map({$0.bytes.count})+closureRecords.map({$0.originalJSON.count}) {
      guard size<=256*1024*1024-total else { throw DrawingExchangeError.limit("Commit asset bytes") };total += size
    }
    // Preconditions protect an unpublished write. They are not part of its
    // content digest, so a retry after an uncertain COMMIT keeps its identity.
    let ordered=DrawingLibraryRecordBatch(records:batch.records.sorted { ($0.kind,$0.id.uuidString)<($1.kind,$1.id.uuidString) },removing:batch.removing.sorted { ($0.kind,$0.id.uuidString)<($1.kind,$1.id.uuidString) },photoMetadata:batch.photoMetadata ?? [],drawingRetention:batch.drawingRetention ?? [])
    let encoder=DrawingArtifactCoding.encoder()
    let object:[String:Any] = ["batch":ExchangeDigest.hash(try encoder.encode(ordered)).description,"assets":try assets.map { value -> String in
      ExchangeDigest.hash(try encoder.encode(value.descriptor)).description+":"+ExchangeDigest.hash(value.bytes).description
    }.sorted(),"retention":retentionRequest?.description ?? "none","records":closureRecords.map { value -> String in
      let ref = value.reference.libraryReference
      return (ref.key+[ref.digest.description,ExchangeDigest.hash(value.originalJSON).description]).joined(separator:":")
    }.sorted()]
    return .hash(try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys,.withoutEscapingSlashes]))
  }
  func prepareDomainPublication(assets: [DrawingLibraryClosureAsset], publicationID: UUID,
    records: [DrawingLibraryClosureRecord] = []) throws -> (package: ValidatedExchangePackage, temporaryRoot: URL) {
    let temporary=FileManager.default.temporaryDirectory.appendingPathComponent("drawing-records-"+UUID().uuidString.lowercased(),isDirectory:true)
    try FileManager.default.createDirectory(at:temporary,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    var success=false
    defer { if !success { try? FileManager.default.removeItem(at:temporary) } }
    let bag=temporary.appendingPathComponent("bag",isDirectory:true)
    var descriptors: [ExchangeDigest: ExchangeAssetDescriptor] = [:]
    var manifest: [String: ExchangeDigest] = [:]
    var total=0
    func file(_ path: String, bytes: Data, digest: ExchangeDigest) throws {
      if let previous = manifest[path] {
        guard previous == digest else { throw DrawingExchangeError.digestMismatch("Domain record collision") }
        return
      }
      let target = bag.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try bytes.write(to: target, options: .atomic)
      manifest[path] = digest
    }
    guard assets.count<=10_000 else { throw DrawingExchangeError.limit("Domain assets") }
    for value in assets {
      guard value.bytes.count<=256*1024*1024-total else { throw DrawingExchangeError.limit("Domain asset bytes") };total += value.bytes.count
      try value.descriptor.asset.validate(value.bytes,maximumBytes:DrawingExchangeLimits.maximumProgramBytes)
      if let old=descriptors[value.descriptor.asset.object],old != value.descriptor { throw DrawingExchangeError.malformed("Asset descriptor conflict") }
      descriptors[value.descriptor.asset.object]=value.descriptor
      try file("data/objects/sha256/" + value.descriptor.asset.object.description, bytes: value.bytes, digest: value.descriptor.asset.object)
    }
    guard records.count+assets.count<=10_000 else { throw DrawingExchangeError.limit("Domain closure") }
    for record in records {
      let digest = record.reference.libraryReference.digest
      guard record.originalJSON.count<=ExchangeJSON.maximumRecordBytes,record.originalJSON.count<=256*1024*1024-total else { throw DrawingExchangeError.limit("Domain closure bytes") };total += record.originalJSON.count
      _ = try ExchangeJSON.validate(record.originalJSON)
      guard ExchangeDigest.hash(record.originalJSON)==digest else { throw DrawingExchangeError.digestMismatch("Domain exact record") }
      try file(record.reference.path, bytes: record.originalJSON, digest: digest)
    }
    let assetsJSON = try DrawingArtifactCoding.encoder().encode(descriptors.values.sorted { $0.asset.object.description < $1.asset.object.description })
    let index: [String: Any] = ["profile": "adaptiveplotter.exchange/1", "requiredFeatures": [String](),
      "kind": "feedback", "roots": [String](), "attempts": [String](), "assessments": [String](),
      "includedAsOf": ISO8601DateFormatter().string(from: Date()), "localPublication": publicationID.uuidString.lowercased(),
      "assets": try JSONSerialization.jsonObject(with: assetsJSON)]
    let bytes = try JSONSerialization.data(withJSONObject: index, options: [.sortedKeys, .withoutEscapingSlashes])
    try file("data/exchange.json", bytes: bytes, digest: .hash(bytes))
    let admitted = try admitLocalBag(bag, stagingParent: temporary, manifest: manifest)
    success=true;return(admitted,temporary)
  }
}

extension LibraryExchangeCatalog {
  package func domainReceipt(_ intent:UUID,request:ExchangeDigest)throws->UUID? {
    guard let row=try database.rows("SELECT request_digest,transaction_id FROM domain_commit WHERE id=?",[intent.uuidString.lowercased()]).first else { return nil }
    let expected=try ExchangeDigest(row[0]!)
    guard expected==request else { throw DrawingLibraryError.recordIntentConflict(intent,expected:expected,actual:request) }
    guard let transaction=row[1].flatMap(UUID.init(uuidString:)) else { throw DrawingLibraryError.invalidIdentity };return transaction
  }
  package func applyDomainCommit(_ commit:DrawingLibraryDomainCommit,transaction:UUID)throws {
    if try domainReceipt(commit.intent,request:commit.request) != nil { return }
    try applyDomainBatch(commit.batch)
    for update in commit.batch.photoMetadata ?? [] { try applyPhotoMetadata(update) }
    for update in commit.batch.drawingRetention ?? [] { try applyRetentionMutation(update) }
    for retained in commit.retained {
      let metadata=retained.metadata,intent=retained.intent,request=retained.request
      guard case .drawing(let ref)=metadata.reference else { throw DrawingLibraryError.invalidIdentity }
      _ = try lookup(metadata.reference)
      if let prior=try retentionIntent(intent,requestDigest:request),prior != ref { throw DrawingLibraryError.staleSelection }
      try writeMetadata(metadata)
      try database.execute("INSERT OR IGNORE INTO dx_retention_intent(id,issuer,revision,digest,request_digest) VALUES(?,?,?,?,?)",[intent.uuidString.lowercased(),ref.issuer.uuidString.lowercased(),ref.revision.uuidString.lowercased(),ref.digest.description,request.description])
    }
    try database.execute("INSERT INTO domain_commit(id,request_digest,transaction_id) VALUES(?,?,?)",[commit.intent.uuidString.lowercased(),commit.request.description,transaction.uuidString.lowercased()])
  }
  /// Reject malformed or dangling domain records before creating a durable
  /// journal. The same checks run again inside the final transaction.
  package func validateDomainBatch(_ batch:DrawingLibraryRecordBatch,included:Set<LibraryExchangeReference>,objects:Set<ExchangeDigest>)throws {
    let recordCount: Int = batch.records.count + batch.removing.count
    let mutationCount: Int = (batch.photoMetadata?.count ?? 0) + (batch.drawingRetention?.count ?? 0)
    let totalCount: Int = recordCount + mutationCount
    guard totalCount <= 10_000 else { throw DrawingExchangeError.limit("Domain records") }
    let recordKeys = Set(batch.records.map(\.key)), removedKeys = Set(batch.removing)
    guard recordKeys.count == batch.records.count,
      removedKeys.count == batch.removing.count, recordKeys.isDisjoint(with: removedKeys) else { throw DrawingExchangeError.limit("Domain records") }
    if let expected = batch.expectedRevision, try database.recordRevision() != expected {
      throw DrawingLibraryError.staleSelection
    }
    let immutable = Set(batch.immutableKinds ?? [])
    guard immutable.count <= 10_000, immutable.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 256 }),
      !batch.removing.contains(where: { immutable.contains($0.kind) }) else { throw DrawingLibraryError.invalidQuery }
    var bytes=0
    for record in batch.records {
      guard !record.kind.isEmpty,record.kind.utf8.count<=256,record.payload.count<=ExchangeJSON.maximumRecordBytes,record.payload.count<=16*1024*1024-bytes,record.drawings.count+record.photos.count+record.inputs.count+record.assets.count<=10_000 else { throw DrawingExchangeError.limit("Domain record bytes") };bytes += record.payload.count
      _ = try ExchangeJSON.validate(record.payload)
      if immutable.contains(record.kind) {
        DrawingLibraryDiagnostics.shared.trace("domainQueries." + record.kind)
        if let raw = try database.scalar("SELECT payload FROM domain_record WHERE kind=? AND id=?",
          [record.kind, record.id.uuidString.lowercased()]) {
          let previous = try database.decode(DrawingLibraryRecord.self, raw)
          DrawingLibraryDiagnostics.shared.trace("domainRows." + record.kind)
          guard previous == record else { throw DrawingLibraryError.staleSelection }
        }
      }
      let refs:[LibraryExchangeReference]=record.drawings.map{.drawing($0)}+record.photos.map{.photo($0)}+record.inputs.map{.input($0)}
      for ref in refs where !included.contains(ref) { _ = try lookup(ref) }
      for digest in record.assets where !objects.contains(digest) {
        guard try database.scalar("SELECT digest FROM dx_object WHERE digest=?",[digest.description]) != nil else { throw DrawingLibraryError.corruptAsset(digest) }
      }
    }
    for update in batch.photoMetadata ?? [] {
      try validatePhotoPatch(update.patch)
      if !included.contains(.photo(update.reference)) { _ = try lookup(.photo(update.reference)) }
    }
    for update in batch.drawingRetention ?? [] {
      if let reason = update.reason { guard !reason.isEmpty, reason.utf8.count <= 4096 else { throw DrawingLibraryError.invalidQuery } }
      _ = try lookup(.drawing(update.reference))
    }
    for key in batch.removing { guard !key.kind.isEmpty,key.kind.utf8.count<=256 else { throw DrawingLibraryError.invalidIdentity } }
  }
  package func applyDomainBatch(_ batch:DrawingLibraryRecordBatch)throws {
    try validateDomainBatch(batch,included:[],objects:[])
    for record in batch.records {
      let refs:[LibraryExchangeReference]=record.drawings.map{.drawing($0)}+record.photos.map{.photo($0)}+record.inputs.map{.input($0)}
      let id=record.id.uuidString.lowercased()
      try database.execute("INSERT INTO domain_record(kind,id,payload) VALUES(?,?,?) ON CONFLICT(kind,id) DO UPDATE SET payload=excluded.payload",[record.kind,id,try database.encode(record)])
      DrawingLibraryDiagnostics.shared.trace("domainWrites." + record.kind)
      try database.execute("DELETE FROM domain_reference WHERE kind=? AND id=?",[record.kind,id])
      for ref in refs { try database.execute("INSERT OR IGNORE INTO domain_reference(kind,id,target_kind,namespace,identity,digest) VALUES(?,?,?,?,?,?)",[record.kind,id]+ref.key.map(Optional.some)+[ref.digest.description]) }
      try database.execute("DELETE FROM domain_asset WHERE kind=? AND id=?",[record.kind,id])
      for digest in Set(record.assets) { try database.execute("INSERT INTO domain_asset(kind,id,digest) VALUES(?,?,?)",[record.kind,id,digest.description]) }
    }
    for key in batch.removing {
      try database.execute("DELETE FROM domain_record WHERE kind=? AND id=?",[key.kind,key.id.uuidString.lowercased()])
      DrawingLibraryDiagnostics.shared.trace("domainWrites." + key.kind)
    }
  }
}
