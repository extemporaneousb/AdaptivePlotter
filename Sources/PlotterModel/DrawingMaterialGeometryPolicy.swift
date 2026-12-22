import Foundation

/// Pen-relative fidelity thresholds in the metric of the geometry being checked.
public enum DrawingMaterialGeometryPolicy {
  /// Nominal pen for new drawings and profiles. A selected profile takes priority.
  package static let referencePenWidthMM = 0.4

  public struct WidthSelection: Hashable, Sendable {
    public enum Source: String, Codable, Hashable, Sendable {
      case nominal, nominalFallback, controllerCoordinateEstimate, independentlyMeasured, recordedBound
    }

    public let width: Double
    public let source: Source
    public let qualification: MaterialWidthQualification
    public let depositedWidth: DepositedWidthDistribution?
    public let measurementEvidenceID: UUID?
  }

  /// The consumer owns the current applicability comparison. A retained width
  /// can influence geometry only under the conditions that produced it.
  public static func selectWidth(
    profile: DrawingMaterialProfileRevision, measurementIsApplicable: Bool
  ) -> WidthSelection {
    let source: WidthSelection.Source
    let hasApplicableDistribution = measurementIsApplicable && profile.depositedWidth != nil
    switch profile.qualification {
    case .nominal:
      source = .nominal
    case .controllerCoordinateEstimate:
      source = hasApplicableDistribution ? .controllerCoordinateEstimate : .nominalFallback
    case .independentlyMeasured:
      source = hasApplicableDistribution ? .independentlyMeasured : .nominalFallback
    case .bounded, .unavailable:
      source = hasApplicableDistribution ? .recordedBound : .nominalFallback
    }
    if source == .nominal || source == .nominalFallback {
      return WidthSelection(width: profile.nominalWidthMM, source: source, qualification: .nominal,
        depositedWidth: nil, measurementEvidenceID: nil)
    }
    return WidthSelection(width: profile.conservativeWidthMM, source: source, qualification: profile.qualification,
      depositedWidth: profile.depositedWidth, measurementEvidenceID: profile.measurementEvidenceID)
  }

  public static func minimumUsefulLength(width: Double) -> Double { width }
  public static func minimumClearGap(width: Double) -> Double { width * 0.5 }
  public static func minimumCenterlineSpacing(width: Double) -> Double { width * 1.5 }
}

package enum DrawingMaterialCrowding: Equatable {
  case retrace
  case closeParallel
  case overlappingCaps
}

package struct DrawingMaterialSegment {
  package let start: CGPoint
  package let end: CGPoint
  package let length: Double

  package init(_ start: CGPoint, _ end: CGPoint) {
    self.start = start
    self.end = end
    length = hypot(end.x - start.x, end.y - start.y)
  }

  package func point(at fraction: Double) -> CGPoint {
    if fraction == 0 { return start }
    if fraction == 1 { return end }
    return CGPoint(x: start.x + (end.x - start.x) * fraction,
      y: start.y + (end.y - start.y) * fraction)
  }

  /// The interval is in this segment's authored direction, for explicit repair.
  /// Call only for a pair already classified as a retrace.
  package func retracedInterval(by other: Self) -> ClosedRange<Double>? {
    let unit = direction
    let a = dot(other.start - start, unit) / length
    let b = dot(other.end - start, unit) / length
    let lower = max(0, min(a, b)), upper = min(1, max(a, b))
    return upper > lower ? lower...upper : nil
  }

  fileprivate var canonical: Self { end.precedes(start) ? Self(end, start) : self }
  private var direction: CGPoint {
    CGPoint(x: (end.x - start.x) / length, y: (end.y - start.y) / length)
  }

  fileprivate func boundsCouldCrowd(_ other: Self, spacing: Double) -> Bool {
    max(min(start.x, end.x), min(other.start.x, other.end.x))
      - min(max(start.x, end.x), max(other.start.x, other.end.x)) < spacing
    && max(min(start.y, end.y), min(other.start.y, other.end.y))
      - min(max(start.y, end.y), max(other.start.y, other.end.y)) < spacing
  }

  fileprivate func crowding(
    with other: Self, spacing: Double, ordinaryJoint: Bool
  ) -> DrawingMaterialCrowding? {
    // Canonicalize the operations as well as the test. Exchanging the inputs or
    // reversing either segment must produce the same result near thresholds.
    let a = canonical, b = other.canonical
    if b.start.precedes(a.start) || (a.start == b.start && b.end.precedes(a.end)) {
      return b.classify(a, spacing: spacing, ordinaryJoint: ordinaryJoint)
    }
    return a.classify(b, spacing: spacing, ordinaryJoint: ordinaryJoint)
  }

  private func classify(_ other: Self, spacing: Double, ordinaryJoint: Bool) -> DrawingMaterialCrowding? {
    let u = direction, v = other.direction
    let alignment = dot(u, v)
    guard abs(alignment) >= cos(.pi / 12) else { return nil }

    // Both intervals are projected onto the same unoriented angle bisector.
    // A projection onto either segment alone would give different answers.
    let sign = alignment >= 0 ? 1.0 : -1.0
    let axis = CGPoint(x: (u.x + sign * v.x) * 0.5, y: (u.y + sign * v.y) * 0.5)
    let relativeStart = other.start - start, relativeEnd = other.end - start
    let endProjection = dot(end - start, axis)
    let startProjection = dot(relativeStart, axis), otherEndProjection = dot(relativeEnd, axis)
    let overlap = min(endProjection, max(startProjection, otherEndProjection))
      - max(0, min(startProjection, otherEndProjection))
    let tolerance = min(1e-10 * max(length, other.length), spacing * 1e-6)
    guard overlap > tolerance * hypot(axis.x, axis.y) else { return nil }

    let sideA = cross(u, relativeStart), sideB = cross(u, relativeEnd)
    let sideC = cross(v, start - other.start), sideD = cross(v, end - other.start)
    if max(abs(sideA), abs(sideB), abs(sideC), abs(sideD)) <= tolerance { return .retrace }
    if ordinaryJoint || (straddle(sideA, sideB) && straddle(sideC, sideD)) { return nil }

    let distance = min(
      distance(to: other.start, direction: u), distance(to: other.end, direction: u),
      other.distance(to: start, direction: v), other.distance(to: end, direction: v))
    return distance < spacing ? .closeParallel : nil
  }

  /// A positive break between collinear marks can disappear under two round
  /// caps even when there is no projected overlap. Preserve intentional joints.
  fileprivate func closesGap(to other: Self, diameter: Double) -> Bool {
    let u = direction
    let a = other.start - start, b = other.end - start
    let tolerance = min(1e-10 * max(length, other.length), diameter * 1e-6)
    guard max(abs(cross(u, a)), abs(cross(u, b))) <= tolerance else { return false }
    let p = dot(u, a), q = dot(u, b)
    let gap = max(min(p, q) - length, -max(p, q))
    return gap > tolerance && gap < diameter
  }

  private func distance(to point: CGPoint, direction: CGPoint) -> Double {
    let relative = point - start
    let along = dot(relative, direction)
    return hypot(along - min(length, max(0, along)), cross(direction, relative))
  }
}

package struct DrawingMaterialPathSegment {
  package let geometry: DrawingMaterialSegment
  package let strokeIndex: Int
  package let ordinal: Int
  package var closesStroke: Bool
  // Only actual pen-down / pen-up ends carry caps. Internal vertices and
  // closed contours must not become extra endpoints through tessellation.
  package var openStart: Bool
  package var openEnd: Bool

  package init(_ geometry: DrawingMaterialSegment, strokeIndex: Int, ordinal: Int, closesStroke: Bool = false,
    openStart: Bool = false, openEnd: Bool = false) {
    self.geometry = geometry
    self.strokeIndex = strokeIndex
    self.ordinal = ordinal
    self.closesStroke = closesStroke
    self.openStart = openStart
    self.openEnd = openEnd
  }

  private func overlapsCaps(of other: Self, diameter: Double) -> Bool {
    guard openStart || openEnd, other.openStart || other.openEnd else { return false }
    let a = geometry, b = other.geometry
    let tolerance = min(1e-10 * max(a.length, b.length), diameter * 1e-6)
    func overlaps(_ p: CGPoint, _ q: CGPoint) -> Bool {
      let d = hypot(p.x - q.x, p.y - q.y)
      return d > tolerance && d < diameter * (1 - 1e-10)
    }
    guard (openStart && other.openStart && overlaps(a.start, b.start))
      || (openStart && other.openEnd && overlaps(a.start, b.end))
      || (openEnd && other.openStart && overlaps(a.end, b.start))
      || (openEnd && other.openEnd && overlaps(a.end, b.end)) else { return false }

    // A crossing or T joint has no positive gap. Include endpoint contact
    // within the same numerical tolerance used for coincident endpoints.
    guard a.boundsCouldCrowd(b, spacing: tolerance) else { return true }
    func separates(_ edge: DrawingMaterialSegment, _ other: DrawingMaterialSegment) -> Bool {
      let u = edge.end - edge.start
      let p = cross(u, other.start - edge.start), q = cross(u, other.end - edge.start)
      return min(p, q) > tolerance * edge.length || max(p, q) < -tolerance * edge.length
    }
    return separates(a, b) || separates(b, a)
  }

  package func crowding(with other: Self, spacing: Double, capDiameter: Double? = nil) -> DrawingMaterialCrowding? {
    let adjacent = strokeIndex == other.strokeIndex && (
      abs(ordinal - other.ordinal) == 1
        || (ordinal == 0 && other.closesStroke) || (other.ordinal == 0 && closesStroke))
    let joint = adjacent && (geometry.start == other.geometry.end || geometry.end == other.geometry.start)
    if let conflict = geometry.crowding(with: other.geometry, spacing: spacing, ordinaryJoint: joint) {
      return conflict
    }
    guard let capDiameter, strokeIndex != other.strokeIndex else { return nil }
    // Keep the v2 collinear check for old receipts. A current path also
    // carries endpoint flags so offset and angled near misses are detected.
    return geometry.closesGap(to: other.geometry, diameter: capDiameter)
      || overlapsCaps(of: other, diameter: capDiameter) ? .overlappingCaps : nil
  }
}

package enum DrawingMaterialGeometryBudgetError: LocalizedError {
  case pairs, spatial, indexEntries, indexSegments

  package var errorDescription: String? {
    switch self {
    case .pairs: "Material geometry comparison budget exhausted."
    case .spatial: "Material geometry spatial work budget exhausted."
    case .indexEntries: "Material geometry spatial index entry budget exhausted."
    case .indexSegments: "Material geometry segment index budget exhausted."
    }
  }
}

package struct DrawingMaterialGeometryWork {
  private var pairs = 0
  private var spatial = 0
  private let maximumPairs: Int
  private let maximumSpatial: Int
  private let cancellationCheck: () throws -> Void

  package init(maximumPairs: Int, maximumSpatial: Int,
    cancellationCheck: @escaping () throws -> Void = { try Task.checkCancellation() }) {
    self.maximumPairs = maximumPairs
    self.maximumSpatial = maximumSpatial
    self.cancellationCheck = cancellationCheck
  }

  fileprivate mutating func spendPair() throws {
    guard pairs < maximumPairs else { throw DrawingMaterialGeometryBudgetError.pairs }
    pairs += 1
  }

  fileprivate mutating func spendSpatial() throws {
    guard spatial < maximumSpatial else { throw DrawingMaterialGeometryBudgetError.spatial }
    if spatial.isMultiple(of: 128) { try cancellationCheck() }
    spatial += 1
  }
}

/// Incremental broad phase in the same metric as the pair policy.
package struct DrawingMaterialSegmentIndex {
  private struct Cell: Hashable { let x: Int; let y: Int }

  private let spacing: Double
  private let cellSize: Double
  private let maximumSegments: Int
  private let maximumEntries: Int
  private var cells: [Cell: [Int]] = [:]
  private var entryCount = 0
  package private(set) var segments: [DrawingMaterialPathSegment] = []

  package init(spacing: Double, span: Double, maximumSegments: Int, maximumEntries: Int) {
    self.spacing = spacing
    // At most 256 steps along either axis for field-bounded geometry. If
    // 2.5 * spacing overflows, all finite coordinates use the same cell.
    cellSize = max(spacing * 2.5, span / 128, Double.leastNormalMagnitude)
    self.maximumSegments = maximumSegments
    self.maximumEntries = maximumEntries
  }

  private func sampledCells(_ segment: DrawingMaterialSegment) throws -> [Cell] {
    let canonical = segment.canonical
    let span = max(abs(segment.end.x - segment.start.x), abs(segment.end.y - segment.start.y))
    guard let steps = Int(exactly: max(1, ceil((span / cellSize) * 2))), steps <= 258 else {
      throw DrawingMaterialGeometryBudgetError.spatial
    }
    var sampled: [Cell] = []
    for step in 0...steps {
      let point = canonical.point(at: Double(step) / Double(steps))
      guard let x = Int(exactly: floor(point.x / cellSize)), let y = Int(exactly: floor(point.y / cellSize)),
        x > Int.min, x < Int.max, y > Int.min, y < Int.max else {
        throw DrawingMaterialGeometryBudgetError.spatial
      }
      let cell = Cell(x: x, y: y)
      if sampled.last != cell { sampled.append(cell) }
    }
    return sampled
  }

  package mutating func insert(_ segment: DrawingMaterialPathSegment) throws {
    guard segments.count < maximumSegments else { throw DrawingMaterialGeometryBudgetError.indexSegments }
    let occupied = try sampledCells(segment.geometry)
    guard occupied.count <= maximumEntries - entryCount else { throw DrawingMaterialGeometryBudgetError.indexEntries }
    let id = segments.count
    segments.append(segment)
    entryCount += occupied.count
    for cell in occupied { cells[cell, default: []].append(id) }
  }

  /// Return true if the visitor requests early exit. Visit each candidate at
  /// most once and charge duplicate bucket entries to the spatial work budget.
  package func visitConflicts(with segment: DrawingMaterialPathSegment, work: inout DrawingMaterialGeometryWork,
    capDiameter: Double? = nil,
    _ visitor: (DrawingMaterialPathSegment, DrawingMaterialCrowding) throws -> Bool) throws -> Bool {
    guard !segments.isEmpty else { return false }
    var visitedCells = Set<Cell>()
    var visitedSegments = Set<Int>()
    // Every point is at most 1/4 cell from a sample in either axis. A pair
    // closer than spacing (at most 0.4 cell) therefore has adjacent samples.
    for sample in try sampledCells(segment.geometry) {
      for dy in -1...1 {
        for dx in -1...1 {
          let cell = Cell(x: sample.x + dx, y: sample.y + dy)
          guard visitedCells.insert(cell).inserted else { continue }
          try work.spendSpatial()
          for id in cells[cell] ?? [] {
            try work.spendSpatial()
            guard visitedSegments.insert(id).inserted else { continue }
            let other = segments[id]
            guard segment.geometry.boundsCouldCrowd(other.geometry, spacing: spacing) else { continue }
            try work.spendPair()
            if let conflict = segment.crowding(with: other, spacing: spacing, capDiameter: capDiameter),
              try visitor(other, conflict) {
              return true
            }
          }
        }
      }
    }
    return false
  }
}

private extension CGPoint {
  func precedes(_ other: Self) -> Bool { x < other.x || (x == other.x && y < other.y) }

  static func - (lhs: Self, rhs: Self) -> Self { CGPoint(x: lhs.x - rhs.x, y: lhs.y - rhs.y) }
}

private func dot(_ lhs: CGPoint, _ rhs: CGPoint) -> Double { lhs.x * rhs.x + lhs.y * rhs.y }
private func cross(_ lhs: CGPoint, _ rhs: CGPoint) -> Double { lhs.x * rhs.y - lhs.y * rhs.x }
private func straddle(_ first: Double, _ second: Double) -> Bool {
  (first < 0 && second > 0) || (first > 0 && second < 0)
}
