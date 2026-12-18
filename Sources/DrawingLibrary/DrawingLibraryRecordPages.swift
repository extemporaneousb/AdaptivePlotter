import Foundation
import PortraitCore

/// A copied catalog retains this identity. Freshness records the creation
/// conditions, not whether any photos or domain records have since been added.
public struct DrawingLibraryRevision: Codable, Equatable, Sendable {
  public let identity: UUID
  public let revision: Int64
  public let isFresh: Bool
}

extension DrawingLibraryDatabase {
  func recordCatalogIdentity() throws -> UUID? {
    // Existing catalogs with retained Drawings already have a durable issuer.
    // Read-only legacy readers must never assign an ID to an anonymous copy.
    guard let raw = try scalar("SELECT value FROM state WHERE key IN ('record_catalog_uuid','library_uuid') ORDER BY key DESC LIMIT 1")
      else { return nil }
    guard let identity = UUID(uuidString: raw) else { throw DrawingLibraryError.invalidIdentity }
    return identity
  }

  func recordRevision() throws -> DrawingLibraryRevision {
    guard let identity = try recordCatalogIdentity() else {
      throw DrawingLibraryError.unavailable("Open the original Library for writing before copying it for receipt indexing.")
    }
    let origin = try scalar("SELECT value FROM state WHERE key='record_catalog_origin'")
    guard origin == nil || origin == "empty/1" else { throw DrawingLibraryError.invalidIdentity }
    return .init(identity: identity, revision: try generation.revision, isFresh: origin == "empty/1")
  }
}

public struct DrawingLibraryRecordCursor: Codable, Sendable {
  fileprivate let target: LibraryExchangeReference?
  fileprivate let kind: String
  fileprivate let catalog: UUID
  fileprivate let revision: Int64
  public let id: UUID
}

public struct DrawingLibraryRecordPage: Sendable {
  public let entries: [DrawingLibraryRecord]
  /// In opt-in migration mode these rows consume a page slot without
  /// materializing their payload. Continue even if entries is empty.
  public let oversizedIDs: [UUID]
  public let next: DrawingLibraryRecordCursor?
}

extension DrawingLibrary {
  public func recordRevision() throws -> DrawingLibraryRevision {
    guard let db = try commonReadDatabase() else { throw DrawingLibraryError.unavailable("Library has no catalog.") }
    return try db.readSnapshot { try $0.recordRevision() }
  }

  /// Resolve only the exact retention intent and reject deleted targets.
  /// The domain must still check the Drawing's producer and membership proof.
  package func retainedDrawing(for intent: DrawingLibraryRetentionIntent) throws -> DrawingRef? {
    guard let db = try commonReadDatabase(), try tableExists("dx_retention_intent", in: db) else { return nil }
    return try db.readSnapshot { db in
      guard let row = try db.rows("SELECT issuer,revision,digest FROM dx_retention_intent WHERE id=?",
        [intent.id.uuidString.lowercased()]).first else { return nil }
      guard let issuer = row[0].flatMap(UUID.init(uuidString:)), let revision = row[1].flatMap(UUID.init(uuidString:)),
        let digest = row[2] else { throw DrawingLibraryError.invalidIdentity }
      let ref = DrawingRef(issuer: issuer, revision: revision, digest: try ExchangeDigest(digest))
      try assertSourceReference(.drawing(ref), database: db)
      if try preparedMetadata(ref, database: db)?.tombstoned == true { throw DrawingLibraryError.deleted(ref) }
      return ref
    }
  }

  public func records(kind: String, for drawing: DrawingRef, limit: Int = 50,
    after: DrawingLibraryRecordCursor? = nil) throws -> DrawingLibraryRecordPage {
    try recordPage(kind: kind, target: .drawing(drawing), limit: limit, after: after)
  }

  public func records(kind: String, for photo: PhotoRef, limit: Int = 50,
    after: DrawingLibraryRecordCursor? = nil, maximumPayloadBytes: Int = 65_536,
    allowOversized: Bool = false) throws -> DrawingLibraryRecordPage {
    try recordPage(kind: kind, target: .photo(photo), limit: limit, after: after,
      maximumPayloadBytes: maximumPayloadBytes, allowOversized: allowOversized)
  }

  /// Bounded inventory for explicit migration. Payload limits apply to the
  /// encoded record envelope (including base64 payload and references).
  package func records(kind: String, limit: Int, after: DrawingLibraryRecordCursor? = nil,
    maximumPayloadBytes: Int = 65_536, allowOversized: Bool = false) throws -> DrawingLibraryRecordPage {
    try recordPage(kind: kind, target: nil, limit: limit, after: after,
      maximumPayloadBytes: maximumPayloadBytes, allowOversized: allowOversized)
  }

  /// Resume an explicit backfill after its own commits. This starts a new
  /// snapshot, so the caller must recheck the source inventory before adoption.
  package func records(kind: String, for photo: PhotoRef? = nil, limit: Int, resumingAfterID: UUID?,
    maximumPayloadBytes: Int = 65_536, allowOversized: Bool = false) throws -> DrawingLibraryRecordPage {
    try recordPage(kind: kind, target: photo.map(LibraryExchangeReference.photo), limit: limit, after: nil,
      startID: resumingAfterID, maximumPayloadBytes: maximumPayloadBytes, allowOversized: allowOversized)
  }

  /// CROSS JOIN keeps the exact target index on the outside of the lookup.
  /// The ORDER BY and seek both use its last key, even for long mixed histories.
  package static func recordPageSQL(scoped: Bool) -> String {
    let payload = "CASE WHEN length(CAST(r.payload AS BLOB))<=CAST(? AS INTEGER) THEN r.payload END"
    if scoped {
      return """
        SELECT d.id,\(payload) FROM domain_reference d INDEXED BY domain_reference_target
        CROSS JOIN domain_record r ON r.kind=d.kind AND r.id=d.id
        WHERE d.target_kind=? AND d.namespace=? AND d.identity=? AND d.digest=? AND d.kind=? AND d.id>?
        ORDER BY d.id LIMIT ?
        """
    }
    return "SELECT r.id,\(payload) FROM domain_record r WHERE r.kind=? AND r.id>? ORDER BY r.id LIMIT ?"
  }

  private func recordPage(kind: String, target: LibraryExchangeReference?, limit: Int, after: DrawingLibraryRecordCursor?,
    startID: UUID? = nil, maximumPayloadBytes: Int = 65_536, allowOversized: Bool = false) throws -> DrawingLibraryRecordPage {
    let budget = 16 << 20
    guard (1...500).contains(limit), (1...256).contains(kind.utf8.count), (1...budget).contains(maximumPayloadBytes)
      else { throw DrawingLibraryError.invalidQuery }
    if let after, after.kind != kind || after.target != target { throw DrawingLibraryError.invalidQuery }
    DrawingLibraryDiagnostics.shared.trace("domainQueries." + kind)
    guard let db = try commonReadDatabase(), try tableExists("domain_record", in: db) else {
      guard after == nil else { throw DrawingLibraryError.staleSelection }
      return .init(entries: [], oversizedIDs: [], next: nil)
    }
    return try db.readSnapshot { db in
      let catalog = try db.recordCatalogIdentity() ?? ownerID
      let revision = try db.generation.revision
      if let after, after.catalog != catalog || after.revision != revision { throw DrawingLibraryError.staleSelection }
      var bindings = [String(maximumPayloadBytes)]
      if let target {
        try assertSourceReference(target, database: db)
        bindings += target.key + [target.digest.description]
      }
      bindings += [kind, (after?.id ?? startID)?.uuidString.lowercased() ?? "", String(limit + 1)]
      var remaining = budget, count = 0
      let rows = try db.rows(Self.recordPageSQL(scoped: target != nil), bindings, stoppingWhen: { row in
        let bytes = row[1]?.utf8.count ?? 0
        if count == limit || bytes > remaining { return true }
        count += 1
        remaining -= bytes
        return false
      }, work: { steps, scans in
        DrawingLibraryDiagnostics.shared.trace("domainPageVMSteps", count: max(0, steps))
        DrawingLibraryDiagnostics.shared.trace("domainPageFullscanSteps", count: max(0, scans))
      })
      DrawingLibraryDiagnostics.shared.trace("domainPageRows", count: rows.count)
      var entries = [DrawingLibraryRecord](), oversized = [UUID]()
      var lastID: UUID?
      for row in rows.prefix(count) {
        guard let id = row[0].flatMap(UUID.init(uuidString:)), id.uuidString.lowercased() == row[0]
          else { throw DrawingLibraryError.invalidIdentity }
        lastID = id
        guard let raw = row[1] else {
          guard allowOversized else { throw DrawingLibraryError.invalidQuery }
          oversized.append(id)
          continue
        }
        let record = try db.decode(DrawingLibraryRecord.self, raw)
        DrawingLibraryDiagnostics.shared.trace("domainRows." + kind)
        guard record.kind == kind, record.id == id else { throw DrawingLibraryError.invalidIdentity }
        if case .photo(let photo) = target, !record.photos.contains(photo) { throw DrawingLibraryError.invalidIdentity }
        if case .drawing(let drawing) = target, !record.drawings.contains(drawing) { throw DrawingLibraryError.invalidIdentity }
        entries.append(record)
      }
      let next = rows.count > count ? lastID.map {
        DrawingLibraryRecordCursor(target: target, kind: kind, catalog: catalog, revision: revision, id: $0)
      } : nil
      return .init(entries: entries, oversizedIDs: oversized, next: next)
    }
  }
}
