import Foundation

extension PortraitEvolution {
  /// Positions are a viewport. Every non-killed individual, including those
  /// displaced from the viewport, is eligible for sexual reproduction.
  package mutating func birth(after prior: PopulationSearch, killed: Set<UUID>,
    rounds: Int, sparseChoices: Int) throws -> (search: PopulationSearch, breeders: [UUID]) {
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
    var result: PopulationSearch
    var chosen = [PopulationMember]()
    if live.isEmpty {
      result = try migrate(incumbents: panel, slot: slot, rounds: rounds, reserve: reservedInk, study: study)
      // A killed specimen can still be restored from a visible slot. Preserve
      // its fixed references so Undo never strands an orphaned descendant.
      let retainedIDs = Set(result.members.flatMap { $0.anchorIDs ?? [] })
      roots = [result.steps[0][slot]] + roots.filter { retainedIDs.contains($0.id) }
      reserve.removeAll()
    } else {
      if !killed.contains(panel[slot].id) { reserve.append(panel[slot]) }
      // Draw without replacement. Prefer an unlike mark vocabulary for
      // the second source but do not make all same-style matings impossible.
      var found: PopulationSearch?
      for _ in 0..<min(8, live.count + 1) {
        try Task.checkCancellation()
        let first = live[random.pick(live.count)]
        chosen = [first]
        if live.count > 1 {
          let others = live.filter { $0.id != first.id }
          let unlike = others.filter { $0.metrics.family != first.metrics.family }
          let options = !unlike.isEmpty && random.pick(4) != 0 ? unlike : others
          chosen.append(options[random.pick(options.count)])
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
}
