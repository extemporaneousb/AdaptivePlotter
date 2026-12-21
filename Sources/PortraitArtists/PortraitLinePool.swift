import Foundation
import PlotterModel
import PortraitCore

/// Frozen once per crop. Index is meaningful only inside this ordered pool.
package struct PortraitLinePool: Codable, Sendable {
  package let raster: PortraitRaster
  package let bank: PopulationMarkBank
  package let order: [PopulationMarkSource]
  package let swiftSketchReceipt: SwiftSketchInference.Receipt?

  // Absent in the first-generation archive. Never reinterpret its line IDs.
  package let fieldWidth: Double?
  package var isHistorical: Bool { fieldWidth == nil }

  package init(raster: PortraitRaster, width: Double = 0.4, study: PopulationStudy = .styles,
    extending existing: PortraitLinePool? = nil, inferred: [PopulationMarkSource: [[CGPoint]]] = [:],
    swiftSketchReceipt: SwiftSketchInference.Receipt? = nil) throws {
    guard width.isFinite, width > 0 else { throw PopulationError.invalidHistory }
    fieldWidth = width
    self.raster = raster
    bank = try PopulationMarkBank(raster: raster, width: width, study: study, extending: existing,
      inferred: inferred, includeContinuations: true)
    let available = bank.layers.keys
    order = PopulationMarkSource.allCases.filter { available.contains($0) }
    self.swiftSketchReceipt = available.contains(.swiftSketch) ? swiftSketchReceipt ?? existing?.swiftSketchReceipt : nil
  }

  package func indexed() throws -> PopulationIndex {
    try raster.validateAnalysisEvidence()
    guard Set(order) == Set(bank.layers.keys), Set(order).count == order.count,
      swiftSketchReceipt == nil || bank.layers[.swiftSketch]?.isEmpty == false else {
      throw PopulationError.invalidHistory
    }
    return try PopulationIndex(pool: self)
  }
}

package enum PopulationError: LocalizedError {
  case noLines, invalidHistory, noParent, noFace, noVariation, noOmission, archived
  package var errorDescription: String? {
    switch self {
    case .noOmission: "No contour could be opened on this crop. Try a different crop or compare other artists."
    case .noVariation: "No further variations passed the stroke checks. Choose another drawing or try a different crop."
    case .archived: "This earlier study is available for review. Draw again from its crop to use checked strokes."
    case .noLines: "Too few distinct marks to draw. Try a larger crop or include the background."
    case .invalidHistory: "These drawings do not match their stored lines or source photo."
    case .noParent: "Choose an available drawing and try again."
    case .noFace: "This crop has no usable face regions. Try a wider crop or choose Mark styles."
    }
  }
}

/// Shared, transient lookup for crossover, mutation, fitness and previews.
/// A genome is a sorted set of indices, never a replacement rendering recipe.
package struct PopulationIndex: Sendable {
  struct Line: Sendable {
    let artist: PopulationMarkSource
    let mark: PopulationMark
    // Immutable Stroke input. All programs that reuse this gene can share
    // its field coordinates, including large historical reserve rosters.
    let fieldPoints: [Point2<FieldSpace>]
    let tile: Int
    // A path can cross several grid cells. Compute the coverage and local ink
    // once per crop, so scoring a subset doesn't have to resample its vertices.
    let footprint: [(cell: Int, ink: Double)]
    let length: Double
    let straightness: Double
    let vertical: Double
  }
  let lines: [Line]
  let occupied: Int
  let featureCells: Int
  let families: [PopulationMarkSource]
  let raster: PortraitRaster
  let aspect: Double
  let penWidth: Double
  let historical: Bool
  private let conflicts: [[Int]]?
  let alternatives: [Int: Int]

  init(pool: PortraitLinePool) throws {
    raster = pool.raster
    aspect = pool.raster.sourceCropExtent?.aspectRatio ?? Double(pool.raster.width) / Double(pool.raster.height)
    penWidth = pool.fieldWidth ?? 0.4
    historical = pool.isHistorical
    guard aspect.isFinite, aspect > 0, penWidth > 0, penWidth.isFinite else { throw PopulationError.invalidHistory }
    func cell(_ p: CGPoint) -> Int {
      min(11, Int(12 * p.x)) + 12 * min(11, Int(12 * p.y))
    }
    let field = try PopulationNativeProducer.fieldExtent(for: pool.raster)
    var all = [Line]()
    var offsets = [PopulationMarkSource: Int]()
    for artist in pool.order {
      offsets[artist] = all.count
      for mark in pool.bank.layers[artist] ?? [] {
        try Task.checkCancellation()
        guard let a = mark.points.first, let b = mark.points.last else { throw PopulationError.invalidHistory }
        var touched = [Int: Double](), length = 0.0, vertical = 0.0
        for (p, q) in zip(mark.points, mark.points.dropFirst()) {
          let dx = q.x - p.x, dy = q.y - p.y
          let segment = hypot(dx * aspect, dy)
          length += segment
          vertical += abs(dy)
          let n = max(1, Int(ceil(max(abs(dx), abs(dy)) * 24)))
          for j in 0..<n {
            let t = (Double(j) + 0.5) / Double(n)
            let pos = CGPoint(x: p.x + dx * t, y: p.y + dy * t)
            touched[cell(pos), default: 0] += segment / Double(n)
          }
        }
        guard length > 0, length.isFinite else { throw PopulationError.invalidHistory }
        let straight = hypot((b.x - a.x) * aspect, b.y - a.y) / length
        let points = try PopulationNativeProducer.fieldPath(mark.points, field: field)
        all.append(.init(artist: artist, mark: mark, fieldPoints: points, tile: cell(mark.points[mark.points.count / 2]),
          footprint: touched.sorted { $0.key < $1.key }.map { ($0.key, $0.value) },
          length: length, straightness: min(1, straight), vertical: vertical / length))
      }
    }
    guard all.count >= 2 else { throw PopulationError.noLines }
    lines = all
    var alternatives = [Int: Int]()
    for id in all.indices where all[id].artist == .continuation {
      // continuationOf is a layer-local index. Archives freeze their own
      // order, so the source need not occupy the beginning of the line pool.
      let family = all[id].artist.family
      guard let offset = offsets[family], let local = all[id].mark.continuationOf,
        local >= 0, local < all.count - offset else { throw PopulationError.invalidHistory }
      let source = offset + local
      guard all[source].artist == family, alternatives[source] == nil
      else { throw PopulationError.invalidHistory }
      alternatives[source] = id
      alternatives[id] = source
    }
    self.alternatives = alternatives
    occupied = Set(all.flatMap { $0.footprint.map(\.cell) }).count
    featureCells = Set(all.filter { $0.mark.region == .features }.flatMap { $0.footprint.map(\.cell) }).count
    conflicts = historical ? nil : try? PopulationGeometry.conflicts(all.map { $0.mark.points },
      aspect: aspect, width: penWidth)
    try Task.checkCancellation()
    families = pool.order.filter { !(pool.bank.layers[$0] ?? []).isEmpty }
  }

  func featureAnchors(_ ids: [Int]) -> Set<Int> {
    var best = [Int: Int]()
    for id in ids where lines[id].mark.region == .features {
      let line = lines[id]
      if let other = best[line.tile], lines[other].mark.rank <= line.mark.rank { continue }
      best[line.tile] = id
    }
    return Set(best.values)
  }

  package func composition(_ member: PopulationMember) -> String {
    let groups = Dictionary(grouping: member.lines) { lines[$0].artist }
    return families.compactMap { artist in
      groups[artist].map { "\(artist.title) \($0.count)" }
    }.joined(separator: "  ·  ")
  }

  package func usesSwiftSketch(_ member: PopulationMember) -> Bool {
    member.valid(in: self) && member.lines.contains { lines[$0].artist == .swiftSketch }
  }

  package func matches(_ pool: PortraitLinePool) -> Bool {
    guard pool.raster == raster, pool.fieldWidth == penWidth else { return false }
    var offset = 0
    for artist in pool.order {
      for mark in pool.bank.layers[artist] ?? [] {
        guard offset < lines.count, lines[offset].artist == artist, lines[offset].mark == mark else { return false }
        offset += 1
      }
    }
    return offset == lines.count
  }

  func strokePaths(for member: PopulationMember) throws -> [[Point2<FieldSpace>]] {
    _ = try checkedPaths(for: member)
    return member.lines.map { lines[$0].fieldPoints }
  }

  package func checkedPaths(for candidate: PopulationMember) throws -> [[CGPoint]] {
    let paths = try paths(for: candidate)
    guard paths.count <= DrawingExchangeLimits.maximumStrokes,
      paths.reduce(0, { $0 + $1.count }) <= DrawingExchangeLimits.maximumPoints
    else { throw PopulationError.invalidHistory }
    let check = compatibility(candidate.lines)
    guard check.analysisIsComplete, check.indices == candidate.lines else { throw PopulationError.invalidHistory }
    return paths
  }

  package func paths(for candidate: PopulationMember) throws -> [[CGPoint]] {
    guard candidate.valid(in: self) else { throw PopulationError.invalidHistory }
    return candidate.lines.map { lines[$0].mark.points }
  }

  /// A cross can introduce collinear strokes from two compatible parents.
  /// Keep admitted paths whole and return canonical traversal order.
  func compatible(_ ids: [Int]) -> [Int] {
    compatibility(ids).indices
  }

  private func compatibility(_ ids: [Int]) -> PopulationGeometry.Compatibility {
    if let conflicts {
      var blocked = Set<Int>(), keep = [Int]()
      for id in ids where !blocked.contains(id) {
        keep.append(id)
        blocked.insert(id)
        blocked.formUnion(conflicts[id])
      }
      return PopulationGeometry.Compatibility(indices: keep.sorted(), analysisIsComplete: true)
    }
    let check = PopulationGeometry.compatibleSelection(ids.map { lines[$0].mark.points },
      aspect: aspect, width: penWidth)
    return PopulationGeometry.Compatibility(indices: check.indices.map { ids[$0] }.sorted(),
      analysisIsComplete: check.analysisIsComplete)
  }

  /// Reuse the crop's per-line coverage only for an exact compiled match.
  /// A serialized member's claimed fitness is never a score input.
  package func metrics(for artwork: ArtistArtwork, member: PopulationMember) throws -> PopulationMetrics {
    let program = artwork.program
    guard member.valid(in: self), program.id.rawValue == member.id,
      program.fieldExtent == (try PopulationNativeProducer.fieldExtent(for: raster)),
      program.strokes.first?.style.nominalLineWidth == penWidth,
      program.strokes.count == member.lines.count else { throw PopulationError.invalidHistory }
    for (stroke, id) in zip(program.strokes, member.lines) {
      guard stroke.path.points == lines[id].fieldPoints else { throw PopulationError.invalidHistory }
    }
    return evaluate(member.lines)
  }

  /// Coverage follows the visible centerlines. No RGB, opacity or pressure
  /// variable can affect either the descriptor or the retained program.
  package func evaluate(_ ids: [Int]) -> PopulationMetrics {
    var cells = [Double](repeating: 0, count: 144)
    var featureTiles = Set<Int>()
    var salience = 0.0, ink = 0.0, face = 0.0
    var weights: [PopulationMarkSource: Double] = [:]
    var parts = [String: Double]()
    var straight = 0.0, vertical = 0.0
    var local = [Double](repeating: 0, count: 36)
    for id in ids {
      let line = lines[id], m = line.mark
      let weight = line.length
      straight += line.straightness * weight
      vertical += line.vertical * weight
      let artist = line.artist.family
      weights[artist, default: 0] += weight
      parts[artist.rawValue + "." + m.region.rawValue, default: 0] += weight
      ink += weight
      salience += m.salience * weight
      for (cell, length) in line.footprint {
        cells[cell] += length
        local[cell / 24 * 6 + cell % 12 / 2] += length
        if m.region == .features { featureTiles.insert(cell) }
      }
      if m.region == .face { face += weight }
    }
    let dominant = families.max { weights[$0, default: 0] < weights[$1, default: 0] }!
    let coverage = Double(cells.filter { $0 > 0 }.count) / Double(occupied)
    let focus = featureCells > 0 ? Double(featureTiles.count) / Double(featureCells) : coverage
    let crowding = cells.reduce(0) { $0 + max(0, $1 - 0.7) } / ink
    var features = parts.mapValues { $0 / ink }
    for (i, value) in local.enumerated() where value > 0 {
      features["ink.\(i)"] = min(1, value / max(0.1, ink) * 6)
    }
    // Preserve count resolution above the legacy 4,000-lift saturation.
    features["strokeLog"] = log1p(Double(ids.count)) / log(100_001.0)
    features["straightness"] = straight / ink
    features["vertical"] = vertical / ink
    features["continuity"] = min(1, ink / (Double(ids.count) * 0.12))
    return .init(family: dominant, salience: salience / ink, coverage: coverage,
      featureCoverage: focus, faceInk: face / ink, crowding: crowding, ink: ink, lifts: ids.count, shares: features)
  }
}

package struct PopulationMetrics: Codable, Equatable, Sendable {
  package let family: PopulationMarkSource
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
  package var isReference: Bool? = nil
  /// Founder identities survive a slot replacement, including across app restarts.
  package var anchorIDs: [UUID]? = nil
  package func valid(in index: PopulationIndex) -> Bool {
    !lines.isEmpty && lines.count == metrics.lifts && lines.first! >= 0
      && lines.last! < index.lines.count && zip(lines, lines.dropFirst()).allSatisfy(<)
  }
}

/// One seeded search. Each array records survivors after a machine step,
/// retaining all ancestry required to interpret the final displayed set.
package struct PopulationSearch: Codable, Sendable {
  package let seed: UInt64
  package let study: PopulationStudy
  package let steps: [[PopulationMember]]
  // Retain the original wire bytes on canonical re-encoding of old searches.
  // New births cannot accept either historical model as input.
  private struct HistoricalScore: Codable, Sendable {
    struct Direction: Codable, Sendable { let more, less: Int }
    let weights: [String: Double]
    let count: Int
    let exemplars: [[String: Double]]?
    let informativePairs: Int?
    let directions: [String: Direction]?
  }
  private var preference: HistoricalScore?
  private var breederPreference: HistoricalScore?

  package init(seed: UInt64, study: PopulationStudy, steps: [[PopulationMember]]) {
    self.seed = seed
    self.study = study
    self.steps = steps
  }
  package var lineage: PopulationLineage? = nil
  /// Only explicit artist picks constrain subsequent single-parent variations.
  package var selectedArtist: PopulationMarkSource?
  package var additionalFounders: [PopulationMember]? = nil
  package var members: [PopulationMember] { steps.last ?? [] }
  package var reserve: [PopulationMember] { lineage?.reserve ?? additionalFounders ?? [] }
  package var population: [PopulationMember] { members + reserve }

  /// Starting panels may already be scored. Their first step is the original
  /// reference until a later birth creates a separate lineage.
  package var references: [PopulationMember] {
    if let lineage { return lineage.anchors }
    return steps.count > 1 ? steps[0] : []
  }

  package var reviewable: [PopulationMember] { population + references }

  package func reference(for member: PopulationMember) -> PopulationMember? {
    if let anchor = member.anchorIDs?.first {
      return references.first { $0.id == anchor }
    }
    return members.first { $0.isReference == true }
  }
}

/// A single stable grid position changes per turn. The roots are frozen,
/// so automatic selection cannot quietly lower its own structural baseline.
package struct PopulationLineage: Codable, Sendable {
  package let slot: Int
  package let anchors: [PopulationMember]
  package let eligibleIDs: [UUID]
  package let migrated: Bool
  package let sparseChoices: Int
  package var reserve: [PopulationMember]
  /// Present only for a batch requested from one explicit selection.
  package var variationSource: UUID?

  package init(slot: Int, anchors: [PopulationMember], eligibleIDs: [UUID], migrated: Bool, sparseChoices: Int,
    reserve: [PopulationMember] = []) {
    self.slot = slot
    self.anchors = anchors
    self.eligibleIDs = eligibleIDs
    self.migrated = migrated
    self.sparseChoices = sparseChoices
    self.reserve = reserve
  }
}
