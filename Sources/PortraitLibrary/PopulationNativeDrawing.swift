import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore

package enum PopulationNativeDrawing {
  package typealias Draft = StudioArtistDraft<PopulationNativeProducer.Evidence>

  /// Comparison and Save share this exact materialization. No retention is
  /// prepared until the caller expressly chooses to publish the member.
  package static func draft(in library: DrawingLibrary, record: PopulationRecord, member: PopulationMember,
    source: Data, style: StrokeStyle, nominalPenWidthMM: Double? = nil, budget: ArtistBudget = .standard,
    attempt: ArtistAttempt = .replay, host: ArtistHost = .shared, capture: ArtistCapture? = nil) async throws -> Draft {
    // Only a comparison may materialize an unchanged historical anchor.
    // A selection for retention still has to belong to this population.
    let roster: [PopulationMember]
    switch attempt {
    case .replay: roster = record.search.population
    case .sample: roster = record.search.reviewable
    }
    guard roster.first(where: { $0.id == member.id }) == member else {
      throw PopulationError.invalidHistory
    }
    let original = try await library.photo(record.summary.photo)
    let provenance = try record.provenance(member, style: style, nominalPenWidthMM: nominalPenWidthMM)
    return try await StudioArtists.population.make(host: host).produce(photo: original, source: source,
      pool: record.pool, index: record.index, provenance: provenance, budget: budget, attempt: attempt, capture: capture)
  }

  package static func prepare(in library: DrawingLibrary, draft: Draft, title: String)
    async throws -> DrawingLibraryPreparedRetention {
    try Task.checkCancellation()
    guard let input = draft.pendingInput else { throw PopulationError.invalidHistory }
    return try await library.prepareRetention(draft.drawing, title: title, reason: "population-selection",
      closure: .init(input: input), intent: .init(id: draft.artifacts.candidateID))
  }
}
