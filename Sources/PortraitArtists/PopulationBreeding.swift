import Foundation

extension PortraitEvolution {
  /// Positions are a viewport. Every non-killed individual, including those
  /// displaced from the viewport, is eligible for sexual reproduction.
  package mutating func birth(after prior: PopulationSearch, killed: Set<UUID>,
    rounds: Int, sparseChoices: Int, visibleIDs: [UUID]? = nil) throws -> (search: PopulationSearch, breeders: [UUID]) {
    let panel = prior.members
    guard !panel.isEmpty else { throw PopulationError.noLines }
    let previousSlot = prior.lineage?.slot ?? -1
    let population = prior.population
    guard (-1..<panel.count).contains(previousSlot), sparseChoices >= 0,
      Set(population.map(\.id)).count == population.count else { throw PopulationError.invalidHistory }
    let slot = (previousSlot + 1) % panel.count
    let live = population.filter { !killed.contains($0.id) }
    // A controlled pair ceases to be a controlled comparison after mating.
    let study: PopulationStudy = prior.study.paired ? .styles : prior.study
    var reserve = prior.reserve
    let reservedInk = Set(reserve.map(\.lines))
    var roots = prior.lineage?.anchors ?? prior.steps[0]
    // An older scored panel had no ancestry baseline. Its reviewed specimens
    // are the earliest reliable reference in that case.
    var known = Set(roots.map(\.id))
    for member in live where member.anchorIDs == nil && known.insert(member.id).inserted {
      roots.append(member)
    }
    // A rejection hides a specimen. Keep its identity and stroke set in
    // history for undo and duplicate exclusion, even across migration.
    reserve.append(panel[slot])
    var result: PopulationSearch
    var chosen = [PopulationMember]()
    if live.isEmpty {
      result = try migrate(incumbents: panel, slot: slot, rounds: rounds, reserve: reservedInk, study: study)
      roots.append(result.steps[0][slot])
    } else {
      // Draw without replacement. Prefer an unlike mark vocabulary for
      // the second source but do not make all same-style matings impossible.
      var found: PopulationSearch?
      let fit = rounds > 0 && preference?.isTrained == true ? preference : nil
      // The operator can rotate or refill cards without rewriting history.
      // Compare against the cards that will remain visible after this birth.
      let visible = visibleIDs ?? panel.map(\.id)
      let replaced = visible.count == PopulationStudy.panelSize || visibleIDs == nil ? slot : -1
      let peerIDs = Set(visible.enumerated().compactMap { $0.offset == replaced ? nil : $0.element })
      let peers = live.filter { peerIDs.contains($0.id) }
      // One exploratory position keeps alternative ink distributions
      // reachable even when the same favorite wins many comparisons.
      let explore = study == .audition && slot == PopulationStudy.panelSize - 1
      var ranked = [PopulationMember]()
      if fit != nil || study == .audition {
        ranked = sourceOrder(live, peers: peers, fit: fit, slot: slot, explore: explore)
      }
      for trialIndex in 0..<min(8, live.count + 1) {
        try Task.checkCancellation()
        let first = trialIndex < ranked.count ? ranked[trialIndex] : live[random.pick(live.count)]
        chosen = [first]
        if live.count > 1 {
          let others = live.filter { $0.id != first.id }
          let unlike = others.filter { $0.metrics.family != first.metrics.family }
          let options = !unlike.isEmpty && random.pick(4) != 0 ? unlike : others
          if fit != nil || explore, let mate = ranked.first(where: { member in
            member.id != first.id && (unlike.isEmpty || member.metrics.family != first.metrics.family)
          }), explore || random.pick(3) != 0 {
            chosen.append(mate)
          } else {
            chosen.append(options[random.pick(options.count)])
          }
        }
        // Only repeated independent human choices may establish a lighter
        // baseline. Automatic survival, skipping and the timer never do this.
        let reset = sparseChoices >= 3
        let permitted = Set(chosen.flatMap { $0.anchorIDs ?? [$0.id] })
        let references = reset ? chosen : roots.filter { permitted.contains($0.id) }
        do {
          let trial = try evolve(parents: chosen, rounds: rounds, incumbents: panel, slot: slot,
            anchors: references, reserve: reservedInk, study: study)
          if reset {
            for m in chosen where known.insert(m.id).inserted { roots.append(m) }
          }
          found = trial
          break
        } catch PopulationError.noVariation { continue }
      }
      guard let found else { throw PopulationError.noVariation }
      result = found
    }
    let child = result.members[slot]
    let relevant = Set(child.anchorIDs ?? [child.id])
    let kept = Set((result.members + reserve).flatMap { $0.anchorIDs ?? [$0.id] })
    roots = roots.filter { kept.contains($0.id) }
    roots = roots.filter { relevant.contains($0.id) } + roots.filter { !relevant.contains($0.id) }
    let ids = (result.members + reserve).map(\.id).filter { !killed.contains($0) }
    result.lineage = .init(slot: slot, anchors: roots, eligibleIDs: ids, migrated: live.isEmpty,
      sparseChoices: live.isEmpty || sparseChoices >= 3 ? 0 : sparseChoices, reserve: reserve)
    return (result, chosen.map(\.id))
  }

  /// Two slots favor the best live utility. The other four protect style
  /// coverage and penalize near-copies of ink still on the panel. Rank only
  /// a bounded sample plus one elite per family as the archive grows.
  private mutating func sourceOrder(_ live: [PopulationMember], peers: [PopulationMember],
    fit: PortraitPreference?, slot: Int, explore: Bool) -> [PopulationMember] {
    let counts = Dictionary(grouping: peers, by: { $0.metrics.family }).mapValues(\.count)
    var scored = live.map { ($0, fit?.utility($0.metrics) ?? 0) }
    random.shuffle(&scored)
    if scored.count > 64 {
      var best = [PopulationArtist: Double]()
      for (member, value) in scored { best[member.metrics.family] = max(value, best[member.metrics.family] ?? value) }
      var seen = Set<PopulationArtist>()
      let leaders = scored.filter { member, value in
        best[member.metrics.family] == value && seen.insert(member.metrics.family).inserted
      }
      let ids = Set(leaders.map { $0.0.id })
      scored = leaders + scored.filter { !ids.contains($0.0.id) }.prefix(max(0, 64 - leaders.count))
    }
    let elite = fit != nil && slot.isMultiple(of: 3)
    let ranked = scored.map { member, utility in
      let family = counts[member.metrics.family, default: 0]
      let novelty = peers.map {
        explore ? member.visualDistance(to: $0) : member.inkDistance(to: $0)
      }.min() ?? 1
      let score = explore ? novelty
        : utility + (elite ? 0.04 : 0.65) * novelty - (elite ? 0 : 0.6 * Double(family))
      return (member, score, !elite && family > 0)
    }.sorted { a, b in
      if a.2 != b.2 { return !a.2 }
      return a.1 > b.1
    }
    return ranked.map { $0.0 }
  }
}
