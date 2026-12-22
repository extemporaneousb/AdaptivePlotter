import Foundation
import PlotterModel

/// A comparison at authored scale and order. No placement, rounding, motion
/// admission, or edits to the program. Only device preparation can check the
/// actual wire path against the selected machine and material.
package struct PortraitPlotEstimate: Sendable {
  package struct Policy: Sendable {
    package let heightMM: Double
    package let usesReferenceHeight: Bool
    package let penWidthMM: Double
    package let minimumLengthMM: Double
    package let minimumSpanMM: Double
    package let minimumXSpanMM: Double
    package let minimumYSpanMM: Double
    /// Required spacing for distinct overlapping near-parallel runs.
    package let minimumSpacingMM: Double
    package let feedMMPerMinute: Double
    package let settleSeconds: Double
    fileprivate let widthMM: Double?
    fileprivate let targetField: Size2<FieldSpace>?
    private let widthSource: String
    private let resolutionSource: DrawingTarget.ResolutionEvidence.Source?

    package init?(target: DrawingTarget? = nil, requestedHeightMM: Double? = nil,
      requestedWidthMM: Double? = nil, penWidthMM: Double? = nil, referencePenWidthMM: Double = DrawingMaterialGeometryPolicy.referencePenWidthMM,
      minimumLengthMM: Double? = nil, minimumSpanMM: Double? = nil,
      feedMMPerMinute: Double = PlotterMotionThroughput.applicationXYFeedMMPerMinute,
      settleSeconds: Double = 0.3) {
      let material = target?.material ?? .unknown
      let appearance = DrawingStrokeAppearance(material: material)
      let width = appearance.widthMM ?? material.nominalWidthMM ?? penWidthMM ?? referencePenWidthMM
      let settle = target?.pen.settleSeconds ?? settleSeconds
      let wire = target?.wireIncrementMM ?? 0
      let positive = [requestedHeightMM, requestedWidthMM, penWidthMM, referencePenWidthMM, minimumLengthMM,
        minimumSpanMM, material.nominalWidthMM, width, feedMMPerMinute, target?.wireIncrementMM]
      let nonnegative = [material.minimumUsefulLengthMM, material.minimumCenterlineSpacingMM,
        material.minimumClearGapMM, settle]
      guard positive.compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 > 0 }),
        nonnegative.compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 >= 0 }),
        requestedWidthMM == nil || requestedHeightMM != nil else { return nil }

      targetField = target?.field
      widthMM = target?.intendedSize.width ?? requestedWidthMM
      heightMM = target?.intendedSize.height ?? requestedHeightMM ?? 100
      usesReferenceHeight = target == nil && requestedHeightMM == nil
      self.penWidthMM = width
      if appearance.widthMM != nil {
        widthSource = appearance.source.label.lowercased()
      } else {
        widthSource = material.nominalWidthMM != nil || penWidthMM != nil ? "nominal pen width" : "reference pen width"
      }
      resolutionSource = target?.resolutionEvidence.source
      self.feedMMPerMinute = feedMMPerMinute
      self.settleSeconds = settle

      typealias Geometry = DrawingMaterialGeometryPolicy
      self.minimumLengthMM = max(Geometry.minimumUsefulLength(width: width),
        material.minimumUsefulLengthMM ?? 0, minimumLengthMM ?? 0)
      minimumSpacingMM = max(Geometry.minimumCenterlineSpacing(width: width),
        material.minimumCenterlineSpacingMM ?? 0, width + (material.minimumClearGapMM ?? 0))
      // Half a pen width is a Studio detail heuristic, independent of clearance.
      // A coarser wire increment or controller axis step raises the corresponding floor.
      self.minimumSpanMM = max(width * 0.5, minimumSpanMM ?? 0, wire)
      minimumXSpanMM = max(self.minimumSpanMM, target.map { 1 / $0.axisResolution.xStepsPerMM } ?? 0)
      minimumYSpanMM = max(self.minimumSpanMM, target.map { 1 / $0.axisResolution.yStepsPerMM } ?? 0)
      guard minimumSpacingMM.isFinite, minimumXSpanMM.isFinite, minimumYSpanMM.isFinite,
        self.minimumSpanMM > 0 else { return nil }
    }

    fileprivate var scaleText: String {
      "\(plotNumber(heightMM)) mm \(usesReferenceHeight ? "reference" : "intended") height"
    }

    fileprivate var spanText: String {
      if minimumXSpanMM == minimumYSpanMM { return "\(plotNumber(minimumXSpanMM)) mm on either axis" }
      return "\(plotNumber(minimumXSpanMM)) mm on X or \(plotNumber(minimumYSpanMM)) mm on Y"
    }

    fileprivate var penText: String {
      "\(plotNumber(penWidthMM)) mm \(widthSource)"
    }

    fileprivate var stepText: String {
      switch resolutionSource {
      case .simulation: "Axis steps from simulation, assuming unrotated axes."
      case .controllerReadback: "Axis steps from controller readback, assuming unrotated axes."
      case nil: "No device steps supplied."
      }
    }

    package var prompt: String {
      """
      At \(scaleText) and \(penText), each complete pen-down stroke must be at least \
      \(plotNumber(minimumLengthMM)) mm long and span at least \(spanText). Measure the full path, \
      including turns. Sample intervals may be shorter. Keep \(plotNumber(minimumSpacingMM)) mm \
      or more between the centerlines of distinct parallel lines. Avoid retracing lines. Prefer economical continuous marks \
      and short pen-up travel. Budget \(plotNumber(feedMMPerMinute)) mm/min for both moves and \
      \(plotNumber(settleSeconds)) s for each lowering and each lift.
      """
    }
  }

  package let policy: Policy
  package let seconds: Double
  package let inkMM: Double
  package let travelMM: Double
  package let penSeconds: Double
  package let penLifts: Int
  package let shortStrokeCount: Int
  package let unresolvedStrokeCount: Int
  /// One-based position in the compiled drawing order.
  package let firstViolation: Int?
  package let clearanceFailure: String?
  package var meetsMinimums: Bool { firstViolation == nil && clearanceFailure == nil }

  package init?(drawing: Drawing, target: DrawingTarget? = nil) {
    let size = drawing.units.intendedPhysicalFieldMM
    // The single-pen estimate follows the authored pen at any requested size.
    // Preview policy and producer identity carry no material information.
    guard let style = drawing.program.strokes.first?.style,
      drawing.program.strokes.allSatisfy({ $0.style == style }),
      let policy = Policy(target: target, requestedHeightMM: size?.height,
        requestedWidthMM: size?.width, penWidthMM: drawing.units.nominalPenWidthMM,
        referencePenWidthMM: style.nominalLineWidth)
    else { return nil }
    self.init(program: drawing.program, policy: policy)
  }

  package init?(program: DrawingProgram, policy: Policy) {
    let field = program.fieldExtent
    let sy = policy.heightMM / field.height
    let sx = policy.widthMM.map { $0 / field.width } ?? sy
    guard policy.targetField == nil || policy.targetField == field,
      sx.isFinite, sy.isFinite, sx > 0, sy > 0 else { return nil }

    func distance(_ p: Point2<FieldSpace>, _ q: Point2<FieldSpace>) -> Double {
      hypot((p.x - q.x) * sx, (p.y - q.y) * sy)
    }
    // Allow for subtraction at decimal boundaries such as 95.3 - 94.9.
    func below(_ value: Double, _ threshold: Double) -> Bool {
      value < threshold * (1 - 1e-10)
    }

    var ink = 0.0, travel = 0.0
    var short = 0, unresolved = 0
    var first: Int?
    var previousEnd: Point2<FieldSpace>?
    for (index, stroke) in program.strokes.enumerated() {
      guard var point = stroke.path.points.first else { return nil }
      if let previousEnd { travel += distance(previousEnd, point) }
      var length = 0.0
      var minX = point.x, maxX = point.x, minY = point.y, maxY = point.y
      for next in stroke.path.points.dropFirst() {
        length += distance(point, next)
        minX = min(minX, next.x)
        maxX = max(maxX, next.x)
        minY = min(minY, next.y)
        maxY = max(maxY, next.y)
        point = next
      }
      previousEnd = point
      ink += length
      let tooShort = below(length, policy.minimumLengthMM)
      let tooSmall = below((maxX - minX) * sx, policy.minimumXSpanMM)
        && below((maxY - minY) * sy, policy.minimumYSpanMM)
      if tooShort { short += 1 }
      if tooSmall { unresolved += 1 }
      if first == nil && (tooShort || tooSmall) { first = index + 1 }
    }

    // Targets carry axis steps, not controller acceleration or junction limits.
    // Use the motion owner's distance/feed fallback for the total XY distance.
    guard let uncaptured = try? DrawingControllerMotionLimits() else { return nil }
    let xy = DrawingMotionCost.isolatedMoveSeconds(dx: ink + travel, dy: 0,
      feedMMPerMinute: policy.feedMMPerMinute, limits: uncaptured)
    let pen = Double(program.strokes.count) * 2 * policy.settleSeconds
    guard (xy + pen).isFinite, xy > 0 else { return nil }
    self.policy = policy
    seconds = xy + pen
    inkMM = ink
    travelMM = travel
    penSeconds = pen
    penLifts = program.strokes.count
    shortStrokeCount = short
    unresolvedStrokeCount = unresolved
    if first == nil {
      do {
        try DrawingMaterialFeasibility.admit(strokes: program.strokes.count,
          span: hypot(field.width * sx, field.height * sy), width: policy.penWidthMM,
          length: policy.minimumLengthMM, spacing: policy.minimumSpacingMM) { i in
            program.strokes[i].path.points.map { CGPoint(x: $0.x * sx, y: $0.y * sy) }
          }
        clearanceFailure = nil
      } catch DrawingMaterialFeasibility.Refusal.shortStroke(let index) {
        first = index
        clearanceFailure = nil
      } catch DrawingMaterialFeasibility.Refusal.crowded {
        clearanceFailure = "Retraced lines, insufficient spacing or overlapping end caps at this scale."
      } catch {
        clearanceFailure = "Could not verify clearance within the analysis limits."
      }
    } else { clearanceFailure = nil }
    firstViolation = first
  }

  package var durationText: String {
    guard let total = Int(exactly: seconds.rounded(.up)) else { return "\(plotNumber(seconds)) s" }
    if total >= 3600 { return "\(total / 3600) h \(total / 60 % 60) min" }
    if total >= 60 { return "\(total / 60) min \(total % 60) s" }
    return "\(total) s"
  }

  package var summary: String {
    "≈ \(durationText) · \(penLifts) lifts · \(plotNumber(inkMM)) mm ink · "
      + "\(plotNumber(travelMM)) mm travel · \(policy.scaleText)"
  }

  package var details: String {
    """
    Authored order at \(plotNumber(policy.feedMMPerMinute)) mm/min, plus \(plotNumber(policy.settleSeconds)) s each \
    time the pen moves up or down (\(plotNumber(penSeconds)) s total). Optimistic estimate excludes setup, approach, return, \
    acceleration and command overhead.
    \(policy.penText). Minimum stroke length \(plotNumber(policy.minimumLengthMM)) mm (\(shortStrokeCount) too short). \
    Minimum span \(policy.spanText) (\(unresolvedStrokeCount) too small). \(policy.stepText) \
    \(clearanceFailure ?? (firstViolation == nil ? "Reference clearance checked." : "Clearance unchecked.")) Machine admission unchecked.
    """
  }
}

private func plotNumber(_ value: Double) -> String {
  String(format: "%.6g", locale: Locale(identifier: "en_US_POSIX"), value)
}
