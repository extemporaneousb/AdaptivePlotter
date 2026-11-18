import Foundation
import PlotterRuntime

enum LearningPathOperationError: LocalizedError, Sendable {
  case freshFrameUnavailable
  case controllerRefused(String)
  case controllerCancelled(String)
  case controllerAmbiguous(String)
  case controllerFailed(String)
  case possibleInk(String)
  case controllerContextChanged(ControllerCheckpointContextComparison)
  case inkRejected(String)
  case requiredState(String)

  var errorDescription: String? {
    switch self {
    case .freshFrameUnavailable:
      "A strictly newer exact camera frame was unavailable."
    case .controllerRefused(let detail), .controllerCancelled(let detail),
      .controllerAmbiguous(let detail), .controllerFailed(let detail), .possibleInk(let detail),
      .inkRejected(let detail), .requiredState(let detail):
      detail
    case .controllerContextChanged(let comparison):
      "Controller context changed during calibration: \(comparison.actionableDescription) The sample was discarded without motion retry."
    }
  }
}

enum WorkflowFailureKind: String, Codable, Hashable, Sendable {
  case refused
  case unclear
  case ambiguous
  case cancelled
  case failed
  case possibleInk
}

struct WorkflowFailure: Error, Hashable, Sendable {
  let kind: WorkflowFailureKind
  let detail: String
  let recovery: WorkflowTelemetryRecovery

  static func failed(_ detail: String) -> Self {
    Self(kind: .failed, detail: detail, recovery: .resolveNamedFailure)
  }

  static func refused(_ detail: String) -> Self {
    Self(kind: .refused, detail: detail, recovery: .resolveNamedFailure)
  }

  static func ambiguous(_ detail: String) -> Self {
    Self(kind: .ambiguous, detail: detail, recovery: .resolveNamedFailure)
  }

  var attemptDisposition: ExerciseAttemptDisposition {
    switch kind {
    case .refused: .refused(detail)
    case .unclear: .unclear(detail)
    case .ambiguous, .possibleInk: .ambiguous(detail)
    case .cancelled: .cancelled
    case .failed: .failed(detail)
    }
  }

}

func actionableDescription(_ error: any Error) -> String {
  if let cameraError = error as? CameraCaptureError {
    return cameraError.actionableDescription
  }
  if let localized = error as? LocalizedError,
    let description = localized.errorDescription
  {
    return description
  }
  return String(describing: error)
}

func workflowFailure(for error: any Error) -> WorkflowFailure {
  let detail = actionableDescription(error)
  guard let operationError = error as? LearningPathOperationError else {
    return WorkflowFailure(kind: .failed, detail: detail, recovery: .resolveNamedFailure)
  }
  switch operationError {
  case .controllerRefused:
    return WorkflowFailure(kind: .refused, detail: detail, recovery: .resolveNamedFailure)
  case .controllerCancelled:
    return WorkflowFailure(kind: .cancelled, detail: detail, recovery: .none)
  case .controllerAmbiguous:
    return WorkflowFailure(kind: .ambiguous, detail: detail, recovery: .resolveNamedFailure)
  case .possibleInk:
    return WorkflowFailure(kind: .possibleInk, detail: detail, recovery: .resolveNamedFailure)
  case .inkRejected:
    return WorkflowFailure(kind: .unclear, detail: detail, recovery: .resolveNamedFailure)
  case .freshFrameUnavailable, .controllerFailed, .controllerContextChanged, .requiredState:
    return WorkflowFailure(kind: .failed, detail: detail, recovery: .resolveNamedFailure)
  }
}

func operationError(
  for outcome: MotionOutcome,
  action: String
) -> LearningPathOperationError {
  switch outcome {
  case .refused(let refusal): .controllerRefused(refusal.actionableDescription)
  case .ambiguous(let ambiguity): .controllerAmbiguous(ambiguity.actionableDescription)
  case .cancelled:
    .controllerCancelled(
      "\(action) was stopped or cancelled before an arrival artifact could be accepted.")
  case .acceptedThenCompleted:
    .controllerFailed(
      "\(action) completed before its active-operation handle was returned.")
  }
}

func operationError(
  for outcome: DrawingStrokeOutcome,
  possibleInk: Bool
) -> LearningPathOperationError {
  switch outcome {
  case .refused(let refusal): .controllerRefused(String(describing: refusal))
  case .ambiguous(let ambiguity):
    possibleInk
      ? .possibleInk(ambiguity.actionableDescription)
      : .controllerAmbiguous(ambiguity.actionableDescription)
  case .cancelled(_, let penRaiseOutcome):
    possibleInk
      ? .possibleInk("Drawing was cancelled; Pen Up outcome: \(penRaiseOutcome)")
      : .controllerCancelled("Drawing was cancelled before contact authority existed.")
  case .completed:
    .controllerFailed("Drawing completed before its active-operation handle was returned.")
  }
}

func operationError(
  for outcome: PenOutcome,
  possibleInk: Bool
) -> LearningPathOperationError {
  switch outcome {
  case .refused(let refusal): .controllerRefused(String(describing: refusal))
  case .ambiguous(let ambiguity):
    possibleInk
      ? .possibleInk(ambiguity.actionableDescription)
      : .controllerAmbiguous(ambiguity.actionableDescription)
  case .commandedAndSettled:
    .controllerFailed("A settled Pen outcome reached a failure-only conversion path.")
  }
}
