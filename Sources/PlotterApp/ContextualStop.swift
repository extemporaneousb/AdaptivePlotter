import Foundation
import PlotterEpisodeModel
import PlotterEpisodeRuntime
import PlotterRuntime

enum ContextualStopTarget: Hashable, Sendable {
  case exerciseMotion(
    capabilityID: ContextualStopCapabilityID,
    operationOwner: ContextualMotionOwnerID,
    ownerID: LearningPathItemID,
    action: LearningMotionAction
  )
  case borderValidation(
    capabilityID: ContextualStopCapabilityID, operationOwner: ContextualMotionOwnerID)
  case positionRecovery(capabilityID: ContextualStopCapabilityID)
  case sparseTipBatch(
    capabilityID: ContextualStopCapabilityID,
    attemptID: ExerciseAttemptID
  )
  case sparseTipBatchSegment(
    capabilityID: ContextualStopCapabilityID,
    operationOwner: ContextualMotionOwnerID,
    location: BlacklistedToolContactLocation
  )

  var capabilityID: ContextualStopCapabilityID {
    switch self {
    case .exerciseMotion(let capabilityID, _, _, _),
      .borderValidation(let capabilityID, _),
      .positionRecovery(let capabilityID),
      .sparseTipBatch(let capabilityID, _),
      .sparseTipBatchSegment(let capabilityID, _, _):
      capabilityID
    }
  }

  var operationOwner: ContextualMotionOwnerID? {
    switch self {
    case .exerciseMotion(_, let owner, _, _),
      .borderValidation(_, let owner),
      .sparseTipBatchSegment(_, let owner, _):
      owner
    case .sparseTipBatch, .positionRecovery:
      nil
    }
  }
}

/// Semantic identity for every supervised Learning Path travel. These values
/// cross admission, Stop ownership, settlement, telemetry, and presentation;
/// callers cannot silently invent a new lifecycle action with display text.
enum LearningMotionAction: Hashable, Sendable {
  case cameraCalibrationSample(index: Int, total: Int)
  case returnFromCameraCalibration
  case returnToAcceptedCameraCenter
  case sparseTipApproach(ToolContactCalibrationPosition)
  case sparseTipCircleStart(ToolContactCalibrationPosition)
  case sparseTipBatchReveal
  case moveToDrawingBorderStart
  case confirmDrawingBorderStart
  case returnToLocalRevealPose

  var title: String {
    switch self {
    case .cameraCalibrationSample(let index, let total):
      "Current-Camera Calibration Sample \(index) of \(total)"
    case .returnToAcceptedCameraCenter: "Return Pen Up to Accepted Center"
    case .returnFromCameraCalibration: "Return from Current-Camera Calibration"
    case .sparseTipApproach(let position):
      "Sparse Tip Mark \(position.sparseTipBatchLocationTitle) Approach"
    case .sparseTipCircleStart(let position):
      "Sparse Tip Circle \(position.sparseTipBatchLocationTitle) Start"
    case .sparseTipBatchReveal: "Reveal Four Corner Tip Circles"
    case .moveToDrawingBorderStart: "Move to Drawing Border Start"
    case .confirmDrawingBorderStart: "Confirm Drawing Border Start"
    case .returnToLocalRevealPose: "Return to Local Reveal Pose"
    }
  }
}

private extension ToolContactCalibrationPosition {
  var sparseTipBatchLocationTitle: String {
    switch self {
    case .center: "Center"
    case .negativeX: "Minimum-X / Minimum-Y Corner"
    case .positiveY: "Minimum-X / Maximum-Y Corner"
    case .positiveX: "Maximum-X / Maximum-Y Corner"
    case .negativeY: "Maximum-X / Minimum-Y Corner"
    }
  }
}

enum ContextualMotionOwnerID: Hashable, Sendable {
  case liveOperation(UUID)
  case simulated(PlotterCausalSimulatorOperation)
}

struct ContextualStopPresentation: Hashable, Sendable {
  let capabilityID: ContextualStopCapabilityID
  let title: String
  let detail: String
}

struct ContextualStopAuditRecord: Hashable, Sendable {
  let capabilityID: ContextualStopCapabilityID
  let actor: String
  let action: String
  let disposition: JogCancelIntent
  let outcome: String
}

struct ContextualStopDispositionLatch: Hashable, Sendable {
  let capabilityID: ContextualStopCapabilityID
  let intent: JogCancelIntent
  let actor: String
}

enum ContextualStopLifecycleState: Hashable {
  case available
  case latched(ContextualStopDispositionLatch, cancellationRequestInProgress: Bool)

  var latch: ContextualStopDispositionLatch? {
    switch self {
    case .available: nil
    case .latched(let latch, _): latch
    }
  }

  var cancellationRequestInProgress: Bool {
    if case .latched(_, let inProgress) = self { return inProgress }
    return false
  }
}

enum PlotterRetainedStopHandle {
  case boundary(Task<Void, Never>)
  case batch(Task<Void, Never>)
  case motion(Task<MotionOutcome, Never>)
  case drawing(Task<DrawingStrokeOutcome, Never>)
  case drawingPlan(Task<DrawingPlanOutcome, Never>)
  case simulated(Task<PlotterCausalSimulatorOperationOutcome, Never>)

  func settle() async {
    switch self {
    case .boundary(let task): await task.value
    case .batch(let task): await task.value
    case .motion(let task): _ = await task.value
    case .drawing(let task): _ = await task.value
    case .drawingPlan(let task): _ = await task.value
    case .simulated(let task): _ = await task.value
    }
  }

  func cancelBatch() {
    guard case .batch(let task) = self else { return }
    task.cancel()
  }

  var drawingMayHaveInk: Bool {
    switch self {
    case .drawing, .drawingPlan, .simulated: true
    case .boundary, .batch, .motion: false
    }
  }
}

struct PlotterRetainedStopSegment {
  let target: ContextualStopTarget
  let owner: PlotterRetainedStopHandle
}

struct PlotterRetainedStopRegistration {
  let target: ContextualStopTarget
  let owner: PlotterRetainedStopHandle
  var segment: PlotterRetainedStopSegment? = nil
  var possibleInkLocation: BlacklistedToolContactLocation? = nil
  var state: ContextualStopLifecycleState = .available

  var presentationSignature: PlotterRetainedStopPresentationSignature {
    PlotterRetainedStopPresentationSignature(target: target, state: state)
  }
}

/// Only the root capability and its public cancellation lifecycle are projected.
/// Sparse-tip segment owners and the possible-ink slot remain runtime safety
/// state and must not make an unchanged Stop button rebuild Learning.
struct PlotterRetainedStopPresentationSignature: Hashable {
  let target: ContextualStopTarget
  let state: ContextualStopLifecycleState
}
