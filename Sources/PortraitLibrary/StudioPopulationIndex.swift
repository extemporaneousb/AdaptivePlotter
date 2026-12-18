import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore

package enum StudioPopulationHistoryError: LocalizedError {
  case indexRequired, requiresRegeneration

  package var errorDescription: String? {
    switch self {
    case .indexRequired: "Index earlier generations to browse the full history for this photo."
    case .requiresRegeneration: "This study needs a current population geometry check. Regenerate from this crop to save new drawings."
    }
  }
}

extension StudioPopulationStore {
  // A projection of the immutable manifest. A page never touches a pool, a
  // reserve block, an original image or the independently changing review.
  static let summaryKind = "adaptiveplotter.portrait-generation-summary/1"
  private struct Projection: Codable {
    let summary: PopulationSummary
    let manifest: ExchangeDigest
  }

  private struct Progress: Codable {
    let last: UUID?
    let unavailable: Int
    let complete: Bool

    static func key(_ photo: PhotoRef) -> DrawingLibraryRecordKey {
      .init(kind: "adaptiveplotter.portrait-generation-index/1",
        id: PortraitVectorizer.stableID("population-index|\(photo.issuer)|\(photo.revision)|\(photo.digest)"))
    }

    static func read(_ photo: PhotoRef, in library: isolated DrawingLibrary) throws -> Self? {
      guard let row = try library.record(key(photo)) else { return nil }
      let value = try JSONDecoder().decode(Self.self, from: row.payload)
      guard row.photos == [photo], value.unavailable >= 0,
        value.complete || value.last != nil else { throw PopulationError.invalidHistory }
      return value
    }
  }

  // The reference index sorts UUIDs lexicographically. Descending IEEE time
  // occupies the first half. Hash the entire generation ID to break ties,
  // including IDs sharing either half. Immutable commits refuse any collision.
  private static func orderKey(_ summary: PopulationSummary) -> UUID {
    let time = summary.createdAt.timeIntervalSinceReferenceDate
    let bits = time == 0 ? UInt64(0) : time.bitPattern
    let descending = time < 0 ? bits : (~bits ^ (1 << 63))
    let b = withUnsafeBytes(of: descending.bigEndian) { Array($0) }
    let id = PortraitVectorizer.stableID(summary.id.uuidString).uuid
    return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
      id.0, id.1, id.2, id.3, id.4, id.5, id.6, id.7))
  }

  static func summaryRow(_ record: DrawingLibraryRecord) throws -> DrawingLibraryRecord {
    let summary = try manifest(record).summary
    let payload = try DrawingArtifactCoding.encoder().encode(Projection(summary: summary, manifest: .hash(record.payload)))
    guard payload.count <= 32_768 else { throw DrawingExchangeError.limit("Generation summary") }
    return .init(kind: summaryKind, id: orderKey(summary), payload: payload, photos: [summary.photo])
  }

  static func verifyIndex(_ record: DrawingLibraryRecord, summary: PopulationSummary,
    in library: isolated DrawingLibrary) throws {
    if let index = try library.record(.init(kind: summaryKind, id: orderKey(summary))) {
      guard try index == summaryRow(record) else { throw PopulationError.invalidHistory }
    } else if try library.recordRevision().isFresh || Progress.read(summary.photo, in: library)?.complete == true {
      throw PopulationError.invalidHistory
    }
  }

  package func populationSummary(id: UUID, photo: PhotoRef) async throws -> PopulationSummary {
    guard let row = try await library.record(.init(kind: Self.populationKind, id: id)),
      row.photos == [photo] else { throw PopulationError.invalidHistory }
    let summary = try Self.manifest(row).summary
    try await Self.verifyIndex(row, summary: summary, in: library)
    return summary
  }

  package typealias HistoryPage = (summaries: [PopulationSummary], unavailable: Int, next: DrawingLibraryRecordCursor?)

  package func populationHistory(for photo: PhotoRef, limit: Int = 100,
    after cursor: DrawingLibraryRecordCursor? = nil) async throws -> HistoryPage {
    try await Self.history(photo, limit: limit, after: cursor, in: library)
  }

  private static func history(_ photo: PhotoRef, limit: Int, after cursor: DrawingLibraryRecordCursor?,
    in library: isolated DrawingLibrary) throws -> HistoryPage {
    let progress = try Progress.read(photo, in: library)
    if try !library.recordRevision().isFresh && progress?.complete != true {
      // Old UUIDs have no relationship to dates. Never claim a partial page
      // contains the newest generation, even after a new indexed publication.
      guard cursor == nil else { throw DrawingLibraryError.staleSelection }
      let old = try library.records(kind: populationKind, for: photo, limit: limit, allowOversized: true)
      guard old.next == nil && old.oversizedIDs.isEmpty else { throw StudioPopulationHistoryError.indexRequired }
      let summaries = old.entries.compactMap { try? manifest($0).summary }
        .sorted { orderKey($0).uuidString < orderKey($1).uuidString }
      return (summaries, old.entries.count - summaries.count, nil)
    }
    let page = try library.records(kind: summaryKind, for: photo, limit: limit, after: cursor, allowOversized: true)
    let summaries = page.entries.compactMap { row -> PopulationSummary? in
      guard let value = try? JSONDecoder().decode(Projection.self, from: row.payload),
        value.summary.photo == photo, row.photos == [photo], orderKey(value.summary) == row.id else { return nil }
      return value.summary
    }
    let missed = page.entries.count - summaries.count + page.oversizedIDs.count
    return (summaries, missed + (cursor == nil ? progress?.unavailable ?? 0 : 0), page.next)
  }

  /// One cancellable page per explicit request. A single commit advances the
  /// cursor with the derived rows. New births carry their own projection, so
  /// inserting before the cursor cannot hide them or restart this walk.
  package func indexPopulationHistory(for photo: PhotoRef, limit: Int = 32) async throws -> Bool {
    try await Self.indexPage(photo, limit: limit, in: library)
  }

  private static func indexPage(_ photo: PhotoRef, limit: Int, in library: isolated DrawingLibrary) throws -> Bool {
    guard (1...100).contains(limit) else { throw DrawingLibraryError.invalidQuery }
    try library.open()
    let basis = try library.recordRevision()
    let progress = try Progress.read(photo, in: library)
    if progress?.complete == true { return true }
    let page = try library.records(kind: populationKind, for: photo, limit: limit,
      resumingAfterID: progress?.last, maximumPayloadBytes: 16 << 20, allowOversized: true)
    var output = [DrawingLibraryRecord]()
    var missed = (progress?.unavailable ?? 0) + page.oversizedIDs.count
    for row in page.entries {
      try Task.checkCancellation()
      guard row.photos == [photo], let projection = try? summaryRow(row) else {
        missed += 1
        continue
      }
      if let existing = try library.record(projection.key) {
        guard existing == projection else { throw PopulationError.invalidHistory }
      } else {
        output.append(projection)
      }
    }
    let next = Progress(last: page.next?.id, unavailable: missed, complete: page.next == nil)
    let key = Progress.key(photo)
    output.append(.init(kind: key.kind, id: key.id, payload: try DrawingArtifactCoding.encoder().encode(next), photos: [photo]))
    try Task.checkCancellation()
    try library.commitRecords(output, immutableKinds: [summaryKind], ifUnchanged: basis)
    return next.complete
  }
}
