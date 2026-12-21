import Foundation

extension PortraitEvolution {
  mutating func migrationFounders() throws -> [PopulationMember] {
    var founders = [PopulationMember]()
    for study in PopulationStudy.allCases where !study.paired {
      do {
        if study == .styles || (study == .audition && index.families.contains(.sweep)) {
          founders += try start(study: study).members
        } else if study != .audition, index.families.contains(where: { $0.studies.first == study }) {
          founders += try index.studyFounders(study)
        }
      } catch PopulationError.noLines { continue }
    }
    return founders
  }

  /// A larger study starts with all available founder families in the
  /// breeding population. Only the requested comparison occupies the grid.
  package mutating func initialPopulation(study: PopulationStudy, rounds: Int) throws -> PopulationSearch {
    var result = try start(study: study, rounds: rounds)
    let otherStudies = study.supportingStudies
    guard !otherStudies.isEmpty else { return result }
    var seen = Set(result.members.map(\.lines))
    var additional = [PopulationMember]()
    for other in otherStudies {
      do {
        let panel = try start(study: other)
        for member in panel.members where seen.insert(member.lines).inserted { additional.append(member) }
      } catch PopulationError.noLines { continue }
    }
    result.additionalFounders = additional
    return result
  }
}

extension PopulationIndex {
  /// A recipe selects whole strokes in priority order. It never draws an
  /// overlay or substitutes model pixels for the shared centerline geometry.
  func studyFounders(_ study: PopulationStudy) throws -> [PopulationMember] {
    var panel = [PopulationMember]()
    func layer(_ artist: PopulationMarkSource, _ features: Double, _ face: Double, _ scene: Double) -> [Int] {
      lines.indices.filter { id in
        let line = lines[id]
        guard line.artist == artist else { return false }
        let threshold: Double = switch line.mark.region {
        case .features: features
        case .face: face
        case .surround: scene
        }
        return line.mark.rank < threshold
      }
    }
    func propose(_ title: String, _ priority: [Int], requiring source: PopulationMarkSource) throws {
      let ids = compatible(priority)
      guard ids.contains(where: { lines[$0].artist == source }), !panel.contains(where: { $0.lines == ids }) else { return }
      let m = PopulationMember(id: UUID(), name: title, lines: ids, parents: [], metrics: evaluate(ids))
      _ = try checkedPaths(for: m)
      panel.append(m)
    }
    func primary(_ artist: PopulationMarkSource) -> [Int] {
      layer(artist, artist.fraction(in: .features), artist.fraction(in: .face), artist.fraction(in: .surround))
    }
    let flow = primary(.flow)
    let sketch = layer(.sketch, 0.85, 0.38, 0.42)
    let outline = layer(.contour, 0.8, 0.32, 0.50)
    let features = layer(.flow, 1, 0, 0)
    switch study {
    case .linework:
      try propose(PopulationMarkSource.flow.title, flow, requiring: .flow)
      for artist in PopulationMarkSource.sources(for: study) where artist.studies.first == study {
        let changed = primary(artist)
        if !changed.isEmpty { try propose(artist.title, changed + flow, requiring: artist) }
      }
    case .flowVariants:
      let fine = primary(.fineFlow)
      let details = layer(.fineFlow, 1, 0, 0)
      let broad = primary(.broadFlow)
      try propose(PopulationMarkSource.flow.title, flow, requiring: .flow)
      try propose(PopulationMarkSource.fineFlow.title, fine, requiring: .fineFlow)
      try propose(PopulationMarkSource.broadFlow.title, broad, requiring: .broadFlow)
      try propose("Fine features", details + layer(.broadFlow, 0, 0.08, 0.48), requiring: .fineFlow)
      try propose("Face and scene", features + layer(.flow, 0, 0.12, 0) + layer(.broadFlow, 0, 0, 0.96), requiring: .broadFlow)
      try propose("Flow and sketch", fine + sketch, requiring: .sketch)
    case .models:
      let model = primary(.swiftSketch)
      guard !model.isEmpty else { throw PopulationError.noLines }
      try propose(PopulationMarkSource.swiftSketch.title, model, requiring: .swiftSketch)
      try propose(PopulationMarkSource.flow.title, flow, requiring: .flow)
      try propose("Model and features", features + model, requiring: .swiftSketch)
      try propose("Model and contour", model + outline, requiring: .contour)
      try propose("Model and sketch", model + sketch, requiring: .sketch)
      try propose(PopulationMarkSource.contour.title, outline, requiring: .contour)
    default: throw PopulationError.invalidHistory
    }
    guard panel.count >= 2 else { throw PopulationError.noLines }
    return panel
  }
}
