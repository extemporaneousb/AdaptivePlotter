import Foundation
import PlotterModel

public struct InterpreterTransitionToken: Codable, Hashable, Sendable {
  public let id: UUID
  public let generation: UInt64

  public init(id: UUID = UUID(), generation: UInt64) {
    self.id = id
    self.generation = generation
  }
}
public enum RunInterpreterError: Error, Equatable, Sendable {
  case transitionAlreadyInFlight
  case staleTransition
}

/// A boundary operation whose logical owner is already registered with the
/// interpreter. Publishing this handle is the admission acknowledgement; a
/// caller may expose Stop only after it receives the handle.
public struct BoundaryMotionOperation: Sendable {
  public let ownerID: BoundaryMotionOwnerID
  private let task: Task<BoundaryMotionOutcome, Never>

  public init(
    ownerID: BoundaryMotionOwnerID,
    task: Task<BoundaryMotionOutcome, Never>
  ) {
    self.ownerID = ownerID
    self.task = task
  }

  public func outcome() async -> BoundaryMotionOutcome {
    await task.value
  }
}

public enum BoundaryMotionAdmission: Sendable {
  case admitted(BoundaryMotionOperation)
  case rejected(BoundaryMotionOutcome)
}

public struct RelativeJogOperation: Sendable {
  public let id: UUID
  private let task: Task<MotionOutcome, Never>

  public init(id: UUID, task: Task<MotionOutcome, Never>) {
    self.id = id
    self.task = task
  }

  public func outcome() async -> MotionOutcome {
    await task.value
  }
}

public enum RelativeJogAdmission: Sendable {
  case admitted(RelativeJogOperation)
  case rejected(MotionOutcome)
}

public struct DrawingStrokeOperation: Sendable {
  public let id: UUID
  private let task: Task<DrawingStrokeOutcome, Never>

  public init(id: UUID, task: Task<DrawingStrokeOutcome, Never>) {
    self.id = id
    self.task = task
  }

  public func outcome() async -> DrawingStrokeOutcome {
    await task.value
  }
}

public enum DrawingStrokeAdmission: Sendable {
  case admitted(DrawingStrokeOperation)
  case rejected(DrawingStrokeOutcome)
}

/// The exact interpreter-owned direct Pen operation. Publication of this handle
/// acknowledges admission without waiting for controller settlement.
public struct PenActuationOperation: Sendable {
  public let id: UUID
  private let task: Task<PenOutcome, Never>

  public init(id: UUID, task: Task<PenOutcome, Never>) {
    self.id = id
    self.task = task
  }

  public func outcome() async -> PenOutcome {
    await task.value
  }
}

public enum PenActuationAdmission: Sendable {
  case admitted(PenActuationOperation)
  case rejected(PenOutcome)
}

/// The handle is published only after the entire plan has one registered
/// interpreter owner. Awaiting it never transfers operation ownership to the
/// caller.
public struct DrawingPlanOperation: Sendable {
  public let id: DrawingPlanOperationID
  public let planRevisionID: ExecutionPlanRevisionID
  private let task: Task<DrawingPlanOutcome, Never>

  public init(
    id: DrawingPlanOperationID,
    planRevisionID: ExecutionPlanRevisionID,
    task: Task<DrawingPlanOutcome, Never>
  ) {
    self.id = id
    self.planRevisionID = planRevisionID
    self.task = task
  }

  public func outcome() async -> DrawingPlanOutcome {
    await task.value
  }
}

public enum DrawingPlanAdmission: Sendable {
  case admitted(DrawingPlanOperation)
  case rejected(DrawingPlanOutcome)
}

public enum RunOperation: Hashable, Sendable {
  case idle
  case passiveProbe
  case alarmClear
  case axisCalibration(UUID)
  case relativeJog(RelativeJogRequest)
  case boundaryMotion(BoundaryMotionRequest)
  case drawingStroke(DrawingStrokeRequest)
  case drawingPlan(DrawingPlanOperationID)
  case penActuation(PenCommand)
}

public struct RunInterpreterSnapshot: Hashable, Sendable {
  public let currentOperation: RunOperation
  public let machine: MachineSnapshot
  public let lastMotionOutcome: MotionOutcome?
  public let lastBoundaryMotionOutcome: BoundaryMotionOutcome?
  public let lastDrawingStrokeOutcome: DrawingStrokeOutcome?
  public let lastDrawingPlanOutcome: DrawingPlanOutcome?
  public let drawingPlanProgress: DrawingPlanProgressSnapshot?
  public let lastPenOutcome: PenOutcome?
  public let lastProbe: PassiveProbeResult?
  public let jogCancellationInFlight: Bool
  public let lastJogCancelOutcome: JogCancelOutcome?

  public init(
    currentOperation: RunOperation,
    machine: MachineSnapshot,
    lastMotionOutcome: MotionOutcome?,
    lastBoundaryMotionOutcome: BoundaryMotionOutcome? = nil,
    lastDrawingStrokeOutcome: DrawingStrokeOutcome? = nil,
    lastDrawingPlanOutcome: DrawingPlanOutcome? = nil,
    drawingPlanProgress: DrawingPlanProgressSnapshot? = nil,
    lastPenOutcome: PenOutcome? = nil,
    lastProbe: PassiveProbeResult?,
    jogCancellationInFlight: Bool = false,
    lastJogCancelOutcome: JogCancelOutcome? = nil
  ) {
    self.currentOperation = currentOperation
    self.machine = machine
    self.lastMotionOutcome = lastMotionOutcome
    self.lastBoundaryMotionOutcome = lastBoundaryMotionOutcome
    self.lastDrawingStrokeOutcome = lastDrawingStrokeOutcome
    self.lastDrawingPlanOutcome = lastDrawingPlanOutcome
    self.drawingPlanProgress = drawingPlanProgress
    self.lastPenOutcome = lastPenOutcome
    self.lastProbe = lastProbe
    self.jogCancellationInFlight = jogCancellationInFlight
    self.lastJogCancelOutcome = lastJogCancelOutcome
  }
}

/// Serializes the current operator-requested operation. MachineController still
/// owns protocol encoding, safety validation, transport, and physical outcome.
public actor RunInterpreter {
  private struct ActiveBoundaryMotion {
    let request: BoundaryMotionRequest
    var renewalOpen = true
    var cancelIntent: JogCancelIntent?
    var cancelTask: Task<JogCancelOutcome, Never>?
    var cancelOutcome: JogCancelOutcome?
    var completedSegmentCount = 0
    var lastSettledPosition: MachinePosition?
    var completionWaiters: [CheckedContinuation<Void, Never>] = []
  }
  private struct ActiveDrawingPlan {
    let request: DrawingPlanRequest
    let plannedSegmentCount: Int
    let wireSchedule: DrawingWireSchedule?
    let wireScheduleRefusal: DrawingPlanRefusal?
    let wireStrokeMappings: [DrawingWireStrokeMapping]?
    var commandedStrokeCount = 0
    var controllerCompletedStrokeCount = 0
    var submittedSegmentCount = 0
    var acknowledgedSegmentCount = 0
    var operationSpans: [DrawingOperationSpan] = []
    var polylineCancellationTimed = false
    var controllerCompletedSegmentCount = 0
    var completedStrokeIDs: [StrokeID] = []
    var completedCheckpointIDs: [PlanCheckpointID] = []
    var activeStrokeID: StrokeID?
    var activeSegmentIndex: Int?
    var cancelIntent: JogCancelIntent?
    var cancelTask: Task<JogCancelOutcome, Never>?
    var cancelOutcome: JogCancelOutcome?
    var completionWaiters: [CheckedContinuation<Void, Never>] = []

    init(request: DrawingPlanRequest) {
      self.request = request
      do {
        let schedule: DrawingWireSchedule
        if let prepared = request.devicePreparation {
          schedule = prepared.schedule
        } else {
          schedule = try DrawingWireSchedule(plan: request.plan,
            retainIsolatedSuffixes: request.motionRecipe?.policy.continuity != .continuousWithinStroke)
        }
        wireSchedule = schedule
        wireStrokeMappings = schedule.strokes.map { DrawingWireStrokeMapping(strokeID: $0.strokeID,
          sourceSegmentRanges: $0.segments.map(\.sourceSegmentRange)) }
        wireScheduleRefusal = nil
        plannedSegmentCount = schedule.segmentCount
      } catch {
        wireSchedule = nil
        wireStrokeMappings = nil
        wireScheduleRefusal = error.refusal
        // A refused plan has no controller schedule. Preserve its intended
        // segment count in the zero-dispatch refusal snapshot.
        plannedSegmentCount = request.plan.strokes.reduce(0) { count, stroke in
          count + zip(stroke.path.points, stroke.path.points.dropFirst()).filter { $0 != $1 }.count
        }
      }
    }

    var snapshot: DrawingPlanProgressSnapshot {
      DrawingPlanProgressSnapshot(
        operationID: request.operationID,
        planRevisionID: request.plan.revisionID,
        plannedStrokeCount: request.plan.strokes.count,
        plannedSegmentCount: plannedSegmentCount,
        commandedStrokeCount: commandedStrokeCount,
        controllerCompletedStrokeCount: controllerCompletedStrokeCount,
        submittedSegmentCount: submittedSegmentCount,
        controllerCompletedSegmentCount: controllerCompletedSegmentCount,
        completedStrokeIDs: completedStrokeIDs,
        completedCheckpointIDs: completedCheckpointIDs,
        activeStrokeID: activeStrokeID,
        activeSegmentIndex: activeSegmentIndex,
        acknowledgedSegmentCount: request.motionRecipe?.policy.continuity == .continuousWithinStroke
          ? acknowledgedSegmentCount : nil,
        operationSpans: operationSpans,
        wireStrokeMappings: wireStrokeMappings
      )
    }
  }
  private let machineController: MachineController
  private let clock: any RuntimeClock
  private var generation: UInt64 = 0
  private var activeTransition: InterpreterTransitionToken?
  private var activeAxisCalibration: (id: UUID, task: Task<ControllerAxisCalibrationOutcome, Never>)?
  private var axisCalibrationDisconnectInProgress = false
  private var currentOperation: RunOperation = .idle
  private var lastProbe: PassiveProbeResult?
  private var lastMotionOutcome: MotionOutcome?
  private var lastBoundaryMotionOutcome: BoundaryMotionOutcome?
  private var lastDrawingStrokeOutcome: DrawingStrokeOutcome?
  private var lastDrawingPlanOutcome: DrawingPlanOutcome?
  private var drawingPlanProgress: DrawingPlanProgressSnapshot?
  private var lastPenOutcome: PenOutcome?
  private var activeBoundaryMotion: ActiveBoundaryMotion?
  private var activeDrawingPlan: ActiveDrawingPlan?
  private var jogCancelRequestInFlight = false
  private var lastJogCancelOutcome: JogCancelOutcome?

  public init(machineController: MachineController, clock: (any RuntimeClock)? = nil) {
    self.clock = clock ?? machineController.clock
    self.machineController = machineController
  }

  public func snapshot() async -> RunInterpreterSnapshot {
    let machine = await machineController.snapshot()
    return RunInterpreterSnapshot(
      currentOperation: currentOperation,
      machine: machine,
      lastMotionOutcome: lastMotionOutcome,
      lastBoundaryMotionOutcome: lastBoundaryMotionOutcome,
      lastDrawingStrokeOutcome: lastDrawingStrokeOutcome,
      lastDrawingPlanOutcome: lastDrawingPlanOutcome,
      drawingPlanProgress: drawingPlanProgress,
      lastPenOutcome: lastPenOutcome,
      lastProbe: lastProbe,
      jogCancellationInFlight: jogCancelRequestInFlight || machine.jogCancellationInFlight,
      lastJogCancelOutcome: machine.lastJogCancelOutcome ?? lastJogCancelOutcome
    )
  }

  public func requestPassiveProbe() async throws -> PassiveProbeResult {
    let token = try beginPassiveProbe()
    let result = await machineController.runPassiveProbe()
    try completePassiveProbe(token: token, result: result)
    return result
  }

  public func requestControllerAlarmClear() async -> ControllerAlarmClearOutcome {
    guard currentOperation == .idle, activeTransition == nil else {
      return .refused(.operationInFlight)
    }
    generation &+= 1
    currentOperation = .alarmClear
    let outcome = await machineController.requestControllerAlarmClear()
    if currentOperation == .alarmClear { currentOperation = .idle }
    return outcome
  }

  public func applyAxisCalibration(
    _ proposal: ControllerAxisCalibrationProposal,
    beforeSettingsWrite: @escaping @Sendable () async throws -> Void
  ) async -> ControllerAxisCalibrationOutcome {
    guard currentOperation == .idle, activeTransition == nil, !axisCalibrationDisconnectInProgress else {
      return try! ControllerAxisCalibrationOutcome(status: .refused, reason: "Another interpreter operation is in flight.")
    }
    guard !Task.isCancelled else {
      return try! ControllerAxisCalibrationOutcome(status: .cancelled, reason: "Cancelled before calibration admission.")
    }
    generation &+= 1
    currentOperation = .axisCalibration(proposal.proposalID)
    let controller = machineController
    let task = Task {
      await controller.applyAxisCalibration(proposal, beforeSettingsWrite: beforeSettingsWrite)
    }
    activeAxisCalibration = (proposal.proposalID, task)
    let outcome = await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    if activeAxisCalibration?.id == proposal.proposalID {
      activeAxisCalibration = nil
      currentOperation = .idle
      lastProbe = outcome.verificationProbe ?? outcome.baselineProbe
    }
    return outcome
  }

  public func activateMotionGuard() async -> MotionGuardActivationOutcome {
    await machineController.activateMotionGuard()
  }

  public func deactivateMotionGuard() async {
    await machineController.deactivateMotionGuard()
  }

  public func requestRelativeJog(_ request: RelativeJogRequest) async -> MotionOutcome {
    switch beginRelativeJog(request) {
    case .admitted(let operation):
      return await operation.outcome()
    case .rejected(let outcome):
      return outcome
    }
  }

  public func beginRelativeJog(_ request: RelativeJogRequest) -> RelativeJogAdmission {
    guard currentOperation == .idle else {
      let outcome = MotionOutcome.refused(.operationInFlight)
      lastMotionOutcome = outcome
      return .rejected(outcome)
    }
    generation &+= 1
    currentOperation = .relativeJog(request)
    let operationID = UUID()
    let task = Task { await self.runAdmittedRelativeJog(request) }
    return .admitted(RelativeJogOperation(id: operationID, task: task))
  }

  private func runAdmittedRelativeJog(_ request: RelativeJogRequest) async -> MotionOutcome {
    let outcome = await machineController.requestRelativeJog(request)
    lastMotionOutcome = outcome
    if case .relativeJog = currentOperation { currentOperation = .idle }
    return outcome
  }

  /// Registers the logical owner before returning. This closes the UI/runtime
  /// race where Stop could be published while the request task was still
  /// waiting to enter this actor.
  public func beginBoundaryMotion(
    _ request: BoundaryMotionRequest,
    renewalPlanner: BoundaryMotionRenewalPlanner? = nil
  ) async -> BoundaryMotionAdmission {
    guard currentOperation == .idle else {
      let outcome = BoundaryMotionOutcome.needsAttention(
        ownerID: request.ownerID,
        terminal: .refusal(.operationInFlight)
      )
      lastBoundaryMotionOutcome = outcome
      return .rejected(outcome)
    }
    generation &+= 1
    currentOperation = .boundaryMotion(request)
    activeBoundaryMotion = ActiveBoundaryMotion(request: request)
    activeBoundaryMotion?.lastSettledPosition = await machineController.snapshot().position
    let task = Task {
      await self.runAdmittedBoundaryMotion(request, renewalPlanner: renewalPlanner)
    }
    return .admitted(BoundaryMotionOperation(ownerID: request.ownerID, task: task))
  }

  /// Compatibility entry point for non-UI callers. UI composition uses
  /// `beginBoundaryMotion` so it cannot publish Stop before admission.
  public func requestBoundaryMotion(
    _ request: BoundaryMotionRequest
  ) async -> BoundaryMotionOutcome {
    switch await beginBoundaryMotion(request) {
    case .admitted(let operation):
      return await operation.outcome()
    case .rejected(let outcome):
      return outcome
    }
  }

  /// Runs finite GRBL jog segments under one admitted logical Boundary
  /// Discovery owner. Natural segment completion yields and rechecks the Stop
  /// latch before renewal; it is never successful boundary evidence.
  private func runAdmittedBoundaryMotion(
    _ request: BoundaryMotionRequest,
    renewalPlanner: BoundaryMotionRenewalPlanner?
  ) async -> BoundaryMotionOutcome {
    defer {
      if case .boundaryMotion(let current) = currentOperation,
        current.ownerID == request.ownerID
      {
        currentOperation = .idle
      }
      if activeBoundaryMotion?.request.ownerID == request.ownerID {
        let waiters = activeBoundaryMotion?.completionWaiters ?? []
        activeBoundaryMotion = nil
        for waiter in waiters { waiter.resume() }
      }
    }

    var currentSegment = request.segment
    let controllerStartPosition = await machineController.snapshot().position
    guard var segmentStartPosition =
      activeBoundaryMotion?.lastSettledPosition ?? controllerStartPosition
    else {
      return finishBoundaryNeedsAttention(
        request: request,
        terminal: .fault(.transport("boundary motion started without a controller position"))
      )
    }
    while activeBoundaryMotion?.renewalOpen == true {
      if activeBoundaryMotion?.cancelIntent != nil {
        return await finishBoundarySettlement(request: request, segmentOutcome: nil)
      }
      let motionOutcome = await machineController.requestRelativeJog(currentSegment)
      lastMotionOutcome = motionOutcome
      if case .acceptedThenCompleted = motionOutcome {
        activeBoundaryMotion?.completedSegmentCount += 1
      }
      if case .acceptedThenCompleted(let position) = motionOutcome {
        activeBoundaryMotion?.lastSettledPosition = position
      }

      if activeBoundaryMotion?.cancelIntent != nil {
        switch motionOutcome {
        case .acceptedThenCompleted, .cancelled, .refused(.operationInFlight):
          return await finishBoundarySettlement(
            request: request,
            segmentOutcome: motionOutcome
          )
        case .refused(let refusal):
          return finishBoundaryNeedsAttention(
            request: request,
            terminal: Self.boundaryTerminal(for: refusal)
          )
        case .ambiguous(let ambiguity):
          return finishBoundaryNeedsAttention(
            request: request,
            terminal: Self.boundaryTerminal(for: ambiguity)
          )
        }
      }

      switch motionOutcome {
      case .acceptedThenCompleted(let finalPosition):
        let machine = await machineController.snapshot()
        if machine.pins.hasRelevantLimitAsserted {
          return finishBoundaryNeedsAttention(
            request: request,
            terminal: .limitAsserted(
              pins: machine.pins.rawValue,
              finalPosition: finalPosition
            )
          )
        }
        await Task.yield()
        if activeBoundaryMotion?.cancelIntent != nil {
          return await finishBoundarySettlement(
            request: request,
            segmentOutcome: motionOutcome
          )
        }
        guard activeBoundaryMotion?.renewalOpen == true else {
          return finishBoundaryNeedsAttention(
            request: request,
            terminal: .fault(.transport("boundary renewal closed without a disposition"))
          )
        }
        if let renewalPlanner {
          let progress = BoundaryMotionSegmentProgress(
            ownerID: request.ownerID,
            direction: request.direction,
            completedSegmentCount: activeBoundaryMotion?.completedSegmentCount ?? 0,
            completedSegment: currentSegment,
            startPosition: segmentStartPosition,
            finalPosition: finalPosition
          )
          let proposedLength = await renewalPlanner.nextSegmentLength(after: progress)
          if activeBoundaryMotion?.cancelIntent != nil {
            return await finishBoundarySettlement(
              request: request,
              segmentOutcome: motionOutcome
            )
          }
          currentSegment = request.segment(
            lengthMM: request.renewalBounds.clamped(proposedLength)
          )
        }
        segmentStartPosition = finalPosition
      case .cancelled:
        return finishBoundaryNeedsAttention(
          request: request,
          terminal: .fault(.transport("boundary segment cancelled without a recorded intent"))
        )
      case .refused(let refusal):
        return finishBoundaryNeedsAttention(
          request: request,
          terminal: Self.boundaryTerminal(for: refusal)
        )
      case .ambiguous(let ambiguity):
        return finishBoundaryNeedsAttention(
          request: request,
          terminal: Self.boundaryTerminal(for: ambiguity)
        )
      }
    }

    return await finishBoundarySettlement(request: request, segmentOutcome: nil)
  }

  public func requestDrawingStroke(
    _ request: DrawingStrokeRequest
  ) async -> DrawingStrokeOutcome {
    switch beginDrawingStroke(request) {
    case .admitted(let operation):
      return await operation.outcome()
    case .rejected(let outcome):
      return outcome
    }
  }

  public func beginDrawingStroke(
    _ request: DrawingStrokeRequest
  ) -> DrawingStrokeAdmission {
    guard currentOperation == .idle else {
      let outcome = DrawingStrokeOutcome.refused(.operationInFlight)
      lastDrawingStrokeOutcome = outcome
      return .rejected(outcome)
    }
    generation &+= 1
    currentOperation = .drawingStroke(request)
    let operationID = UUID()
    let task = Task { await self.runAdmittedDrawingStroke(request) }
    return .admitted(DrawingStrokeOperation(id: operationID, task: task))
  }

  private func runAdmittedDrawingStroke(
    _ request: DrawingStrokeRequest
  ) async -> DrawingStrokeOutcome {
    let outcome = await machineController.requestDrawingStroke(request)
    lastDrawingStrokeOutcome = outcome
    if case .drawingStroke = currentOperation { currentOperation = .idle }
    return outcome
  }

  public func requestDrawingPlan(
    _ request: DrawingPlanRequest
  ) async -> DrawingPlanOutcome {
    switch beginDrawingPlan(request) {
    case .admitted(let operation):
      return await operation.outcome()
    case .rejected(let outcome):
      return outcome
    }
  }

  /// Registers one owner for travel, pen actuation, every drawing segment, and
  /// every checkpoint before publishing the operation handle.
  public func beginDrawingPlan(
    _ request: DrawingPlanRequest,
    checkpointObserver: (any DrawingPlanCheckpointObserver)? = nil
  ) -> DrawingPlanAdmission {
    guard currentOperation == .idle else {
      let progress = ActiveDrawingPlan(request: request).snapshot
      let outcome = DrawingPlanOutcome.refused(
        progress: progress,
        reason: .operationInFlight
      )
      lastDrawingPlanOutcome = outcome
      return .rejected(outcome)
    }
    generation &+= 1
    currentOperation = .drawingPlan(request.operationID)
    activeDrawingPlan = ActiveDrawingPlan(request: request)
    drawingPlanProgress = activeDrawingPlan?.snapshot
    let task = Task { await self.runAdmittedDrawingPlan(request, checkpointObserver: checkpointObserver) }
    return .admitted(DrawingPlanOperation(
      id: request.operationID,
      planRevisionID: request.plan.revisionID,
      task: task
    ))
  }

  private func runAdmittedDrawingPlan(
    _ request: DrawingPlanRequest,
    checkpointObserver: (any DrawingPlanCheckpointObserver)?
  ) async -> DrawingPlanOutcome {
    defer {
      if currentOperation == .drawingPlan(request.operationID) {
        currentOperation = .idle
      }
      if activeDrawingPlan?.request.operationID == request.operationID {
        let waiters = activeDrawingPlan?.completionWaiters ?? []
        activeDrawingPlan = nil
        for waiter in waiters { waiter.resume() }
      }
    }

    if let refusal = activeDrawingPlan?.wireScheduleRefusal {
      return finishDrawingPlan(.refused(progress: currentDrawingPlanProgress(request), reason: refusal))
    }
    guard let wireSchedule = activeDrawingPlan?.wireSchedule else {
      return finishDrawingPlan(.refused(progress: currentDrawingPlanProgress(request),
        reason: .invalidWireGeometry(request.plan.strokes[0].logicalStrokeID)))
    }
    let machineSnapshot = await machineController.snapshot()
    if let preparation = request.devicePreparation {
      guard preparation.isCurrent(machineSnapshot) else {
        return finishDrawingPlan(.refused(progress: currentDrawingPlanProgress(request),
          reason: .deviceConfigurationChanged))
      }
    } else if let recipe = request.motionRecipe,
      recipe.policy.controllerLimits != DrawingMotionPolicyContext.controllerLimits(from: machineSnapshot.lastProbe) {
      return finishDrawingPlan(.refused(progress: currentDrawingPlanProgress(request),
        reason: .motionPolicyContextChanged))
    }
    var lastKnownPosition = machineSnapshot.position
    if activeDrawingPlan?.cancelIntent != nil {
      return await finishDrawingPlanCancellation(
        request: request,
        finalPosition: lastKnownPosition,
        penRaiseOutcome: nil
      )
    }

    // Pen state is controller-command knowledge, not a prerequisite the
    // operator must re-verify. Always issue the idempotent Pen Up command before
    // plan travel, including when this process previously commanded Pen Up.
    let initialPenUp = await executePlanPen(.raise, request: request, initialNormalization: true)
    switch initialPenUp {
    case .commandedAndSettled:
      break
    case .refused(let refusal):
      return finishDrawingPlan(.refused(
        progress: currentDrawingPlanProgress(request),
        reason: .initialPenRaise(refusal)
      ))
    case .ambiguous(let ambiguity):
      return finishDrawingPlan(.ambiguous(
        progress: currentDrawingPlanProgress(request),
        reason: .pen(command: .raise, reason: ambiguity)
      ))
    }
    lastKnownPosition = await machineController.snapshot().position
    if activeDrawingPlan?.cancelIntent != nil {
      return await finishDrawingPlanCancellation(
        request: request,
        finalPosition: lastKnownPosition,
        penRaiseOutcome: nil
      )
    }

    for (stroke, wireStroke) in zip(request.plan.strokes, wireSchedule.strokes) {
      activeDrawingPlan?.activeStrokeID = stroke.logicalStrokeID
      activeDrawingPlan?.activeSegmentIndex = nil
      publishDrawingPlanProgress()

      var sampledPosition = lastKnownPosition
      if sampledPosition == nil {
        sampledPosition = await machineController.snapshot().position
      }
      guard let currentPosition = sampledPosition else {
        return finishDrawingPlan(.refused(
          progress: currentDrawingPlanProgress(request),
          reason: .machinePositionUnavailable
        ))
      }
      let strokeStart = MachinePosition(point: stroke.path.start)
      let delta: Vector2<MachineSpace>
      do {
        delta = try currentPosition.point.vector(to: stroke.path.start)
      } catch {
        return finishDrawingPlan(.refused(
          progress: currentDrawingPlanProgress(request),
          reason: .machinePositionUnavailable
        ))
      }
      let travel = RelativeJogRequest(
        delta: delta,
        feedMMPerMinute: request.travelFeedMMPerMinute,
        acceptedMovementBounds: request.acceptedMovementBounds,
        expectedDrawingTravelArrival: request.devicePreparation == nil ? nil : strokeStart,
        expectedDrawingCapability: request.devicePreparation?.capture.capability
      )
      if !MachineController.relativeJogRoundsToZero(travel) {
        let started = clock.nowNanoseconds()
        let outcome = await machineController.requestRelativeJog(travel)
        let disposition: DrawingOperationSpan.Disposition
        switch outcome {
        case .acceptedThenCompleted: disposition = .completed
        case .cancelled: disposition = .cancelled
        case .refused: disposition = .refused
        case .ambiguous: disposition = .ambiguous
        }
        recordDrawingSpan(kind: .travel, started: started, disposition: disposition)
        lastMotionOutcome = outcome
        switch outcome {
        case .acceptedThenCompleted(let finalPosition):
          lastKnownPosition = finalPosition
          guard MachinePositionAcceptancePolicy.accepts(finalPosition, target: strokeStart) else {
            return finishDrawingPlan(.ambiguous(
              progress: currentDrawingPlanProgress(request),
              reason: .travelSettledOutsidePlannedPoint(
                expected: stroke.path.start,
                actual: finalPosition
              )
            ))
          }
        case .cancelled(let finalPosition):
          lastKnownPosition = finalPosition
          return await finishDrawingPlanCancellation(
            request: request,
            finalPosition: finalPosition,
            penRaiseOutcome: nil
          )
        case .refused(let refusal):
          if activeDrawingPlan?.cancelIntent != nil {
            return await finishDrawingPlanCancellation(
              request: request,
              finalPosition: lastKnownPosition,
              penRaiseOutcome: nil
            )
          }
          return finishDrawingPlan(.refused(
            progress: currentDrawingPlanProgress(request),
            reason: .travel(refusal)
          ))
        case .ambiguous(let ambiguity):
          return finishDrawingPlan(.ambiguous(
            progress: currentDrawingPlanProgress(request),
            reason: .travel(ambiguity)
          ))
        }
      }
      if activeDrawingPlan?.cancelIntent != nil {
        return await finishDrawingPlanCancellation(
          request: request,
          finalPosition: lastKnownPosition,
          penRaiseOutcome: nil
        )
      }

      let lowerOutcome = await executePlanPen(.lower, request: request,
        requiring: wireStroke.settledPosition(at: 0))
      switch lowerOutcome {
      case .commandedAndSettled:
        break
      case .refused(let refusal):
        if activeDrawingPlan?.cancelIntent != nil {
          return await finishDrawingPlanCancellation(
            request: request,
            finalPosition: lastKnownPosition,
            penRaiseOutcome: nil
          )
        }
        return finishDrawingPlan(.refused(
          progress: currentDrawingPlanProgress(request),
          reason: .penLower(refusal)
        ))
      case .ambiguous(let ambiguity):
        return finishDrawingPlan(.ambiguous(
          progress: currentDrawingPlanProgress(request),
          reason: .pen(command: .lower, reason: ambiguity)
        ))
      }
      if activeDrawingPlan?.cancelIntent != nil {
        let raise = await executePlanPen(.raise, request: request)
        if case .ambiguous(let ambiguity) = raise {
          return finishDrawingPlan(.ambiguous(
            progress: currentDrawingPlanProgress(request),
            reason: .pen(command: .raise, reason: ambiguity)
          ))
        }
        return await finishDrawingPlanCancellation(
          request: request,
          finalPosition: lastKnownPosition,
          penRaiseOutcome: raise
        )
      }

      let segments = wireStroke.segments
      if request.motionRecipe?.policy.continuity == .continuousWithinStroke {
        let drawingStarted = clock.nowNanoseconds()
        activeDrawingPlan?.polylineCancellationTimed = false
        let outcome = await machineController.requestDrawingPolyline(DrawingPolylineRequest(
          segments: segments.map { DrawingStrokeRequest(delta: $0.delta,
            feedMMPerMinute: request.drawingFeedMMPerMinute) },
          sourceSegmentRanges: segments.map(\.sourceSegmentRange)
        ), requiring: wireStroke.settledPosition(at: 0),
          movementBounds: request.acceptedMovementBounds,
          expectedDevice: request.devicePreparation?.capture) { update in
          await self.recordPolylineProgress(update, segments: segments, drawingStarted: drawingStarted)
        }
        switch outcome {
        case .completed(let evidence):
          recordDrawingSpan(kind: .drawing, started: drawingStarted, disposition: .completed)
          activeDrawingPlan?.controllerCompletedSegmentCount += segments.count
          activeDrawingPlan?.controllerCompletedStrokeCount += 1
          publishDrawingPlanProgress()
          lastKnownPosition = evidence.finalPosition
          guard MachinePositionAcceptancePolicy.accepts(evidence.finalPosition,
            target: MachinePosition(point: stroke.path.end)) else {
            let raised = await executePlanPen(.raise, request: request)
            if case .ambiguous(let ambiguity) = raised {
              return finishDrawingPlan(.ambiguous(progress: currentDrawingPlanProgress(request),
                reason: .pen(command: .raise, reason: ambiguity)))
            }
            return finishDrawingPlan(.possibleInk(progress: currentDrawingPlanProgress(request),
              reason: .controllerCompletedOutsidePlannedPoint(expected: stroke.path.end,
                actual: evidence.finalPosition), penRaiseOutcome: raised))
          }
        case .cancelled(let evidence, let raised):
          if activeDrawingPlan?.polylineCancellationTimed != true {
            recordDrawingSpan(kind: .drawing, started: drawingStarted, disposition: .cancelled)
          }
          lastPenOutcome = raised
          return await finishDrawingPlanCancellation(request: request,
            finalPosition: evidence.finalPosition, penRaiseOutcome: raised)
        case .refused(let refusal):
          recordDrawingSpan(kind: .drawing, started: drawingStarted, disposition: .refused)
          let raised = await executePlanPen(.raise, request: request)
          if case .ambiguous(let ambiguity) = raised {
            return finishDrawingPlan(.ambiguous(progress: currentDrawingPlanProgress(request),
              reason: .pen(command: .raise, reason: ambiguity)))
          }
          if activeDrawingPlan?.cancelIntent != nil {
            return await finishDrawingPlanCancellation(request: request,
              finalPosition: lastKnownPosition, penRaiseOutcome: raised)
          }
          return finishDrawingPlan(.possibleInk(progress: currentDrawingPlanProgress(request),
            reason: .strokeRefused(refusal), penRaiseOutcome: raised))
        case .ambiguous(let ambiguity):
          if activeDrawingPlan?.polylineCancellationTimed != true {
            recordDrawingSpan(kind: .drawing, started: drawingStarted, disposition: .ambiguous)
          }
          return finishDrawingPlan(.ambiguous(progress: currentDrawingPlanProgress(request),
            reason: .stroke(ambiguity)))
        }
      } else {
      for (strokeSegmentOrdinal, wireSegment) in segments.enumerated() {
        let segmentIndex = wireSegment.sourceSegmentRange.upperBound
        if activeDrawingPlan?.cancelIntent != nil {
          let raise = await executePlanPen(.raise, request: request)
          if case .ambiguous(let ambiguity) = raise {
            return finishDrawingPlan(.ambiguous(
              progress: currentDrawingPlanProgress(request),
              reason: .pen(command: .raise, reason: ambiguity)
            ))
          }
          return await finishDrawingPlanCancellation(
            request: request,
            finalPosition: lastKnownPosition,
            penRaiseOutcome: raise
          )
        }
        if strokeSegmentOrdinal == 0 {
          activeDrawingPlan?.commandedStrokeCount += 1
        }
        activeDrawingPlan?.activeSegmentIndex = segmentIndex
        activeDrawingPlan?.submittedSegmentCount += 1
        publishDrawingPlanProgress()
        let segment = DrawingStrokeRequest(
          delta: wireSegment.delta,
          feedMMPerMinute: request.drawingFeedMMPerMinute
        )
        let started = clock.nowNanoseconds()
        let outcome = await machineController.requestDrawingStroke(segment,
          requiring: wireStroke.settledPosition(at: strokeSegmentOrdinal),
          movementBounds: request.acceptedMovementBounds,
          expectedDevice: request.devicePreparation?.capture)
        let disposition: DrawingOperationSpan.Disposition
        switch outcome {
        case .completed: disposition = .completed; activeDrawingPlan?.acknowledgedSegmentCount += 1
        case .cancelled: disposition = .cancelled
        case .refused: disposition = .refused
        case .ambiguous: disposition = .ambiguous
        }
        if case .cancelled(let evidence, let raise) = outcome {
          recordDrawingSpan(kind: .drawing, started: started,
            ended: evidence.finalSampleNanoseconds, disposition: .cancelled)
          let raiseDisposition: DrawingOperationSpan.Disposition
          switch raise {
          case .commandedAndSettled: raiseDisposition = .completed
          case .refused: raiseDisposition = .refused
          case .ambiguous: raiseDisposition = .ambiguous
          }
          recordDrawingSpan(kind: .penRaise, started: evidence.finalSampleNanoseconds,
            disposition: raiseDisposition)
        } else {
          recordDrawingSpan(kind: .drawing, started: started, disposition: disposition)
        }
        lastDrawingStrokeOutcome = outcome
        switch outcome {
        case .completed(let evidence):
          activeDrawingPlan?.controllerCompletedSegmentCount += 1
          if strokeSegmentOrdinal == segments.count - 1 {
            activeDrawingPlan?.controllerCompletedStrokeCount += 1
          }
          publishDrawingPlanProgress()
          lastKnownPosition = evidence.finalPosition
          let target = MachinePosition(point: wireSegment.intendedEndpoint)
          guard MachinePositionAcceptancePolicy.accepts(evidence.finalPosition, target: target)
          else {
            let raise = await executePlanPen(.raise, request: request)
            if case .ambiguous(let ambiguity) = raise {
              return finishDrawingPlan(.ambiguous(
                progress: currentDrawingPlanProgress(request),
                reason: .pen(command: .raise, reason: ambiguity)
              ))
            }
            return finishDrawingPlan(.possibleInk(
              progress: currentDrawingPlanProgress(request),
              reason: .controllerCompletedOutsidePlannedPoint(
                expected: wireSegment.intendedEndpoint,
                actual: evidence.finalPosition
              ),
              penRaiseOutcome: raise
            ))
          }
        case .cancelled(let evidence, let penRaiseOutcome):
          lastKnownPosition = evidence.finalPosition
          lastPenOutcome = penRaiseOutcome
          return await finishDrawingPlanCancellation(
            request: request,
            finalPosition: evidence.finalPosition,
            penRaiseOutcome: penRaiseOutcome
          )
        case .refused(let refusal):
          let raise = await executePlanPen(.raise, request: request)
          if case .ambiguous(let ambiguity) = raise {
            return finishDrawingPlan(.ambiguous(
              progress: currentDrawingPlanProgress(request),
              reason: .pen(command: .raise, reason: ambiguity)
            ))
          }
          if activeDrawingPlan?.cancelIntent != nil {
            return await finishDrawingPlanCancellation(
              request: request,
              finalPosition: lastKnownPosition,
              penRaiseOutcome: raise
            )
          }
          return finishDrawingPlan(.possibleInk(
            progress: currentDrawingPlanProgress(request),
            reason: .strokeRefused(refusal),
            penRaiseOutcome: raise
          ))
        case .ambiguous(let ambiguity):
          return finishDrawingPlan(.ambiguous(
            progress: currentDrawingPlanProgress(request),
            reason: .stroke(ambiguity)
          ))
        }
        if activeDrawingPlan?.cancelIntent != nil {
          let raise = await executePlanPen(.raise, request: request)
          if case .ambiguous(let ambiguity) = raise {
            return finishDrawingPlan(.ambiguous(
              progress: currentDrawingPlanProgress(request),
              reason: .pen(command: .raise, reason: ambiguity)
            ))
          }
          return await finishDrawingPlanCancellation(
            request: request,
            finalPosition: lastKnownPosition,
            penRaiseOutcome: raise
          )
        }
      }

      }

      let raiseOutcome = await executePlanPen(.raise, request: request)
      switch raiseOutcome {
      case .commandedAndSettled:
        break
      case .refused(let refusal):
        return finishDrawingPlan(.possibleInk(
          progress: currentDrawingPlanProgress(request),
          reason: .penRaiseRefused(refusal),
          penRaiseOutcome: raiseOutcome
        ))
      case .ambiguous(let ambiguity):
        return finishDrawingPlan(.ambiguous(
          progress: currentDrawingPlanProgress(request),
          reason: .pen(command: .raise, reason: ambiguity)
        ))
      }
      if activeDrawingPlan?.cancelIntent != nil {
        return await finishDrawingPlanCancellation(
          request: request,
          finalPosition: lastKnownPosition,
          penRaiseOutcome: raiseOutcome
        )
      }
      activeDrawingPlan?.completedStrokeIDs.append(stroke.logicalStrokeID)
      activeDrawingPlan?.completedCheckpointIDs.append(stroke.endingCheckpointID)
      activeDrawingPlan?.activeStrokeID = nil
      activeDrawingPlan?.activeSegmentIndex = nil
      publishDrawingPlanProgress()
      if let checkpointObserver, let position = lastKnownPosition {
        await checkpointObserver.reachedCheckpoint(currentDrawingPlanProgress(request), position: position)
        if activeDrawingPlan?.cancelIntent != nil {
          return await finishDrawingPlanCancellation(request: request,
            finalPosition: lastKnownPosition, penRaiseOutcome: raiseOutcome)
        }
      }
    }

    var sampledFinalPosition = lastKnownPosition
    if sampledFinalPosition == nil {
      sampledFinalPosition = await machineController.snapshot().position
    }
    guard let finalPosition = sampledFinalPosition else {
      return finishDrawingPlan(.refused(
        progress: currentDrawingPlanProgress(request),
        reason: .machinePositionUnavailable
      ))
    }
    return finishDrawingPlan(.completed(
      progress: currentDrawingPlanProgress(request),
      finalPosition: finalPosition
    ))
  }

  /// Priority subordinate request for the active `$J` operation. It deliberately
  /// does not replace `currentOperation`; the original jog remains the only
  /// owner of controller replies and final Idle completion.
  public func requestJogCancel(
    _ intent: JogCancelIntent = .operatorStop
  ) async -> JogCancelOutcome {
    if case .boundaryMotion(let request) = currentOperation,
      activeBoundaryMotion?.request.ownerID == request.ownerID
    {
      guard activeBoundaryMotion?.cancelIntent == nil else {
        return .refused(.alreadyRequested)
      }
      activeBoundaryMotion?.renewalOpen = false
      activeBoundaryMotion?.cancelIntent = intent
      let controller = machineController
      let task = Task { await controller.requestJogCancel() }
      activeBoundaryMotion?.cancelTask = task
      let outcome = await task.value
      if activeBoundaryMotion?.request.ownerID == request.ownerID {
        activeBoundaryMotion?.cancelOutcome = outcome
      }
      lastJogCancelOutcome = outcome
      return outcome
    }

    if case .drawingPlan(let operationID) = currentOperation,
      activeDrawingPlan?.request.operationID == operationID
    {
      guard activeDrawingPlan?.cancelIntent == nil else {
        return .refused(.alreadyRequested)
      }
      activeDrawingPlan?.cancelIntent = intent
      let controller = machineController
      let task = Task { await controller.requestJogCancel() }
      activeDrawingPlan?.cancelTask = task
      let outcome = await task.value
      if activeDrawingPlan?.request.operationID == operationID {
        activeDrawingPlan?.cancelOutcome = outcome
      }
      lastJogCancelOutcome = outcome
      return outcome
    }

    guard !jogCancelRequestInFlight else {
      return .refused(.alreadyRequested)
    }
    switch currentOperation {
    case .relativeJog, .drawingStroke:
      break
    case .boundaryMotion, .drawingPlan, .axisCalibration:
      return .refused(.noActiveJog)
    case .idle, .passiveProbe, .alarmClear, .penActuation:
      let outcome = await machineController.requestJogCancel()
      lastJogCancelOutcome = outcome
      return outcome
    }

    jogCancelRequestInFlight = true
    defer { jogCancelRequestInFlight = false }
    let outcome = await machineController.requestJogCancel()
    lastJogCancelOutcome = outcome
    return outcome
  }

  /// A settings-only update shares the existing controller operation lane.
  /// It cannot invalidate the knowledge of an operation still settling.
  public func reconcilePenActuationProfile(_ profile: PenActuationProfile) async -> Bool {
    guard currentOperation == .idle else { return false }
    return await machineController.reconcilePenActuationProfile(profile)
  }

  public func requestPenActuation(
    _ command: PenCommand,
    profile: PenActuationProfile
  ) async -> PenOutcome {
    switch beginPenActuation(command, profile: profile) {
    case let .admitted(operation): return await operation.outcome()
    case let .rejected(outcome): return outcome
    }
  }

  public func beginPenActuation(
    _ command: PenCommand,
    profile: PenActuationProfile,
    expectedDrawingDevice: DrawingDeviceCapture? = nil
  ) -> PenActuationAdmission {
    guard currentOperation == .idle else {
      let outcome = PenOutcome.refused(.operationInFlight)
      lastPenOutcome = outcome
      return .rejected(outcome)
    }
    generation &+= 1
    currentOperation = .penActuation(command)
    let operationID = UUID()
    let task = Task { await self.runAdmittedPenActuation(command, profile: profile, expectedDevice: expectedDrawingDevice) }
    return .admitted(PenActuationOperation(id: operationID, task: task))
  }

  private func runAdmittedPenActuation(
    _ command: PenCommand,
    profile: PenActuationProfile,
    expectedDevice: DrawingDeviceCapture?
  ) async -> PenOutcome {
    let outcome = await machineController.requestPenActuation(command, profile: profile,
      requiring: nil, movementBounds: nil, expectedDevice: expectedDevice)
    lastPenOutcome = outcome
    if currentOperation == .penActuation(command) { currentOperation = .idle }
    return outcome
  }

  public func freshDrawingObservationPosition(capability: DrawingDeviceCapabilities) async -> MachinePosition? {
    guard currentOperation == .idle, activeTransition == nil else { return nil }
    generation &+= 1
    currentOperation = .passiveProbe
    defer { if currentOperation == .passiveProbe { currentOperation = .idle } }
    return await machineController.freshDrawingObservationPosition(capability: capability)
  }

  /// Forwards a non-authoritative workflow fact to the controller's ordered
  /// diagnostic ledger tail. The hop completes after enqueue, not persistence.
  @discardableResult
  public func enqueueWorkflowTelemetry(_ event: WorkflowTelemetryEvent) async -> Bool {
    await machineController.enqueueWorkflowTelemetry(event)
  }

  public func disconnect() async {
    axisCalibrationDisconnectInProgress = true
    defer { axisCalibrationDisconnectInProgress = false }
    if let calibration = activeAxisCalibration {
      calibration.task.cancel()
      _ = await calibration.task.value
    }
    if let boundary = activeBoundaryMotion {
      if let cancelTask = boundary.cancelTask {
        _ = await cancelTask.value
      } else {
        _ = await requestJogCancel(.shutdown)
      }
      await waitForBoundaryCompletion(ownerID: boundary.request.ownerID)
    }
    if let drawingPlan = activeDrawingPlan {
      if let cancelTask = drawingPlan.cancelTask {
        _ = await cancelTask.value
      } else {
        _ = await requestJogCancel(.shutdown)
      }
      await waitForDrawingPlanCompletion(operationID: drawingPlan.request.operationID)
    }
    generation &+= 1
    activeTransition = nil
    currentOperation = .idle
    await machineController.disconnect()
  }

  public func beginPassiveProbe() throws -> InterpreterTransitionToken {
    guard currentOperation == .idle, activeTransition == nil else {
      throw RunInterpreterError.transitionAlreadyInFlight
    }
    generation &+= 1
    let token = InterpreterTransitionToken(generation: generation)
    activeTransition = token
    currentOperation = .passiveProbe
    return token
  }

  public func completePassiveProbe(
    token: InterpreterTransitionToken,
    result: PassiveProbeResult
  ) throws {
    guard activeTransition == token, token.generation == generation else {
      throw RunInterpreterError.staleTransition
    }
    lastProbe = result
    activeTransition = nil
    currentOperation = .idle
  }

  public func invalidatePendingTransition() {
    guard activeTransition != nil else { return }
    generation &+= 1
    activeTransition = nil
    currentOperation = .idle
  }

  private func finishBoundarySettlement(
    request: BoundaryMotionRequest,
    segmentOutcome: MotionOutcome?
  ) async -> BoundaryMotionOutcome {
    guard let boundary = activeBoundaryMotion,
      boundary.request.ownerID == request.ownerID,
      let intent = boundary.cancelIntent
    else {
      return finishBoundaryNeedsAttention(
        request: request,
        terminal: .fault(.transport("boundary operation lost its recorded result"))
      )
    }
    let cancelOutcome: JogCancelOutcome
    if let task = boundary.cancelTask {
      cancelOutcome = await task.value
    } else {
      cancelOutcome = boundary.cancelOutcome ?? .refused(.noActiveJog)
    }
    activeBoundaryMotion?.cancelOutcome = cancelOutcome

    let finalPosition: MachinePosition?
    switch segmentOutcome {
    case .acceptedThenCompleted(let position), .cancelled(let position):
      finalPosition = position
    case .none, .refused, .ambiguous:
      if case .completed(let position) = cancelOutcome {
        finalPosition = position
      } else {
        finalPosition = nil
      }
    }
    let settledPosition = finalPosition ?? boundary.lastSettledPosition
    if let settledPosition,
      cancelOutcome.isSettled(at: settledPosition)
    {
      let outcome = BoundaryMotionOutcome.settled(
        BoundaryMotionSettlement(
          ownerID: request.ownerID,
          intent: intent,
          completedSegmentCount: boundary.completedSegmentCount,
          finalPosition: settledPosition,
          jogCancelOutcome: cancelOutcome
        )
      )
      lastBoundaryMotionOutcome = outcome
      return outcome
    }
    switch cancelOutcome {
    case .ambiguous(let ambiguity):
      return finishBoundaryNeedsAttention(
        request: request,
        terminal: Self.boundaryTerminal(for: ambiguity)
      )
    case .refused(.notConnected):
      return finishBoundaryNeedsAttention(request: request, terminal: .disconnected)
    case .refused(.stickyAmbiguity(let ambiguity)):
      return finishBoundaryNeedsAttention(
        request: request,
        terminal: Self.boundaryTerminal(for: ambiguity)
      )
    case .refused(let refusal):
      return finishBoundaryNeedsAttention(
        request: request,
        terminal: .fault(.transport("Jog Cancel refused: \(refusal.actionableDescription)"))
      )
    case .transmitted, .completed:
      return finishBoundaryNeedsAttention(
        request: request,
        terminal: .fault(.transport("boundary settlement omitted final MPos"))
      )
    }
  }

  private func waitForBoundaryCompletion(ownerID: BoundaryMotionOwnerID) async {
    guard activeBoundaryMotion?.request.ownerID == ownerID else { return }
    await withCheckedContinuation { continuation in
      activeBoundaryMotion?.completionWaiters.append(continuation)
    }
  }

  private func waitForDrawingPlanCompletion(operationID: DrawingPlanOperationID) async {
    guard activeDrawingPlan?.request.operationID == operationID else { return }
    await withCheckedContinuation { continuation in
      activeDrawingPlan?.completionWaiters.append(continuation)
    }
  }

  private func executePlanPen(
    _ command: PenCommand,
    request: DrawingPlanRequest,
    requiring settledPosition: DrawingWireSettledPosition? = nil,
    initialNormalization: Bool = false
  ) async -> PenOutcome {
    let started = clock.nowNanoseconds()
    let outcome = await machineController.requestPenActuation(
      command,
      profile: request.penActuationProfile,
      requiring: settledPosition,
      movementBounds: request.acceptedMovementBounds,
      expectedDevice: command == .lower || initialNormalization ? request.devicePreparation?.capture : nil
    )
    let disposition: DrawingOperationSpan.Disposition
    switch outcome {
    case .commandedAndSettled: disposition = .completed
    case .refused: disposition = .refused
    case .ambiguous: disposition = .ambiguous
    }
    recordDrawingSpan(kind: command == .raise ? .penRaise : .penLower,
      started: started, disposition: disposition)
    lastPenOutcome = outcome
    return outcome
  }

  private func recordPolylineProgress(_ update: DrawingPolylineProgress,
    segments: [DrawingWireSegment], drawingStarted: UInt64) {
    switch update {
    case .submitting(let index):
      if index == 0 { activeDrawingPlan?.commandedStrokeCount += 1 }
      activeDrawingPlan?.submittedSegmentCount += 1
      activeDrawingPlan?.activeSegmentIndex = segments[index].sourceSegmentRange.upperBound
    case .acknowledged:
      activeDrawingPlan?.acknowledgedSegmentCount += 1
    case .cancellationSettled(let ended, let disposition):
      activeDrawingPlan?.polylineCancellationTimed = true
      recordDrawingSpan(kind: .drawing, started: drawingStarted, ended: ended, disposition: disposition)
    case .penCleanup(let started, let ended, let disposition):
      recordDrawingSpan(kind: .penRaise, started: started, ended: ended, disposition: disposition)
    }
    publishDrawingPlanProgress()
  }

  private func recordDrawingSpan(kind: DrawingOperationSpan.Kind, started: UInt64, ended: UInt64? = nil,
    disposition: DrawingOperationSpan.Disposition) {
    let span = DrawingOperationSpan(kind: kind,
      strokeID: activeDrawingPlan?.activeStrokeID, startedNanoseconds: started,
      endedNanoseconds: max(started, ended ?? clock.nowNanoseconds()), disposition: disposition)
    activeDrawingPlan?.operationSpans.append(span)
    publishDrawingPlanProgress()
  }

  private func currentDrawingPlanProgress(
    _ request: DrawingPlanRequest
  ) -> DrawingPlanProgressSnapshot {
    if let activeDrawingPlan,
      activeDrawingPlan.request.operationID == request.operationID
    {
      return activeDrawingPlan.snapshot
    }
    return ActiveDrawingPlan(request: request).snapshot
  }

  private func publishDrawingPlanProgress() {
    if let activeDrawingPlan {
      drawingPlanProgress = activeDrawingPlan.snapshot
    }
  }

  private func finishDrawingPlan(_ outcome: DrawingPlanOutcome) -> DrawingPlanOutcome {
    lastDrawingPlanOutcome = outcome
    drawingPlanProgress = outcome.progress
    return outcome
  }

  private func finishDrawingPlanCancellation(
    request: DrawingPlanRequest,
    finalPosition: MachinePosition?,
    penRaiseOutcome: PenOutcome?
  ) async -> DrawingPlanOutcome {
    guard let active = activeDrawingPlan,
      active.request.operationID == request.operationID,
      let intent = active.cancelIntent
    else {
      return finishDrawingPlan(.ambiguous(
        progress: currentDrawingPlanProgress(request),
        reason: .travel(.transport("drawing plan lost its cancellation owner"))
      ))
    }
    let cancelOutcome: JogCancelOutcome
    if let task = active.cancelTask {
      cancelOutcome = await task.value
    } else {
      cancelOutcome = active.cancelOutcome ?? .refused(.noActiveJog)
    }
    activeDrawingPlan?.cancelOutcome = cancelOutcome
    return finishDrawingPlan(.cancelled(
      progress: currentDrawingPlanProgress(request),
      intent: intent,
      jogCancelOutcome: cancelOutcome,
      finalPosition: finalPosition,
      penRaiseOutcome: penRaiseOutcome
    ))
  }

  private func finishBoundaryNeedsAttention(
    request: BoundaryMotionRequest,
    terminal: BoundaryMotionTerminal
  ) -> BoundaryMotionOutcome {
    activeBoundaryMotion?.renewalOpen = false
    let outcome = BoundaryMotionOutcome.needsAttention(
      ownerID: request.ownerID,
      terminal: terminal
    )
    lastBoundaryMotionOutcome = outcome
    return outcome
  }

  private static func boundaryTerminal(for refusal: MotionRefusal) -> BoundaryMotionTerminal {
    switch refusal {
    case .notConnected: .disconnected
    case .controllerAlarm(let detail): .alarm(detail)
    case .relevantLimitAsserted(let pins): .limitAsserted(pins: pins, finalPosition: nil)
    case .stickyAmbiguity(let ambiguity): boundaryTerminal(for: ambiguity)
    default: .refusal(refusal)
    }
  }

  private static func boundaryTerminal(
    for ambiguity: MotionAmbiguity
  ) -> BoundaryMotionTerminal {
    switch ambiguity {
    case .disconnected: .disconnected
    case .controllerAlarm(let detail): .alarm(detail)
    default: .fault(ambiguity)
    }
  }
}
