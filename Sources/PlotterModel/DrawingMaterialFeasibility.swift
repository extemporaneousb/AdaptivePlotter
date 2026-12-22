import Foundation

/// A diagnostic of an immutable program at one exact accepted placement. Counts
/// describe examined geometry; they are lower bounds when analysis is incomplete.
/// The gap and useful-length fields are policy requirements, not observed minima.
public struct DrawingMaterialFeasibilityReport: Codable, Hashable, Sendable, CanonicalEncodable {
  public let profileKey: String
  public let programHash: String
  public let placementHash: String
  /// Nil only in reports serialized before the width source was recorded.
  public let widthSource: DrawingMaterialGeometryPolicy.WidthSelection.Source?
  public let conservativeWidthMM: Double
  /// Authored field height at the minimum controller-space scale. For camera
  /// placements this is a conservative spacing reference, not a physical height.
  public let drawingHeightMM: Double
  public let minimumClearGapMM: Double
  public let minimumUsefulLengthMM: Double
  public let shortStrokeCount: Int
  public let closeSegmentPairCount: Int
  public let examinedSegmentCount: Int
  public let analysisIsComplete: Bool
  public let limitations: [String]
  public let summary: String

  public func encodeCanonical(to encoder: inout CanonicalEncoder) throws {
    try encoder.appendString(widthSource == nil ? "DrawingMaterialFeasibilityReport-v1" : "DrawingMaterialFeasibilityReport-v2")
    if let widthSource { try encoder.appendString(widthSource.rawValue) }
    for value in [profileKey, programHash, placementHash] { try encoder.appendString(value) }
    for value in [conservativeWidthMM, drawingHeightMM, minimumClearGapMM, minimumUsefulLengthMM] {
      try encoder.appendDouble(value)
    }
    for value in [shortStrokeCount, closeSegmentPairCount, examinedSegmentCount] {
      try encoder.appendCount(value)
    }
    encoder.appendBool(analysisIsComplete)
    try encoder.appendCount(limitations.count)
    for value in limitations { try encoder.appendString(value) }
    try encoder.appendString(summary)
  }
}

public enum DrawingMaterialFeasibility {
  public static let maximumSegments = 20_000
  public static let maximumPairChecks = 250_000
  static let maximumSpatialChecks = 4_000_000
  static let maximumIndexEntries = 1_000_000

  /// The caller confirms applicability to the exact current material conditions.
  /// The default uses the declared nominal width without a current measurement.
  public static func assess(
    program: DrawingProgram, placement: DrawingPlacement, profile: DrawingMaterialProfileRevision,
    measurementIsApplicable: Bool = false
  ) throws -> DrawingMaterialFeasibilityReport {
    try assess(program: program, placement: placement, profile: profile,
      measurementIsApplicable: measurementIsApplicable, segmentBudget: maximumSegments, pairBudget: maximumPairChecks)
  }

  // Smaller budgets let tests verify exact boundary behavior without enormous fixtures.
  static func assess(
    program: DrawingProgram, placement: DrawingPlacement, profile: DrawingMaterialProfileRevision,
    measurementIsApplicable: Bool = false, segmentBudget: Int, pairBudget: Int,
    spatialBudget: Int = maximumSpatialChecks, indexEntryBudget: Int = maximumIndexEntries,
    cancellationCheck: @escaping () throws -> Void = { try Task.checkCancellation() }
  ) throws -> DrawingMaterialFeasibilityReport {
    try cancellationCheck()
    try profile.validate()
    guard segmentBudget > 0, pairBudget >= 0, spatialBudget >= 0, indexEntryBudget >= 0 else {
      throw PlotterModelError.invalidValue("Invalid material feasibility work budget")
    }
    let basis = DrawingMaterialGeometryPolicy.selectWidth(profile: profile, measurementIsApplicable: measurementIsApplicable)
    let width = basis.width
    let height = program.fieldExtent.height * placement.minimumScale
    let spacing = DrawingMaterialGeometryPolicy.minimumCenterlineSpacing(width: width)
    let usefulLength = DrawingMaterialGeometryPolicy.minimumUsefulLength(width: width)
    let fieldDiagonal = hypot(program.fieldExtent.width, program.fieldExtent.height) * placement.maximumScale
    guard height.isFinite, height > 0, fieldDiagonal.isFinite, spacing.isFinite else {
      throw PlotterModelError.invalidValue("Material feasibility geometry overflow")
    }

    let transform = try placement.fieldToMachineTransform
    func metricPoint(_ point: Point2<FieldSpace>) throws -> CGPoint {
      // Translation has no effect on either threshold. Omitting it preserves
      // detail when the placement anchor is much larger than a stroke.
      let x = transform.m11 * point.x + transform.m12 * point.y
      let y = transform.m21 * point.x + transform.m22 * point.y
      guard x.isFinite, y.isFinite else {
        throw PlotterModelError.invalidValue("Material feasibility geometry overflow")
      }
      return CGPoint(x: x, y: y)
    }

    var segments: [DrawingMaterialPathSegment] = []
    var examinedSegments = 0
    var shortStrokes = 0
    var complete = true
    var limitations = [
      "Minimum clear gap is 0.5 times the conservative width. Minimum centerline spacing is 1.5 times that width. The minimum whole-stroke length is one width.",
      "Crowding counts retraces, overlapping open round caps and close near-parallel segments within 15 degrees with shared projected extent. True crossings and ordinary path joints are excluded. Other topology and intentional parallel overlap are not classified.",
      "These are fidelity diagnostics for a conservative isotropic width. Counts do not predict ink pooling, paper behavior, likeness or attended drawing quality."
    ]

    strokeLoop: for (strokeIndex, stroke) in program.strokes.enumerated() {
      let firstSegment = segments.count
      var length = 0.0
      var ordinal = 0
      let first = try metricPoint(stroke.path.points[0])
      var start = first
      for point in stroke.path.points.dropFirst() {
        if examinedSegments == segmentBudget {
          complete = false
          // A partial stroke has unknown closing topology. Either a trailing
          // repeat or another edge can change whether its final joint is exempt.
          segments.removeLast(segments.count - firstSegment)
          limitations.append("Segment budget exhausted. Only fully examined strokes contribute to the reported lower bounds.")
          break strokeLoop
        }
        if examinedSegments.isMultiple(of: 128) { try cancellationCheck() }
        let end = try metricPoint(point)
        let segment = DrawingMaterialSegment(start, end)
        length += segment.length
        guard length.isFinite else { throw PlotterModelError.invalidValue("Material feasibility geometry overflow") }
        examinedSegments += 1
        if segment.length > 0 {
          segments.append(DrawingMaterialPathSegment(segment, strokeIndex: strokeIndex, ordinal: ordinal))
          ordinal += 1
        }
        start = end
      }
      if ordinal > 0 {
        if first == start {
          segments[segments.count - 1].closesStroke = true
        } else {
          segments[firstSegment].openStart = true
          segments[segments.count - 1].openEnd = true
        }
      }
      if length < usefulLength * (1 - 1e-10) { shortStrokes += 1 }
    }

    var closePairs = 0
    var index = DrawingMaterialSegmentIndex(spacing: spacing, span: fieldDiagonal,
      maximumSegments: segmentBudget, maximumEntries: indexEntryBudget)
    var work = DrawingMaterialGeometryWork(maximumPairs: pairBudget, maximumSpatial: spatialBudget,
      cancellationCheck: cancellationCheck)
    do {
      for (offset, segment) in segments.enumerated() {
        _ = try index.visitConflicts(with: segment, work: &work, capDiameter: width) { _, _ in
          closePairs += 1
          return false
        }
        if offset + 1 < segments.count { try index.insert(segment) }
      }
    } catch let exhausted as DrawingMaterialGeometryBudgetError {
      complete = false
      let label = switch exhausted {
      case .pairs: "Pair budget"
      case .spatial: "Spatial work budget"
      case .indexEntries: "Spatial index entry budget"
      case .indexSegments: "Segment index budget"
      }
      limitations.append("\(label) exhausted. Crowding analysis ended early. Reported close-pair count is a lower bound.")
    }
    try cancellationCheck()
    let result = complete
      ? "\(shortStrokes) short strokes and \(closePairs) crowded pairs"
      : "Incomplete analysis found at least \(shortStrokes) short strokes and \(closePairs) crowded pairs"
    return DrawingMaterialFeasibilityReport(
      profileKey: profile.key, programHash: program.contentHash.description,
      placementHash: try canonicalDigest(of: placement).description,
      widthSource: basis.source, conservativeWidthMM: width, drawingHeightMM: height,
      minimumClearGapMM: DrawingMaterialGeometryPolicy.minimumClearGap(width: width), minimumUsefulLengthMM: usefulLength,
      shortStrokeCount: shortStrokes, closeSegmentPairCount: closePairs,
      examinedSegmentCount: examinedSegments, analysisIsComplete: complete,
      limitations: limitations + (basis.depositedWidth != nil ? profile.measurementLimitations : []),
      summary: "\(describeWidth(basis, profile: profile)). Conservative width \(width) mm at spacing reference height \(height) controller units. \(result).")
  }

  private static func describeWidth(
    _ basis: DrawingMaterialGeometryPolicy.WidthSelection, profile: DrawingMaterialProfileRevision
  ) -> String {
    switch basis.source {
    case .nominal:
      return "Nominal width with unmeasured deposition"
    case .nominalFallback:
      return profile.depositedWidth == nil
        ? "Width measurement unavailable. Using a nominal fallback"
        : "Recorded width is inapplicable to current material conditions. Using a nominal fallback"
    case .controllerCoordinateEstimate:
      return "Controller-coordinate width estimate with independent physical metric unverified"
    case .independentlyMeasured:
      return "Independently measured width for the recorded physical metric"
    case .recordedBound:
      return basis.qualification == .bounded
        ? "Bounded width with no resolved independent physical-width estimate"
        : "Width measurement unavailable. Using the applicable retained bound"
    }
  }
}

extension DrawingMaterialFeasibility {
  package enum Refusal: Error { case shortStroke(Int), crowded, incomplete }

  /// Fail closed on the first conflict or exhausted budget. The same bounded
  /// policy runs on compiled reference, placed and nominal wire coordinates.
  /// Only legacy device replay uses the v2 collinear-only cap rule.
  package static func admit(strokes: Int, span: Double, width: Double, length: Double, spacing: Double,
    legacyCollinearCaps: Bool = false,
    wireSource: (plan: ExecutionPlanRevision, roundingMM: Double)? = nil,
    points: (Int) throws -> [CGPoint]) throws {
    if let wireSource {
      guard wireSource.plan.strokes.count == strokes, wireSource.roundingMM.isFinite,
        wireSource.roundingMM > 0 else { throw Refusal.incomplete }
    }
    guard strokes > 0, width > 0, length >= width, spacing >= width,
      span.isFinite, span > 0, length.isFinite, spacing.isFinite else { throw Refusal.incomplete }
    var index = DrawingMaterialSegmentIndex(spacing: spacing, span: span,
      maximumSegments: maximumSegments, maximumEntries: maximumIndexEntries)
    // This bounded verdict is cached and also replayed during archive
    // verification. Cancellation of a UI observer must not change the verdict.
    var work = DrawingMaterialGeometryWork(maximumPairs: maximumPairChecks, maximumSpatial: maximumSpatialChecks,
      cancellationCheck: {})
    var remaining = maximumSegments
    do {
      for i in 0..<strokes {
        let path = try points(i)
        guard let first = path.first, path.count > 1, path.count - 1 <= remaining else { throw Refusal.incomplete }
        remaining -= path.count - 1
        var edges = [DrawingMaterialSegment]()
        var total = 0.0
        for (a, b) in zip(path, path.dropFirst()) where a != b {
          let edge = DrawingMaterialSegment(a, b)
          total += edge.length
          edges.append(edge)
        }
        guard total.isFinite else { throw Refusal.incomplete }
        guard total >= length * (1 - 1e-10) else { throw Refusal.shortStroke(i + 1) }
        let hasCaps = !legacyCollinearCaps && first != path.last
        for (j, edge) in edges.enumerated() {
          let segment = DrawingMaterialPathSegment(edge, strokeIndex: i, ordinal: j,
            closesStroke: j == edges.count - 1 && first == path.last,
            openStart: hasCaps && j == 0, openEnd: hasCaps && j == edges.count - 1)
          if try index.visitConflicts(with: segment, work: &work, capDiameter: width, { other, conflict in
            guard conflict == .overlappingCaps, let wireSource, !legacyCollinearCaps else { return true }
            return !isSerializedJoint(segment, other, diameter: width,
              plan: wireSource.plan, roundingMM: wireSource.roundingMM)
          }) {
            throw Refusal.crowded
          }
          try index.insert(segment)
        }
      }
    } catch is DrawingMaterialGeometryBudgetError { throw Refusal.incomplete }
  }

  /// Each stroke uses its own wire origin. A single placed joint can therefore
  /// become two slightly different nominal endpoints. Require exact equality
  /// before rounding and account for every affected pair of open caps.
  private static func isSerializedJoint(_ a: DrawingMaterialPathSegment, _ b: DrawingMaterialPathSegment,
    diameter: Double, plan: ExecutionPlanRevision, roundingMM: Double) -> Bool {
    func matches(_ point: CGPoint, _ placed: Point2<MachineSpace>) -> Bool {
      let limit = roundingMM + 1e-10
      return abs(point.x - placed.x) <= limit && abs(point.y - placed.y) <= limit
    }
    let left = plan.strokes[a.strokeIndex].path.points, right = plan.strokes[b.strokeIndex].path.points
    var joined = false
    for startA in [true, false] where startA ? a.openStart : a.openEnd {
      let p = startA ? a.geometry.start : a.geometry.end
      for startB in [true, false] where startB ? b.openStart : b.openEnd {
        let q = startB ? b.geometry.start : b.geometry.end
        guard p != q, hypot(p.x - q.x, p.y - q.y) < diameter else { continue }
        guard let joint = startA ? left.first : left.last,
          joint == (startB ? right.first : right.last), matches(p, joint), matches(q, joint)
        else { return false }
        joined = true
      }
    }
    return joined
  }
}
