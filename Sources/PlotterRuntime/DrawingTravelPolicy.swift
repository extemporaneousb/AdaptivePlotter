import PlotterModel

/// One nominal pen-up leg. Observation can use an inward-rounded endpoint
/// within pose tolerance. A stroke approach retains ordinary wire rounding.
enum DrawingTravelPolicy {
  struct Leg {
    let request: RelativeJogRequest?
    let endpoint: MachinePosition
  }

  static func leg(from start: MachinePosition, to target: MachinePosition, observation: Bool,
    bounds: AxisAlignedBounds<MachineSpace>, feed: Double, capability: DrawingDeviceCapabilities) throws -> Leg {
    typealias Refusal = DrawingDevicePreparation.Refusal
    guard DrawingRegionContainmentPolicy.contains(start.point, in: bounds),
      DrawingRegionContainmentPolicy.contains(target.point, in: bounds) else {
      throw Refusal.outsideAcceptedMovementBounds
    }
    if observation && MachinePositionAcceptancePolicy.accepts(start, target: target) {
      return Leg(request: nil, endpoint: start)
    }
    var delta = try start.point.vector(to: target.point)
    if observation {
      guard let xUnits = MachineWirePrecision.units(delta.dx),
        let yUnits = MachineWirePrecision.units(delta.dy),
        let xRange = MachineWirePrecision.containedUnits(minimum: bounds.minX, maximum: bounds.maxX, origin: start.point.x),
        let yRange = MachineWirePrecision.containedUnits(minimum: bounds.minY, maximum: bounds.maxY, origin: start.point.y)
      else { throw Refusal.invalidWireGeometry }
      delta = try Vector2(
        dx: Double(min(xRange.upperBound, max(xRange.lowerBound, xUnits))) / MachineWirePrecision.unitsPerMillimetre,
        dy: Double(min(yRange.upperBound, max(yRange.lowerBound, yUnits))) / MachineWirePrecision.unitsPerMillimetre)
    }

    let request = RelativeJogRequest(delta: delta, feedMMPerMinute: feed, acceptedMovementBounds: bounds,
      expectedDrawingTravelArrival: target, expectedDrawingCapability: capability)
    let result = MachineController.makeWireRelativeJog(request)
    guard let wire = result.wire else {
      if result.refusal == .zeroDelta && MachinePositionAcceptancePolicy.accepts(start, target: target) {
        return Leg(request: nil, endpoint: start)
      }
      throw Refusal.invalidWireGeometry
    }
    let limits = capability.configuration.motionLimits
    guard let x = limits.maximumXFeedMMPerMinute, let y = limits.maximumYFeedMMPerMinute else {
      throw Refusal.configurationUnavailable
    }
    let feedLimits = ControllerAxisFeedLimits(maximumXFeedMMPerMinute: x, maximumYFeedMMPerMinute: y)
    guard let ceiling = MachineController.controllerMaximumFeed(for: wire, axisLimits: feedLimits),
      wire.feedMMPerMinute <= ceiling else { throw Refusal.travelFeedExceedsAxisLimit }
    guard let endpoint = containedEndpoint(from: start, delta: wire.delta, bounds: bounds,
      expectedArrival: target) else { throw Refusal.outsideAcceptedMovementBounds }
    return Leg(request: request, endpoint: endpoint)
  }

  /// Recheck the transmitted delta from the controller's own fresh position.
  /// The bounds constrain the entire straight leg, including its start.
  static func containedEndpoint(from start: MachinePosition, delta: Vector2<MachineSpace>,
    bounds: AxisAlignedBounds<MachineSpace>, expectedArrival: MachinePosition? = nil) -> MachinePosition? {
    guard let end = try? start.point.translated(by: delta),
      DrawingRegionContainmentPolicy.contains(start.point, in: bounds),
      DrawingRegionContainmentPolicy.contains(end, in: bounds) else { return nil }
    let endpoint = MachinePosition(point: end)
    if let expectedArrival, !MachinePositionAcceptancePolicy.accepts(endpoint, target: expectedArrival) { return nil }
    return endpoint
  }
}
