import Foundation

extension PortraitEvolution {
  private var count: Int { PopulationStudy.panelSize }

  package mutating func start(study: PopulationStudy, rounds: Int = 0) throws -> PopulationSearch {
    guard !index.historical else { throw PopulationError.archived }
    if study == .audition { return try audition() }
    if study == .omission { return try omissionPair() }
    if !study.supportingStudies.isEmpty {
      return try scoreFounders(index.studyFounders(study), study: study, rounds: rounds)
    }
    var panel = [PopulationMember]()
    let scale = random.value(0.90, 1.04)
    for artist in index.families where PopulationMarkSource.active.contains(artist) {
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
          let combined = index.compatible(skeleton + ids)
          if combined.contains(where: { index.lines[$0].artist == artist }) {
            append(combined, to: &panel, named: "Flow + tone")
          }
        }
      } else {
        append(ids, to: &panel, named: artist.title)
      }
    }
    if study.paired {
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
    if !traced.isEmpty {
      append(coverage(traced, budget: 48), to: &panel, named: "Flow + coverage")
    }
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
        // A padded slot is an independent founder. Its source may be omitted
        // when combining panels, so it cannot retain a dangling ancestry ID.
        panel += children.map {
          PopulationMember(id: $0.id, name: $0.name, lines: $0.lines, parents: [], metrics: $0.metrics)
        }
      }
    }
    guard panel.count >= 2 else { throw PopulationError.noLines }
    return try scoreFounders(panel, study: .styles, rounds: rounds)
  }

  // Compare both complete layers. Independently thresholding their ranks would
  // change which contours participate after a stroke splits into two fragments.
  private mutating func omissionPair() throws -> PopulationSearch {
    var pair = [PopulationMember]()
    for artist in [PopulationMarkSource.flow, .lostEdges] {
      let ids = index.lines.indices.filter { index.lines[$0].artist == artist }
      guard !ids.isEmpty else { throw PopulationError.noLines }
      append(ids, to: &pair, named: artist.title)
    }
    // Avoid asking for a judgment when no detectable ink was removed.
    guard pair[0].metrics.ink - pair[1].metrics.ink > 1e-8 else { throw PopulationError.noOmission }
    for member in pair { _ = try index.checkedPaths(for: member) }
    if random.pick(2) == 0 { pair.reverse() }
    return .init(seed: seed, study: .omission, steps: [pair])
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
      let name = base.name
      append(altered, to: &result, named: name + (study == .restraint ? " · light" : " · Flow"))
      append(base.lines, to: &result, named: name + (study == .restraint ? " · full" : " · original"))
      if random.pick(2) == 0 { result.swapAt(result.count - 2, result.count - 1) }
      if result.count == count { break }
    }
    guard result.count >= 2 else { throw PopulationError.noFace }
    return result
  }

  private func append(_ lines: [Int], to output: inout [PopulationMember], named name: String) {
    guard !lines.isEmpty, !output.contains(where: { $0.lines == lines }) else { return }
    output.append(.init(id: UUID(), name: name, lines: lines, parents: [], metrics: index.evaluate(lines)))
  }
}
