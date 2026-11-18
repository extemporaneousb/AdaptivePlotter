import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
import DrawingLibrary

extension FlowPortfolioStore {
  @discardableResult package func presentRanking(scope: FlowRankingScope, count: Int = 6,
    seed: UInt64) async throws -> FlowPortfolioPresentation {
    guard (2...24).contains(count) else { throw FlowPortfolioError.invalid("Ranking sets contain two to twenty-four drawings.") }
    let permitted: [FlowPortfolioCandidate]
    switch scope {
    case .portfolio: permitted = state.candidates
    case .candidate(let id): permitted = [try candidate(id)]
    case .source(let id):
      _ = try source(id)
      let aliases = state.photoSourceIDs(for: id)
      permitted = state.candidates.filter { aliases.contains($0.sourceID) }
    case .round(let id): _ = try round(id); permitted = state.candidates.filter { $0.roundID == id }
    }
    var items: [FlowPortfolioPresentationItem] = []
    let sourceIDs = Set(state.sources.filter { !$0.excluded }.map(\.id))
    let revisions = Dictionary(grouping: state.pruneRevisions, by: \.candidateID)
    for candidate in permitted where !candidate.excluded && sourceIDs.contains(candidate.sourceID) {
      do {
        items.append(.init(id: candidate.id, candidateID: candidate.id, revisionID: nil, sourceID: candidate.sourceID, removedIndices: []))
      }
      for edit in revisions[candidate.id] ?? [] {
        do {
          items.append(.init(id: edit.id, candidateID: candidate.id, revisionID: edit.id, sourceID: candidate.sourceID, removedIndices: edit.removedIndices))
        }
      }
    }
    guard items.count >= 2 else { throw FlowPortfolioError.unavailable("Create at least two distinct drawing versions before ranking.") }
    var random = FlowPortfolioRandom(state: seed)
    for index in stride(from: items.count - 1, through: 1, by: -1) {
      items.swapAt(index, Int(random.next() % UInt64(index + 1)))
    }
    if count == 2 {
      func pairKey(_ a: String, _ b: String) -> String { [a, b].sorted().joined(separator: "::") }
      let presentations = Dictionary(uniqueKeysWithValues: state.presentations.map { ($0.id, $0) })
      var reviewed = Set<String>()
      for rank in state.latestRankings {
        guard let shown = presentations[rank.presentationID] else { continue }
        let ranked = rank.skipped || rank.neither ? Set(shown.items.map(\.id)) : Set(rank.orderedGroups.flatMap { $0 })
        let versions = shown.items.filter { ranked.contains($0.id) }.map { $0.id.uuidString }
        for a in versions.indices { for b in versions.indices where b > a { reviewed.insert(pairKey(versions[a], versions[b])) } }
      }
      var pair: [FlowPortfolioPresentationItem]?
      search: for a in items.indices { for b in items.indices where b > a {
        if !reviewed.contains(pairKey(items[a].id.uuidString, items[b].id.uuidString)) {
          pair = [items[a], items[b]]; break search
        }
      } }
      guard let pair else { throw FlowPortfolioError.unavailable("Every available pair here has a current ranking. Reopen a previous comparison to revise it, or create another drawing version.") }
      items = pair
    }
    let presentation = FlowPortfolioPresentation(id: UUID(), createdAt: Date(), scope: scope,
      seed: seed, items: Array(items.prefix(count)))
    var next = state; next.presentations.append(presentation); next.currentPresentationID = presentation.id
    try await commit(next)
    return presentation
  }

  /// Freeze the actual current panel: one latest displayed version per included
  /// candidate. Historical intermediate masks belong to the random version flow.
  @discardableResult package func presentRoundRanking(_ roundID: UUID, seed: UInt64) async throws -> FlowPortfolioPresentation {
    let round = try round(roundID)
    let order = round.displayedCandidateIDs.isEmpty ? round.candidateIDs : round.displayedCandidateIDs
    let values = Dictionary(uniqueKeysWithValues: state.candidates.map { ($0.id, $0) })
    let includedSources = Set(state.sources.filter { !$0.excluded }.map(\.id))
    var items: [FlowPortfolioPresentationItem] = order.compactMap { id in
      guard let candidate = values[id], !candidate.excluded, includedSources.contains(candidate.sourceID) else { return nil }
      let revision = state.latestPrune(candidateID: id)
      return .init(id: revision?.id ?? id, candidateID: id, revisionID: revision?.id,
        sourceID: candidate.sourceID, removedIndices: revision?.removedIndices ?? [])
    }
    guard items.count >= 2 else { throw FlowPortfolioError.unavailable("The current panel needs at least two included drawings to compare.") }
    var random = FlowPortfolioRandom(state: seed)
    for index in stride(from: items.count - 1, through: 1, by: -1) { items.swapAt(index, Int(random.next() % UInt64(index + 1))) }
    let presentation = FlowPortfolioPresentation(id: UUID(), createdAt: Date(), scope: .round(roundID), seed: seed, items: items)
    var next = state; next.presentations.append(presentation); next.currentPresentationID = presentation.id
    try await commit(next)
    return presentation
  }

  package func selectPresentation(_ id: UUID) async throws {
    guard state.presentations.contains(where: { $0.id == id }) else { throw FlowPortfolioError.unavailable("Ranking presentation is unavailable.") }
    var next = state; next.currentPresentationID = id
    try await commit(next)
  }

  @discardableResult package func recordRanking(presentationID: UUID, orderedGroups: [[UUID]],
    skipped: Bool = false, neither: Bool = false) async throws -> FlowPortfolioRanking {
    guard let presentation = state.presentations.first(where: { $0.id == presentationID }) else {
      throw FlowPortfolioError.invalid("The exact ranking presentation is unavailable.")
    }
    let flat = orderedGroups.flatMap { $0 }, available = Set(presentation.items.map(\.id))
    guard orderedGroups.allSatisfy({ !$0.isEmpty }), Set(flat).count == flat.count,
      Set(flat).isSubset(of: available), !(skipped && neither),
      (!(skipped || neither) || flat.isEmpty) else {
      throw FlowPortfolioError.invalid("Ranks must name each presented item at most once; unranked stays unknown.")
    }
    let ranking = FlowPortfolioRanking(id: UUID(), createdAt: Date(), presentationID: presentationID,
      orderedGroups: orderedGroups, skipped: skipped, neither: neither,
      supersedesID: state.rankings.last(where: { $0.presentationID == presentationID })?.id)
    for item in presentation.items {
      _ = try await featureCapsule(candidateID: item.candidateID)
      if let revision = item.revisionID { _ = try await featureCapsule(candidateID: item.candidateID, revisionID: revision) }
    }
    var next = state; next.rankings.append(ranking); next.currentPresentationID = presentationID
    try await commit(next)
    return ranking
  }
}

private struct FlowPortfolioRandom {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9e3779b97f4a7c15
    var value = state; value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
    value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
    return value ^ (value >> 31)
  }
}
