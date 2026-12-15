import Foundation
import PlotterModel

/// Runtime bridge for captured controller settings. Parsing stays beside the
/// controller protocol; pure Model policy never reads or changes firmware.
public enum DrawingMotionPolicyContext {
  public static let continuousStrategyRevision = "$J-bounded-stroke-v1"
  public static let isolatedStrategyRevision = "$J-idle-per-segment-v1"

  public static func controllerLimits(from probe: PassiveProbeResult?) -> DrawingControllerMotionLimits {
    controllerLimits(from: probe?.exchanges ?? [])
  }

  public static func controllerLimits(from exchanges: [PassiveProbeExchange]) -> DrawingControllerMotionLimits {
    ControllerMotionReadback(exchanges).motionLimits
  }

  public static func makeRecipe(plan: ExecutionPlanRevision, travelFeedMMPerMinute: Double,
    drawingFeedMMPerMinute: Double, penActuationProfile: PenActuationProfile,
    probe: PassiveProbeResult?, continuity: DrawingMotionPolicy.Continuity) throws -> DrawingMotionRecipe {
    try makeRecipe(plan: plan, travelFeedMMPerMinute: travelFeedMMPerMinute,
      drawingFeedMMPerMinute: drawingFeedMMPerMinute, penActuationProfile: penActuationProfile,
      limits: controllerLimits(from: probe), continuity: continuity)
  }

  static func makeRecipe(plan: ExecutionPlanRevision, travelFeedMMPerMinute: Double,
    drawingFeedMMPerMinute: Double, penActuationProfile: PenActuationProfile,
    limits: DrawingControllerMotionLimits, continuity: DrawingMotionPolicy.Continuity) throws -> DrawingMotionRecipe {
    let policy = try DrawingMotionPolicy(continuity: continuity,
      drawingFeedMMPerMinute: drawingFeedMMPerMinute, travelFeedMMPerMinute: travelFeedMMPerMinute,
      pen: DrawingMotionPenPolicy(raisedSpindleValue: penActuationProfile.raisedSpindleValue,
        loweredSpindleValue: penActuationProfile.loweredSpindleValue,
        settleSeconds: penActuationProfile.settleSeconds), controllerLimits: limits,
      executionStrategyRevision: continuity == .continuousWithinStroke
        ? continuousStrategyRevision : isolatedStrategyRevision)
    return try DrawingPlanner.motionRecipe(for: plan, policy: policy)
  }

  public static func validate(recipe: DrawingMotionRecipe, plan: ExecutionPlanRevision,
    travelFeedMMPerMinute: Double, drawingFeedMMPerMinute: Double,
    penActuationProfile: PenActuationProfile, requireSupportedStrategy: Bool = true) throws {
    try recipe.validate(plan: plan)
    let supported = recipe.policy.continuity == .continuousWithinStroke
      ? continuousStrategyRevision : isolatedStrategyRevision
    guard !requireSupportedStrategy || recipe.policy.executionStrategyRevision == supported else {
      throw PlotterModelError.invalidValue("unsupported drawing motion execution strategy")
    }
    guard recipe.policy.travelFeedMMPerMinute == travelFeedMMPerMinute,
      recipe.policy.drawingFeedMMPerMinute == drawingFeedMMPerMinute,
      recipe.policy.pen.raisedSpindleValue == penActuationProfile.raisedSpindleValue,
      recipe.policy.pen.loweredSpindleValue == penActuationProfile.loweredSpindleValue,
      recipe.policy.pen.settleSeconds == penActuationProfile.settleSeconds else {
      throw PlotterModelError.invalidValue("drawing motion recipe differs from requested feeds or pen settings")
    }
  }
}
