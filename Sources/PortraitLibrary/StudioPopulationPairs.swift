import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore

extension StudioPopulationStore {
  struct LegacyQuestions {
    let digest: ExchangeDigest
    let pairs: Set<Set<UUID>>
  }

  /// Old pair identities still prevent repeat questions. They never enter a
  /// prospective fit, including when their photo is later unexcluded.
  package func reviewedPairs(for photo: PhotoRef) async throws -> Set<Set<UUID>> {
    let legacy = try await Self.legacyQuestions(for: photo, previous: legacyPairs, in: library)
    legacyPairs = legacy
    var seen = try await StudioDecisionStore.seenPairs(for: photo, in: library)
    for review in legacy.values { seen.formUnion(review.pairs) }
    return seen
  }

  private static func legacyQuestions(for photo: PhotoRef, previous: [UUID: LegacyQuestions],
    in library: isolated DrawingLibrary) throws -> [UUID: LegacyQuestions] {
    var result = [UUID: LegacyQuestions]()
    var cursor: DrawingLibraryRecordCursor?
    repeat {
      try Task.checkCancellation()
      let page = try library.records(kind: reviewKind, for: photo, limit: 32,
        after: cursor, maximumPayloadBytes: 16 << 20)
      cursor = page.next
      for row in page.entries {
        guard row.photos == [photo] else { throw PopulationError.invalidHistory }
        let digest = ExchangeDigest.hash(row.payload)
        if let cached = previous[row.id], cached.digest == digest { result[row.id] = cached; continue }
        guard let review = try? decodeReview(row) else { throw PopulationError.invalidHistory }
        let pairs = Set(review.events.filter { $0.targets.count == 2 }.map { Set($0.targets) })
        result[row.id] = .init(digest: digest, pairs: pairs)
      }
    } while cursor != nil
    return result
  }
}
