import Foundation
import PortraitCore

extension DrawingLibrary {
  /// Exact visible Drawing totals for navigator Photos. Projected rows are read
  /// in bounded pages in one snapshot; programs and assets are never opened.
  /// The join and mutable metadata rules match `drawings(in: .photo(...))`.
  package func drawingCountsByPhoto(_ photos: [PhotoRef], excluding: Set<DrawingRef> = []) throws -> [PhotoRef: Int] {
    guard photos.count <= 10_000 else { throw DrawingLibraryError.invalidQuery }
    var wanted: [ExchangeIdentity: PhotoRef] = [:]
    for photo in photos {
      if let prior = wanted.updateValue(photo, forKey: photo.identity), prior != photo {
        throw DrawingExchangeError.digestMismatch("Photo drawing count reference")
      }
    }
    guard let db = try commonReadDatabase() else {
      guard photos.isEmpty else { throw DrawingLibraryError.unavailable("Exact Photo is not present") }
      return [:]
    }
    return try db.readSnapshot { db in
      var counts = Dictionary(uniqueKeysWithValues: wanted.values.map { ($0, 0) })
      let ordered = Array(wanted.values)
      for start in stride(from: 0, to: ordered.count, by: 200) {
        try Task.checkCancellation()
        let chunk = Array(ordered[start..<min(start + 200, ordered.count)])
        let slots = Array(repeating: "(?,?)", count: chunk.count).joined(separator: ",")
        let arguments: [String?] = chunk.flatMap { [$0.issuer.uuidString.lowercased(), $0.revision.uuidString.lowercased()] }
        let sources = try db.rows("SELECT namespace,identity,digest FROM dx_record WHERE kind='photo' AND (namespace,identity) IN (" + slots + ")", arguments)
        var found = Set<PhotoRef>()
        for row in sources {
          guard let issuer = row[0].flatMap(UUID.init(uuidString:)), let revision = row[1].flatMap(UUID.init(uuidString:)),
            let digest = row[2] else { throw DrawingLibraryError.invalidIdentity }
          let reference = PhotoRef(issuer: issuer, revision: revision, digest: try ExchangeDigest(digest))
          guard wanted[reference.identity] == reference else { throw DrawingExchangeError.digestMismatch("Photo drawing count reference") }
          found.insert(reference)
        }
        guard found == Set(chunk) else { throw DrawingLibraryError.unavailable("Exact Photo is not present") }
        guard try tableExists("dx_drawing_summary", in: db) else { continue }
        var after: [String?] = ["", "", "", ""]
        while true {
          try Task.checkCancellation()
          // DISTINCT prevents multiple admitted input/link paths from counting
          // a single exact Drawing twice, including duplicate publications.
          let rows = try db.rows("""
            SELECT DISTINCT i.target_namespace,i.target_identity,s.namespace,s.identity,s.digest,m.payload
            FROM dx_link i
            JOIN dx_link d ON d.target_kind='input' AND d.target_namespace=i.source_namespace
              AND d.target_identity=i.source_identity AND d.relation='input' AND d.source_kind='drawing'
            JOIN dx_drawing_summary s ON s.namespace=d.source_namespace AND s.identity=d.source_identity
            LEFT JOIN dx_metadata m ON m.kind='drawing' AND m.namespace=s.namespace AND m.identity=s.identity
            WHERE i.source_kind='input' AND i.relation='photo' AND i.target_kind='photo'
              AND (i.target_namespace,i.target_identity) IN (
            """ + slots + ") AND COALESCE(m.tombstoned,0)=0 AND (i.target_namespace,i.target_identity,s.namespace,s.identity)>(?,?,?,?) ORDER BY i.target_namespace,i.target_identity,s.namespace,s.identity LIMIT 500", arguments + after)
          for row in rows {
            guard let photoIssuer = row[0].flatMap(UUID.init(uuidString:)), let photoRevision = row[1].flatMap(UUID.init(uuidString:)),
              let issuer = row[2].flatMap(UUID.init(uuidString:)), let revision = row[3].flatMap(UUID.init(uuidString:)),
              let digest = row[4], let photo = wanted[ExchangeIdentity(issuer: photoIssuer, revision: photoRevision)] else {
              throw DrawingLibraryError.invalidIdentity
            }
            let reference = DrawingRef(issuer: issuer, revision: revision, digest: try ExchangeDigest(digest))
            if let raw = row[5] {
              let metadata = try db.decode(LibraryExchangeMetadata.self, raw)
              guard metadata.reference == .drawing(reference) else { throw DrawingLibraryError.invalidIdentity }
            }
            if !excluding.contains(reference) { counts[photo, default: 0] += 1 }
          }
          guard rows.count == 500, let last = rows.last else { break }
          after = Array(last.prefix(4))
        }
      }
      return counts
    }
  }
}
