import Foundation

extension PortraitEvolution {
  /// Seed the first set with structural Flow, then spread the choices across
  /// artist families, line coverage and density. A second set starts elsewhere.
  package mutating func explore(count: Int, avoiding: [[Int]] = []) throws -> PopulationSearch {
    guard (2...PopulationStudy.panelSize).contains(count) else { throw PopulationError.invalidHistory }
    var options = try audition().population
    let previous = Set(avoiding)
    if !previous.isEmpty {
      options.removeAll { previous.contains($0.lines) }
      random.shuffle(&options)
    }
    guard options.count >= 2 else { throw PopulationError.noLines }
    var panel = [options.removeFirst()]
    while panel.count < count && !options.isEmpty {
      let families = Set(panel.map(\.metrics.family))
      let spread = options.map { candidate in
        let distance = panel.map { candidate.visualDistance(to: $0) }.min() ?? 0
        return distance + (families.contains(candidate.metrics.family) ? 0 : 1)
      }
      let best = spread.indices.max { spread[$0] < spread[$1] }!
      panel.append(options.remove(at: best))
    }
    return .init(seed: seed, study: .audition, steps: [panel])
  }

  /// Use the artist's existing regional admission rates as the center of
  /// the range. Derived layers without a tuned rate use the audition midpoint.
  package func artistRange(_ artist: PopulationMarkSource) throws -> PopulationSearch {
    let base = artist.family
    let tuned = base.fraction(in: .face) < 1
    var members = [PopulationMember](), seen = Set<[Int]>()
    for (step, label) in ["Spare", "Light", "Balanced", "Rich", "Full"].enumerated() {
      try Task.checkCancellation()
      func fraction(_ region: PopulationRegion) -> Double {
        let center = tuned ? base.fraction(in: region) : (region == .features ? 0.82 : 0.5)
        let low = center * (region == .features ? 0.67 : 0.30)
        let high = center + 0.85 * (1 - center)
        let delta = Double(step - 2) / 2
        return center + delta * (delta < 0 ? center - low : high - center)
      }
      // A few shadow curves over an identical Flow drawing can be nearly
      // indistinguishable. Vary the scaffold around its audition setting too.
      let ids = index.artistLines(artist, features: fraction(.features), face: fraction(.face),
        surround: fraction(.surround), flowScale: 0.5 + Double(step) * 0.25)
      guard ids.count >= 3, ids.contains(where: { index.lines[$0].artist == artist }),
        seen.insert(ids).inserted else { continue }
      let member = PopulationMember(id: UUID(), name: label, lines: ids, parents: [], metrics: index.evaluate(ids))
      _ = try index.checkedPaths(for: member)
      members.append(member)
    }
    guard members.count >= 2 else { throw PopulationError.noLines }
    var result = PopulationSearch(seed: seed, study: artist == .swiftSketch ? .models : .audition, steps: [members])
    result.selectedArtist = artist
    return result
  }

  /// An explicit pick establishes a new structural baseline. Previous cards
  /// stay available for history, duplicate exclusion and saved drawing links.
  /// None of them may contribute strokes to this batch.
  package mutating func variations(of id: UUID, count: Int, after prior: PopulationSearch,
    killed: Set<UUID>) throws -> PopulationSearch {
    guard (2...PopulationStudy.panelSize).contains(count), !index.historical,
      !killed.contains(id), let source = prior.population.first(where: { $0.id == id }) else {
      throw PopulationError.noParent
    }
    _ = try index.checkedPaths(for: source)
    let reserve = prior.reserve + prior.members
    let candidates = try closeVariations(of: source, excluding: Set(reserve.map(\.lines)),
      count: count, artist: prior.selectedArtist)
    guard candidates.count >= 2 else { throw PopulationError.noVariation }
    var result = PopulationSearch(seed: seed, study: prior.study.paired ? .styles : prior.study, steps: [candidates])
    result.selectedArtist = prior.selectedArtist
    let anchors = [source] + prior.references.filter { $0.id != id }
    result.lineage = .init(slot: candidates.count - 1, anchors: anchors,
      eligibleIDs: (candidates + reserve).map(\.id).filter { !killed.contains($0) },
      migrated: false, sparseChoices: 0, reserve: reserve)
    result.lineage?.variationSource = id
    return result
  }

  /// A single playback edit changes at most a few strokes. At gallery size
  /// those edits can be indistinguishable on a portrait with hundreds of lines.
  /// Scale the edit to the selection and vary where detail is concentrated.
  private mutating func closeVariations(of source: PopulationMember, excluding prior: Set<[Int]>,
    count: Int, artist: PopulationMarkSource?) throws -> [PopulationMember] {
    let support = support(for: source)
    let free = source.lines.filter { !support.protected.contains($0) }
    // Most nearby marks overlap a retained stroke. Filter these out before
    // sampling extra detail so the search can move in both directions.
    let original = Set(source.lines)
    // Derived artists share a mutation family. An explicit pick narrows
    // additions to that layer and preserves any supporting Flow scaffold.
    let nearby = support.nearby.filter { artist == nil || index.lines[$0].artist == artist }
    let extra = index.compatible(source.lines + nearby).filter { !original.contains($0) }
    var seen = prior
    var options = [PopulationMember]()
    for pass in 0..<24 {
      try Task.checkCancellation()
      let region = PopulationRegion.allCases[(pass / 4) % PopulationRegion.allCases.count]
      let amount = max(1, Int(Double(source.lines.count) * random.value(0.11, 0.20)))
      let mode = pass % 4
      var omissions = free
      var additions = mode == 1 ? extra : nearby
      random.shuffle(&omissions)
      random.shuffle(&additions)
      // Keep the strongest feature lines. Try lighter, richer and
      // redistributed detail, giving original strokes admission priority.
      if mode == 0 {
        omissions.sort { index.lines[$0].mark.rank > index.lines[$1].mark.rank }
      } else if mode == 3 {
        omissions.removeAll { index.lines[$0].mark.region == region }
        additions.removeAll { index.lines[$0].mark.region != region }
      }
      let removed = Set(omissions.prefix(mode == 1 ? 0 : amount))
      let kept = source.lines.filter { !removed.contains($0) }
      let ids = mode == 0 ? kept : index.compatible(kept + additions.prefix(amount))
      if let artist, !ids.contains(where: { index.lines[$0].artist == artist }) { continue }
      guard !seen.contains(ids), retains(ids, root: support.structure) else { continue }
      let metrics = index.evaluate(ids)
      let fraction = metrics.ink / max(0.001, source.metrics.ink)
      let name = fraction < 0.92 ? "Lighter" : fraction > 1.08 ? "Richer" : "Variation"
      var candidate = PopulationMember(id: UUID(), name: name, lines: ids, parents: [source.id], metrics: metrics)
      candidate.anchorIDs = [source.id]
      _ = try index.checkedPaths(for: candidate)
      seen.insert(ids)
      options.append(candidate)
    }
    // Sparse drawings may only support a few removals or a continuation.
    if artist == nil && options.count < count {
      options += try proposals(sources: [source], anchors: [source], excluded: seen,
        limit: count - options.count, attempts: 96)
    }
    var chosen = [source]
    // Distance alone favors deletions. Include both ends of the available
    // range before filling the remaining slots with distinct treatments.
    options.sort { $0.metrics.ink < $1.metrics.ink }
    if let light = options.first, light.metrics.ink < source.metrics.ink { chosen.append(options.removeFirst()) }
    if let rich = options.last, rich.metrics.ink > source.metrics.ink { chosen.append(options.removeLast()) }
    while chosen.count <= count && !options.isEmpty {
      let distances = options.map { option in chosen.map { option.visualDistance(to: $0) }.min() ?? 0 }
      let next = distances.indices.max { distances[$0] < distances[$1] }!
      chosen.append(options.remove(at: next))
    }
    return Array(chosen.dropFirst())
  }
}

extension PopulationIndex {
  /// Thresholds are within-region rank cutoffs, not percentages of final ink.
  func artistLines(_ artist: PopulationMarkSource, features: Double, face: Double, surround: Double,
    flowScale: Double = 1
  ) -> [Int] {
    var marks = [Int](), scaffold = [Int]()
    for (id, line) in lines.enumerated() {
      let mark = line.mark
      if artist.usesFlowSupport && artist != .continuation && line.artist == .flow
        && mark.rank < (mark.region == .features ? min(1, 0.9 * flowScale) : 0.16 * flowScale) {
        scaffold.append(id)
      }
      guard line.artist == artist.family else { continue }
      let cutoff = mark.region == .features ? features : mark.region == .face ? face : surround
      guard mark.rank < cutoff else { continue }
      marks.append(artist == .continuation ? alternatives[id] ?? id : id)
    }
    return compatible(scaffold + marks)
  }
}
