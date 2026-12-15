import PlotterModel

struct DrawingWireSegment: Hashable, Sendable {
  /// Inclusive source segment range represented by this controller request.
  /// Collapsed vertices remain mapped, including residue at a stroke's end.
  let sourceSegmentRange: ClosedRange<Int>
  let delta: Vector2<MachineSpace>
  let intendedEndpoint: Point2<MachineSpace>
}

struct DrawingWireStroke: Hashable, Sendable {
  let strokeID: StrokeID
  let segments: [DrawingWireSegment]
  let origin: Point2<MachineSpace>
  let bounds: AxisAlignedBounds<MachineSpace>
  let endpointOffset: Vector2<MachineSpace>
  let remainingEnvelopes: [DrawingWireEnvelope]

  func settledPosition(at index: Int) -> DrawingWireSettledPosition {
    let intended = index == 0 ? origin : segments[index - 1].intendedEndpoint
    return DrawingWireSettledPosition(intended: MachinePosition(point: intended),
      bounds: bounds, envelope: remainingEnvelopes[index])
  }
}

struct DrawingWireEnvelope: Hashable, Sendable {
  let minimum: Vector2<MachineSpace>
  let maximum: Vector2<MachineSpace>
}

/// A translated axis-aligned envelope is sufficient for every straight segment
/// to remain inside the convex drawable bounds. Offsets include the anchor so
/// Pen Down itself, intermediate vertices and the end are all constrained.
struct DrawingWireSettledPosition: Sendable {
  let intended: MachinePosition
  let bounds: AxisAlignedBounds<MachineSpace>
  let envelope: DrawingWireEnvelope

  func refusal(at reported: MachinePosition, movementBounds: AxisAlignedBounds<MachineSpace>?)
    -> DrawingPositionRefusal? {
    guard MachinePositionAcceptancePolicy.accepts(reported, target: intended) else {
      return .outsideArrivalTolerance(expected: intended, reported: reported)
    }
    guard let minimum = try? reported.point.translated(by: envelope.minimum),
      let maximum = try? reported.point.translated(by: envelope.maximum),
      DrawingRegionContainmentPolicy.contains(minimum, in: bounds),
      DrawingRegionContainmentPolicy.contains(maximum, in: bounds) else {
      return .outsideDrawableRegion(reported: reported)
    }
    if let movementBounds,
      !DrawingRegionContainmentPolicy.contains(minimum, in: movementBounds)
        || !DrawingRegionContainmentPolicy.contains(maximum, in: movementBounds) {
      return .outsideAcceptedMovementBounds(reported: reported)
    }
    return nil
  }
}

enum DrawingWireScheduleError: Error, Equatable, Sendable {
  case unrepresentableStroke(StrokeID)
  case invalidWireGeometry(StrokeID)

  var refusal: DrawingPlanRefusal {
    switch self {
    case .unrepresentableStroke(let id): .unrepresentableStroke(id)
    case .invalidWireGeometry(let id): .invalidWireGeometry(id)
    }
  }
}

/// A controller serialization schedule derived from the immutable intended
/// geometry. It does not mutate the plan, create checkpoints, or bridge strokes.
/// Cumulative offsets bound interior component error to half a wire unit.
/// At a non-grid boundary the nearest contained offset rounds inward by less
/// than one unit. Both use the admitted region's numerical epsilon, never pose
/// settlement tolerance or a rebase to measured MPos.
struct DrawingWireSchedule: Hashable, Sendable {
  let strokes: [DrawingWireStroke]
  var segmentCount: Int { strokes.reduce(0) { $0 + $1.segments.count } }

  init(plan: ExecutionPlanRevision, retainIsolatedSuffixes: Bool = true) throws(DrawingWireScheduleError) {
    var result: [DrawingWireStroke] = []
    result.reserveCapacity(plan.strokes.count)
    for stroke in plan.strokes {
      result.append(try Self.stroke(stroke, bounds: plan.drawableRegion.effectiveBounds,
        retainIsolatedSuffixes: retainIsolatedSuffixes))
    }
    strokes = result
  }

  private static func stroke(_ stroke: PlannedMachineStroke, bounds: AxisAlignedBounds<MachineSpace>,
    retainIsolatedSuffixes: Bool) throws(DrawingWireScheduleError) -> DrawingWireStroke {
    let origin = stroke.path.start
    guard let xInterval = MachineWirePrecision.containedUnits(minimum: bounds.minX, maximum: bounds.maxX, origin: origin.x),
      let yInterval = MachineWirePrecision.containedUnits(minimum: bounds.minY, maximum: bounds.maxY, origin: origin.y) else {
      throw .invalidWireGeometry(stroke.logicalStrokeID)
    }
    var previousX: Int64 = 0
    var previousY: Int64 = 0
    var segments: [DrawingWireSegment] = []
    var offsets: [Vector2<MachineSpace>] = []
    var minimumX = 0.0, maximumX = 0.0
    var minimumY = 0.0, maximumY = 0.0
    var finalOffset: Vector2<MachineSpace>?
    for (index, point) in stroke.path.points.dropFirst().enumerated() {
      let dx = point.x - origin.x
      let dy = point.y - origin.y
      guard let nearestX = MachineWirePrecision.units(dx), let nearestY = MachineWirePrecision.units(dy) else {
        throw .invalidWireGeometry(stroke.logicalStrokeID)
      }
      let x = min(xInterval.upperBound, max(xInterval.lowerBound, nearestX))
      let y = min(yInterval.upperBound, max(yInterval.lowerBound, nearestY))
      let roundedX = Double(x) / MachineWirePrecision.unitsPerMillimetre
      let roundedY = Double(y) / MachineWirePrecision.unitsPerMillimetre
      // The epsilon admits only floating-point subtraction residue. This is
      // independent of the much larger controller pose-settlement tolerance.
      let xBound = x == nearestX ? MachineWirePrecision.maximumComponentRoundingErrorMM
        : 1 / MachineWirePrecision.unitsPerMillimetre
      let yBound = y == nearestY ? MachineWirePrecision.maximumComponentRoundingErrorMM
        : 1 / MachineWirePrecision.unitsPerMillimetre
      guard abs(roundedX - dx) <= xBound + 1e-12, abs(roundedY - dy) <= yBound + 1e-12,
        let endpoint = try? Point2<MachineSpace>(x: origin.x + roundedX, y: origin.y + roundedY),
        DrawingRegionContainmentPolicy.contains(endpoint, in: bounds) else {
        throw .invalidWireGeometry(stroke.logicalStrokeID)
      }
      if x == previousX, y == previousY {
        if let previous = segments.last {
          segments[segments.count - 1] = DrawingWireSegment(
            sourceSegmentRange: previous.sourceSegmentRange.lowerBound...index,
            delta: previous.delta, intendedEndpoint: point)
        }
        continue
      }
      let (xUnits, xOverflow) = x.subtractingReportingOverflow(previousX)
      let (yUnits, yOverflow) = y.subtractingReportingOverflow(previousY)
      let wireX = Double(xUnits) / MachineWirePrecision.unitsPerMillimetre
      let wireY = Double(yUnits) / MachineWirePrecision.unitsPerMillimetre
      guard !xOverflow, !yOverflow,
        MachineWirePrecision.units(wireX) == xUnits, MachineWirePrecision.units(wireY) == yUnits,
        let delta = try? Vector2<MachineSpace>(dx: wireX, dy: wireY),
        let offset = try? Vector2<MachineSpace>(dx: roundedX, dy: roundedY) else {
        throw .invalidWireGeometry(stroke.logicalStrokeID)
      }
      let sourceStart = segments.last.map { $0.sourceSegmentRange.upperBound + 1 } ?? 0
      segments.append(DrawingWireSegment(sourceSegmentRange: sourceStart...index,
        delta: delta, intendedEndpoint: point))
      finalOffset = offset
      if retainIsolatedSuffixes {
        offsets.append(offset)
      } else {
        minimumX = min(minimumX, offset.dx)
        maximumX = max(maximumX, offset.dx)
        minimumY = min(minimumY, offset.dy)
        maximumY = max(maximumY, offset.dy)
      }
      previousX = x
      previousY = y
    }
    guard let finalOffset else { throw .unrepresentableStroke(stroke.logicalStrokeID) }
    if !retainIsolatedSuffixes {
      guard let minimum = try? Vector2<MachineSpace>(dx: minimumX, dy: minimumY),
        let maximum = try? Vector2<MachineSpace>(dx: maximumX, dy: maximumY) else {
        throw .invalidWireGeometry(stroke.logicalStrokeID)
      }
      return DrawingWireStroke(strokeID: stroke.logicalStrokeID, segments: segments, origin: origin,
        bounds: bounds, endpointOffset: finalOffset, remainingEnvelopes: [.init(minimum: minimum, maximum: maximum)])
    }
    // Build all suffix envelopes in one reverse pass. Isolated dispatch can
    // then recheck the remaining path in constant time at every fresh anchor.
    var minX = offsets[segments.count - 1].dx
    var maxX = minX
    var minY = offsets[segments.count - 1].dy
    var maxY = minY
    var envelopes: [DrawingWireEnvelope] = []
    envelopes.reserveCapacity(segments.count)
    for index in segments.indices.reversed() {
      let x = index == 0 ? 0 : offsets[index - 1].dx
      let y = index == 0 ? 0 : offsets[index - 1].dy
      minX = min(minX, x)
      maxX = max(maxX, x)
      minY = min(minY, y)
      maxY = max(maxY, y)
      guard let minimum = try? Vector2<MachineSpace>(dx: minX - x, dy: minY - y),
        let maximum = try? Vector2<MachineSpace>(dx: maxX - x, dy: maxY - y) else {
        throw .invalidWireGeometry(stroke.logicalStrokeID)
      }
      envelopes.append(DrawingWireEnvelope(minimum: minimum, maximum: maximum))
    }
    envelopes.reverse()
    return DrawingWireStroke(strokeID: stroke.logicalStrokeID, segments: segments,
      origin: origin, bounds: bounds, endpointOffset: finalOffset,
      remainingEnvelopes: envelopes)
  }
}
