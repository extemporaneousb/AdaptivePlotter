import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore

/// Only the derived model and identities of its inputs survive a read. A birth
/// creates a new review, but an unanswered panel must not trigger a refit.
struct PopulationTrainingCache {
  let inputs: [UUID: ExchangeDigest]
  let fit: PortraitPreference
}

// Decoding all feature dictionaries for every unanswered birth makes automatic
// play progressively more expensive. Decode the full evidence only on a miss.
private struct PopulationBallot: Decodable {
  let round: UUID
  let events: [PopulationDecision]
}

extension FlowPortfolioStore {
  package func populationPreference() async throws -> PortraitPreference {
    try await populationTraining().fit
  }

  /// Questions are deduplicated by member identity, including after branching,
  /// relaunch and exclusion. Only explicit judgments on included photos train.
  package func populationTraining(for photo: PhotoRef? = nil) async throws
    -> (fit: PortraitPreference, seen: Set<Set<UUID>>, excluded: Bool) {
    let (rows, metadata) = try await Self.trainingRows(in: library, including: photo)
    let excluded = photo.flatMap { metadata[$0]?.excluded } ?? false
    var seen = Set<Set<UUID>>()
    var inputs = [UUID: ExchangeDigest]()
    let decoder = JSONDecoder()
    for row in rows {
      try Task.checkCancellation()
      guard row.photos.count == 1, let photo = row.photos.first, let info = metadata[photo] else {
        throw PopulationError.invalidHistory
      }
      let ballot: PopulationBallot
      if info.excluded {
        // An unavailable excluded record cannot block training on other photos.
        guard let excluded = try? decoder.decode(PopulationBallot.self, from: row.payload), excluded.round == row.id else { continue }
        ballot = excluded
      } else {
        ballot = try decoder.decode(PopulationBallot.self, from: row.payload)
        guard ballot.round == row.id else { throw PopulationError.invalidHistory }
      }
      for event in ballot.events where event.targets.count == 2 { seen.insert(Set(event.targets)) }
      guard !info.excluded, ballot.events.contains(where: { $0.vote != .skip && $0.vote != .save }) else { continue }
      inputs[row.id] = .hash(row.payload)
    }
    if let cache = populationTrainingCache, cache.inputs == inputs { return (cache.fit, seen, excluded) }
    let included = try rows.filter { inputs[$0.id] != nil }.map(Self.decodeReview)
    let fit = try PortraitPreference(PopulationReview.observations(from: included))
    populationTrainingCache = .init(inputs: inputs, fit: fit)
    return (fit, seen, excluded)
  }

  // One actor turn prevents a metadata edit between reading reviews and their
  // exclusions. No search assets, line pools or image data enter this path.
  private static func trainingRows(in library: isolated DrawingLibrary, including photo: PhotoRef?) throws
    -> ([DrawingLibraryRecord], [PhotoRef: DrawingLibraryPhotoMetadata]) {
    // The same feature tile can be an eye in one portrait and a wall in
    // another. Keep on-screen fits photo-local. Nil remains the offline report.
    let rows = try library.records(kind: reviewKind).filter { row in
      photo.map { row.photos.contains($0) } ?? true
    }
    var requested = Set(rows.flatMap(\.photos))
    if let photo { requested.insert(photo) }
    let photos = Array(requested)
    var metadata = [PhotoRef: DrawingLibraryPhotoMetadata]()
    for first in stride(from: 0, to: photos.count, by: 10_000) {
      let page = photos[first..<min(first + 10_000, photos.count)]
      metadata.merge(try library.photoMetadata(Array(page))) { first, _ in first }
    }
    return (rows, metadata)
  }
}
