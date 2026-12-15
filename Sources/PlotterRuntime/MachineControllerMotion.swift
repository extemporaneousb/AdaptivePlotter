import Foundation
import PlotterModel

extension MachineController {
  struct WireRelativeJog {
    let delta: Vector2<MachineSpace>
    let feedMMPerMinute: Double
    let xText: String
    let yText: String
    let feedText: String

    var bytes: Data {
      var components = ["$J=G91", "G21"]
      if delta.dx != 0 { components.append("X\(xText)") }
      if delta.dy != 0 { components.append("Y\(yText)") }
      components.append("F\(feedText)")
      return Data((components.joined(separator: " ") + "\n").utf8)
    }

    var request: RelativeJogRequest {
      RelativeJogRequest(delta: delta, feedMMPerMinute: feedMMPerMinute)
    }
  }

  struct ControllerMotionTiming: Equatable, Sendable {
    let maximumXFeedMMPerMinute: Double
    let maximumYFeedMMPerMinute: Double
    let xAccelerationMMPerSecondSquared: Double
    let yAccelerationMMPerSecondSquared: Double
  }

  public static func encodePenActuation(
    _ command: PenCommand,
    profile: PenActuationProfile
  ) -> Data {
    profile.actuationBytes(for: command)
  }

  public static func encodePenSettle(
    profile: PenActuationProfile
  ) -> Data {
    profile.settleBytes
  }

  public static func completionTimeoutNanoseconds(
    for request: RelativeJogRequest,
    graceNanoseconds: UInt64 = 1_000_000_000
  ) -> UInt64 {
    completionTimeoutNanoseconds(
      for: request,
      controllerMotionTiming: nil,
      graceNanoseconds: graceNanoseconds
    )
  }

  static func completionTimeoutNanoseconds(
    for request: RelativeJogRequest,
    controllerMotionTiming: ControllerMotionTiming?,
    graceNanoseconds: UInt64 = 1_000_000_000
  ) -> UInt64 {
    guard let wire = makeWireRelativeJog(request).wire else {
      return min(graceNanoseconds, maximumCompletionTimeoutNanoseconds)
    }
    let travelSeconds = estimatedTravelSeconds(
      wire: wire,
      controllerMotionTiming: controllerMotionTiming
    )
    let travelNanoseconds = travelSeconds * 1_000_000_000
    guard travelNanoseconds.isFinite,
      travelNanoseconds < Double(maximumCompletionTimeoutNanoseconds)
    else {
      return maximumCompletionTimeoutNanoseconds
    }
    let boundedTravel = UInt64(max(0, travelNanoseconds.rounded(.up)))
    return min(
      addingClamped(boundedTravel, graceNanoseconds),
      maximumCompletionTimeoutNanoseconds
    )
  }

  static func controllerMotionTiming(
    from exchanges: [PassiveProbeExchange]
  ) -> ControllerMotionTiming? {
    controllerMotionConfiguration(from: exchanges).timing
  }

  static func controllerMotionConfiguration(
    from exchanges: [PassiveProbeExchange]
  ) -> (feedLimits: ControllerAxisFeedLimits?, timing: ControllerMotionTiming?) {
    controllerMotionConfiguration(from: ControllerMotionReadback(exchanges))
  }

  static func controllerMotionConfiguration(
    from readback: ControllerMotionReadback
  ) -> (feedLimits: ControllerAxisFeedLimits?, timing: ControllerMotionTiming?) {
    guard let feedLimits = readback.conservativeFeedLimits else { return (nil, nil) }
    let limits = readback.motionLimits
    guard let xAcceleration = limits.xAccelerationMMPerSecondSquared,
      let yAcceleration = limits.yAccelerationMMPerSecondSquared else { return (feedLimits, nil) }
    return (feedLimits, ControllerMotionTiming(
      maximumXFeedMMPerMinute: feedLimits.maximumXFeedMMPerMinute,
      maximumYFeedMMPerMinute: feedLimits.maximumYFeedMMPerMinute,
      xAccelerationMMPerSecondSquared: xAcceleration,
      yAccelerationMMPerSecondSquared: yAcceleration
    ))
  }

  private static func estimatedTravelSeconds(
    wire: WireRelativeJog,
    controllerMotionTiming: ControllerMotionTiming?
  ) -> Double {
    let limits = try! DrawingControllerMotionLimits(
      maximumXFeedMMPerMinute: controllerMotionTiming?.maximumXFeedMMPerMinute,
      maximumYFeedMMPerMinute: controllerMotionTiming?.maximumYFeedMMPerMinute,
      xAccelerationMMPerSecondSquared: controllerMotionTiming?.xAccelerationMMPerSecondSquared,
      yAccelerationMMPerSecondSquared: controllerMotionTiming?.yAccelerationMMPerSecondSquared)
    return DrawingMotionCost.isolatedMoveSeconds(dx: wire.delta.dx, dy: wire.delta.dy,
      feedMMPerMinute: wire.feedMMPerMinute, limits: limits)
  }

  /// A requested move may be omitted only when both axes round to zero in the
  /// same encoder used for controller admission. Settlement tolerance does not
  /// define whether distinct planned stroke starts require Pen-Up travel.
  static func relativeJogRoundsToZero(_ request: RelativeJogRequest) -> Bool {
    makeWireRelativeJog(request).refusal == .zeroDelta
  }

  public static func encodeRelativeJog(_ request: RelativeJogRequest) -> Data {
    makeWireRelativeJog(request).wire?.bytes ?? Data()
  }

  public static func encodeDrawingStroke(_ request: DrawingStrokeRequest) -> Data {
    encodeRelativeJog(
      RelativeJogRequest(
        delta: request.delta,
        feedMMPerMinute: request.feedMMPerMinute
      )
    )
  }

  static func controllerMaximumFeed(for wire: WireRelativeJog, axisLimits: ControllerAxisFeedLimits) -> Double? {
    controllerMaximumFeed(for: wire.delta, axisLimits: axisLimits)
  }

  static func controllerMaximumFeed(for delta: Vector2<MachineSpace>, axisLimits: ControllerAxisFeedLimits) -> Double? {
    let xMagnitude = abs(delta.dx)
    let yMagnitude = abs(delta.dy)
    let scale = max(xMagnitude, yMagnitude)
    guard scale.isFinite, scale > 0 else { return nil }
    let scaledMagnitude = hypot(xMagnitude / scale, yMagnitude / scale)
    guard scaledMagnitude.isFinite, scaledMagnitude > 0 else { return nil }

    var pathLimits: [Double] = []
    let xComponent = (xMagnitude / scale) / scaledMagnitude
    let yComponent = (yMagnitude / scale) / scaledMagnitude
    if xComponent > 0 {
      pathLimits.append(axisLimits.maximumXFeedMMPerMinute / xComponent)
    }
    if yComponent > 0 {
      pathLimits.append(axisLimits.maximumYFeedMMPerMinute / yComponent)
    }
    return pathLimits.min()
  }

  static func makeWireRelativeJog(
    _ request: RelativeJogRequest
  ) -> (wire: WireRelativeJog?, refusal: MotionRefusal?) {
    guard request.delta.dx.isFinite, request.delta.dy.isFinite else {
      return (nil, .nonFiniteDelta)
    }
    guard request.feedMMPerMinute.isFinite else {
      return (nil, .nonPositiveFeed(request.feedMMPerMinute))
    }
    let x = MachineWirePrecision.number(request.delta.dx)
    let y = MachineWirePrecision.number(request.delta.dy)
    let feed = MachineWirePrecision.number(request.feedMMPerMinute)
    guard let x, let y, let feed else { return (nil, .nonFiniteDelta) }
    guard x.value != 0 || y.value != 0 else { return (nil, .zeroDelta) }
    guard feed.value > 0 else { return (nil, .nonPositiveFeed(feed.value)) }
    guard let delta = try? Vector2<MachineSpace>(dx: x.value, dy: y.value) else {
      return (nil, .nonFiniteDelta)
    }
    return (
      WireRelativeJog(
        delta: delta,
        feedMMPerMinute: feed.value,
        xText: x.text,
        yText: y.text,
        feedText: feed.text
      ),
      nil
    )
  }

  static func addingClamped(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
    let (sum, overflow) = lhs.addingReportingOverflow(rhs)
    return overflow ? UInt64.max : sum
  }
}
