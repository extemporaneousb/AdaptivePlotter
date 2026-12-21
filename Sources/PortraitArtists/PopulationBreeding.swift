import Foundation

/// A frozen proposal set. Scoring cannot request replacement draws.
package struct PopulationBirthSlate: Sendable {
  package let candidates: [PopulationMember]
  package let slot: Int
  package let attempted, duplicates, invalid: Int
  package var refused: Int { attempted - duplicates - invalid - candidates.count }
  package var breeders: [UUID] { parents.map(\.id) }
  fileprivate let parents, references, roots, panel, reserve: [PopulationMember]
  fileprivate let study: PopulationStudy
  fileprivate let seed: UInt64
  fileprivate let killed: Set<UUID>

  package func selected(at position: Int) throws -> PopulationSearch {
    guard candidates.indices.contains(position) else { throw PopulationError.noVariation }
    var next = panel
    next[slot] = candidates[position]
    return finished(.init(seed: seed, study: study, steps: [next]))
  }

  fileprivate func finished(_ search: PopulationSearch) -> PopulationSearch {
    var result = search
    let child = search.members[slot]
    let relevant = Set(child.anchorIDs ?? [child.id])
    let population = search.members + reserve
    let kept = Set(population.flatMap { $0.anchorIDs ?? [$0.id] })
    let anchors = roots.filter { kept.contains($0.id) }
    let ordered = anchors.filter { relevant.contains($0.id) } + anchors.filter { !relevant.contains($0.id) }
    result.lineage = .init(slot: slot, anchors: ordered, eligibleIDs: population.map(\.id).filter { !killed.contains($0) },
      migrated: parents.isEmpty, sparseChoices: 0, reserve: reserve)
    return result
  }
}

extension PortraitEvolution {
  package mutating func birth(after prior: PopulationSearch, killed: Set<UUID>,
    rounds: Int, visibleIDs: [UUID]? = nil, scorer: PopulationScorer? = nil) throws
    -> (search: PopulationSearch, breeders: [UUID]) {
    let slate = try slate(after: prior, killed: killed, visibleIDs: visibleIDs)
    let ranker = scorer ?? (rounds == 0 ? .unscored : .fixed)
    let position = try ranker.winner(slate.candidates, index: index)
    let chosen = try slate.selected(at: position)
    guard rounds > 0 else { return (chosen, slate.breeders) }
    let parents = slate.parents.isEmpty ? [slate.candidates[position]] : slate.parents
    let excluded = Set((prior.population + parents).map(\.lines))
    let refined = try optimizeSlot(chosen.members, slot: slate.slot, parents: parents, anchors: slate.references,
      rounds: rounds, excluded: excluded, study: slate.study, scorer: ranker)
    return (slate.finished(refined), slate.breeders)
  }

  /// The study budget counts each draw, including invalid geometry,
  /// duplicates and failed crosses. No retry or migration draw in a trial.
  package mutating func slate(after prior: PopulationSearch, killed: Set<UUID>,
    visibleIDs: [UUID]? = nil, attempts: Int? = nil) throws -> PopulationBirthSlate {
    let panel = prior.members
    let previousSlot = prior.lineage?.slot ?? -1
    let population = prior.population
    guard !panel.isEmpty, (-1..<panel.count).contains(previousSlot),
      attempts.map({ (1...64).contains($0) }) ?? true,
      Set(population.map(\.id)).count == population.count else { throw PopulationError.invalidHistory }
    draws = Draws()
    let slot = (previousSlot + 1) % panel.count
    let live = population.filter { !killed.contains($0.id) }
    let study: PopulationStudy = prior.study.paired ? .styles : prior.study
    let reserve = prior.reserve + [panel[slot]]
    let reservedInk = Set(population.map(\.lines))
    var roots = prior.lineage?.anchors ?? prior.steps[0]
    var known = Set(roots.map(\.id))
    for member in live where member.anchorIDs == nil && known.insert(member.id).inserted {
      roots.append(member)
    }
    var chosen = [PopulationMember](), references = [PopulationMember](), candidates = [PopulationMember]()
    if live.isEmpty {
      if attempts == nil {
        let immigrant = try migrate(incumbents: panel, slot: slot, reserve: reservedInk, study: study).members[slot]
        roots.append(immigrant)
        references = [immigrant]
        candidates = [immigrant]
        if draws.attempted == 0 { draws.attempted = 1 }
      }
    } else {
      let visible = visibleIDs ?? panel.map(\.id)
      let replaced = visible.count == PopulationStudy.panelSize || visibleIDs == nil ? slot : -1
      let peerIDs = Set(visible.enumerated().compactMap { $0.offset == replaced ? nil : $0.element })
      let peers = live.filter { peerIDs.contains($0.id) }
      let explore = study == .audition && slot == PopulationStudy.panelSize - 1
      let ranked = study == .audition ? sourceOrder(live, peers: peers, explore: explore) : []
      let tries = attempts == nil ? min(8, live.count + 1) : 1
      for trial in 0..<tries {
        try Task.checkCancellation()
        let first = trial < ranked.count ? ranked[trial] : live[random.pick(live.count)]
        chosen = [first]
        if live.count > 1 {
          let others = live.filter { $0.id != first.id }
          let unlike = others.filter { $0.metrics.family != first.metrics.family }
          let options = !unlike.isEmpty && random.pick(4) != 0 ? unlike : others
          if explore, let mate = ranked.first(where: {
            $0.id != first.id && (unlike.isEmpty || $0.metrics.family != first.metrics.family)
          }) {
            chosen.append(mate)
          } else {
            chosen.append(options[random.pick(options.count)])
          }
        }
        let permitted = Set(chosen.flatMap { $0.anchorIDs ?? [$0.id] })
        references = try validatedRoots(parents: chosen, incumbents: panel, slot: slot,
          anchors: roots.filter { permitted.contains($0.id) })
        candidates = try proposals(sources: chosen, anchors: references, excluded: reservedInk,
          limit: attempts ?? 5, attempts: attempts)
        if !candidates.isEmpty { break }
      }
    }
    return .init(candidates: candidates, slot: slot, attempted: draws.attempted,
      duplicates: draws.duplicates, invalid: draws.invalid, parents: chosen, references: references,
      roots: roots, panel: panel, reserve: reserve, study: study, seed: seed, killed: killed)
  }

  /// Preserve audition diversity before ranking the offspring.
  private mutating func sourceOrder(_ live: [PopulationMember], peers: [PopulationMember],
    explore: Bool) -> [PopulationMember] {
    let counts = Dictionary(grouping: peers, by: { $0.metrics.family }).mapValues(\.count)
    var source = live
    random.shuffle(&source)
    var seen = Set<PopulationMarkSource>()
    let leaders = source.filter { seen.insert($0.metrics.family).inserted }
    let ids = Set(leaders.map(\.id))
    let sample = leaders + source.filter { !ids.contains($0.id) }.prefix(max(0, 64 - leaders.count))
    return sample.map { member in
      let family = counts[member.metrics.family, default: 0]
      let novelty = peers.map {
        explore ? member.visualDistance(to: $0) : member.inkDistance(to: $0)
      }.min() ?? 1
      let score = explore ? novelty : 0.65 * novelty - 0.6 * Double(family)
      return (member, score, family > 0)
    }.sorted { a, b in
      if a.2 != b.2 { return !a.2 }
      return a.1 > b.1
    }.map { $0.0 }
  }
}
