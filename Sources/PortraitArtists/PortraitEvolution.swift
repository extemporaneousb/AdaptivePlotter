import Foundation

/// All artists contribute to one population of strokes. No operator here
/// decodes an image, runs a detector, or calls a vectorizer.
package struct PortraitEvolution {
  private let index: PopulationIndex
  private var random: Seeded
  private let seed: UInt64
  private let count = 6
  mutating func pickIndex(_ count: Int) -> Int { random.pick(count) }
  private let preference: PortraitPreference?

  package init(index: PopulationIndex, seed: UInt64, preference: PortraitPreference? = nil) {
    self.preference = preference
    self.index = index
    self.seed = seed
    random = Seeded(state: seed)
  }

  package mutating func start(study: PopulationStudy, rounds: Int = 0) throws -> PopulationSearch {
    guard !index.historical else { throw PopulationError.archived }
    if study == .flowVariants || study == .models {
      return try scoreFounders(index.studyFounders(study), study: study, rounds: rounds)
    }
    var panel = [PopulationMember]()
    let scale = random.value(0.90, 1.04)
    for artist in index.families where PopulationArtist.active.contains(artist) {
      let ids = index.lines.indices.filter { i in
        let line = index.lines[i]
        return line.artist == artist && line.mark.rank < artist.fraction(in: line.mark.region) * scale
      }
      if artist == .tone {
        // Tonal streamlines alone carry little structure. Retain observed
        // features and the strongest silhouette before adding compatible tone.
        let skeleton = index.lines.indices.filter {
          let line = index.lines[$0]
          return line.artist == .flow && line.mark.rank < (line.mark.region == .features ? 0.83 : 0.18)
        }
        if !skeleton.isEmpty, !ids.isEmpty {
          append(index.compatible(skeleton + ids), to: &panel, named: "Flow + tone")
        }
      } else {
        append(ids, to: &panel, named: artist.title)
      }
    }
    if study.paired {
      guard index.featureCells > 0 else { throw PopulationError.noFace }
      let paired = try pairs(study, from: panel)
      return .init(seed: seed, study: study, steps: [paired])
    }
    // Start with actual Flow evidence at the eyes, mouth and any rims.
    // Fill uncovered areas with whole contour or sketch strokes. Prefer a new
    // cell over yet another line along an already represented structure.
    let traced = index.lines.indices.filter {
      let l = index.lines[$0]
      return l.artist == .flow && (l.mark.region == .features || l.mark.rank < 0.12)
    }
    let boundaries = index.lines.indices.filter {
      let l = index.lines[$0]
      return l.artist == .contour || l.artist == .sketch
    }.sorted {
      let a = index.lines[$0], b = index.lines[$1]
      let sa = a.mark.salience * min(1, a.length * 10)
      let sb = b.mark.salience * min(1, b.length * 10)
      return sa == sb ? $0 < $1 : sa > sb
    }
    func coverage(_ prefix: [Int], budget: Int) -> [Int] {
      var chosen = prefix
      var visits = [Int](repeating: 0, count: 144)
      func visit(_ id: Int) {
        for sample in index.lines[id].footprint { visits[sample.cell] += 1 }
      }
      for id in prefix { visit(id) }
      for id in boundaries where chosen.count < prefix.count + budget {
        let line = index.lines[id]
        let maxVisits = line.mark.region == .features ? 2 : 1
        guard line.footprint.contains(where: { visits[$0.cell] < maxVisits }) else { continue }
        chosen.append(id)
        visit(id)
      }
      return index.compatible(chosen)
    }
    append(coverage([], budget: 95), to: &panel, named: "Contour coverage")
    append(coverage(traced, budget: 48), to: &panel, named: "Flow + coverage")
    guard !panel.isEmpty else { throw PopulationError.noLines }
    // All current styles fit. Once the catalog grows, sample before limiting
    // the visible panel so late registrations can still be founders.
    if panel.contains(where: { $0.lines.count >= 3 }) { panel.removeAll { $0.lines.count < 3 } }
    if panel.count > count {
      random.shuffle(&panel)
      panel = Array(panel.prefix(count))
    }
    if panel.count < count {
      let founders = panel
      for founder in founders where panel.count < count {
        let children = try proposals(sources: [founder], anchors: [founder],
          excluded: Set(panel.map(\.lines)), limit: count - panel.count)
        panel.append(contentsOf: children)
      }
    }
    guard panel.count >= 2 else { throw PopulationError.noLines }
    return try scoreFounders(panel, study: .styles, rounds: rounds)
  }

  package mutating func evolve(parents: [PopulationMember], rounds: Int = 0,
    incumbents: [PopulationMember], slot: Int = 0, anchors: [PopulationMember] = []) throws -> PopulationSearch {
    guard !index.historical else { throw PopulationError.archived }
    guard !parents.isEmpty else { throw PopulationError.noParent }
    guard parents.allSatisfy({ $0.valid(in: index) }) else { throw PopulationError.invalidHistory }
    return try replace(parents: parents, incumbents: incumbents, slot: slot, anchors: anchors, rounds: rounds)
  }

  /// Migration explicitly admits a new founder from the frozen crop bank.
  /// Ordinary reproduction below remains closed to selected founder families.
  package mutating func migrate(incumbents: [PopulationMember], slot: Int, rounds: Int = 0) throws -> PopulationSearch {
    try validate(incumbents: incumbents, slot: slot)
    var founders = try start(study: .styles).members
    for study in [PopulationStudy.flowVariants, .models] where PopulationArtist.sources(for: study).allSatisfy(index.families.contains) {
      founders += try index.studyFounders(study)
    }
    if founders.contains(where: { $0.lines.count >= 3 }) { founders.removeAll { $0.lines.count < 3 } }
    let excluded = Set(incumbents.map(\.lines))
    var choices = founders.filter { !excluded.contains($0.lines) }
    if choices.isEmpty {
      for founder in founders {
        choices += try proposals(sources: [founder], anchors: [founder], excluded: excluded, limit: 2)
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
    return try optimizeSlot(panel, slot: slot, parents: [chosen], anchors: [chosen], rounds: rounds)
  }

  private func validate(incumbents: [PopulationMember], slot: Int) throws {
    guard !index.historical else { throw PopulationError.archived }
    guard incumbents.indices.contains(slot), incumbents.allSatisfy({ $0.valid(in: index) }) else {
      throw PopulationError.invalidHistory
    }
  }

  private mutating func replace(parents: [PopulationMember], incumbents: [PopulationMember], slot: Int,
    anchors: [PopulationMember], rounds: Int) throws -> PopulationSearch {
    try validate(incumbents: incumbents, slot: slot)
    // A descendant with recorded roots cannot silently use itself as a fresh
    // root just because a caller omitted the immutable reference specimens.
    guard !anchors.isEmpty || parents.allSatisfy({ ($0.anchorIDs ?? []).isEmpty }) else {
      throw PopulationError.invalidHistory
    }
    let roots = anchors.isEmpty ? parents : anchors.filter { anchor in
      parents.contains { $0.id == anchor.id || ($0.anchorIDs ?? []).contains(anchor.id) || $0.parents.contains(anchor.id) }
    }
    guard !roots.isEmpty, roots.allSatisfy({ $0.valid(in: index) }) else { throw PopulationError.invalidHistory }
    for member in parents + roots { _ = try index.checkedPaths(for: member) }
    let excluded = Set((incumbents + parents).map(\.lines))
    let options = try proposals(sources: parents, anchors: roots, excluded: excluded, limit: 1)
    guard let child = options.first else { throw PopulationError.noVariation }
    var panel = incumbents
    panel[slot] = child
    return try optimizeSlot(panel, slot: slot, parents: parents, anchors: roots, rounds: rounds)
  }

  private func better(_ a: PopulationMember, than b: PopulationMember) -> Bool {
    let sa = preference?.selectionScore(a.metrics) ?? a.metrics.score
    let sb = preference?.selectionScore(b.metrics) ?? b.metrics.score
    return sa == sb ? a.metrics.score > b.metrics.score : sa > sb
  }

  private mutating func optimizeSlot(_ initial: [PopulationMember], slot: Int, parents: [PopulationMember],
    anchors: [PopulationMember], rounds: Int) throws -> PopulationSearch {
    var history = [initial]
    let excluded = Set(initial.enumerated().filter { $0.offset != slot }.map { $0.element.lines })
    for _ in 0..<max(0, min(5, rounds)) {
      var panel = history.last!
      let current = panel[slot]
      let sources = [current] + parents.filter { $0.id != current.id }
      let options = try proposals(sources: sources, anchors: anchors, excluded: excluded.union([current.lines]), limit: 8)
      // The current candidate competes only with its own permitted descendants.
      // Unselected incumbents neither breed nor enter this comparison.
      panel[slot] = options.reduce(current) { better($1, than: $0) ? $1 : $0 }
      history.append(panel)
    }
    return .init(seed: seed, study: .styles, steps: history, preference: rounds > 0 ? preference : nil)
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

  private struct Structure {
    let count: Int
    let ink: Double
    let occupied, features: Set<Int>
    var minimum: Int { max(1, min(count - 1, Int(ceil(Double(count) * 0.8)))) }
    var maximum: Int { max(count + 1, Int(ceil(Double(count) * 1.25))) }
  }

  private func structure(of root: PopulationMember) -> Structure {
    let occupied = Set(root.lines.flatMap { index.lines[$0].footprint.map(\.cell) })
    let features = Set(root.lines.filter { index.lines[$0].mark.region == .features }
      .flatMap { index.lines[$0].footprint.map(\.cell) })
    return .init(count: root.lines.count, ink: root.metrics.ink, occupied: occupied, features: features)
  }

  /// Feasibility is measured against ONE fixed contributing source, never a
  /// ratcheting child or a pooled collection of unrelated fragments.
  private func retains(_ ids: [Int], root: Structure) -> Bool {
    guard ids.count >= root.minimum, ids.count <= root.maximum else { return false }
    var ink = 0.0, occupied = Set<Int>(), features = Set<Int>()
    for id in ids {
      let line = index.lines[id]
      ink += line.length
      for sample in line.footprint {
        occupied.insert(sample.cell)
        if line.mark.region == .features { features.insert(sample.cell) }
      }
    }
    return ink >= root.ink * 0.8 && ink <= root.ink * 1.25
      && occupied.intersection(root.occupied).count >= Int(ceil(Double(root.occupied.count) * 0.85))
      && features.intersection(root.features).count >= Int(ceil(Double(root.features.count) * 0.9))
  }

  /// Recruit only neighboring cached observations of the root's SAME artist
  /// and anatomical region, touching its existing footprint. No vectorizer or
  /// unselected style is consulted. The lookup is bounded once per root batch.
  private func neighbors(of root: PopulationMember, occupied: Set<Int>) -> [Int] {
    let groups = Dictionary(grouping: root.lines) {
      index.lines[$0].artist.family.rawValue + "." + index.lines[$0].mark.region.rawValue
    }.mapValues { Set($0.map { index.lines[$0].tile }) }
    let existing = Set(root.lines)
    return index.lines.indices.filter { id in
      guard !existing.contains(id) else { return false }
      let line = index.lines[id]
      guard let tiles = groups[line.artist.family.rawValue + "." + line.mark.region.rawValue],
        line.footprint.contains(where: { occupied.contains($0.cell) }) else { return false }
      return tiles.contains { abs($0 % 12 - line.tile % 12) + abs($0 / 12 - line.tile / 12) <= 1 }
    }
  }

  private mutating func proposals(sources: [PopulationMember], anchors: [PopulationMember],
    excluded: Set<[Int]>, limit: Int) throws -> [PopulationMember] {
    guard !sources.isEmpty, !anchors.isEmpty else { return [] }
    let structures = anchors.map { structure(of: $0) }
    let nearby = zip(anchors, structures).map { neighbors(of: $0.0, occupied: $0.1.occupied) }
    let protected = anchors.map { index.featureAnchors($0.lines) }
    var result = [PopulationMember]()
    let budget = max(32, limit * 8)
    for attempt in 0..<budget {
      try Task.checkCancellation()
      guard result.count < limit else { break }
      let a = attempt % sources.count
      let b = sources.count > 1 ? (a + 1 + random.pick(sources.count - 1)) % sources.count : a
      let rootIndex = attempt % anchors.count, root = anchors[rootIndex]
      let source = sources[a]
      var origins = Dictionary(uniqueKeysWithValues: source.lines.map { ($0, source.id) })
      let aSet = Set(source.lines)
      func gene(_ id: Int) -> Int { index.lines[id].artist == .continuation ? (index.alternatives[id] ?? id) : id }
      let aGenes = Set(source.lines.map(gene)), bGenes = Set(sources[b].lines.map(gene))
      let onlyA = aGenes.subtracting(bGenes), onlyB = bGenes.subtracting(aGenes)
      let crossing = a != b && !onlyA.isEmpty && !onlyB.isEmpty
      let requireCross = crossing && attempt < budget * 3 / 4
      // Prefer actual mating: both parents must transmit exclusive observed
      // geometry, rather than claiming two parents for a shared stroke.
      if crossing {
        if attempt % 3 == 0 {
          let axis = 2 + random.pick(9)
          for id in source.lines where index.lines[id].tile % 12 >= axis { origins.removeValue(forKey: id) }
          for id in sources[b].lines where index.lines[id].tile % 12 >= axis && !aSet.contains(id) {
            origins[id] = sources[b].id
          }
        } else {
          let choices = sources[b].lines.filter { onlyB.contains(gene($0)) }
          let id = choices[random.pick(choices.count)], line = index.lines[id]
          // An intentional local replacement may clear a nearby source mark;
          // all other retained marks have priority when admitting the donor.
          let replaceable = source.lines.filter { old in
            let other = index.lines[old]
            return !protected[rootIndex].contains(old) && other.mark.region == line.mark.region
              && abs(other.tile % 12 - line.tile % 12) + abs(other.tile / 12 - line.tile / 12) <= 1
          }
          if let old = replaceable.first { origins.removeValue(forKey: old) }
          origins[id] = sources[b].id
        }
      }
      // Recombining the same fixed root with a selected descendant can
      // escape a local low-count basin without moving the structural baseline.
      // Retain real source attribution for every shared or continued path.
      let mode = attempt % 6
      if !crossing, mode == 4 {
        origins = Dictionary(uniqueKeysWithValues: root.lines.map { id in
          let owner = sources.first { member in
            member.lines.contains(id) || index.alternatives[id].map { member.lines.contains($0) } == true
          }
          return (id, owner?.id ?? root.id)
        })
      }
      let selected = sources.flatMap(\.lines) + root.lines
      let lost = Array(Set(selected).subtracting(origins.keys)).sorted()
      let donor = nearby[rootIndex].filter { origins[$0] == nil }
      let free = origins.keys.sorted().filter { id in
        !protected[rootIndex].contains(id)
          && !(index.alternatives[id].map { protected[rootIndex].contains($0) } ?? false)
      }
      let changes = 1 + random.pick(min(4, max(1, root.lines.count / 8)))
      func cluster(_ candidates: [Int], around center: Int) -> [Int] {
        let anchor = index.lines[center]
        return candidates.filter { id in
          let line = index.lines[id]
          return line.mark.region == anchor.mark.region && line.artist.family == anchor.artist.family
            && abs(line.tile % 12 - anchor.tile % 12) + abs(line.tile / 12 - anchor.tile / 12) <= 1
        }
      }
      if (mode == 0 || mode == 3 || mode == 4), !free.isEmpty {
        var patch = cluster(free, around: free[random.pick(free.count)])
        random.shuffle(&patch)
        for id in patch.prefix(changes) { origins.removeValue(forKey: id) }
      }
      var additions = [Int]()
      if (mode == 1 || mode == 3), !lost.isEmpty {
        var patch = cluster(lost, around: lost[random.pick(lost.count)])
        random.shuffle(&patch)
        for id in patch.prefix(changes) {
          let owner = sources.first { $0.lines.contains(id) } ?? root
          origins[id] = owner.id
        }
      }
      if (mode == 2 || mode == 3), !donor.isEmpty {
        var patch = cluster(donor, around: donor[random.pick(donor.count)])
        random.shuffle(&patch)
        additions = Array(patch.prefix(changes))
        if mode == 3 {
          // A replacement explicitly clears only the same local patch. All
          // other reviewed paths keep priority at new-mark admission.
          let replaced = cluster(free, around: additions[0])
          for id in replaced.prefix(changes) { origins.removeValue(forKey: id) }
        }
      }
      // Repair from the fixed root when crossover or previous selection lost
      // too much structure. This also allows lost root marks to reappear.
      let retained = source.lines.filter { origins[$0] != nil }
      let retainedSet = Set(retained)
      var ids = index.compatible(retained + origins.keys.filter { !retainedSet.contains($0) }.sorted())
      let bounds = structures[rootIndex]
      guard ids.count <= bounds.maximum,
        ids.reduce(0, { $0 + index.lines[$1].length }) <= bounds.ink * 1.25 else { continue }
      if !retains(ids, root: bounds) {
        let retainedSet = Set(ids)
        let missing = root.lines.filter { !retainedSet.contains($0) }
        // One admission pass; retained paths have priority. Root restoration
        // is separately recorded as anchor provenance, never an invented
        // direct mating parent (the root may have been killed).
        ids = index.compatible(ids + missing)
        let admitted = Set(ids)
        for id in missing where admitted.contains(id) {
          if let owner = sources.first(where: { $0.lines.contains(id) }) { origins[id] = owner.id }
        }
      }
      if !additions.isEmpty {
        // Existing geometry has priority during admission.
        ids = index.compatible(ids + additions)
      }
      // Independent, bounded continuation toggles create genuine geometric
      // combinations rather than cycling through one deletion at a time.
      // Each variant preserves the observed source centerline and is admitted
      // last so no unrelated retained geometry can be displaced.
      if !index.alternatives.isEmpty {
        var replaceable = ids.filter { index.alternatives[$0] != nil && origins[$0] != nil }
        random.shuffle(&replaceable)
        let toggles = mode == 5 ? min(4, replaceable.count) : min(1 + random.pick(3), replaceable.count)
        for old in replaceable.prefix(toggles) {
          guard let replacement = index.alternatives[old] else { continue }
          let trial = index.compatible(ids.filter { $0 != old } + [replacement])
          if trial.count == ids.count, trial.contains(replacement) {
            ids = trial
            origins[replacement] = origins[old]
          }
        }
      }
      guard retains(ids, root: bounds), !excluded.contains(ids), !sources.contains(where: { $0.lines == ids }),
        !result.contains(where: { $0.lines == ids }) else { continue }
      let childGenes = Set(ids.map(gene))
      if requireCross && (onlyA.isDisjoint(with: childGenes) || onlyB.isDisjoint(with: childGenes)) { continue }
      let used = Set(ids.compactMap { origins[$0] })
      let known = sources
      let parentIDs = known.map(\.id).filter { used.contains($0) }
        .reduce(into: [UUID]()) { if !$0.contains($1) { $0.append($1) } }
      guard !parentIDs.isEmpty else { continue }
      let ancestry = known.filter { used.contains($0.id) }.flatMap { member in
        anchors.contains(where: { $0.id == member.id }) ? [member.id] : (member.anchorIDs ?? [])
      }
      let genuineCross = crossing && !onlyA.isDisjoint(with: childGenes) && !onlyB.isDisjoint(with: childGenes)
      var child = PopulationMember(id: UUID(), name: genuineCross ? "Cross" : "Variation", lines: ids,
        parents: parentIDs, metrics: index.evaluate(ids))
      let usedRoots = Set(ancestry + [root.id])
      child.anchorIDs = anchors.map(\.id).filter(usedRoots.contains)
      _ = try index.checkedPaths(for: child)
      result.append(child)
    }
    return result
  }

  private mutating func pairs(_ study: PopulationStudy, from bases: [PopulationMember]) throws -> [PopulationMember] {
    let region: PopulationRegion = study == .restraint ? .face : .features
    let flow = index.lines.indices.filter { index.lines[$0].artist == .flow && index.lines[$0].mark.region == .features }
    var result = [PopulationMember]()
    var eligible = bases.filter { study != .accents || $0.metrics.family != .flow }
    random.shuffle(&eligible)
    for base in eligible {
      let fixed = base.lines.filter { index.lines[$0].mark.region != region }
      let variable = base.lines.filter { index.lines[$0].mark.region == region }
      let sparse = study == .restraint ? variable.filter { index.lines[$0].mark.rank < 0.10 } : flow
      let altered = index.compatible(fixed + sparse)
      guard !variable.isEmpty, !altered.isEmpty, altered != base.lines, study == .restraint || altered.count > fixed.count,
        !result.contains(where: { $0.lines == altered || $0.lines == base.lines }) else { continue }
      let name = base.metrics.family.title
      append(altered, to: &result, named: name + (study == .restraint ? " · light" : " · Flow"))
      append(base.lines, to: &result, named: name + (study == .restraint ? " · full" : " · original"))
      if random.pick(2) == 0 { result.swapAt(result.count - 2, result.count - 1) }
      if result.count == count { break }
    }
    guard result.count >= 2 else { throw PopulationError.noFace }
    return result
  }

  private func append(_ lines: [Int], to output: inout [PopulationMember], named name: String, parents: [UUID] = [], reference: Bool = false) {
    guard !lines.isEmpty, !output.contains(where: { $0.lines == lines }) else { return }
    output.append(.init(id: UUID(), name: name, lines: lines, parents: parents, metrics: index.evaluate(lines),
      isReference: reference ? true : nil))
  }

  private struct Seeded {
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
}


extension PopulationArtist {
  /// Evidence-traced endpoint continuations belong to their original Flow
  /// vocabulary; they are not an independently selected or foreign artist.
  package var family: PopulationArtist { self == .continuation ? .flow : self }
}
