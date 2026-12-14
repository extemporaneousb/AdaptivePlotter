import Foundation

/// All artists contribute to one population of strokes. No operator here
/// decodes an image, runs a detector, or calls a vectorizer.
package struct PortraitEvolution {
  let index: PopulationIndex
  var random: PopulationRandom
  let seed: UInt64
  let preference: PortraitPreference?
  // A scoring run often revisits the same root over several rounds. Reuse
  // its crop-local footprint and neighborhood instead of scanning the bank.
  var support = [UUID: MutationSupport]()

  package init(index: PopulationIndex, seed: UInt64, preference: PortraitPreference? = nil) {
    self.preference = preference
    self.index = index
    self.seed = seed
    random = PopulationRandom(state: seed)
  }

  package mutating func evolve(parents: [PopulationMember], rounds: Int = 0,
    incumbents: [PopulationMember], slot: Int = 0, anchors: [PopulationMember] = [],
    reserve: Set<[Int]> = [], study: PopulationStudy = .styles) throws -> PopulationSearch {
    try validate(incumbents: incumbents, slot: slot)
    guard !parents.isEmpty else { throw PopulationError.noParent }
    guard Set(parents.map(\.id)).count == parents.count else { throw PopulationError.invalidHistory }

    // Every recorded root must be available, unless the caller explicitly
    // supplies the selected specimen itself as the new structural baseline.
    let offered = Set(anchors.map(\.id))
    var required = Set<UUID>()
    for parent in parents {
      if offered.contains(parent.id) || parent.anchorIDs == nil { required.insert(parent.id) }
      else if let ids = parent.anchorIDs, !ids.isEmpty { required.formUnion(ids) }
      else { throw PopulationError.invalidHistory }
    }
    let roots = (anchors.isEmpty ? parents : anchors).filter { required.contains($0.id) }
    guard roots.count == required.count, Set(roots.map(\.id)) == required else {
      throw PopulationError.invalidHistory
    }
    for member in parents + roots { _ = try index.checkedPaths(for: member) }
    let excluded = reserve.union((incumbents + parents).map(\.lines))
    let guided = rounds > 0 && preference?.isTrained == true
    let options = try proposals(sources: parents, anchors: roots, excluded: excluded, limit: guided ? 5 : 1)
    guard let first = options.first else { throw PopulationError.noVariation }
    let child = options.dropFirst().reduce(first) { better($1, than: $0) ? $1 : $0 }
    var panel = incumbents
    panel[slot] = child
    return try optimizeSlot(panel, slot: slot, parents: parents, anchors: roots,
      rounds: rounds, excluded: excluded, study: study)
  }

  /// Migration explicitly admits a new founder from the frozen crop bank.
  /// Ordinary reproduction below remains closed to selected founder families.
  package mutating func migrate(incumbents: [PopulationMember], slot: Int, rounds: Int = 0,
    reserve: Set<[Int]> = [], study: PopulationStudy = .styles) throws -> PopulationSearch {
    try validate(incumbents: incumbents, slot: slot)
    // A recipe offered by several studies gets one chance at migration.
    var seen = Set<[Int]>()
    var founders = try migrationFounders().filter { seen.insert($0.lines).inserted }
    if founders.contains(where: { $0.lines.count >= 3 }) { founders.removeAll { $0.lines.count < 3 } }
    let excluded = reserve.union(incumbents.map(\.lines))
    var choices = founders.filter { !excluded.contains($0.lines) }
    if choices.isEmpty {
      for founder in founders {
        let variants = try proposals(sources: [founder], anchors: [founder], excluded: excluded, limit: 2)
        choices += variants.filter { seen.insert($0.lines).inserted }
      }
    }
    guard !choices.isEmpty else { throw PopulationError.noVariation }
    random.shuffle(&choices)
    var chosen = choices[0]
    if choices.count > 1, let preference {
      let first = preference.proposalProbability(chosen.metrics, over: choices[1].metrics)
      if random.value(0, 1) > first { chosen = choices[1] }
    }
    // This new source is persisted in the first step, even if later rounds
    // replace it. Future ticks must retain this fixed root rather than ratchet
    // structural bounds around each surviving child.
    chosen = .init(id: chosen.id, name: chosen.name, lines: chosen.lines, parents: [],
      metrics: chosen.metrics, anchorIDs: [chosen.id])
    var panel = incumbents
    panel[slot] = chosen
    return try optimizeSlot(panel, slot: slot, parents: [chosen], anchors: [chosen],
      rounds: rounds, excluded: excluded, study: study)
  }

  private func validate(incumbents: [PopulationMember], slot: Int) throws {
    guard !index.historical else { throw PopulationError.archived }
    guard incumbents.indices.contains(slot), incumbents.allSatisfy({ $0.valid(in: index) }) else {
      throw PopulationError.invalidHistory
    }
  }

  private func better(_ a: PopulationMember, than b: PopulationMember) -> Bool {
    let sa = preference?.selectionScore(a.metrics) ?? a.metrics.score
    let sb = preference?.selectionScore(b.metrics) ?? b.metrics.score
    return sa == sb ? a.metrics.score > b.metrics.score : sa > sb
  }

  private mutating func optimizeSlot(_ initial: [PopulationMember], slot: Int, parents: [PopulationMember],
    anchors: [PopulationMember], rounds: Int, excluded: Set<[Int]>, study: PopulationStudy) throws -> PopulationSearch {
    var history = [initial]
    for _ in 0..<max(0, min(5, rounds)) {
      var panel = history.last!
      let current = panel[slot]
      let sources = [current] + parents.filter { $0.id != current.id }
      let options = try proposals(sources: sources, anchors: anchors, excluded: excluded, limit: 8)
      // The current candidate competes only with its own permitted descendants.
      // Unselected incumbents neither breed nor enter this comparison.
      panel[slot] = options.reduce(current) { better($1, than: $0) ? $1 : $0 }
      history.append(panel)
    }
    return .init(seed: seed, study: study, steps: history, preference: rounds > 0 ? preference : nil)
  }

  /// Starting styles retain a separate search lineage per original slot. A
  /// learned sparsity preference cannot replace every founder with one style.
  package mutating func scoreFounders(_ initial: [PopulationMember], study: PopulationStudy, rounds: Int) throws -> PopulationSearch {
    var history = [initial]
    for _ in 0..<max(0, min(5, rounds)) {
      var panel = history.last!
      for slot in panel.indices {
        let current = panel[slot], root = initial[slot]
        let excluded = Set(panel.map(\.lines))
        let options = try proposals(sources: [current], anchors: [root], excluded: excluded, limit: 6)
        var chosen = options.reduce(current) { better($1, than: $0) ? $1 : $0 }
        // This is still the named founder's in-family exploration.
        if chosen.id != current.id {
          chosen = .init(id: chosen.id, name: root.name, lines: chosen.lines, parents: chosen.parents,
            metrics: chosen.metrics, anchorIDs: chosen.anchorIDs)
        }
        panel[slot] = chosen
      }
      history.append(panel)
    }
    return .init(seed: seed, study: study, steps: history, preference: rounds > 0 ? preference : nil)
  }
}

struct PopulationRandom {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9e3779b97f4a7c15
    var value = state
    value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
    value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
    return value ^ (value >> 31)
  }
  mutating func shuffle<T>(_ values: inout [T]) {
    for i in stride(from: values.count - 1, through: 1, by: -1) {
      values.swapAt(i, pick(i + 1))
    }
  }
  mutating func pick(_ n: Int) -> Int { Int(next() % UInt64(n)) }
  mutating func value(_ low: Double, _ high: Double) -> Double {
    low + Double(next() >> 11) / 9007199254740992 * (high - low)
  }
}
