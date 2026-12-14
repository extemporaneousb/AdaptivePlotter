import Foundation

extension PortraitEvolution {
  struct MutationSupport {
    let lines: [Int]
    let structure: Structure
    let nearby: [Int]
    let protected: Set<Int>
  }

  private mutating func support(for root: PopulationMember) -> MutationSupport {
    if let cached = support[root.id], cached.lines == root.lines { return cached }
    let bounds = structure(of: root)
    let result = MutationSupport(lines: root.lines, structure: bounds,
      nearby: neighbors(of: root, occupied: bounds.occupied), protected: index.featureAnchors(root.lines))
    if support.count >= 32 { support.removeAll(keepingCapacity: true) }
    support[root.id] = result
    return result
  }

  struct Structure {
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
    var groups = [PopulationArtist: [PopulationRegion: Set<Int>]]()
    for id in root.lines {
      let line = index.lines[id]
      groups[line.artist.sourceFamily, default: [:]][line.mark.region, default: []].insert(line.tile)
    }
    let existing = Set(root.lines)
    return index.lines.indices.filter { id in
      guard !existing.contains(id) else { return false }
      let line = index.lines[id]
      guard let tiles = groups[line.artist.sourceFamily]?[line.mark.region],
        line.footprint.contains(where: { occupied.contains($0.cell) }) else { return false }
      return tiles.contains { abs($0 % 12 - line.tile % 12) + abs($0 / 12 - line.tile / 12) <= 1 }
    }
  }

  mutating func proposals(sources: [PopulationMember], anchors: [PopulationMember],
    excluded: Set<[Int]>, limit: Int) throws -> [PopulationMember] {
    guard !sources.isEmpty, !anchors.isEmpty else { return [] }
    let supports = anchors.map { support(for: $0) }
    // Archive order can differ from mating order. Use the closest contributing
    // root of each source, even when the caller swaps the two parents.
    let boundsForSource = try sources.map { member -> Int in
      if let own = anchors.firstIndex(where: { $0.id == member.id }) { return own }
      let inherited = Set(member.anchorIDs ?? [])
      let permitted = anchors.indices.filter { inherited.contains(anchors[$0].id) }
      guard let nearest = permitted.min(by: {
        member.inkDistance(to: anchors[$0]) < member.inkDistance(to: anchors[$1])
      }) else { throw PopulationError.invalidHistory }
      return nearest
    }
    func gene(_ id: Int) -> Int { index.lines[id].mark.continuationOf == nil ? id : (index.alternatives[id] ?? id) }
    let genes = sources.map { Set($0.lines.map(gene)) }
    let supplied = sources.flatMap(\.lines)
    let countDirection = preference?.countDirection ?? 0
    var result = [PopulationMember]()
    let budget = max(32, limit * 8)
    for attempt in 0..<budget {
      try Task.checkCancellation()
      guard result.count < limit else { break }
      let a = attempt % sources.count
      let b = sources.count > 1 ? (a + 1 + random.pick(sources.count - 1)) % sources.count : a
      let rootIndex = boundsForSource[a], root = anchors[rootIndex]
      let source = sources[a]
      var origins = Dictionary(uniqueKeysWithValues: source.lines.map { ($0, source.id) })
      let aSet = Set(source.lines)
      let support = supports[rootIndex]
      func protected(_ id: Int) -> Bool {
        support.protected.contains(id) || (index.alternatives[id].map(support.protected.contains) ?? false)
      }
      let aGenes = genes[a], bGenes = genes[b]
      let onlyA = aGenes.subtracting(bGenes), onlyB = bGenes.subtracting(aGenes)
      let crossing = a != b && !onlyA.isEmpty && !onlyB.isEmpty
      let requireCross = crossing && attempt < budget * 3 / 4
      // Prefer actual mating: both parents must transmit exclusive observed
      // geometry, rather than claiming two parents for a shared stroke.
      if crossing {
        if attempt % 3 == 0 {
          let axis = 2 + random.pick(9)
          // Shared strokes belong to both sides of the cut. Removing them
          // from A and then skipping them in B punched a gap in every cross.
          for id in source.lines where index.lines[id].tile % 12 >= axis && onlyA.contains(gene(id)) {
            origins.removeValue(forKey: id)
          }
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
            return !protected(old) && other.mark.region == line.mark.region
              && abs(other.tile % 12 - line.tile % 12) + abs(other.tile / 12 - line.tile / 12) <= 1
          }
          if let old = replaceable.first { origins.removeValue(forKey: old) }
          origins[id] = sources[b].id
        }
      }
      // Recombining the same fixed root with a selected descendant can
      // escape a local low-count basin without moving the structural baseline.
      // Retain real source attribution for every shared or continued path.
      // Unbiased proposals used to begin with a deletion on every birth.
      // Offer a larger patch in the learned direction, then keep exploring.
      // Five is coprime to the two/three-source and spatial-cut cycles.
      let directed = countDirection != 0 && attempt % 5 == 1
      let mode = directed ? (countDirection > 0 ? 2 : 0) : attempt % 6
      if !crossing, mode == 4 {
        origins = Dictionary(uniqueKeysWithValues: root.lines.map { id in
          let owner = sources.first { member in
            member.lines.contains(id) || index.alternatives[id].map { member.lines.contains($0) } == true
          }
          return (id, owner?.id ?? root.id)
        })
      }
      let selected = supplied + root.lines
      let lost = Array(Set(selected).subtracting(origins.keys)).sorted()
      let donor = support.nearby.filter { origins[$0] == nil }
      let free = origins.keys.sorted().filter { !protected($0) }
      let changes = directed ? max(2, min(32, root.lines.count / 10))
        : 1 + random.pick(min(4, max(1, root.lines.count / 8)))
      func cluster(_ candidates: [Int], around center: Int) -> [Int] {
        let anchor = index.lines[center]
        return candidates.filter { id in
          let line = index.lines[id]
          return line.mark.region == anchor.mark.region && line.artist.sourceFamily == anchor.artist.sourceFamily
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
        if directed {
          // Draw multiple local patches from the frozen bank. Existing marks
          // retain priority and the original root still caps total geometry.
          var nearby = donor
          random.shuffle(&nearby)
          patch = nearby
        }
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
      let bounds = support.structure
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
      // A shared stroke restored through a second source is not evidence of
      // mating. Retain the earliest minimal set of actual contributors that
      // covers the inherited genes. Do not credit a neighbor or a killed root.
      let used = Set(ids.compactMap { origins[$0] })
      var contributors = sources.indices.filter { used.contains(sources[$0].id) }
      guard !contributors.isEmpty else { continue }
      for candidate in contributors.reversed() where contributors.count > 1 {
        let unique = contributors.filter { $0 != candidate }.reduce(genes[candidate].intersection(childGenes)) {
          $0.subtracting(genes[$1])
        }
        if unique.isEmpty { contributors.removeAll { $0 == candidate } }
      }
      if requireCross && (!contributors.contains(a) || !contributors.contains(b)) { continue }
      let parentIDs = contributors.map { sources[$0].id }
      let ancestry = contributors.flatMap { i -> [UUID] in
        let member = sources[i]
        return anchors.contains(where: { $0.id == member.id }) ? [member.id] : (member.anchorIDs ?? [])
      }
      let genuineCross = parentIDs.count > 1
      var child = PopulationMember(id: UUID(), name: genuineCross ? "Cross" : "Variation", lines: ids,
        parents: parentIDs, metrics: index.evaluate(ids))
      let usedRoots = Set(ancestry + [root.id])
      child.anchorIDs = anchors.map(\.id).filter(usedRoots.contains)
      _ = try index.checkedPaths(for: child)
      result.append(child)
    }
    return result
  }
}
