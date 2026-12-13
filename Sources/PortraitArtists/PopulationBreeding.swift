import Foundation

extension PortraitEvolution {
  /// Positions are a viewport. Every non-killed individual, including those
  /// displaced from the viewport, is eligible for sexual reproduction.
  package mutating func birth(after prior: PopulationSearch, killed: Set<UUID>,
    rounds: Int, sparseChoices: Int) throws -> (search: PopulationSearch, breeders: [UUID]) {
    let panel = prior.members
    guard !panel.isEmpty else { throw PopulationError.noLines }
    let slot = ((prior.lineage?.slot ?? -1) + 1) % panel.count
    let live = prior.population.filter { !killed.contains($0.id) }
    var reserve = prior.reserve
    var roots = prior.lineage?.anchors ?? prior.steps[0]
    // An older scored panel had no ancestry baseline. Its reviewed specimens
    // are the earliest reliable reference in that case.
    var known = Set(roots.map(\.id))
    for member in live where member.anchorIDs == nil && known.insert(member.id).inserted {
      roots.append(member)
    }
    var result: PopulationSearch
    var chosen = [PopulationMember]()
    if live.isEmpty {
      result = try migrate(incumbents: panel, slot: slot, rounds: rounds)
      roots = [result.steps[0][slot]]
      reserve.removeAll()
    } else {
      if !killed.contains(panel[slot].id) { reserve.append(panel[slot]) }
      // Draw without replacement. Prefer an unlike mark vocabulary for
      // the second source but do not make all same-style matings impossible.
      let previous = Set(live.map(\.lines))
      var found: PopulationSearch?
      for _ in 0..<min(8, live.count + 1) {
        try Task.checkCancellation()
        let first = live[pickIndex(live.count)]
        chosen = [first]
        if live.count > 1 {
          let others = live.filter { $0.id != first.id }
          let unlike = others.filter { $0.metrics.family != first.metrics.family }
          let options = !unlike.isEmpty && pickIndex(4) != 0 ? unlike : others
          chosen.append(options[pickIndex(options.count)])
        }
        // Only repeated independent human choices may establish a lighter
        // baseline. Automatic survival, skipping and the timer never do this.
        let reset = sparseChoices >= 3
        let permitted = Set(chosen.flatMap { $0.anchorIDs ?? [$0.id] })
        let references = reset ? chosen : roots.filter { permitted.contains($0.id) }
        do {
          let trial = try evolve(parents: chosen, rounds: rounds, incumbents: panel, slot: slot, anchors: references)
          guard !previous.contains(trial.members[slot].lines) else { continue }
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
}
