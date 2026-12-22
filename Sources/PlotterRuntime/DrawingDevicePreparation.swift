import Foundation
import PlotterModel
import PortraitCore

private extension DrawingTarget.Material {
  var preparationWidthMM: Double? {
    DrawingStrokeAppearance(material: self).widthMM ?? nominalWidthMM ?? minimumUsefulLengthMM
  }
}

/// Durable inputs to ordinary drawing admission. A retained capture is evidence
/// for that preparation only. Dispatch must confirm the current configuration.
public struct DrawingDeviceCapture: Codable, Hashable, Sendable {
  // v1 motion only, v2 also checked material and collinear breaks,
  // v3 checks offset and angled round-cap breaks on open paths.
  public static let policyRevision = 3
  public let revision: Int
  public let planHash: Digest
  public let capability: DrawingDeviceCapabilities
  public let target: DrawingTarget
  public let belowStepSegmentCount: Int

  /// A motion inspection may omit a pen policy. Its wire coordinates are
  /// useful for diagnostics but cannot supply a drawable preview.
  package var preparationWidthMM: Double? {
    guard revision == Self.policyRevision, let width = target.material.preparationWidthMM,
      width.isFinite, width > 0 else { return nil }
    return width
  }

  package var hasCurrentMaterialPolicy: Bool { preparationWidthMM != nil }

  func isCurrent(_ machine: MachineSnapshot?) -> Bool {
    revision == Self.policyRevision && capability.isCurrent(machine)
  }
}

public struct DrawingDevicePreparation: Hashable, Sendable {
  public enum Refusal: Error, LocalizedError, Hashable, Sendable {
    case configurationUnavailable
    case programPlanMismatch
    case programBudgetExceeded
    case invalidWireGeometry
    case insufficientMaterialDetail
    case materialAnalysisIncomplete
    case unrepresentableStroke(StrokeID)
    case invalidDrawingFeed
    case drawingFeedExceedsAxisLimit
    case outsideAcceptedMovementBounds
    case travelFeedExceedsAxisLimit
    case translatedStrokeWouldLeaveRegion

    public var errorDescription: String? {
      switch self {
      case .configurationUnavailable:
        "Plot preparation needs current controller X/Y resolution and feed readback."
      case .programPlanMismatch:
        "The drawing does not match its immutable execution plan."
      case .programBudgetExceeded:
        "The drawing exceeds the supported stroke or point budget."
      case .insufficientMaterialDetail:
        "At this size a stroke is too short, retraced or too close to another mark for the selected or reference pen."
      case .materialAnalysisIncomplete:
        "Cannot verify pen clearance within the material analysis limits."
      case .invalidWireGeometry:
        "The drawing cannot be represented by the controller wire schedule at this size."
      case .unrepresentableStroke:
        "A complete stroke spans less than one configured controller step at this size."
      case .invalidDrawingFeed:
        "The drawing or travel feed cannot be represented by the controller."
      case .drawingFeedExceedsAxisLimit:
        "The drawing feed exceeds the controller-reported axis limit."
      case .outsideAcceptedMovementBounds:
        "A scheduled stroke or approach would leave the accepted movement bounds."
      case .travelFeedExceedsAxisLimit:
        "The travel feed exceeds the controller-reported axis limit for a scheduled approach."
      case .translatedStrokeWouldLeaveRegion:
        "The nominal rounded approach would carry a stroke outside its drawable region."
      }
    }
  }

  public static let budget = DrawingTarget.Budget(maximumStrokes: DrawingExchangeLimits.maximumStrokes,
    maximumPoints: DrawingExchangeLimits.maximumPoints)
  // The archive verifier keeps the originally issued v1 limits when a later
  // live policy changes its supported limits.
  private static let v1Budget = DrawingTarget.Budget(maximumStrokes: 100_000, maximumPoints: 2_000_000)
  private static let v1WireIncrementMM = 0.001

  public struct ScheduledStroke: Hashable, Sendable {
    public let id: StrokeID
    /// Starts at the nominal anchor and accumulates the serialized XY deltas.
    /// A controller can report a different settled anchor at execution time.
    public let points: [Point2<MachineSpace>]
    public let sourceSegmentRanges: [ClosedRange<Int>]
  }

  public let capture: DrawingDeviceCapture
  public let motionRecipe: DrawingMotionRecipe
  public let scheduledMotionCount: Int
  public let coalescedSourceSegmentCount: Int
  let schedule: DrawingWireSchedule

  /// Materialize paths for inspection only. Dispatch uses this same schedule.
  public var scheduledStrokes: [ScheduledStroke] {
    schedule.strokes.map { stroke in
      ScheduledStroke(id: stroke.strokeID, points: Self.nominalPoints(for: stroke, check: {}),
        sourceSegmentRanges: stroke.segments.map(\.sourceSegmentRange))
    }
  }

  /// Display only needs points. The admitted schedule still owns source ranges
  /// for inspection and commands for dispatch.
  package func scheduledRenderGeometry(plan: ExecutionPlanRevision, unknownAuthoredWidth: Bool,
    frameIDs: Set<StrokeID>) throws -> DrawingRenderGeometry<MachineSpace> {
    guard capture.planHash == plan.contentHash else { throw Refusal.programPlanMismatch }
    guard let admittedWidth = capture.preparationWidthMM else { throw Refusal.materialAnalysisIncomplete }
    try validateNominalTravel()
    return try DrawingRenderGeometry(paths: zip(plan.strokes, schedule.strokes).map { nominal, wire in
      let appearance = DrawingStrokeAppearance.placed(nominal.style, targetMaterial: capture.target.material,
        unknownAuthoredWidth: unknownAuthoredWidth)
      let points = try Self.nominalPoints(for: wire, check: Task.checkCancellation)
      // Width drives paint. A reference width does not establish the
      // physical pen declaration, so preserve the unknown appearance.
      return DrawingRenderPath(id: wire.strokeID, points: points, appearance: appearance,
        width: appearance.widthMM ?? admittedWidth, isFrame: frameIDs.contains(wire.strokeID))
    })
  }

  private static func nominalPoints(for stroke: DrawingWireStroke, check: () throws -> Void) rethrows
    -> [Point2<MachineSpace>] {
    var points = [stroke.origin]
    points.reserveCapacity(stroke.segments.count + 1)
    var x: Int64 = 0, y: Int64 = 0
    for (index, move) in stroke.segments.enumerated() {
      if index.isMultiple(of: 512) { try check() }
      // Schedule construction checked containment and the serialized units.
      // Accumulate the integer wire deltas without floating-point drift.
      x += MachineWirePrecision.units(move.delta.dx)!
      y += MachineWirePrecision.units(move.delta.dy)!
      points.append(try! Point2(x: stroke.origin.x + Double(x) / MachineWirePrecision.unitsPerMillimetre,
        y: stroke.origin.y + Double(y) / MachineWirePrecision.unitsPerMillimetre))
    }
    return points
  }

  // The recipe and capture bind the schedule deterministically. Avoid walking
  // the segment buffers on every unchanged Run snapshot comparison.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.capture == rhs.capture && lhs.motionRecipe == rhs.motionRecipe
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(capture)
    hasher.combine(motionRecipe)
  }

  public init(retained intent: DrawingRunIntent) throws {
    guard let recipe = intent.context.motionRecipe, let capture = intent.context.deviceCapture else {
      throw Refusal.configurationUnavailable
    }
    try self.init(plan: intent.plan, recipe: recipe, capture: capture, requiresCurrentPolicy: false)
  }

  public init(program: DrawingProgram, plan: ExecutionPlanRevision, machine: MachineSnapshot?,
    acceptedMovementBounds: AxisAlignedBounds<MachineSpace>, material: DrawingTarget.Material,
    travelFeedMMPerMinute: Double, drawingFeedMMPerMinute: Double,
    penActuationProfile: PenActuationProfile) throws {
    guard plan.sourceProgramID == program.id, plan.sourceProgramContentHash == program.contentHash else {
      throw Refusal.programPlanMismatch
    }
    guard let capability = machine?.drawingDeviceCapabilities else { throw Refusal.configurationUnavailable }
    let recipe = try DrawingMotionPolicyContext.makeRecipe(plan: plan, travelFeedMMPerMinute: travelFeedMMPerMinute,
      drawingFeedMMPerMinute: drawingFeedMMPerMinute, penActuationProfile: penActuationProfile,
      limits: capability.configuration.motionLimits, continuity: .continuousWithinStroke)
    let target = DrawingTarget(field: program.fieldExtent,
      intendedSize: try plan.placement.controllerEdgeLengths(for: program.fieldExtent),
      drawableRegion: plan.drawableRegion, acceptedMovementBounds: acceptedMovementBounds,
      calibration: plan.provenance, axisResolution: capability.configuration.axisResolution,
      resolutionEvidence: capability.resolutionEvidence, wireIncrementMM: 1 / MachineWirePrecision.unitsPerMillimetre, pen: recipe.policy.pen,
      material: material, budget: Self.budget)
    let (schedule, belowStepSegmentCount) = try Self.checkedSchedule(plan: plan, target: target, recipe: recipe)
    self.schedule = schedule
    scheduledMotionCount = schedule.segmentCount
    coalescedSourceSegmentCount = plan.strokes.reduce(0) { $0 + $1.path.points.count - 1 } - scheduledMotionCount
    motionRecipe = recipe
    capture = DrawingDeviceCapture(revision: DrawingDeviceCapture.policyRevision, planHash: plan.contentHash,
      capability: capability, target: target, belowStepSegmentCount: belowStepSegmentCount)
  }

  /// Decode a previously serialized request using its plan as geometry authority.
  /// A caller cannot supply replacement deltas independent of that plan.
  init(plan: ExecutionPlanRevision, recipe: DrawingMotionRecipe, capture: DrawingDeviceCapture,
    requiresCurrentPolicy: Bool = true) throws {
    guard (1...DrawingDeviceCapture.policyRevision).contains(capture.revision),
      !requiresCurrentPolicy || capture.revision == DrawingDeviceCapture.policyRevision, capture.planHash == plan.contentHash,
      capture.target.budget == Self.v1Budget, capture.target.drawableRegion == plan.drawableRegion,
      capture.target.calibration == plan.provenance,
      capture.target.wireIncrementMM == Self.v1WireIncrementMM,
      capture.target.axisResolution == capture.capability.configuration.axisResolution,
      capture.target.resolutionEvidence == capture.capability.resolutionEvidence,
      capture.capability.configuration.motionLimits == recipe.policy.controllerLimits,
      capture.target.pen == recipe.policy.pen,
      try plan.placement.controllerEdgeLengths(for: capture.target.field) == capture.target.intendedSize else {
      throw Refusal.programPlanMismatch
    }
    try recipe.validate(plan: plan)
    let (schedule, belowStepSegmentCount) = try Self.checkedSchedule(plan: plan, target: capture.target, recipe: recipe,
      policyRevision: capture.revision)
    guard capture.belowStepSegmentCount == belowStepSegmentCount else { throw Refusal.invalidWireGeometry }
    self.schedule = schedule
    scheduledMotionCount = schedule.segmentCount
    coalescedSourceSegmentCount = plan.strokes.reduce(0) { $0 + $1.path.points.count - 1 } - scheduledMotionCount
    self.motionRecipe = recipe
    self.capture = capture
  }

  public func isCurrent(_ machine: MachineSnapshot?) -> Bool {
    capture.isCurrent(machine)
  }

  /// Validate the full planned travel chain before an ordinary issuance.
  /// Without an observation plan, the first stroke is the known anchor.
  public func validateNominalTravel(_ observationPlan: DrawingRunObservationPlan? = nil) throws {
    let bounds = capture.target.acceptedMovementBounds
    if let observationPlan {
      guard observationPlan.executionPlanRevisionID.rawValue == capture.planHash,
        observationPlan.acceptedMovementBounds == bounds else { throw Refusal.programPlanMismatch }
    }
    var position = observationPlan?.currentPosition ?? MachinePosition(point: schedule.strokes[0].origin)
    let feed = motionRecipe.policy.travelFeedMMPerMinute
    let capability = capture.capability
    for observation in observationPlan?.poses ?? [] {
      position = try DrawingTravelPolicy.leg(from: position, to: observation.position, observation: true,
        bounds: bounds, feed: feed, capability: capability).endpoint
    }
    for stroke in schedule.strokes {
      let requirement = stroke.settledPosition(at: 0)
      position = try DrawingTravelPolicy.leg(from: position, to: requirement.intended, observation: false,
        bounds: bounds, feed: feed, capability: capability).endpoint
      if let refusal = requirement.refusal(at: position, movementBounds: bounds) {
        if case .outsideAcceptedMovementBounds = refusal { throw Refusal.outsideAcceptedMovementBounds }
        throw Refusal.translatedStrokeWouldLeaveRegion
      }
      position = MachinePosition(point: try position.point.translated(by: stroke.endpointOffset))
    }
    for observation in observationPlan?.poses ?? [] {
      position = try DrawingTravelPolicy.leg(from: position, to: observation.position, observation: true,
        bounds: bounds, feed: feed, capability: capability).endpoint
    }
  }

  public func observationTravel(from position: MachinePosition, to target: MachinePosition) throws -> RelativeJogRequest? {
    try DrawingTravelPolicy.leg(from: position, to: target, observation: true,
      bounds: capture.target.acceptedMovementBounds, feed: motionRecipe.policy.travelFeedMMPerMinute,
      capability: capture.capability).request
  }

  private static func checkedSchedule(plan: ExecutionPlanRevision, target: DrawingTarget,
    recipe: DrawingMotionRecipe, policyRevision: Int = DrawingDeviceCapture.policyRevision) throws -> (DrawingWireSchedule, Int) {
    guard plan.strokes.count <= target.budget.maximumStrokes else { throw Refusal.programBudgetExceeded }
    var remainingPoints = target.budget.maximumPoints
    for stroke in plan.strokes {
      guard stroke.path.points.count <= remainingPoints else { throw Refusal.programBudgetExceeded }
      remainingPoints -= stroke.path.points.count
    }
    let schedule: DrawingWireSchedule
    do {
      schedule = try DrawingWireSchedule(plan: plan,
        retainIsolatedSuffixes: recipe.policy.continuity != .continuousWithinStroke)
    }
    catch .unrepresentableStroke(let strokeID) { throw Refusal.unrepresentableStroke(strokeID) }
    catch { throw Refusal.invalidWireGeometry }
    guard let travelFeed = MachineWirePrecision.number(recipe.policy.travelFeedMMPerMinute)?.value, travelFeed > 0,
      let drawingFeed = MachineWirePrecision.number(recipe.policy.drawingFeedMMPerMinute)?.value, drawingFeed > 0 else {
      throw Refusal.invalidDrawingFeed
    }
    let limits = recipe.policy.controllerLimits
    guard let xFeed = limits.maximumXFeedMMPerMinute, let yFeed = limits.maximumYFeedMMPerMinute else {
      throw Refusal.configurationUnavailable
    }
    let feedLimits = ControllerAxisFeedLimits(maximumXFeedMMPerMinute: xFeed, maximumYFeedMMPerMinute: yFeed)
    let resolution = target.axisResolution
    var belowStepSegmentCount = 0
    let movement = target.acceptedMovementBounds
    let minimumSteps = 1 - 16 * Double.ulpOfOne
    for stroke in schedule.strokes {
      let start = stroke.settledPosition(at: 0)
      guard start.refusal(at: start.intended, movementBounds: movement) == nil else {
        throw Refusal.outsideAcceptedMovementBounds
      }
      let envelope = stroke.remainingEnvelopes[0]
      let spanX = (envelope.maximum.dx - envelope.minimum.dx) * resolution.xStepsPerMM
      let spanY = (envelope.maximum.dy - envelope.minimum.dy) * resolution.yStepsPerMM
      guard spanX.isFinite, spanY.isFinite else { throw Refusal.invalidWireGeometry }
      // The cumulative extent includes the origin, reversals and intermediate
      // vertices. A full step guarantees multiple lattice positions irrespective
      // of substep phase. A short feature may still be present in a valid stroke.
      guard spanX >= minimumSteps || spanY >= minimumSteps else { throw Refusal.unrepresentableStroke(stroke.strokeID) }
      for segment in stroke.segments {
        guard let feedCeiling = MachineController.controllerMaximumFeed(for: segment.delta, axisLimits: feedLimits),
          drawingFeed <= feedCeiling else { throw Refusal.drawingFeedExceedsAxisLimit }
        if abs(segment.delta.dx) * resolution.xStepsPerMM < minimumSteps,
          abs(segment.delta.dy) * resolution.yStepsPerMM < minimumSteps {
          belowStepSegmentCount += 1
        }
      }
    }
    if policyRevision >= 2 {
      try validateMaterial(plan: plan, schedule: schedule, target: target, legacyCollinearCaps: policyRevision == 2)
    }
    return (schedule, belowStepSegmentCount)
  }
}

extension DrawingDevicePreparation {
  private static func validateMaterial(plan: ExecutionPlanRevision, schedule: DrawingWireSchedule,
    target: DrawingTarget, legacyCollinearCaps: Bool) throws {
    let material = target.material
    // Pure motion inspections may have no pen policy. Ordinary preparation
    // always binds either the selected material or the program reference.
    guard let width = material.preparationWidthMM else {
      guard material.profileKey == nil, material.minimumClearGapMM == nil,
        material.minimumCenterlineSpacingMM == nil else { throw Refusal.materialAnalysisIncomplete }
      return
    }
    let length = max(width, material.minimumUsefulLengthMM ?? 0)
    let spacing = max(DrawingMaterialGeometryPolicy.minimumCenterlineSpacing(width: width),
      width + (material.minimumClearGapMM ?? 0), material.minimumCenterlineSpacingMM ?? 0)
    let bounds = target.acceptedMovementBounds
    let span = hypot(bounds.maxX - bounds.minX, bounds.maxY - bounds.minY)
    do {
      try DrawingMaterialFeasibility.admit(strokes: plan.strokes.count, span: span,
        width: width, length: length, spacing: spacing, legacyCollinearCaps: legacyCollinearCaps) { i in
          plan.strokes[i].path.points.map { CGPoint(x: $0.x, y: $0.y) }
        }
      try DrawingMaterialFeasibility.admit(strokes: schedule.strokes.count, span: span,
        width: width, length: length, spacing: spacing, legacyCollinearCaps: legacyCollinearCaps,
        wireSource: (plan, MachineWirePrecision.maximumComponentRoundingErrorMM)) { i in
          nominalPoints(for: schedule.strokes[i], check: {}).map { CGPoint(x: $0.x, y: $0.y) }
        }
    } catch let error as DrawingMaterialFeasibility.Refusal {
      switch error {
      case .shortStroke, .crowded: throw Refusal.insufficientMaterialDetail
      case .incomplete: throw Refusal.materialAnalysisIncomplete
      }
    }
  }
}
