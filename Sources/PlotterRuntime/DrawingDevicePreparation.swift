import Foundation
import PlotterModel
import PortraitCore

/// Durable inputs to ordinary drawing admission. A retained capture is evidence
/// for that preparation only. Dispatch must confirm the current configuration.
public struct DrawingDeviceCapture: Codable, Hashable, Sendable {
  public static let policyRevision = 1
  public let revision: Int
  public let planHash: Digest
  public let capability: DrawingDeviceCapabilities
  public let target: DrawingTarget
  public let belowStepSegmentCount: Int

  func isCurrent(_ machine: MachineSnapshot?) -> Bool {
    capability.isCurrent(machine)
  }
}

public struct DrawingDevicePreparation: Hashable, Sendable {
  public enum Refusal: Error, LocalizedError, Equatable, Sendable {
    case configurationUnavailable
    case programPlanMismatch
    case programBudgetExceeded
    case invalidWireGeometry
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

  public let capture: DrawingDeviceCapture
  public let motionRecipe: DrawingMotionRecipe
  let schedule: DrawingWireSchedule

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
    motionRecipe = recipe
    capture = DrawingDeviceCapture(revision: DrawingDeviceCapture.policyRevision, planHash: plan.contentHash,
      capability: capability, target: target, belowStepSegmentCount: belowStepSegmentCount)
  }

  /// Decode a previously serialized request using its plan as geometry authority.
  /// A caller cannot supply replacement deltas independent of that plan.
  init(plan: ExecutionPlanRevision, recipe: DrawingMotionRecipe, capture: DrawingDeviceCapture,
    requiresCurrentPolicy: Bool = true) throws {
    guard capture.revision == 1,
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
    let (schedule, belowStepSegmentCount) = try Self.checkedSchedule(plan: plan, target: capture.target, recipe: recipe)
    guard capture.belowStepSegmentCount == belowStepSegmentCount else { throw Refusal.invalidWireGeometry }
    self.schedule = schedule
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
    recipe: DrawingMotionRecipe) throws -> (DrawingWireSchedule, Int) {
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
    return (schedule, belowStepSegmentCount)
  }
}
