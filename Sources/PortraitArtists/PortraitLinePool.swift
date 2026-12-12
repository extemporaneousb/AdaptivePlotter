import Foundation

/// Frozen once per crop. Index is meaningful only inside this ordered pool.
package struct PortraitLinePool: Codable, Sendable {
  package let raster: PortraitRaster
  package let bank: PopulationMarkBank
  package let order: [PopulationArtist]

  package init(raster: PortraitRaster) throws {
    self.raster = raster
    bank = try PopulationMarkBank(raster: raster)
    order = PopulationArtist.allCases
  }

  package func indexed() throws -> PopulationIndex {
    try raster.validateAnalysisEvidence()
    guard Set(order) == Set(bank.layers.keys), Set(order).count == order.count else {
      throw PopulationError.invalidHistory
    }
    return try PopulationIndex(pool: self)
  }
}

package enum PopulationError: LocalizedError {
  case noLines, invalidHistory, noParent, noFace
  package var errorDescription: String? {
    switch self {
    case .noLines: "Too few distinct marks for a population. Try a larger crop or include the background."
    case .invalidHistory: "The saved population does not match its line pool or source photo."
    case .noParent: "Choose at least one parent to evolve this generation."
    case .noFace: "This crop has no usable face regions. Try a wider crop or choose Mark styles."
    }
  }
}

/// Shared, transient lookup for crossover, mutation, fitness and previews.
/// A genome is a sorted set of indices, never a replacement rendering recipe.
package struct PopulationIndex: Sendable {
  struct Line: Sendable {
    let artist: PopulationArtist
    let mark: PopulationMark
    let tile: Int
  }
  let lines: [Line]
  let occupied: Int
  let featureCells: Int
  let families: [PopulationArtist]

  init(pool: PortraitLinePool) throws {
    var all = [Line]()
    for artist in pool.order {
      for mark in pool.bank.layers[artist] ?? [] {
        guard !mark.points.isEmpty else { throw PopulationError.invalidHistory }
        let p = mark.points[mark.points.count / 2]
        let tile = min(11, Int(12 * p.x)) + 12 * min(11, Int(12 * p.y))
        all.append(.init(artist: artist, mark: mark, tile: tile))
      }
    }
    guard all.count >= 12 else { throw PopulationError.noLines }
    lines = all
    occupied = Set(all.map(\.tile)).count
    featureCells = Set(all.filter { $0.mark.region == .features }.map(\.tile)).count
    families = pool.order.filter { !(pool.bank.layers[$0] ?? []).isEmpty }
  }

  package func paths(for candidate: PopulationMember) throws -> [[CGPoint]] {
    guard candidate.valid(in: self) else { throw PopulationError.invalidHistory }
    return candidate.lines.map { lines[$0].mark.points }
  }

  /// Measure distribution and evidence on actual selected geometry. All terms
  /// are proxies. Short stipples occupy space but contribute little path length.
  func evaluate(_ ids: [Int]) -> PopulationMetrics {
    var cells = [Double](repeating: 0, count: 144)
    var featureTiles = Set<Int>()
    var salience = 0.0, ink = 0.0, face = 0.0
    var weights: [PopulationArtist: Double] = [:]
    var parts = [String: Double]()
    for id in ids {
      let line = lines[id], m = line.mark
      let weight = max(m.length, 0.005)
      weights[line.artist, default: 0] += weight
      parts[line.artist.rawValue + "." + m.region.rawValue, default: 0] += weight
      ink += weight
      cells[line.tile] += weight
      salience += m.salience * weight
      if m.region == .features { featureTiles.insert(line.tile) }
      if m.region == .face { face += weight }
    }
    let dominant = families.max { weights[$0, default: 0] < weights[$1, default: 0] }!
    let coverage = Double(cells.filter { $0 > 0 }.count) / Double(occupied)
    let focus = featureCells > 0 ? Double(featureTiles.count) / Double(featureCells) : coverage
    let crowding = cells.reduce(0) { $0 + max(0, $1 - 0.7) } / ink
    return .init(family: dominant, salience: salience / ink, coverage: coverage,
      featureCoverage: focus, faceInk: face / ink, crowding: crowding, ink: ink, lifts: ids.count, shares: parts.mapValues { $0 / ink })
  }
}

package struct PopulationMetrics: Codable, Equatable, Sendable {
  package let family: PopulationArtist
  package let salience, coverage, featureCoverage, faceInk, crowding, ink: Double
  package let lifts: Int
  let shares: [String: Double]
  package var features: [String: Double] {
    var result = shares
    result["coverage"] = coverage
    result["features"] = featureCoverage
    result["crowding"] = crowding
    result["face"] = faceInk
    result["lifts"] = min(1, Double(lifts) / 4000)
    result["salience"] = salience
    return result
  }
  package var score: Double {
    0.38 * featureCoverage + 0.30 * coverage + 0.32 * salience
      - 0.18 * crowding - 0.08 * faceInk - 0.06 * min(1, Double(lifts) / 4000)
  }
}

package struct PopulationMember: Codable, Identifiable, Equatable, Sendable {
  package let id: UUID
  package let name: String
  package let lines: [Int]
  package let parents: [UUID]
  package let metrics: PopulationMetrics
  package func valid(in index: PopulationIndex) -> Bool {
    !lines.isEmpty && lines.count == metrics.lifts && lines.first! >= 0
      && lines.last! < index.lines.count && zip(lines, lines.dropFirst()).allSatisfy(<)
  }
}

package enum PopulationStudy: String, Codable, CaseIterable, Sendable {
  case styles, restraint, accents
  package var title: String {
    switch self {
    case .styles: "Mark styles"
    case .restraint: "Facial detail"
    case .accents: "Feature lines"
    }
  }
  package var question: String {
    switch self {
    case .styles: "Which marks carry the likeness?"
    case .restraint: "Can we leave the cheeks quiet? Compare fewer and more strokes classified as facial shading."
    case .accents: "Do observed Flow lines help? Swap only the strokes tagged as facial features."
    }
  }
}

/// One seeded search. Each array records survivors after a machine step,
/// retaining all ancestry required to interpret the final displayed set.
package struct PopulationSearch: Codable, Sendable {
  package let seed: UInt64
  package let study: PopulationStudy
  package let steps: [[PopulationMember]]
  package var preference: PortraitPreference? = nil
  package var members: [PopulationMember] { steps.last ?? [] }
}

