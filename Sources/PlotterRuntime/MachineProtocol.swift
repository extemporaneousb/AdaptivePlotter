import Foundation
import PlotterModel

public protocol MachineLink: Sendable {
  var descriptor: MachineLinkDescriptor { get }
  func open() async throws -> MachineLinkOpenReceipt
  func close() async throws
  func discardPendingInput() async throws -> MachineLinkDiscardReceipt
  func write(_ bytes: Data) async throws -> MachineLinkWriteReceipt
  func read(
    maximumBytes: Int,
    timeoutNanoseconds: UInt64
  ) async throws -> MachineLinkReadReceipt
}

public enum MachineLinkParity: String, Codable, Hashable, Sendable {
  case none
  case even
  case odd
}

public enum MachineLinkFlowControl: String, Codable, Hashable, Sendable {
  case none
  case hardware
  case software
  case hardwareAndSoftware
}

/// The serial settings read back from the descriptor after `tcsetattr`.
/// These are applied facts, not requested defaults.
public struct MachineLinkBSDSerialAppliedConfiguration: Codable, Hashable, Sendable {
  public let endpoint: String
  public let inputBaudRate: UInt64
  public let outputBaudRate: UInt64
  public let dataBits: UInt8
  public let stopBits: UInt8
  public let parity: MachineLinkParity
  public let flowControl: MachineLinkFlowControl
  public let localModeEnabled: Bool
  public let receiverEnabled: Bool

  public init(
    endpoint: String,
    inputBaudRate: UInt64,
    outputBaudRate: UInt64,
    dataBits: UInt8,
    stopBits: UInt8,
    parity: MachineLinkParity,
    flowControl: MachineLinkFlowControl,
    localModeEnabled: Bool,
    receiverEnabled: Bool
  ) {
    self.endpoint = endpoint
    self.inputBaudRate = inputBaudRate
    self.outputBaudRate = outputBaudRate
    self.dataBits = dataBits
    self.stopBits = stopBits
    self.parity = parity
    self.flowControl = flowControl
    self.localModeEnabled = localModeEnabled
    self.receiverEnabled = receiverEnabled
  }
}

public enum MachineLinkAppliedConfiguration: Codable, Hashable, Sendable {
  case bsdSerial(MachineLinkBSDSerialAppliedConfiguration)
  /// A simulated transport has no serial settings. Its identity is retained
  /// without manufacturing baud, parity, or flow-control values.
  case simulated(identifier: String)
}

public struct MachineLinkOpenReceipt: Codable, Hashable, Sendable {
  public let appliedConfiguration: MachineLinkAppliedConfiguration

  public init(appliedConfiguration: MachineLinkAppliedConfiguration) {
    self.appliedConfiguration = appliedConfiguration
  }
}

public struct MachineLinkDiscardReceipt: Codable, Hashable, Sendable {
  public let discardedByteCount: Int

  public init(discardedByteCount: Int) {
    precondition(discardedByteCount >= 0)
    self.discardedByteCount = discardedByteCount
  }
}

public struct MachineLinkWriteReceipt: Codable, Hashable, Sendable {
  public let writtenByteCount: Int

  public init(writtenByteCount: Int) {
    precondition(writtenByteCount >= 0)
    self.writtenByteCount = writtenByteCount
  }
}

public struct MachineLinkReadReceipt: Codable, Hashable, Sendable {
  public let bytes: Data
  /// Captured by the link immediately after bytes cross its receive boundary.
  public let receivedAtMonotonicNanoseconds: UInt64

  public init(bytes: Data, receivedAtMonotonicNanoseconds: UInt64) {
    self.bytes = Data(bytes)
    self.receivedAtMonotonicNanoseconds = receivedAtMonotonicNanoseconds
  }
}

public enum MachineLinkTransferFailureReason: Equatable, Sendable {
  case timedOut
  case cancelled
  case disconnected
  case operatingSystem(code: Int32, operation: String)
}

public struct MachineLinkDescriptor: Codable, Hashable, Sendable {
  public let identifier: String
  public let displayName: String
  public let bsdPath: String?
  public let transport: Transport

  public enum Transport: String, Codable, Hashable, Sendable {
    case bsdSerial
    case simulated
  }

  public init(identifier: String, displayName: String, bsdPath: String?, transport: Transport) {
    self.identifier = identifier
    self.displayName = displayName
    self.bsdPath = bsdPath
    self.transport = transport
  }
}

public enum MachineLinkError: Error, Equatable, Sendable {
  case notOpen
  case alreadyOpen
  case timedOut
  case writeTimedOut(bytesWritten: Int, totalBytes: Int)
  case writeCancelled(bytesWritten: Int, totalBytes: Int)
  /// The operation failed before removing the complete observed input snapshot.
  /// `total` is nil only when snapshot acquisition itself failed.
  case discardFailed(
    discarded: Int,
    total: Int?,
    reason: MachineLinkTransferFailureReason
  )
  /// The operation wrote bytes before an OS/disconnect failure not represented
  /// by the timeout and cancellation cases above.
  case writeFailed(
    bytesWritten: Int,
    totalBytes: Int,
    reason: MachineLinkTransferFailureReason
  )
  /// The operation received timestamped chunks before reaching a terminal failure.
  case readFailed(
    partialReceipts: [MachineLinkReadReceipt],
    maximumBytes: Int,
    reason: MachineLinkTransferFailureReason
  )
  case readExceededMaximum(expected: Int, actual: Int)
  case disconnected
  case unexpectedWrite(expected: Data, actual: Data)
  case invalidPath(String)
  case operatingSystem(code: Int32, operation: String)
}

public struct RelativeJogRequest: Codable, Hashable, Sendable {
  public let delta: Vector2<MachineSpace>
  public let feedMMPerMinute: Double
  /// Manual operator motion may proceed when the controller-commanded pen
  /// state is unknown. That move is conservatively treated as possible ink;
  /// automated carriage travel leaves this false and still requires Pen Up.
  public let permitsUnknownPenStateAsPossibleInk: Bool
  public let acceptedMovementBounds: AxisAlignedBounds<MachineSpace>?
  public let expectedDrawingTravelArrival: MachinePosition?
  public let expectedDrawingCapability: DrawingDeviceCapabilities?

  public init(
    delta: Vector2<MachineSpace>,
    feedMMPerMinute: Double,
    permitsUnknownPenStateAsPossibleInk: Bool = false,
    acceptedMovementBounds: AxisAlignedBounds<MachineSpace>? = nil,
    expectedDrawingTravelArrival: MachinePosition? = nil,
    expectedDrawingCapability: DrawingDeviceCapabilities? = nil
  ) {
    self.delta = delta
    self.feedMMPerMinute = feedMMPerMinute
    self.permitsUnknownPenStateAsPossibleInk = permitsUnknownPenStateAsPossibleInk
    self.acceptedMovementBounds = acceptedMovementBounds
    self.expectedDrawingTravelArrival = expectedDrawingTravelArrival
    self.expectedDrawingCapability = expectedDrawingCapability
  }

  private enum CodingKeys: String, CodingKey {
    case delta
    case feedMMPerMinute
    case permitsUnknownPenStateAsPossibleInk
    case acceptedMovementBounds, expectedDrawingTravelArrival, expectedDrawingCapability
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    delta = try container.decode(Vector2<MachineSpace>.self, forKey: .delta)
    feedMMPerMinute = try container.decode(Double.self, forKey: .feedMMPerMinute)
    permitsUnknownPenStateAsPossibleInk =
      try container.decodeIfPresent(
        Bool.self,
        forKey: .permitsUnknownPenStateAsPossibleInk
      ) ?? false
    acceptedMovementBounds = try container.decodeIfPresent(
      AxisAlignedBounds<MachineSpace>.self, forKey: .acceptedMovementBounds)
    expectedDrawingTravelArrival = try container.decodeIfPresent(
      MachinePosition.self, forKey: .expectedDrawingTravelArrival)
    expectedDrawingCapability = try container.decodeIfPresent(
      DrawingDeviceCapabilities.self, forKey: .expectedDrawingCapability)
  }
}

public struct ControllerAxisFeedLimits: Codable, Hashable, Sendable {
  public let maximumXFeedMMPerMinute: Double
  public let maximumYFeedMMPerMinute: Double

  public init(maximumXFeedMMPerMinute: Double, maximumYFeedMMPerMinute: Double) {
    precondition(maximumXFeedMMPerMinute.isFinite && maximumXFeedMMPerMinute > 0)
    precondition(maximumYFeedMMPerMinute.isFinite && maximumYFeedMMPerMinute > 0)
    self.maximumXFeedMMPerMinute = maximumXFeedMMPerMinute
    self.maximumYFeedMMPerMinute = maximumYFeedMMPerMinute
  }

  /// Returns the conservative controller-reported ceiling for the axes that
  /// participate in this typed path. This selects a request feed; it is not a
  /// claim about achieved physical velocity.
  public func applicableFeedCeiling(for delta: Vector2<MachineSpace>) -> Double? {
    var limits: [Double] = []
    if delta.dx != 0 { limits.append(maximumXFeedMMPerMinute) }
    if delta.dy != 0 { limits.append(maximumYFeedMMPerMinute) }
    return limits.min()
  }
}

public enum FeedSelectionSource: String, Codable, Hashable, Sendable {
  case controllerReportedCeiling
  case existingFallback
}

public struct TravelFeedSelection: Codable, Hashable, Sendable {
  public let requestedFeedMMPerMinute: Double
  public let source: FeedSelectionSource

  public init(requestedFeedMMPerMinute: Double, source: FeedSelectionSource) {
    precondition(requestedFeedMMPerMinute.isFinite && requestedFeedMMPerMinute > 0)
    self.requestedFeedMMPerMinute = requestedFeedMMPerMinute
    self.source = source
  }
}

/// One closed finite XY move whose admission requires the controller-commanded
/// pen state to be Down. Ordinary carriage travel continues to use
/// `RelativeJogRequest` and continues to require Pen Up.
public struct DrawingStrokeRequest: Codable, Hashable, Sendable {
  public let delta: Vector2<MachineSpace>
  public let feedMMPerMinute: Double

  public init(delta: Vector2<MachineSpace>, feedMMPerMinute: Double) {
    self.delta = delta
    self.feedMMPerMinute = feedMMPerMinute
  }
}

public struct DrawingPlanOperationID: Codable, Hashable, Sendable {
  public let rawValue: UUID

  public init(rawValue: UUID = UUID()) {
    self.rawValue = rawValue
  }
}

public enum DrawingPlanRequestError: Error, Equatable, Sendable {
  case invalidTravelFeed
  case invalidDrawingFeed
  case invalidPenActuationProfile
  case invalidDevicePreparation
}

/// One immutable plan execution request. Geometry and current planning
/// provenance are owned by `ExecutionPlanRevision`; Runtime owns only the
/// controller feeds, pen profile, and execution lifecycle.
public struct DrawingPlanRequest: Codable, Hashable, Sendable {
  public let operationID: DrawingPlanOperationID
  public let plan: ExecutionPlanRevision
  public let travelFeedMMPerMinute: Double
  public let drawingFeedMMPerMinute: Double
  public let penActuationProfile: PenActuationProfile
  public let motionRecipe: DrawingMotionRecipe?
  public let acceptedMovementBounds: AxisAlignedBounds<MachineSpace>?
  public let devicePreparation: DrawingDevicePreparation?

  public init(
    operationID: DrawingPlanOperationID = DrawingPlanOperationID(),
    plan: ExecutionPlanRevision,
    travelFeedMMPerMinute: Double,
    drawingFeedMMPerMinute: Double,
    penActuationProfile: PenActuationProfile,
    motionRecipe: DrawingMotionRecipe? = nil,
    acceptedMovementBounds: AxisAlignedBounds<MachineSpace>? = nil,
    devicePreparation: DrawingDevicePreparation? = nil
  ) throws {
    guard travelFeedMMPerMinute.isFinite, travelFeedMMPerMinute > 0 else {
      throw DrawingPlanRequestError.invalidTravelFeed
    }
    guard drawingFeedMMPerMinute.isFinite, drawingFeedMMPerMinute > 0 else {
      throw DrawingPlanRequestError.invalidDrawingFeed
    }
    guard (0...1000).contains(penActuationProfile.raisedSpindleValue),
      (0...1000).contains(penActuationProfile.loweredSpindleValue),
      penActuationProfile.settleSeconds.isFinite,
      penActuationProfile.settleSeconds >= 0
    else { throw DrawingPlanRequestError.invalidPenActuationProfile }
    if let motionRecipe {
      try DrawingMotionPolicyContext.validate(recipe: motionRecipe, plan: plan,
        travelFeedMMPerMinute: travelFeedMMPerMinute, drawingFeedMMPerMinute: drawingFeedMMPerMinute,
        penActuationProfile: penActuationProfile)
    }
    if let preparation = devicePreparation {
      guard preparation.capture.revision == DrawingDeviceCapture.policyRevision,
        preparation.capture.planHash == plan.contentHash, preparation.motionRecipe == motionRecipe,
        preparation.capture.target.acceptedMovementBounds == acceptedMovementBounds else {
        throw DrawingPlanRequestError.invalidDevicePreparation
      }
    }
    self.motionRecipe = motionRecipe
    self.acceptedMovementBounds = acceptedMovementBounds
    self.devicePreparation = devicePreparation
    self.operationID = operationID
    self.plan = plan
    self.travelFeedMMPerMinute = travelFeedMMPerMinute
    self.drawingFeedMMPerMinute = drawingFeedMMPerMinute
    self.penActuationProfile = penActuationProfile
  }

  private enum CodingKeys: String, CodingKey {
    case operationID, plan, travelFeedMMPerMinute, drawingFeedMMPerMinute
    case penActuationProfile, motionRecipe, acceptedMovementBounds, deviceCapture
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let plan = try values.decode(ExecutionPlanRevision.self, forKey: .plan)
    let motionRecipe = try values.decodeIfPresent(DrawingMotionRecipe.self, forKey: .motionRecipe)
    let devicePreparation: DrawingDevicePreparation?
    if let capture = try values.decodeIfPresent(DrawingDeviceCapture.self, forKey: .deviceCapture) {
      guard let motionRecipe else { throw DrawingPlanRequestError.invalidDevicePreparation }
      devicePreparation = try DrawingDevicePreparation(plan: plan, recipe: motionRecipe, capture: capture)
    } else {
      devicePreparation = nil
    }
    try self.init(
      operationID: values.decode(DrawingPlanOperationID.self, forKey: .operationID),
      plan: plan,
      travelFeedMMPerMinute: values.decode(Double.self, forKey: .travelFeedMMPerMinute),
      drawingFeedMMPerMinute: values.decode(Double.self, forKey: .drawingFeedMMPerMinute),
      penActuationProfile: values.decode(
        PenActuationProfile.self,
        forKey: .penActuationProfile
      ),
      motionRecipe: motionRecipe,
      acceptedMovementBounds: values.decodeIfPresent(AxisAlignedBounds<MachineSpace>.self, forKey: .acceptedMovementBounds),
      devicePreparation: devicePreparation
    )
  }

  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(operationID, forKey: .operationID)
    try values.encode(plan, forKey: .plan)
    try values.encode(travelFeedMMPerMinute, forKey: .travelFeedMMPerMinute)
    try values.encode(drawingFeedMMPerMinute, forKey: .drawingFeedMMPerMinute)
    try values.encode(penActuationProfile, forKey: .penActuationProfile)
    try values.encodeIfPresent(motionRecipe, forKey: .motionRecipe)
    try values.encodeIfPresent(acceptedMovementBounds, forKey: .acceptedMovementBounds)
    try values.encodeIfPresent(devicePreparation?.capture, forKey: .deviceCapture)
  }
}

/// Latest controller-execution progress. Submitted segments are requests that
/// entered `MachineController`; planned segments count the coalesced wire
/// schedule for an executable plan. The immutable plan retains intended source
/// geometry, and activeSegmentIndex identifies a source segment, not a wire
/// ordinal. A commanded stroke has submitted its first nonzero wire segment.
/// A controller-completed stroke has completed every scheduled segment, even when its subsequent Pen Up or checkpoint commit fails. Only a
/// successful Pen Up commits the logical stroke and checkpoint IDs.
public struct DrawingPlanProgressSnapshot: Codable, Hashable, Sendable {
  public let operationID: DrawingPlanOperationID
  public let planRevisionID: ExecutionPlanRevisionID
  public let plannedStrokeCount: Int
  public let plannedSegmentCount: Int
  public let commandedStrokeCount: Int
  public let controllerCompletedStrokeCount: Int
  public let submittedSegmentCount: Int
  public let controllerCompletedSegmentCount: Int
  public let completedStrokeIDs: [StrokeID]
  public let completedCheckpointIDs: [PlanCheckpointID]
  public let activeStrokeID: StrokeID?
  public let activeSegmentIndex: Int?
  public let acknowledgedSegmentCount: Int?
  public let operationSpans: [DrawingOperationSpan]?
  public let wireStrokeMappings: [DrawingWireStrokeMapping]?

  public init(
    operationID: DrawingPlanOperationID,
    planRevisionID: ExecutionPlanRevisionID,
    plannedStrokeCount: Int,
    plannedSegmentCount: Int,
    commandedStrokeCount: Int,
    controllerCompletedStrokeCount: Int,
    submittedSegmentCount: Int,
    controllerCompletedSegmentCount: Int,
    completedStrokeIDs: [StrokeID],
    completedCheckpointIDs: [PlanCheckpointID],
    activeStrokeID: StrokeID?,
    activeSegmentIndex: Int?,
    acknowledgedSegmentCount: Int? = nil,
    operationSpans: [DrawingOperationSpan]? = nil,
    wireStrokeMappings: [DrawingWireStrokeMapping]? = nil
  ) {
    if let acknowledgedSegmentCount {
      precondition(controllerCompletedSegmentCount...submittedSegmentCount ~= acknowledgedSegmentCount)
    }
    precondition(plannedStrokeCount > 0)
    precondition(plannedSegmentCount > 0)
    precondition(0...plannedStrokeCount ~= commandedStrokeCount)
    precondition(0...commandedStrokeCount ~= controllerCompletedStrokeCount)
    precondition(0...plannedSegmentCount ~= submittedSegmentCount)
    precondition(0...submittedSegmentCount ~= controllerCompletedSegmentCount)
    precondition(commandedStrokeCount <= submittedSegmentCount)
    precondition(controllerCompletedStrokeCount <= controllerCompletedSegmentCount)
    precondition(completedStrokeIDs.count == completedCheckpointIDs.count)
    precondition(completedStrokeIDs.count <= controllerCompletedStrokeCount)
    precondition(activeSegmentIndex == nil || activeSegmentIndex! >= 0)
    self.operationID = operationID
    self.planRevisionID = planRevisionID
    self.plannedStrokeCount = plannedStrokeCount
    self.plannedSegmentCount = plannedSegmentCount
    self.commandedStrokeCount = commandedStrokeCount
    self.controllerCompletedStrokeCount = controllerCompletedStrokeCount
    self.submittedSegmentCount = submittedSegmentCount
    self.controllerCompletedSegmentCount = controllerCompletedSegmentCount
    self.completedStrokeIDs = completedStrokeIDs
    self.completedCheckpointIDs = completedCheckpointIDs
    self.activeStrokeID = activeStrokeID
    self.activeSegmentIndex = activeSegmentIndex
    self.acknowledgedSegmentCount = acknowledgedSegmentCount
    self.operationSpans = operationSpans
    self.wireStrokeMappings = wireStrokeMappings
  }

  private enum CodingKeys: String, CodingKey {
    case operationID, planRevisionID, plannedStrokeCount, plannedSegmentCount, commandedStrokeCount, controllerCompletedStrokeCount, submittedSegmentCount, controllerCompletedSegmentCount, completedStrokeIDs, completedCheckpointIDs, activeStrokeID, activeSegmentIndex, acknowledgedSegmentCount, operationSpans, wireStrokeMappings
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let operationID = try values.decode(DrawingPlanOperationID.self, forKey: .operationID)
    let planRevisionID = try values.decode(ExecutionPlanRevisionID.self, forKey: .planRevisionID)
    let plannedStrokeCount = try values.decode(Int.self, forKey: .plannedStrokeCount)
    let plannedSegmentCount = try values.decode(Int.self, forKey: .plannedSegmentCount)
    let commandedStrokeCount = try values.decode(Int.self, forKey: .commandedStrokeCount)
    let controllerCompletedStrokeCount = try values.decode(Int.self, forKey: .controllerCompletedStrokeCount)
    let submittedSegmentCount = try values.decode(Int.self, forKey: .submittedSegmentCount)
    let controllerCompletedSegmentCount = try values.decode(Int.self, forKey: .controllerCompletedSegmentCount)
    let completedStrokeIDs = try values.decode([StrokeID].self, forKey: .completedStrokeIDs)
    let completedCheckpointIDs = try values.decode([PlanCheckpointID].self, forKey: .completedCheckpointIDs)
    let activeStrokeID = try values.decodeIfPresent(StrokeID.self, forKey: .activeStrokeID)
    let activeSegmentIndex = try values.decodeIfPresent(Int.self, forKey: .activeSegmentIndex)
    let acknowledgedSegmentCount = try values.decodeIfPresent(Int.self, forKey: .acknowledgedSegmentCount)
    let operationSpans = try values.decodeIfPresent([DrawingOperationSpan].self, forKey: .operationSpans)
    let wireStrokeMappings = try values.decodeIfPresent([DrawingWireStrokeMapping].self, forKey: .wireStrokeMappings)
    guard plannedStrokeCount > 0, plannedSegmentCount > 0,
      commandedStrokeCount >= 0, commandedStrokeCount <= plannedStrokeCount,
      controllerCompletedStrokeCount >= 0, controllerCompletedStrokeCount <= commandedStrokeCount,
      submittedSegmentCount >= 0, submittedSegmentCount <= plannedSegmentCount,
      controllerCompletedSegmentCount >= 0, controllerCompletedSegmentCount <= submittedSegmentCount,
      commandedStrokeCount <= submittedSegmentCount,
      controllerCompletedStrokeCount <= controllerCompletedSegmentCount,
      completedStrokeIDs.count == completedCheckpointIDs.count,
      completedStrokeIDs.count <= controllerCompletedStrokeCount,
      activeSegmentIndex == nil || activeSegmentIndex! >= 0,
      acknowledgedSegmentCount == nil || (acknowledgedSegmentCount! >= controllerCompletedSegmentCount
        && acknowledgedSegmentCount! <= submittedSegmentCount) else {
      throw DecodingError.dataCorruptedError(forKey: .submittedSegmentCount, in: values,
        debugDescription: "invalid drawing execution frontier")
    }
    if let wireStrokeMappings {
      var mappedCount = 0
      guard wireStrokeMappings.count == plannedStrokeCount,
        Set(wireStrokeMappings.map(\.strokeID)).count == wireStrokeMappings.count,
        wireStrokeMappings.allSatisfy({ mapping in
          let ranges = mapping.sourceSegmentRanges
          guard !ranges.isEmpty, ranges.first?.lowerBound == 0,
            ranges.allSatisfy({ $0.lowerBound >= 0 }),
            zip(ranges, ranges.dropFirst()).allSatisfy({
              $0.upperBound < Int.max && $1.lowerBound == $0.upperBound + 1
            }) else { return false }
          let (sum, overflow) = mappedCount.addingReportingOverflow(ranges.count)
          guard !overflow else { return false }
          mappedCount = sum
          return true
        }), mappedCount == plannedSegmentCount else {
        throw DecodingError.dataCorruptedError(forKey: .wireStrokeMappings, in: values,
          debugDescription: "invalid drawing wire source mapping")
      }
    }
    self.init(
      operationID: operationID,
      planRevisionID: planRevisionID,
      plannedStrokeCount: plannedStrokeCount,
      plannedSegmentCount: plannedSegmentCount,
      commandedStrokeCount: commandedStrokeCount,
      controllerCompletedStrokeCount: controllerCompletedStrokeCount,
      submittedSegmentCount: submittedSegmentCount,
      controllerCompletedSegmentCount: controllerCompletedSegmentCount,
      completedStrokeIDs: completedStrokeIDs,
      completedCheckpointIDs: completedCheckpointIDs,
      activeStrokeID: activeStrokeID,
      activeSegmentIndex: activeSegmentIndex,
      acknowledgedSegmentCount: acknowledgedSegmentCount,
      operationSpans: operationSpans,
      wireStrokeMappings: wireStrokeMappings)
  }

  /// Publication ordering within one lower drawing operation. These are the
  /// interpreter's existing execution/commit frontiers, not a new revision.
  public func isExecutionFrontier(atLeastAsAdvancedAs earlier: Self) -> Bool {
    if let previous = earlier.acknowledgedSegmentCount {
      guard let acknowledgedSegmentCount, acknowledgedSegmentCount >= previous else { return false }
    }
    if let previous = earlier.operationSpans {
      guard let operationSpans, operationSpans.starts(with: previous) else { return false }
    }
    if let previous = earlier.wireStrokeMappings {
      guard wireStrokeMappings == previous else { return false }
    }
    guard operationID == earlier.operationID,
      planRevisionID == earlier.planRevisionID,
      plannedStrokeCount == earlier.plannedStrokeCount,
      plannedSegmentCount == earlier.plannedSegmentCount,
      commandedStrokeCount >= earlier.commandedStrokeCount,
      controllerCompletedStrokeCount >= earlier.controllerCompletedStrokeCount,
      submittedSegmentCount >= earlier.submittedSegmentCount,
      controllerCompletedSegmentCount >= earlier.controllerCompletedSegmentCount,
      completedStrokeIDs.starts(with: earlier.completedStrokeIDs),
      completedCheckpointIDs.starts(with: earlier.completedCheckpointIDs)
    else { return false }
    if commandedStrokeCount == earlier.commandedStrokeCount,
      controllerCompletedStrokeCount == earlier.controllerCompletedStrokeCount,
      submittedSegmentCount == earlier.submittedSegmentCount,
      controllerCompletedSegmentCount == earlier.controllerCompletedSegmentCount,
      completedStrokeIDs.count == earlier.completedStrokeIDs.count,
      let active = earlier.activeStrokeID {
      // Starting the next stroke publishes its identity before submitting a
      // segment. At unchanged frontiers, the preceding nil marker is older.
      guard activeStrokeID == active else { return false }
      if let segment = earlier.activeSegmentIndex {
        guard let activeSegmentIndex, activeSegmentIndex >= segment else { return false }
      }
    }
    return true
  }
}

public enum DrawingPlanRefusal: Codable, Hashable, Sendable {
  case notConnected
  case operationInFlight
  case machinePositionUnavailable
  case initialPenRaise(PenRefusal)
  case travel(MotionRefusal)
  case penLower(PenRefusal)
  /// No representable XY displacement exists for this entire logical stroke.
  /// Preflight refuses before any plan travel or Pen actuation.
  case unrepresentableStroke(StrokeID)
  case invalidWireGeometry(StrokeID)
  case motionPolicyContextChanged
  case deviceConfigurationChanged
}

public enum DrawingPlanAmbiguity: Codable, Hashable, Sendable {
  case travel(MotionAmbiguity)
  case travelSettledOutsidePlannedPoint(
    expected: Point2<MachineSpace>,
    actual: MachinePosition
  )
  case pen(command: PenCommand, reason: MotionAmbiguity)
  case stroke(MotionAmbiguity)
}

public enum DrawingPlanPossibleInk: Codable, Hashable, Sendable {
  case strokeRefused(DrawingStrokeRefusal)
  case penRaiseRefused(PenRefusal)
  case controllerCompletedOutsidePlannedPoint(
    expected: Point2<MachineSpace>,
    actual: MachinePosition
  )
}

/// Controller completion is deliberately distinct from visual ink
/// verification. No terminal case authorizes redraw or model promotion.
public enum DrawingPlanOutcome: Codable, Hashable, Sendable {
  case completed(
    progress: DrawingPlanProgressSnapshot,
    finalPosition: MachinePosition
  )
  case refused(
    progress: DrawingPlanProgressSnapshot,
    reason: DrawingPlanRefusal
  )
  case cancelled(
    progress: DrawingPlanProgressSnapshot,
    intent: JogCancelIntent,
    jogCancelOutcome: JogCancelOutcome,
    finalPosition: MachinePosition?,
    penRaiseOutcome: PenOutcome?
  )
  case ambiguous(
    progress: DrawingPlanProgressSnapshot,
    reason: DrawingPlanAmbiguity
  )
  case possibleInk(
    progress: DrawingPlanProgressSnapshot,
    reason: DrawingPlanPossibleInk,
    penRaiseOutcome: PenOutcome?
  )

  public var progress: DrawingPlanProgressSnapshot {
    switch self {
    case .completed(let progress, _), .refused(let progress, _),
      .ambiguous(let progress, _), .possibleInk(let progress, _, _),
      .cancelled(let progress, _, _, _, _):
      progress
    }
  }
}

/// Explicit operator authorization for machine-affecting commands in the
/// current controller session. It is cleared by disconnects and controller
/// faults; it is never inferred from a successful probe.
public enum MotionGuardState: String, Codable, Hashable, Sendable {
  case inactive
  case active
}

/// Admission failures for the operator's explicit GRBL/grblHAL `$X` request.
/// Alarm clearing is never inferred from Connect and never authorizes motion.
public enum ControllerAlarmClearRefusal: Codable, Hashable, Sendable {
  case noSerialDeviceSelected
  case noCurrentAlarmEvidence
  case currentLimitStateUnknown(String)
  case axisLimitAsserted(String)
  case controllerNoLongerAlarmed(ControllerState)
  case operationInFlight
  case stickyAmbiguity(MotionAmbiguity)
}

/// Transport uncertainty for a non-motion alarm-clear command. This remains
/// separate from `MotionAmbiguity`: `$X` may change the controller lock state,
/// but AdaptivePlotter did not command carriage or pen movement.
public enum ControllerAlarmClearUncertainty: Codable, Hashable, Sendable {
  case partialWrite(written: Int, total: Int)
  case writeTimedOut(written: Int, total: Int)
  case writeCancelled(written: Int, total: Int)
  case acknowledgementTimedOut
  case disconnected
  case malformedReply(String)
  case transport(String)
}

public enum ControllerAlarmClearOutcome: Codable, Hashable, Sendable {
  case refused(ControllerAlarmClearRefusal)
  /// `$X` received `ok`. A fresh passive probe is still required before the
  /// controller session can be responsive or any motion can be authorized.
  case acknowledged
  case controllerRejected(String)
  case unconfirmed(ControllerAlarmClearUncertainty)
}

/// Current operator-facing admission state for the explicit alarm unlock.
/// `armed` is sampled controller evidence, not a claim that the machine is
/// homed, positioned, or safe to move.
public enum ControllerAlarmClearReadiness: Codable, Hashable, Sendable {
  case unavailable
  case limitStateUnknown
  case blockedByAxisLimit(String)
  case armed
}

public struct ControllerAlarmClearRecord: Codable, Hashable, Sendable {
  public let link: MachineLinkDescriptor
  public let outcome: ControllerAlarmClearOutcome
  public let timestamp: RuntimeTimestamp

  public init(
    link: MachineLinkDescriptor,
    outcome: ControllerAlarmClearOutcome,
    timestamp: RuntimeTimestamp
  ) {
    self.link = link
    self.outcome = outcome
    self.timestamp = timestamp
  }
}

extension ControllerAlarmClearRefusal {
  public var actionableDescription: String {
    switch self {
    case .noSerialDeviceSelected:
      return "Select one serial controller before clearing an alarm."
    case .noCurrentAlarmEvidence:
      return "Clear Alarm is available only after the current selected controller reports an alarm."
    case .currentLimitStateUnknown(let detail):
      return
        "Alarm unlock is not armed because the current axis-limit input state is unknown (\(detail)). Reconnect and probe again."
    case .axisLimitAsserted(let pins):
      return
        "Alarm unlock is blocked while a physical axis-limit input is asserted (Pn:\(pins)). Release the switch, then Connect again to resample it."
    case .controllerNoLongerAlarmed(let state):
      return
        "Alarm unlock was not sent because the fresh controller state is \(state.rawValue), not Alarm. Connect again to establish the complete current state."
    case .operationInFlight:
      return "Wait for the current controller operation before clearing an alarm."
    case .stickyAmbiguity(let ambiguity):
      return
        "Alarm clearing is unavailable after ambiguous physical motion: \(ambiguity.actionableDescription)"
    }
  }
}

extension ControllerAlarmClearUncertainty {
  public var actionableDescription: String {
    switch self {
    case .partialWrite(let written, let total):
      return
        "Only \(written) of \(total) alarm-clear bytes were written; the controller lock state is unconfirmed."
    case .writeTimedOut(let written, let total):
      return
        "The alarm-clear write timed out after \(written) of \(total) bytes; the controller lock state is unconfirmed."
    case .writeCancelled(let written, let total):
      return
        "The alarm-clear write was cancelled after \(written) of \(total) bytes; the controller lock state is unconfirmed."
    case .acknowledgementTimedOut:
      return
        "No bounded acknowledgement followed the alarm-clear request; the controller lock state is unconfirmed."
    case .disconnected:
      return
        "The controller disconnected during alarm clearing; reconnect and inspect it before continuing."
    case .malformedReply(let detail):
      return
        "The alarm-clear reply was not trustworthy (\(detail)); reconnect and inspect the controller."
    case .transport(let detail):
      return "Alarm-clear transport failed (\(detail)); the controller lock state is unconfirmed."
    }
  }
}

extension ControllerAlarmClearOutcome {
  public var actionableDescription: String {
    switch self {
    case .refused(let refusal):
      return refusal.actionableDescription
    case .acknowledged:
      return
        "Alarm unlock was acknowledged; a fresh passive probe must establish the current controller state."
    case .controllerRejected(let detail):
      return
        "The controller rejected Clear Alarm (\(detail)); inspect the reported alarm and physical machine."
    case .unconfirmed(let uncertainty):
      return uncertainty.actionableDescription
    }
  }
}

public struct MachinePosition: Codable, Hashable, Sendable {
  public let point: Point2<MachineSpace>

  public init(point: Point2<MachineSpace>) {
    self.point = point
  }

  public init(x: Double, y: Double) throws {
    point = try Point2(x: x, y: y)
  }
}

public enum PenState: String, Codable, Hashable, Sendable {
  case unknown
  case up
  case down
}

/// The only pen actions that the native runtime can put on the controller wire.
/// This is intentionally not a raw G-code escape hatch.
public enum PenCommand: String, Codable, Hashable, Sendable {
  case raise
  case lower

  public var commandedState: PenState {
    switch self {
    case .raise: .up
    case .lower: .down
    }
  }
}

/// Current-run pen actuation settings. The static value is only the initial
/// seed; every physical request carries the session's current values.
public struct PenActuationProfile: Codable, Hashable, Sendable {
  public static let initialDefaults = PenActuationProfile(
    raisedSpindleValue: 40,
    loweredSpindleValue: 760,
    settleSeconds: 0.3
  )

  public let raisedSpindleValue: Int
  public let loweredSpindleValue: Int
  public let settleSeconds: Double

  public init(
    raisedSpindleValue: Int,
    loweredSpindleValue: Int,
    settleSeconds: Double
  ) {
    precondition((0...1000).contains(raisedSpindleValue))
    precondition((0...1000).contains(loweredSpindleValue))
    precondition(settleSeconds.isFinite && settleSeconds >= 0)
    self.raisedSpindleValue = raisedSpindleValue
    self.loweredSpindleValue = loweredSpindleValue
    self.settleSeconds = settleSeconds
  }

  public func replacingValue(for command: PenCommand, with value: Int) -> Self {
    switch command {
    case .raise:
      Self(
        raisedSpindleValue: value,
        loweredSpindleValue: loweredSpindleValue,
        settleSeconds: settleSeconds
      )
    case .lower:
      Self(
        raisedSpindleValue: raisedSpindleValue,
        loweredSpindleValue: value,
        settleSeconds: settleSeconds
      )
    }
  }

  public func value(for command: PenCommand) -> Int {
    command == .raise ? raisedSpindleValue : loweredSpindleValue
  }

  public var revision: String {
    let settle = String(
      format: "%.3f",
      locale: Locale(identifier: "en_US_POSIX"),
      settleSeconds
    )
    return "m3-up-\(raisedSpindleValue)-down-\(loweredSpindleValue)-settle-\(settle)-v2"
  }

  public func actuationBytes(for command: PenCommand) -> Data {
    let value = command == .raise ? raisedSpindleValue : loweredSpindleValue
    return Data("M3 S\(value)\n".utf8)
  }

  public var settleBytes: Data {
    let seconds = String(
      format: "%.1f",
      locale: Locale(identifier: "en_US_POSIX"),
      settleSeconds
    )
    return Data("G4 P\(seconds)\n".utf8)
  }
}

/// The settled controller pose did not authorize planned ink at the wire geometry.
public enum DrawingPositionRefusal: Codable, Hashable, Sendable {
  case outsideArrivalTolerance(expected: MachinePosition, reported: MachinePosition)
  case outsideDrawableRegion(reported: MachinePosition)
  case outsideAcceptedMovementBounds(reported: MachinePosition)

  var actionableDescription: String {
    switch self {
    case .outsideArrivalTolerance:
      return "The settled controller position differs from the requested drawing pose."
    case .outsideDrawableRegion:
      return "The drawing would cross the drawable boundary from the settled controller position."
    case .outsideAcceptedMovementBounds:
      return "The planned move would leave the accepted movement bounds from the settled controller position."
    }
  }
}

public enum PenRefusal: Codable, Hashable, Sendable {
  case noSerialDeviceSelected
  case notConnected
  case motionGuardInactive
  case controllerStateUnknown
  case controllerNotIdle(ControllerState)
  case controllerAlarm(String)
  case relevantLimitAsserted(String)
  case machinePositionUnknown
  case operationInFlight
  case stickyAmbiguity(MotionAmbiguity)
  case controllerRejected(String)
  case freshStatusUnavailable(String)
  case drawingPosition(DrawingPositionRefusal)
  case drawingDeviceConfigurationChanged
}

/// `commandedAndSettled` is controller evidence only: both the actuation and
/// fixed dwell were acknowledged. It is not camera evidence of the physical pen.
public enum PenOutcome: Codable, Hashable, Sendable {
  case refused(PenRefusal)
  case commandedAndSettled(command: PenCommand, commandedState: PenState)
  case ambiguous(MotionAmbiguity)
}

extension PenRefusal {
  public var actionableDescription: String {
    switch self {
    case .noSerialDeviceSelected:
      return "Select one serial controller before actuating the pen."
    case .notConnected:
      return "Connect and run the passive controller probe before actuating the pen."
    case .motionGuardInactive:
      return "Enable Motion before actuating the pen."
    case .controllerStateUnknown:
      return "Query the controller until its current state is known."
    case .controllerNotIdle(let state):
      return "Wait for controller Idle; current state is \(state.rawValue)."
    case .controllerAlarm(let detail):
      return "Controller alarm: \(detail). Clear it physically, then reconnect and probe."
    case .relevantLimitAsserted(let pins):
      return "A motion limit is asserted (Pn:\(pins)); inspect the machine before lowering the pen."
    case .machinePositionUnknown:
      return "Probe the controller until a valid MPos is available before lowering the pen."
    case .operationInFlight:
      return "Wait for the current controller operation to finish."
    case .stickyAmbiguity(let ambiguity):
      return
        "Pen control is disabled after an ambiguous physical command: \(ambiguity.actionableDescription)"
    case .controllerRejected(let detail):
      return
        "Controller rejected the pen command (\(detail)); inspect the controller state before retrying."
    case .freshStatusUnavailable(let detail):
      return
        "Fresh pre-command controller status was unavailable (\(detail)); reconnect and probe before retrying."
    case .drawingPosition(let refusal):
      return refusal.actionableDescription
    case .drawingDeviceConfigurationChanged:
      return "Review drawing preparation after the controller configuration changes."
    }
  }
}

public enum ControllerState: String, Codable, Hashable, Sendable {
  case idle
  case run
  case hold
  case jog
  case alarm
  case door
  case check
  case home
  case sleep
  case tool
  case unknown

  public init(statusText: String) {
    let base = statusText.split(separator: ":", maxSplits: 1).first?.lowercased() ?? ""
    self = Self(rawValue: base) ?? .unknown
  }

  public var isRecognized: Bool { self != .unknown }
  public var isAlarm: Bool { self == .alarm }
}

public struct ControllerPins: Codable, Hashable, Sendable {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public var xLimitAsserted: Bool { rawValue.uppercased().contains("X") }
  public var yLimitAsserted: Bool { rawValue.uppercased().contains("Y") }
  public var zLimitAsserted: Bool { rawValue.uppercased().contains("Z") }
  public var hasAxisLimitAsserted: Bool {
    xLimitAsserted || yLimitAsserted || zLimitAsserted
  }
  public var hasRelevantLimitAsserted: Bool { xLimitAsserted || yLimitAsserted }
}

public enum MotionRefusal: Codable, Hashable, Sendable {
  case noSerialDeviceSelected
  case notConnected
  case motionGuardInactive
  case controllerStateUnknown
  case controllerNotIdle(ControllerState)
  case controllerAlarm(String)
  case relevantLimitAsserted(String)
  case machinePositionUnknown
  case nonFiniteDelta
  case zeroDelta
  case nonPositiveFeed(Double)
  case feedExceedsMaximum(requested: Double, maximum: Double)
  case penNotUp(PenState)
  case outsideAcceptedMovementBounds(reported: MachinePosition)
  case drawingTravelArrivalChanged
  case drawingDeviceConfigurationChanged
  case operationInFlight
  case stickyAmbiguity(MotionAmbiguity)
  case controllerRejected(String)
  case freshStatusUnavailable(String)
}

public enum MotionGuardActivationOutcome: Codable, Hashable, Sendable {
  case activated
  case refused(MotionRefusal)
}

public enum MotionAmbiguity: Codable, Hashable, Sendable {
  case partialWrite(bytesWritten: Int, totalBytes: Int)
  case writeTimedOut(bytesWritten: Int, totalBytes: Int)
  case writeCancelled(bytesWritten: Int, totalBytes: Int)
  case acceptanceTimedOut
  case completionTimedOut(deadlineNanoseconds: UInt64)
  case disconnected
  case malformedReply(String)
  case controllerAlarm(String)
  case controllerHold
  case unexpectedControllerState(ControllerState)
  case settleCommandRejected(String)
  case transport(String)
}

public enum MotionOutcome: Codable, Hashable, Sendable {
  case refused(MotionRefusal)
  case acceptedThenCompleted(finalPosition: MachinePosition)
  /// The controller accepted the `$J` request, then a closed GRBL realtime
  /// jog-cancel byte was transmitted and Idle was observed at this position.
  /// The requested destination must not be inferred from this outcome.
  case cancelled(finalPosition: MachinePosition)
  case ambiguous(MotionAmbiguity)
}

/// Pre-write reasons a closed drawing stroke can be refused. This is distinct
/// from `MotionRefusal` so the Pen Down requirement cannot weaken or be confused
/// with ordinary Pen Up carriage travel.
public enum DrawingStrokeRefusal: Codable, Hashable, Sendable {
  case noSerialDeviceSelected
  case notConnected
  case motionGuardInactive
  case controllerStateUnknown
  case controllerNotIdle(ControllerState)
  case controllerAlarm(String)
  case relevantLimitAsserted(String)
  case machinePositionUnknown
  case nonFiniteDelta
  case zeroDelta
  case nonPositiveFeed(Double)
  case controllerFeedCapabilityUnknown
  case feedExceedsMaximum(requested: Double, maximum: Double)
  case penNotDown(PenState)
  case operationInFlight
  case stickyAmbiguity(MotionAmbiguity)
  case controllerRejected(String)
  case freshStatusUnavailable(String)
  case drawingPosition(DrawingPositionRefusal)
  case drawingDeviceConfigurationChanged
}

/// Exact controller-owned position samples for one accepted drawing stroke.
/// The evidence makes no claim about visible ink or physical pen contact.
public struct DrawingStrokeEvidence: Codable, Hashable, Sendable {
  public let request: DrawingStrokeRequest
  public let startPosition: MachinePosition
  public let startSampleNanoseconds: UInt64
  public let finalPosition: MachinePosition
  public let finalSampleNanoseconds: UInt64

  init(
    request: DrawingStrokeRequest,
    startPosition: MachinePosition,
    startSampleNanoseconds: UInt64,
    finalPosition: MachinePosition,
    finalSampleNanoseconds: UInt64
  ) {
    self.request = request
    self.startPosition = startPosition
    self.startSampleNanoseconds = startSampleNanoseconds
    self.finalPosition = finalPosition
    self.finalSampleNanoseconds = finalSampleNanoseconds
  }
}

/// A completed stroke remains Pen Down so its caller can perform the explicit
/// raise that belongs to the drawing episode. A clean cancellation performs one
/// fixed typed Pen Up attempt while retaining the stroke owner, and reports that
/// exact result. Any uncertain post-write result is top-level `ambiguous`.
public enum DrawingStrokeOutcome: Codable, Hashable, Sendable {
  case refused(DrawingStrokeRefusal)
  case completed(evidence: DrawingStrokeEvidence)
  case cancelled(evidence: DrawingStrokeEvidence, penRaiseOutcome: PenOutcome)
  case ambiguous(MotionAmbiguity)
}

/// Reasons the closed GRBL realtime jog-cancel surface can refuse without
/// putting bytes on the wire.
public enum JogCancelRefusal: Codable, Hashable, Sendable {
  case noSerialDeviceSelected
  case notConnected
  case noActiveJog
  case alreadyRequested
  case stickyAmbiguity(MotionAmbiguity)
}

/// A GRBL realtime jog-cancel byte has no ordinary `ok` acknowledgement.
/// `transmitted` therefore means exactly one `0x85` byte was written; only a
/// later typed Idle status promotes it to `completed`.
public enum JogCancelOutcome: Codable, Hashable, Sendable {
  /// Cancellation and segment completion can carry separate controller samples.
  /// Compare their physical poses through the shared settlement policy.
  func isSettled(at position: MachinePosition) -> Bool {
    switch self {
    case .completed(let actual): MachinePositionAcceptancePolicy.accepts(actual, target: position)
    case .refused(.noActiveJog): true
    default: false
    }
  }

  case refused(JogCancelRefusal)
  case transmitted
  case completed(finalPosition: MachinePosition)
  case ambiguous(MotionAmbiguity)
}

extension JogCancelRefusal {
  public var actionableDescription: String {
    switch self {
    case .noSerialDeviceSelected:
      return "Select one serial controller before requesting Jog Cancel."
    case .notConnected:
      return "Connect to the selected controller before requesting Jog Cancel."
    case .noActiveJog:
      return "Jog Cancel is available only while a transmitted $J jog is active."
    case .alreadyRequested:
      return "A Jog Cancel byte has already been requested for the current jog."
    case .stickyAmbiguity(let ambiguity):
      return
        "Jog Cancel is unavailable after an ambiguous physical command: \(ambiguity.actionableDescription)"
    }
  }
}

extension MotionRefusal {
  public var actionableDescription: String {
    switch self {
    case .noSerialDeviceSelected:
      return "Select one serial controller before moving."
    case .notConnected:
      return "Connect and run the passive controller probe before moving."
    case .motionGuardInactive:
      return "Enable Motion before moving."
    case .controllerStateUnknown:
      return "Query the controller until its current state is known."
    case .controllerNotIdle(let state):
      return "Wait for controller Idle; current state is \(state.rawValue)."
    case .controllerAlarm(let detail):
      return "Controller alarm: \(detail). Clear it physically, then reconnect and probe."
    case .relevantLimitAsserted(let pins):
      return "A motion limit is asserted (Pn:\(pins)); inspect the machine before retrying."
    case .machinePositionUnknown:
      return "Probe the controller until a valid MPos is available."
    case .nonFiniteDelta:
      return "Enter finite X and Y move values."
    case .zeroDelta:
      return "Enter a nonzero X or Y move."
    case .nonPositiveFeed(let feed):
      return "Feed must be positive and finite; received \(feed)."
    case .feedExceedsMaximum(let requested, let maximum):
      return "Feed \(requested) mm/min exceeds the controller-reported axis limit \(maximum)."
    case .penNotUp:
      return "Issue a successful Pen Up command before moving."
    case .outsideAcceptedMovementBounds:
      return "The rounded travel move would leave the accepted movement bounds."
    case .drawingTravelArrivalChanged:
      return "The rounded travel would miss the expected arrival from the current controller position."
    case .drawingDeviceConfigurationChanged:
      return "Review drawing preparation after the controller configuration changes."
    case .operationInFlight:
      return "Wait for the current controller operation to finish."
    case .stickyAmbiguity(let ambiguity):
      return "Motion is disabled after an ambiguous command: \(ambiguity.actionableDescription)"
    case .controllerRejected(let detail):
      return "Controller rejected the jog (\(detail)); correct the request and retry."
    case .freshStatusUnavailable(let detail):
      return
        "Fresh pre-move controller status was unavailable (\(detail)); reconnect and probe before retrying."
    }
  }
}

extension DrawingStrokeRefusal {
  public var actionableDescription: String {
    switch self {
    case .noSerialDeviceSelected:
      return "Select one serial controller before drawing."
    case .notConnected:
      return "Connect and run the passive controller probe before drawing."
    case .motionGuardInactive:
      return "Enable Motion before drawing."
    case .controllerStateUnknown:
      return "Query the controller until its current state is known."
    case .controllerNotIdle(let state):
      return "Wait for controller Idle; current state is \(state.rawValue)."
    case .controllerAlarm(let detail):
      return "Controller alarm: \(detail). Clear it physically, then reconnect and probe."
    case .relevantLimitAsserted(let pins):
      return "A motion limit is asserted (Pn:\(pins)); inspect the machine before drawing."
    case .machinePositionUnknown:
      return "Probe the controller until a valid MPos is available before drawing."
    case .nonFiniteDelta:
      return "The drawing stroke requires finite X and Y deltas."
    case .zeroDelta:
      return "The drawing stroke requires one nonzero machine delta."
    case .nonPositiveFeed(let feed):
      return "Drawing feed must be positive and finite; received \(feed)."
    case .controllerFeedCapabilityUnknown:
      return "Probe the controller until its X/Y feed capabilities are known before drawing."
    case .feedExceedsMaximum(let requested, let maximum):
      return
        "Drawing feed \(requested) mm/min exceeds the controller-reported axis limit \(maximum)."
    case .penNotDown:
      return "Issue a successful Pen Down command before drawing."
    case .operationInFlight:
      return "Wait for the current controller operation to finish."
    case .stickyAmbiguity(let ambiguity):
      return "Drawing is disabled after an ambiguous command: \(ambiguity.actionableDescription)"
    case .controllerRejected(let detail):
      return
        "Controller rejected the drawing stroke (\(detail)); inspect the controller state before retrying."
    case .freshStatusUnavailable(let detail):
      return
        "Fresh pre-stroke controller status was unavailable (\(detail)); reconnect and probe before retrying."
    case .drawingPosition(let refusal):
      return refusal.actionableDescription
    case .drawingDeviceConfigurationChanged:
      return "Review drawing preparation after the controller configuration changes."
    }
  }
}

extension MotionAmbiguity {
  public var actionableDescription: String {
    switch self {
    case .partialWrite(let written, let total):
      return "Only \(written) of \(total) command bytes were written; inspect and reconnect."
    case .writeTimedOut(let written, let total):
      return "The write timed out after \(written) of \(total) bytes; inspect and reconnect."
    case .writeCancelled(let written, let total):
      return "The write was cancelled after \(written) of \(total) bytes; inspect and reconnect."
    case .acceptanceTimedOut:
      return "No bounded controller acknowledgement arrived; inspect and reconnect."
    case .completionTimedOut:
      return
        "The accepted jog did not reach a known Idle state before its deadline; inspect and reconnect."
    case .disconnected:
      return "The controller disconnected during a physical command; inspect and reconnect."
    case .malformedReply(let detail):
      return "The controller reply was not trustworthy (\(detail)); inspect and reconnect."
    case .controllerAlarm(let detail):
      return "The controller alarmed after transmission (\(detail)); inspect and reconnect."
    case .controllerHold:
      return "The controller entered Hold after accepting the jog; inspect before reconnecting."
    case .unexpectedControllerState(let state):
      return "The controller entered unexpected state \(state.rawValue); inspect and reconnect."
    case .settleCommandRejected(let detail):
      return
        "The pen actuation was accepted but its settle command was rejected (\(detail)); inspect and reconnect."
    case .transport(let detail):
      return
        "The transport failed after a physical command may have started (\(detail)); inspect and reconnect."
    }
  }
}

public struct MotionDiagnosticRecord: Codable, Hashable, Sendable {
  public let request: RelativeJogRequest
  public let outcome: MotionOutcome
  public let timestamp: RuntimeTimestamp

  public init(
    request: RelativeJogRequest,
    outcome: MotionOutcome,
    timestamp: RuntimeTimestamp
  ) {
    self.request = request
    self.outcome = outcome
    self.timestamp = timestamp
  }
}

public struct DrawingStrokeDiagnosticRecord: Codable, Hashable, Sendable {
  public let request: DrawingStrokeRequest
  public let outcome: DrawingStrokeOutcome
  public let timestamp: RuntimeTimestamp

  public init(
    request: DrawingStrokeRequest,
    outcome: DrawingStrokeOutcome,
    timestamp: RuntimeTimestamp
  ) {
    self.request = request
    self.outcome = outcome
    self.timestamp = timestamp
  }
}

public struct PenDiagnosticRecord: Codable, Hashable, Sendable {
  public let command: PenCommand
  public let profile: PenActuationProfile
  public let outcome: PenOutcome
  public let timestamp: RuntimeTimestamp

  public init(
    command: PenCommand,
    profile: PenActuationProfile,
    outcome: PenOutcome,
    timestamp: RuntimeTimestamp
  ) {
    self.command = command
    self.profile = profile
    self.outcome = outcome
    self.timestamp = timestamp
  }
}

public enum PassiveQuery: String, Codable, CaseIterable, Hashable, Sendable {
  case buildInfo
  case parserState
  case status
  case configuration
  case coordinateOffsets

  public var wireBytes: Data {
    switch self {
    case .buildInfo: Data("$I\n".utf8)
    case .parserState: Data("$G\n".utf8)
    case .status: Data("?".utf8)
    case .configuration: Data("$$\n".utf8)
    case .coordinateOffsets: Data("$#\n".utf8)
    }
  }

  var terminatesOnStatus: Bool { self == .status }
}

public enum MachineIODirection: String, Codable, Hashable, Sendable {
  case transmit
  case receive
}

public struct RawMachineIO: Codable, Hashable, Sendable {
  public let direction: MachineIODirection
  public let bytes: Data
  public let timestamp: RuntimeTimestamp

  public init(direction: MachineIODirection, bytes: Data, timestamp: RuntimeTimestamp) {
    self.direction = direction
    self.bytes = bytes
    self.timestamp = timestamp
  }
}

public struct PassiveProbeExchange: Codable, Hashable, Sendable {
  public let query: PassiveQuery
  public let commandID: UUID
  public let rawIO: [RawMachineIO]
  public let lines: [ParsedControllerLine]
  public let completed: Bool
  public let blocker: MachineBlocker?

  public init(
    query: PassiveQuery,
    commandID: UUID,
    rawIO: [RawMachineIO],
    lines: [ParsedControllerLine],
    completed: Bool,
    blocker: MachineBlocker?
  ) {
    self.query = query
    self.commandID = commandID
    self.rawIO = rawIO
    self.lines = lines
    self.completed = completed
    self.blocker = blocker
  }

  public var latestStatusReport: ControllerStatusReport? {
    lines.reversed().compactMap { line in
      if case .status(let report) = line.kind { return report }
      return nil
    }.first
  }
}

public enum MachineBlocker: Codable, Hashable, Sendable {
  case noSerialDevice
  case multipleSerialDevices([MachineLinkDescriptor])
  case transport(String)
  case timeout(PassiveQuery)
  case invalidReply(PassiveQuery, reason: String)
  case responseLimitExceeded(PassiveQuery, maximumBytes: Int, maximumChunks: Int)
  case controllerAlarm(String)
  case controllerError(String)
}

public struct ParsedControllerRecord: Codable, Hashable, Sendable {
  public let text: String
  public let kind: ControllerLineKind

  public init(text: String, kind: ControllerLineKind) {
    self.text = text
    self.kind = kind
  }
}

public struct PassiveProbeExchangeRecord: Codable, Hashable, Sendable {
  public let query: PassiveQuery
  public let commandID: UUID
  public let parsedLines: [ParsedControllerRecord]
  public let completed: Bool
  public let blocker: MachineBlocker?

  public init(exchange: PassiveProbeExchange) {
    query = exchange.query
    commandID = exchange.commandID
    parsedLines = exchange.lines.map { ParsedControllerRecord(text: $0.text, kind: $0.kind) }
    completed = exchange.completed
    blocker = exchange.blocker
  }
}

public struct PassiveProbeStartedRecord: Codable, Hashable, Sendable {
  public let probeID: UUID
  public let link: MachineLinkDescriptor
  public let startedAt: RuntimeTimestamp
  public let queries: [PassiveQuery]

  public init(
    probeID: UUID,
    link: MachineLinkDescriptor,
    startedAt: RuntimeTimestamp,
    queries: [PassiveQuery]
  ) {
    self.probeID = probeID
    self.link = link
    self.startedAt = startedAt
    self.queries = queries
  }
}

public struct PassiveProbeFinishedRecord: Codable, Hashable, Sendable {
  public let probeID: UUID
  public let link: MachineLinkDescriptor
  public let startedAt: RuntimeTimestamp
  public let completedAt: RuntimeTimestamp
  public let exchanges: [PassiveProbeExchangeRecord]
  public let blockers: [MachineBlocker]

  public init(result: PassiveProbeResult) {
    probeID = result.probeID
    link = result.link
    startedAt = result.startedAt
    completedAt = result.completedAt
    exchanges = result.exchanges.map(PassiveProbeExchangeRecord.init)
    blockers = result.blockers
  }
}

public struct PassiveProbeResult: Codable, Hashable, Sendable {
  public let probeID: UUID
  public let link: MachineLinkDescriptor
  public let startedAt: RuntimeTimestamp
  public let completedAt: RuntimeTimestamp
  public let exchanges: [PassiveProbeExchange]
  public let blockers: [MachineBlocker]

  public init(
    probeID: UUID = UUID(),
    link: MachineLinkDescriptor,
    startedAt: RuntimeTimestamp,
    completedAt: RuntimeTimestamp,
    exchanges: [PassiveProbeExchange],
    blockers: [MachineBlocker]
  ) {
    self.probeID = probeID
    self.link = link
    self.startedAt = startedAt
    self.completedAt = completedAt
    self.exchanges = exchanges
    self.blockers = blockers
  }

  public var latestStatusReport: ControllerStatusReport? {
    exchanges.reversed().compactMap(\.latestStatusReport).first
  }
}
