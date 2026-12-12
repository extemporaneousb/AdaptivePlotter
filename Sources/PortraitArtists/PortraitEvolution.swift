import Foundation

/// All artists contribute to one population of strokes. No operator here
/// decodes an image, runs a detector, or calls a vectorizer.
package struct PortraitEvolution {
  private let index: PopulationIndex
  private var random: Seeded
  private let seed: UInt64
  private let count = 6
  private let preference: PortraitPreference?
  private let occupiedRegions: [PopulationRegion]

  package init(index: PopulationIndex, seed: UInt64, preference: PortraitPreference? = nil) {
    self.preference = preference
    self.index = index
    // A manual crop can contain only skin, with no feature or surround marks.
    // Keep enum order stable so seeded searches replay across processes.
    occupiedRegions = PopulationRegion.allCases.filter { region in
      index.lines.contains { $0.mark.region == region }
    }
    self.seed = seed
    random = Seeded(state: seed)
  }

  package mutating func start(study: PopulationStudy, rounds: Int = 0) throws -> PopulationSearch {
    var panel = [PopulationMember]()
    let scale = random.value(0.90, 1.04)
    for artist in index.families {
      let ids = index.lines.indices.filter { i in
        let line = index.lines[i]
        return line.artist == artist && line.mark.rank < artist.fraction(in: line.mark.region) * scale
      }
      append(ids, to: &panel, named: artist.title)
    }
    if study != .styles {
      guard index.featureCells > 0 else { throw PopulationError.noFace }
      let paired = try pairs(study, from: panel)
      return .init(seed: seed, study: study, steps: [paired])
    }
    let hybrid = index.lines.indices.filter { i in
      let l = index.lines[i]
      switch l.mark.region {
      case .features: return l.artist == .flow
      case .face: return l.artist == .stipple && l.mark.rank < 0.48
      case .surround: return l.artist == .flow && l.mark.rank < 0.33
      }
    }
    append(hybrid, to: &panel, named: "Ink & grain")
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
    return try optimize(panel, fixedRounds: rounds, protected: nil)
  }

  package mutating func evolve(parents: [PopulationMember], rounds: Int = 0) throws -> PopulationSearch {
    guard !parents.isEmpty else { throw PopulationError.noParent }
    guard parents.allSatisfy({ $0.valid(in: index) }) else { throw PopulationError.invalidHistory }
    // Keep a reference specimen. Its new occurrence has a distinct judgment ID.
    var next = [PopulationMember]()
    append(parents[0].lines, to: &next, named: "Parent", parents: [parents[0].id])
    try offspring(from: parents, into: &next, target: count, coverSelected: true)
    return try optimize(next, fixedRounds: rounds, protected: next[0].id)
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
      let altered = (fixed + sparse).sorted()
      guard !variable.isEmpty, !altered.isEmpty, altered != base.lines, !sparse.isEmpty || study == .restraint,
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

  private func append(_ lines: [Int], to output: inout [PopulationMember], named name: String, parents: [UUID] = []) {
    guard !lines.isEmpty, !output.contains(where: { $0.lines == lines }) else { return }
    output.append(.init(id: UUID(), name: name, lines: lines, parents: parents, metrics: index.evaluate(lines)))
  }

  /// Crossover transfers whole paths in coherent spatial groups. Mutation
  /// thins or recruits actual lines from a chosen artist in one region.
  private mutating func offspring(from parents: [PopulationMember], into output: inout [PopulationMember],
    target: Int, coverSelected: Bool = false) throws {
    var attempts = 0
    let masks = parents.map { Set($0.lines) }
    while output.count < target, attempts < 6 * target {
      try Task.checkCancellation()
      // Cover human selections first. A proposed pairing doesn't count until
      // a surviving stroke from that parent enters a distinct accepted child.
      let covered = coverSelected ? Set(output.flatMap(\.parents)) : []
      let missing = parents.indices.filter { coverSelected && !covered.contains(parents[$0].id) }
      let a = missing.first ?? attempts % parents.count
      let b = missing.dropFirst().first
        ?? (parents.count == 1 ? a : (a + 1 + random.pick(parents.count - 1)) % parents.count)
      if !missing.isEmpty && attempts >= 4 * target {
        // Same-region or tiny drawings can make a distinct crossover impossible.
        // Carry the actual selected specimen instead of inventing a contribution.
        append(parents[a].lines, to: &output, named: "Parent", parents: [parents[a].id])
        attempts += 1
        continue
      }
      let mode = attempts % 4
      let axis = 4 + random.pick(5)
      let zone = occupiedRegions[random.pick(occupiedRegions.count)]
      let family = index.families[random.pick(index.families.count)]
      let limit = random.value(0.08, 0.62)
      let thinning = random.value(0.08, 0.48)
      var ids = [Int](), used = Set<UUID>()
      for i in index.lines.indices {
        let line = index.lines[i], m = line.mark
        let useA: Bool
        switch mode {
        case 0 where index.featureCells > 0: useA = m.region == .features
        case 1 where index.featureCells > 0: useA = m.region != .face
        case 2: useA = line.tile % 12 < axis
        default: useA = line.tile / 12 < axis
        }
        let origin = useA ? a : b
        if masks[origin].contains(i) {
          if m.region == zone && random.value(0, 1) < thinning * (1 - 0.7 * m.salience) { continue }
          ids.append(i)
          used.insert(parents[origin].id)
        } else if m.region == zone && line.artist == family && m.rank < limit {
          ids.append(i)
        }
      }
      attempts += 1
      guard !used.isEmpty, !parents.contains(where: { $0.lines == ids }) else { continue }
      guard missing.isEmpty || missing.contains(where: { used.contains(parents[$0].id) }) else { continue }
      let ancestry = parents.map(\.id).filter(used.contains)
      let label = ancestry.count > 1 ? "Cross" : "Variation"
      append(ids, to: &output, named: label + " \(output.count)", parents: ancestry)
    }
    guard output.count >= count else { throw PopulationError.noLines }
  }

  /// A small quality-diversity archive. Reserve one slot per observed mark
  /// family before admitting more winners from any one family.
  private mutating func optimize(_ initial: [PopulationMember], fixedRounds: Int, protected: UUID?) throws -> PopulationSearch {
    var history = [initial]
    for _ in 0..<max(0, min(5, fixedRounds)) {
      let parents = history.last!
      var evaluated = parents
      try offspring(from: parents, into: &evaluated, target: 3 * count)
      let ordered = evaluated.map { member in
        (member, member.metrics.score + (preference?.adjustment(member.metrics) ?? 0))
      }.sorted { $0.1 > $1.1 }.map(\.0)
      var selected = ordered.filter { $0.id == protected }
      for member in ordered where selected.count < count {
        guard !selected.contains(where: { $0.metrics.family == member.metrics.family }) else { continue }
        selected.append(member)
      }
      for member in ordered where selected.count < count {
        if !selected.contains(where: { $0.id == member.id }) { selected.append(member) }
      }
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
