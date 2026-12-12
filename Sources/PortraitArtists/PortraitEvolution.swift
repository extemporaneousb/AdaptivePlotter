import Foundation

/// All artists contribute to one population of strokes. No operator here
/// decodes an image, runs a detector, or calls a vectorizer.
package struct PortraitEvolution {
  private let index: PopulationIndex
  private var random: Seeded
  private let seed: UInt64
  private let count = 6
  private let preference: PortraitPreference?

  package init(index: PopulationIndex, seed: UInt64, preference: PortraitPreference? = nil) {
    self.preference = preference
    self.index = index
    self.seed = seed
    random = Seeded(state: seed)
  }

  package mutating func start(study: PopulationStudy, rounds: Int = 0) throws -> PopulationSearch {
    guard !index.historical else { throw PopulationError.archived }
    var panel = [PopulationMember]()
    let scale = random.value(0.90, 1.04)
    for artist in index.families {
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
    if study != .styles {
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
    if panel.count > count {
      random.shuffle(&panel)
      panel = Array(panel.prefix(count))
    }
    if panel.count < count {
      let founders = panel
      try offspring(from: founders, into: &panel, target: count)
    }
    guard panel.count >= 2 else { throw PopulationError.noLines }
    return try optimize(panel, fixedRounds: rounds, protected: nil)
  }

  package mutating func evolve(parents: [PopulationMember], rounds: Int = 0) throws -> PopulationSearch {
    guard !index.historical else { throw PopulationError.archived }
    guard !parents.isEmpty else { throw PopulationError.noParent }
    guard parents.allSatisfy({ $0.valid(in: index) }) else { throw PopulationError.invalidHistory }
    // Keep a reference specimen. Its new occurrence has a distinct judgment ID.
    var next = [PopulationMember]()
    append(parents[0].lines, to: &next, named: "Parent", parents: [parents[0].id], reference: true)
    try offspring(from: parents, into: &next, target: count, coverSelected: true)
    guard next.count > 1 else { throw PopulationError.noVariation }
    return try optimize(next, fixedRounds: rounds, protected: next[0].id, crossing: parents.count > 1)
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

  /// Reproduction is closed over selected geometry. A spatial crossover chooses
  /// one actual source for each line; mutation removes a small coherent patch.
  /// Neither operation recruits a mark from the unselected pool.
  private mutating func offspring(from parents: [PopulationMember], into output: inout [PopulationMember],
    target: Int, coverSelected: Bool = false, crossing: Bool = true) throws {
    guard !parents.isEmpty else { return }
    let masks = parents.map { Set($0.lines) }
    var attempts = 0
    while output.count < target, attempts < 12 * target {
      try Task.checkCancellation()
      let covered = Set(output.flatMap(\.parents))
      let missing = parents.indices.filter { coverSelected && !covered.contains(parents[$0].id) }
      let a = missing.first ?? attempts % parents.count
      let b = crossing ? (missing.dropFirst().first
        ?? (parents.count == 1 ? a : (a + 1 + random.pick(parents.count - 1)) % parents.count)) : a
      let mode = attempts % 4
      let axis = 2 + random.pick(9)
      let support = masks[a].union(masks[b]).sorted()
      var origins = [Int: UUID]()
      for id in support {
        let line = index.lines[id]
        let useA: Bool
        switch mode {
        case 0: useA = line.mark.region == .features
        case 1: useA = line.mark.region != .face
        case 2: useA = line.tile % 12 < axis
        default: useA = line.tile / 12 < axis
        }
        let origin = useA ? a : b
        if masks[origin].contains(id) { origins[id] = parents[origin].id }
      }
      var ids = origins.keys.sorted()
      // A genuine cross can be evaluated intact. A single-parent child always
      // changes its phenotype, and most crosses also explore local restraint.
      if a == b || attempts % 3 != 0 { ids = thin(ids) }
      if a != b { ids = index.compatible(ids) }
      attempts += 1
      guard !ids.isEmpty, !parents.contains(where: { $0.lines == ids }) else { continue }
      let used = Set(ids.compactMap { origins[$0] })
      guard missing.isEmpty || missing.contains(where: { used.contains(parents[$0].id) }) else { continue }
      let ancestry = parents.map(\.id).filter(used.contains)
      append(ids, to: &output, named: ancestry.count > 1 ? "Cross" : "Variation", parents: ancestry)
    }
    // Sparse support has few distinct nonempty subsets. Enumerate that bounded
    // space instead of depending on lucky random removals or inventing marks.
    for parent in parents where output.count < target && parent.lines.count <= 8 {
      for bits in 1..<(1 << parent.lines.count) where output.count < target {
        try Task.checkCancellation()
        let ids = parent.lines.enumerated().compactMap { offset, id in bits & (1 << offset) != 0 ? id : nil }
        if ids != parent.lines { append(ids, to: &output, named: "Variation", parents: [parent.id]) }
      }
    }
    if coverSelected {
      // If spatial masks cannot transmit a distinct contribution, retain the
      // actual selected specimen. A claimed parent must supply real geometry.
      let covered = Set(output.flatMap(\.parents))
      for parent in parents where !covered.contains(parent.id) && output.count < target {
        append(parent.lines, to: &output, named: "Parent", parents: [parent.id], reference: true)
      }
    }
  }

  private mutating func thin(_ ids: [Int]) -> [Int] {
    guard ids.count > 1 else { return ids }
    // Preserve a measured stroke in each occupied feature tile. Without this,
    // a local mutation can erase an entire eye or the center of the mouth.
    // Only choose from the parent's lines, even in a sparse region.
    let anchors = index.featureAnchors(ids)
    let free = ids.filter { !anchors.contains($0) }
    let choices = free.isEmpty ? ids : free
    let anchor = index.lines[choices[random.pick(choices.count)]]
    let budget = min(ids.count - 1, max(1, Int(Double(ids.count) * random.value(0.025, 0.10))))
    let local = choices.filter { index.lines[$0].mark.region == anchor.mark.region }.sorted { lhs, rhs in
      let a = index.lines[lhs], b = index.lines[rhs]
      let da = abs(a.tile % 12 - anchor.tile % 12) + abs(a.tile / 12 - anchor.tile / 12)
      let db = abs(b.tile % 12 - anchor.tile % 12) + abs(b.tile / 12 - anchor.tile / 12)
      if da != db { return da < db }
      if a.mark.rank != b.mark.rank { return a.mark.rank > b.mark.rank }
      return lhs < rhs
    }
    let removed = Set(local.prefix(budget))
    return ids.filter { !removed.contains($0) }
  }

  /// The opted-in learned utility owns ranking. The fixed proxy breaks exact
  /// utility ties, or supplies the ranking when no informative model is fitted.
  /// No family quota can restore a style excluded by the human selection.
  private mutating func optimize(_ initial: [PopulationMember], fixedRounds: Int, protected: UUID?, crossing: Bool = true) throws -> PopulationSearch {
    var history = [initial]
    for _ in 0..<max(0, min(5, fixedRounds)) {
      let parents = history.last!
      var evaluated = parents
      try offspring(from: parents, into: &evaluated, target: 3 * count, crossing: crossing)
      let ordered = evaluated.enumerated().sorted { lhs, rhs in
        let a = preference?.selectionScore(lhs.element.metrics) ?? lhs.element.metrics.score
        let b = preference?.selectionScore(rhs.element.metrics) ?? rhs.element.metrics.score
        if a != b { return a > b }
        if lhs.element.metrics.score != rhs.element.metrics.score {
          return lhs.element.metrics.score > rhs.element.metrics.score
        }
        return lhs.offset < rhs.offset
      }.map(\.element)
      var selected = ordered.filter { $0.id == protected }
      for member in ordered where selected.count < count {
        if !selected.contains(where: { $0.id == member.id }) { selected.append(member) }
      }
      // Every child references only parents in the previous persisted step.
      history.append(selected)
    }
    return .init(seed: seed, study: .styles, steps: history, preference: fixedRounds > 0 ? preference : nil)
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
