import EpisodeCore
import Foundation
import os
import PortraitCore
import PlotterEpisodeModel
import PlotterModel
import PlotterRuntime

public struct PlotterDrawingRunPlan: Hashable, Sendable {
  public let identity: PlotterDrawingRunPlanIdentity
  public let program: DrawingProgram
  public let placementID: UUID
  public let plan: ExecutionPlanRevision
  public let evidenceRole: BorderValidationEvidenceRole
  public let paperCoverage: PaperCoverageObservation
  public let registration: TipCameraRegistration
  public let candidate: DrawingRunCandidateReference?
  public let materialProfile: DrawingMaterialProfileRevision?
  public let materialApplicability: DrawingMaterialApplicability?
  public let paperStock: String?
  public let frameStrokeIDs: Set<StrokeID>

  public init(
    draftRevision: PlotterDrawingDraftRevision,
    program: DrawingProgram,
    placementID: UUID,
    plan: ExecutionPlanRevision,
    evidenceRole: BorderValidationEvidenceRole,
    paperCoverage: PaperCoverageObservation,
    registration: TipCameraRegistration,
    candidate: DrawingRunCandidateReference? = nil,
    materialProfile: DrawingMaterialProfileRevision? = nil,
    materialApplicability: DrawingMaterialApplicability? = nil,
    paperStock: String? = nil,
    frameStrokeIDs: Set<StrokeID> = []
  ) {
    precondition(plan.revisionID.rawValue == plan.contentHash)
    self.program = program
    self.placementID = placementID
    self.plan = plan
    self.evidenceRole = evidenceRole
    self.paperCoverage = paperCoverage
    self.registration = registration
    self.candidate = candidate
    self.materialProfile = materialProfile
    self.materialApplicability = materialApplicability
    self.paperStock = paperStock
    self.frameStrokeIDs = frameStrokeIDs
    identity = PlotterDrawingRunPlanIdentity(
      draftRevision: draftRevision,
      programID: program.id,
      programContentHash: program.contentHash,
      placementID: placementID,
      planRevisionID: plan.revisionID,
      planContentHash: plan.contentHash,
      evidenceRole: evidenceRole,
      paperCoverageObservationID: paperCoverage.id.rawValue,
      tipRegistrationRevisionID: registration.acceptedRevisionID.rawValue
    )
  }
}

/// The placed artwork and the captured inputs required for device preparation.
/// Paper coverage is an independent prerequisite for Run ownership.
public final class PlotterDrawingPreparationTarget: Hashable, Sendable {
  public let program: DrawingProgram
  public let plan: ExecutionPlanRevision
  public let placementID: UUID
  public let registration: TipCameraRegistration
  public let materialProfile: DrawingMaterialProfileRevision?
  public let materialApplicability: DrawingMaterialApplicability?
  public let paperStock: String?
  public let frameStrokeIDs: Set<StrokeID>

  public init(program: DrawingProgram, plan: ExecutionPlanRevision, placementID: UUID,
    registration: TipCameraRegistration, materialProfile: DrawingMaterialProfileRevision? = nil,
    materialApplicability: DrawingMaterialApplicability? = nil, paperStock: String? = nil,
    frameStrokeIDs: Set<StrokeID> = []) {
    self.program = program; self.plan = plan; self.placementID = placementID
    self.registration = registration; self.materialProfile = materialProfile
    self.materialApplicability = materialApplicability; self.paperStock = paperStock
    self.frameStrokeIDs = frameStrokeIDs
  }

  convenience init(_ run: PlotterDrawingRunPlan) {
    self.init(program: run.program, plan: run.plan, placementID: run.placementID,
      registration: run.registration, materialProfile: run.materialProfile,
      materialApplicability: run.materialApplicability, paperStock: run.paperStock, frameStrokeIDs: run.frameStrokeIDs)
  }

  public static func == (lhs: PlotterDrawingPreparationTarget, rhs: PlotterDrawingPreparationTarget) -> Bool {
    lhs === rhs || (lhs.program.contentHash == rhs.program.contentHash && lhs.plan.contentHash == rhs.plan.contentHash
      && lhs.placementID == rhs.placementID && lhs.registration == rhs.registration
      && lhs.materialProfile == rhs.materialProfile && lhs.materialApplicability == rhs.materialApplicability
      && lhs.paperStock == rhs.paperStock && lhs.frameStrokeIDs == rhs.frameStrokeIDs)
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(program.contentHash)
    hasher.combine(plan.contentHash)
    hasher.combine(placementID)
    hasher.combine(registration)
    hasher.combine(materialProfile)
    hasher.combine(materialApplicability)
    hasher.combine(paperStock)
    hasher.combine(frameStrokeIDs)
  }
}

/// An immutable prepared plot projected by the Run owner and consumed on Start.
/// Share the immutable binding across Run state, UI and lower requests without
/// enlarging each copied actor state and SwiftUI snapshot by an entire schedule.
public final class PlotterDrawingPreparedPlot: Hashable, Sendable {
  public let program: DrawingProgram
  public let plan: ExecutionPlanRevision
  public let placementID: UUID
  public let registration: TipCameraRegistration
  public let frameStrokeIDs: Set<StrokeID>
  public let preparation: DrawingDevicePreparation
  public let substitutesAuthoredWidth: Bool

  init(program: DrawingProgram, plan: ExecutionPlanRevision, placementID: UUID,
    registration: TipCameraRegistration, frameStrokeIDs: Set<StrokeID>, preparation: DrawingDevicePreparation) {
    self.program = program; self.plan = plan; self.placementID = placementID
    self.registration = registration; self.frameStrokeIDs = frameStrokeIDs; self.preparation = preparation
    let material = preparation.capture.target.material
    substitutesAuthoredWidth = material.profileKey != nil && plan.strokes.contains {
      DrawingStrokeAppearance.placed($0.style, targetMaterial: material, unknownAuthoredWidth: false).source == .substituted
    }
  }

  public static func == (lhs: PlotterDrawingPreparedPlot, rhs: PlotterDrawingPreparedPlot) -> Bool {
    lhs === rhs || (lhs.placementID == rhs.placementID && lhs.frameStrokeIDs == rhs.frameStrokeIDs
      && lhs.registration == rhs.registration && lhs.preparation == rhs.preparation)
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(placementID)
    hasher.combine(registration)
    hasher.combine(frameStrokeIDs)
    hasher.combine(preparation)
  }
}

public enum PlotterDrawingPreparationProjection: Hashable, Sendable {
  case unavailable
  case refused(DrawingDevicePreparation.Refusal)
  case prepared(PlotterDrawingPreparedPlot)

  public var preparedPlot: PlotterDrawingPreparedPlot? {
    guard case .prepared(let plot) = self else { return nil }
    return plot
  }
}

public struct PlotterDrawingRunExternalFacts: Hashable, Sendable {
  public let environment: PlotterEnvironment
  public let interactiveLearningIsComplete: Bool
  public let plan: PlotterDrawingRunPlan?
  public let preparationTarget: PlotterDrawingPreparationTarget?
  public let paperCoverageIsCurrent: Bool
  public let displayedFrame: DisplayedFrame?
  public let interpreter: RunInterpreterSnapshot?
  public let penActuationProfile: PenActuationProfile
  public let physicalPositionUnavailableReason: String?
  public let acceptedMovementBounds: AxisAlignedBounds<MachineSpace>?

  public init(
    environment: PlotterEnvironment,
    interactiveLearningIsComplete: Bool,
    plan: PlotterDrawingRunPlan?,
    paperCoverageIsCurrent: Bool,
    displayedFrame: DisplayedFrame?,
    interpreter: RunInterpreterSnapshot?,
    penActuationProfile: PenActuationProfile,
    physicalPositionUnavailableReason: String? = nil,
    acceptedMovementBounds: AxisAlignedBounds<MachineSpace>? = nil,
    preparationTarget: PlotterDrawingPreparationTarget? = nil
  ) {
    self.environment = environment
    self.interactiveLearningIsComplete = interactiveLearningIsComplete
    self.plan = plan
    self.preparationTarget = plan.map(PlotterDrawingPreparationTarget.init) ?? preparationTarget
    self.paperCoverageIsCurrent = paperCoverageIsCurrent
    self.displayedFrame = displayedFrame
    self.interpreter = interpreter
    self.penActuationProfile = penActuationProfile
    self.physicalPositionUnavailableReason = physicalPositionUnavailableReason
    self.acceptedMovementBounds = acceptedMovementBounds
  }
}

/// Supplies current application facts only. It cannot mutate draft, controller,
/// camera, Vision, or evidence authority.
public protocol PlotterDrawingRunFactSource: Sendable {
  func drawingRunFacts(for environment: PlotterEnvironment) async
    -> PlotterDrawingRunExternalFacts
  func retainCandidateForAttempt(_ intent: DrawingRunIntent) async throws
}

extension PlotterDrawingRunFactSource {
  public func retainCandidateForAttempt(_ intent: DrawingRunIntent) async throws {
    guard intent.context.candidate == nil else { throw DrawingRunEvidenceError.invalidAttemptContext }
  }
}

/// Nominal bridge to the retained RunInterpreter/MachineController stack.
public protocol PlotterDrawingRunInterpreterPort: Sendable {
  func snapshot() async -> RunInterpreterSnapshot?
  func normalizePenUp(profile: PenActuationProfile, device: DrawingDeviceCapture) async -> PenOutcome
  func freshObservationPosition(capability: DrawingDeviceCapabilities) async -> MachinePosition?
  func travelToObservationPosition(_ request: RelativeJogRequest) async -> MotionOutcome
  func beginDrawingPlan(_ request: DrawingPlanRequest, checkpointObserver: (any DrawingPlanCheckpointObserver)?) async -> DrawingPlanAdmission
  func requestStop(_ intent: JogCancelIntent) async -> JogCancelOutcome
}

/// Nominal bridge to the retained CameraCapture owner.
public protocol PlotterDrawingRunCameraPort: Sendable {
  func captureFrame(newerThan captureNanoseconds: UInt64) async throws -> DisplayedFrame
}

/// Nominal bridge to the retained VisionWorker measurement owner.
public protocol PlotterDrawingRunVisionPort: Sendable {
  func observePlannedDrawingInk(
    _ request: PlannedDrawingObservationRequest
  ) async -> PlannedDrawingObservationOutcome
}

/// Nominal bridge to the retained checksummed append-only evidence store.
public protocol PlotterDrawingRunEvidencePort: Sendable {
  func stageIntent(_ intent: DrawingRunIntent) async throws -> DrawingRunEvidenceArchive
  func stageIssuance(_ proposal: DrawingRunIssuanceProposal) async throws -> DrawingRunIssuanceStageReceipt
  func lookupIssuance(_ binding: DrawingJobIssuance) async throws -> DrawingRunIssuanceStageReceipt?
  func installMedia(frame: StampedFrame, source: FrameSourceIdentity) async throws -> DrawingRunMediaReference
  func stageBaseline(runID: RunID, media: DrawingRunMediaReference) async throws -> DrawingRunEvidenceArchive
  func stageProgressFrame(runID: RunID, frame: DrawingRunProgressFrame) async throws -> DrawingRunEvidenceArchive
  func confirmNoInk(_ confirmation: DrawingRunNoInkConfirmation) async throws -> DrawingRunEvidenceArchive
  func markInkDispatchPossible(runID: RunID) async throws -> DrawingRunEvidenceArchive
  func append(_ record: DrawingRunEvidenceRecord) async throws
    -> DrawingRunEvidenceArchive
}

public enum PlotterDrawingRunPhase: Hashable, Sendable {
  case idle
  case validating
  case stagingIntent
  case normalizingPenUp
  case positioningForBaseline
  case capturingBaseline
  case stagingBaseline
  case markingInkDispatchPossible
  case executingPlan
  case stopping
  case positioningForPostObservation
  case capturingPostFrame
  case observingInk
  case appendingEvidence
  case terminal
}

public enum PlotterDrawingRunNoRedrawState: Hashable, Sendable {
  case clear
  case archiveUnavailable(detail: String)
  case newPlanRequired(runID: RunID, planIdentity: PlotterDrawingRunPlanIdentity)
  case planMayContainInk(runID: RunID, planIdentity: PlotterDrawingRunPlanIdentity)
}

public enum PlotterDrawingRunEvidenceArchiveAvailability: Hashable, Sendable {
  case awaitingLoad
  case available(revision: UInt64)
  case rejected(detail: String)
}

public enum PlotterDrawingRunEvidenceArchiveRestoreDisposition: Hashable, Sendable {
  case available(DrawingRunEvidenceArchive)
  case rejected(detail: String)
}

public struct PlotterDrawingRunEvidenceArchiveRestoreResult: Hashable, Sendable {
  public let disposition: PlotterDrawingRunEvidenceArchiveRestoreDisposition
  public let snapshot: PlotterDrawingRunSnapshot
}

public enum PlotterDrawingRunReviewState: Hashable, Sendable {
  case livePreview
  case available(runID: RunID, frame: PlotterExactFrameReference)
  case pinned(runID: RunID, frame: PlotterExactFrameReference)
}

public enum PlotterDrawingRunEvidencePersistence: Hashable, Sendable {
  case none
  case intentPublicationIncomplete(runID: RunID, detail: String)
  case appending(DrawingEvidenceRecordID)
  case persisted(recordID: DrawingEvidenceRecordID, archiveRevision: UInt64)
  case failed(
    recordID: DrawingEvidenceRecordID,
    recoveryCapabilityID: PlotterDrawingRunPublicationRecoveryCapabilityID,
    detail: String
  )
}

public enum PlotterDrawingRunTerminalDisposition: Hashable, Sendable {
  case refused
  case cancelled
  case ambiguous
  case possibleInk
  case nonAttributable
  case visionRejected
  case succeeded
  /// The proposed terminal fact is retained, but no successful result is
  /// published until its exact record is durably appended.
  case publicationIncomplete
}

public struct PlotterDrawingRunTerminal: Hashable, Sendable {
  public let runID: RunID
  public let planIdentity: PlotterDrawingRunPlanIdentity
  public let disposition: PlotterDrawingRunTerminalDisposition
  public let record: DrawingRunEvidenceRecord

  public init(
    runID: RunID,
    planIdentity: PlotterDrawingRunPlanIdentity,
    disposition: PlotterDrawingRunTerminalDisposition,
    record: DrawingRunEvidenceRecord
  ) {
    self.runID = runID
    self.planIdentity = planIdentity
    self.disposition = disposition
    self.record = record
  }
}

public struct PlotterDrawingRunSnapshot: Hashable, Sendable {
  public let projection: PlotterDrawingRunProjectionReference
  public let phase: PlotterDrawingRunPhase
  public let activeRunID: RunID?
  public let pendingRequestID: PlotterDrawingRunRequestID?
  public var ownsWorkflow: Bool { activeRunID != nil || pendingRequestID != nil }
  public let planIdentity: PlotterDrawingRunPlanIdentity?
  /// Exact geometry sealed by the active owner, or its retained terminal record.
  /// This never borrows the currently editable draft.
  public let retainedExecutionPlan: ExecutionPlanRevision?
  public let preparation: PlotterDrawingPreparationProjection
  public let preparationPlanID: ExecutionPlanRevisionID?
  fileprivate let retainedStagedIntent: PlotterDrawingRunRuntime.ImmutablePayload<DrawingRunIntent>?
  public var retainedIntent: DrawingRunIntent? {
    if let terminal { return terminal.record.attemptEvidence?.intent }
    return retainedStagedIntent?.value
  }
  public let progress: DrawingPlanProgressSnapshot?
  public let executionDisposition: DrawingRunExecutionDisposition?
  public let stopCapabilityID: PlotterDrawingRunStopCapabilityID?
  public let terminal: PlotterDrawingRunTerminal?
  public let noRedraw: PlotterDrawingRunNoRedrawState
  public let baselineFrame: DisplayedFrame?
  public let postFrame: DisplayedFrame?
  public let observation: DrawingRunObservationOutcome?
  public let presentationObservation: PlannedDrawingObservation?
  public let evidencePersistence: PlotterDrawingRunEvidencePersistence
  public let evidenceArchiveAvailability: PlotterDrawingRunEvidenceArchiveAvailability
  public let review: PlotterDrawingRunReviewState
  public let lastRefusal: PlotterDrawingRunRefusal?
  public let jobPublicationRecoveryCapabilityID: PlotterDrawingRunPublicationRecoveryCapabilityID?
  public let jobPublicationDetail: String?
  public let physicalEvidenceClaimed: Bool
  public let readiness: PlotterDrawingRunReadiness
}

public enum PlotterDrawingRunSubmissionDisposition: Hashable, Sendable {
  case applied
  case refused(PlotterDrawingRunRefusal)
}

public struct PlotterDrawingRunSubmissionResult: Hashable, Sendable {
  public let disposition: PlotterDrawingRunSubmissionDisposition
  public let snapshot: PlotterDrawingRunSnapshot
}

/// Immutable App bridge. It carries one original request, never an effect closure.
public protocol PlotterDrawingRunIssuancePreparation: Sendable {
  var requestStamp: ExchangeDigest { get }
  func currentFacts() async -> PlotterDrawingRunExternalFacts
  func prepareAndSubmit(pendingID: UUID, submission: PlotterDrawingRunSubmission,
    device: DrawingDeviceCapture) async throws -> DrawingDestinationReply
}

public actor PlotterDrawingRunRuntime {
  /// Share only immutable payloads between value-state copies. Replacing a
  /// payload allocates a new holder; no mutable lifecycle state is aliased.
  fileprivate final class ImmutablePayload<Value: Sendable>: Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
  }
  private struct PendingRun: Sendable {
    let id: UUID
    let submission: PlotterDrawingRunSubmission
    let preparation: any PlotterDrawingRunIssuancePreparation
    let stopCapabilityID: PlotterDrawingRunStopCapabilityID
    let projectedPreparation: PlotterDrawingPreparedPlot?
    var cancellationRequested = false
    var stoppingFromPhase: PlotterDrawingRunPhase?
    private var capturedFacts: ImmutablePayload<PlotterDrawingRunExternalFacts>?
    var initialFacts: PlotterDrawingRunExternalFacts? {
      get { capturedFacts?.value }
      set { capturedFacts = newValue.map(ImmutablePayload.init) }
    }
    var preparedPlot: PlotterDrawingPreparedPlot?
    var observationPlan: DrawingRunObservationPlan?
    var binding: DrawingJobIssuance?
    // The neutral service may turn an admission error into a durable reply.
    // Keep the semantic refusal on this same exact pending Run owner.
    var refusal: PreEffectRefusal?
    var publication: (any DrawingJobPublication)?
    init(id: UUID, submission: PlotterDrawingRunSubmission,
      preparation: any PlotterDrawingRunIssuancePreparation,
      stopCapabilityID: PlotterDrawingRunStopCapabilityID, projectedPreparation: PlotterDrawingPreparedPlot?) {
      self.id = id; self.submission = submission; self.preparation = preparation
      self.stopCapabilityID = stopCapabilityID
      self.projectedPreparation = projectedPreparation
    }
  }
  private struct AdmissionLatchState: Sendable {
    var closed = false
    var task: Task<Void, Never>?
  }
  private nonisolated let admissionLatch = OSAllocatedUnfairLock(initialState: AdmissionLatchState())
  public nonisolated func closeAdmissionAndCancel() {
    let task = admissionLatch.withLock { state in state.closed = true; return state.task }
    task?.cancel()
  }
  private struct ActiveRun: Sendable {
    let runID: RunID
    let requestID: UUID
    let plan: PlotterDrawingRunPlan
    let capturedEffectFacts: CapturedEffectFacts
    let preparedPlot: PlotterDrawingPreparedPlot
    var devicePreparation: DrawingDevicePreparation { preparedPlot.preparation }
    let stopCapabilityID: PlotterDrawingRunStopCapabilityID
    var cancellationRequested = false
  }

  private struct DevicePreparationKey: Hashable {
    let placementID: UUID
    let planHash: Digest
    let configuration: DrawingDeviceCapabilities.Configuration
    let registration: TipCameraRegistration
    let frameStrokeIDs: Set<StrokeID>
    let movement: AxisAlignedBounds<MachineSpace>
    let pen: PenActuationProfile
    let materialProfile: DrawingMaterialProfileRevision?
    let materialApplicability: DrawingMaterialApplicability?
    let paperStock: String?
  }
  package private(set) var devicePreparationBuildCount = 0
  private var cachedDevicePreparation:
    (key: DevicePreparationKey, projection: PlotterDrawingPreparationProjection)?

  private struct NominalTravelKey: Equatable {
    let capture: DrawingDeviceCapture
    let position: MachinePosition
  }
  private var cachedNominalTravel:
    (key: NominalTravelKey, result: Result<DrawingRunObservationPlan, any Error>)?

  private struct CapturedEffectFacts: Hashable, Sendable {
    let environment: PlotterEnvironment
    let interactiveLearningIsComplete: Bool
    let plan: PlotterDrawingRunPlan?
    let paperCoverageIsCurrent: Bool
    let penActuationProfile: PenActuationProfile
    let acceptedMovementBounds: AxisAlignedBounds<MachineSpace>?

    init(_ facts: PlotterDrawingRunExternalFacts) {
      environment = facts.environment
      interactiveLearningIsComplete = facts.interactiveLearningIsComplete
      plan = facts.plan
      paperCoverageIsCurrent = facts.paperCoverageIsCurrent
      penActuationProfile = facts.penActuationProfile
      acceptedMovementBounds = facts.acceptedMovementBounds
    }
  }

  private struct JobPublicationContext: Sendable {
    let binding: DrawingJobIssuance
    let publication: any DrawingJobPublication
  }
  private struct JobPublicationRecoveryOwner: Sendable {
    let capability: PlotterDrawingRunPublicationRecoveryCapabilityID
    let binding: DrawingJobIssuance
    let run: RunID
    let publication: any DrawingJobPublication
    let detail: String
  }
  private struct PublicationRecoveryOwner: Hashable, Sendable {
    let capabilityID: PlotterDrawingRunPublicationRecoveryCapabilityID
    let recordID: DrawingEvidenceRecordID
    let runID: RunID
  }

  private struct PreEffectRefusal: Sendable {
    let owner: EpisodeAuthorityID
    let reason: PlotterDrawingRunRefusalReason
    let remedy: PlotterDrawingRunRemedy
  }

  private struct SourceState: Sendable {
    var revision = PlotterDrawingRunRevision(rawValue: 0)
    var phase = PlotterDrawingRunPhase.idle
    var preparation = PlotterDrawingPreparationProjection.unavailable
    var preparationPlanID: ExecutionPlanRevisionID?
    var readiness = PlotterDrawingRunReadiness.synchronizing
    var active: ActiveRun?
    var pending: PendingRun?
    var retainedTask: Task<Void, Never>?
    var lowerDrawingPlan: DrawingPlanOperation?
    var stopTask: Task<JogCancelOutcome, Never>?
    var nativeRequestID: PlotterDrawingRunRequestID?
    var nativeRequestStamp: ExchangeDigest?
    private var retainedNativeResult: ImmutablePayload<PlotterDrawingRunSubmissionResult>?
    var nativeResult: PlotterDrawingRunSubmissionResult? {
      get { retainedNativeResult?.value }
      set { retainedNativeResult = newValue.map(ImmutablePayload.init) }
    }
    var admissionWaiters: [CheckedContinuation<PlotterDrawingRunSubmissionResult, Never>] = []
    var dispatchPermission = false
    var progress: DrawingPlanProgressSnapshot?
    var terminal: PlotterDrawingRunTerminal?
    var noRedraw = PlotterDrawingRunNoRedrawState.archiveUnavailable(
      detail: "Drawing evidence archive has not been loaded."
    )
    var confirmingNoInk = false
    var blockedPlanHashes = Set<Digest>()
    // Immutable same-paper records back the existing no-redraw index. A known
    // coordinate rebase may change a plan hash without changing physical ink.
    var blockedPlanRecords: [DrawingRunEvidenceRecord] = []
    var blockedPlanIntents: [DrawingRunIntent] = []
    var baselineFrame: DisplayedFrame?
    var postFrame: DisplayedFrame?
    var observation: DrawingRunObservationOutcome?
    var presentationObservation: PlannedDrawingObservation?
    var evidencePersistence = PlotterDrawingRunEvidencePersistence.none
    var evidenceArchiveAvailability = PlotterDrawingRunEvidenceArchiveAvailability.awaitingLoad
    var pendingRecord: DrawingRunEvidenceRecord?
    var retainedStagedIntent: ImmutablePayload<DrawingRunIntent>?
    var stagedIntent: DrawingRunIntent? {
      get { retainedStagedIntent?.value }
      set { retainedStagedIntent = newValue.map(ImmutablePayload.init) }
    }
    var baselineMedia: [DrawingRunMediaReference] = []
    var terminalMedia: [DrawingRunMediaReference] = []
    var progressFrames: [DrawingRunProgressFrame] = []
    // Available originals remain owned until their exact immutable terminal is
    // durable. Failed media installation uses the existing publication retry.
    var terminalMediaBytes: [DrawingRunMediaReference: DisplayedFrame] = [:]
    var mediaCoverage: DrawingRunMediaCoverage?
    var missingCoverageReason: String?
    var inkDispatchPossible = false
    var publicationRecoveryOwner: PublicationRecoveryOwner?
    var jobPublicationRecoveryOwner: JobPublicationRecoveryOwner?
    var jobPublicationContext: JobPublicationContext?
    var jobSettlementPublished = false
    var review = PlotterDrawingRunReviewState.livePreview
    var lastRefusal: PlotterDrawingRunRefusal?
    var currentPlanIdentity: PlotterDrawingRunPlanIdentity?
    init() {}
  }

  private enum Authority {
    static let run = EpisodeAuthorityID(rawValue: "PlotterDrawingRunRuntime")
    static let draft = EpisodeAuthorityID(rawValue: "PlotterDrawingDraftRuntime")
    static let learning = EpisodeAuthorityID(rawValue: "PlotterLearningAuthority")
    static let paper = EpisodeAuthorityID(rawValue: "PlotterPaperCoverageAuthority")
    static let interpreter = EpisodeAuthorityID(rawValue: "RunInterpreter")
    static let evidence = EpisodeAuthorityID(rawValue: "DrawingRunEvidenceStore")
  }

  private let facts: any PlotterDrawingRunFactSource
  private let interpreter: any PlotterDrawingRunInterpreterPort
  private let camera: any PlotterDrawingRunCameraPort
  private let vision: any PlotterDrawingRunVisionPort
  private let evidence: any PlotterDrawingRunEvidencePort
  private let clock: any RuntimeClock
  private var states: [PlotterEnvironment: SourceState] = [:]
  private var admissionClosed: Bool { admissionLatch.withLock { $0.closed } }
  private let defaultPreparation: (any PlotterDrawingRunIssuancePreparation)?
  private var snapshotContinuations:
    [PlotterEnvironment: [UUID: AsyncStream<PlotterDrawingRunSnapshot>.Continuation]] = [:]
  private var quiescenceContinuations:
    [PlotterEnvironment: [UUID: CheckedContinuation<Void, Never>]] = [:]

  public init(
    facts: any PlotterDrawingRunFactSource,
    interpreter: any PlotterDrawingRunInterpreterPort,
    camera: any PlotterDrawingRunCameraPort,
    vision: any PlotterDrawingRunVisionPort,
    evidence: any PlotterDrawingRunEvidencePort,
    clock: any RuntimeClock = SystemRuntimeClock(),
    preparation: (any PlotterDrawingRunIssuancePreparation)? = nil
  ) {
    self.facts = facts
    self.interpreter = interpreter
    self.camera = camera
    self.vision = vision
    self.evidence = evidence
    self.clock = clock
    self.defaultPreparation = preparation
  }

  private func readFacts(for environment: PlotterEnvironment) async -> PlotterDrawingRunExternalFacts {
    if let preparation = states[environment]?.pending?.preparation { return await preparation.currentFacts() }
    return await facts.drawingRunFacts(for: environment)
  }

  public func synchronize(
    environment: PlotterEnvironment
  ) async -> PlotterDrawingRunSnapshot {
    let currentFacts = await readFacts(for: environment)
    var state = states[environment] ?? SourceState()
    if case .appending = state.evidencePersistence {
      return snapshot(state, environment: environment)
    }
    let previous = snapshot(state, environment: environment)
    state.currentPlanIdentity = currentFacts.plan?.identity
    indexEquivalentPhysicalPlan(in: &state, facts: currentFacts)
    state.preparation = preparation(for: currentFacts, machine: currentFacts.interpreter?.machine)
    state.preparationPlanID = currentFacts.preparationTarget?.plan.revisionID
    state.readiness = readiness(state: state, facts: currentFacts, controller: currentFacts.interpreter)
    if state.active == nil, state.pending == nil, state.terminal == nil { state.phase = .idle }
    guard snapshot(state, environment: environment) != previous else { return previous }
    advance(&state)
    states[environment] = state
    return publish(state, environment: environment)
  }

  public func restoreNoRedrawTruth(
    from archive: DrawingRunEvidenceArchive,
    paper: PaperRevisionContext,
    environment: PlotterEnvironment
  ) -> PlotterDrawingRunSnapshot {
    var state = states[environment] ?? SourceState()
    guard state.active == nil, state.pending == nil, state.retainedTask == nil,
      state.jobPublicationRecoveryOwner == nil, !state.confirmingNoInk else {
      return snapshot(state, environment: environment)
    }
    if case .appending = state.evidencePersistence {
      return snapshot(state, environment: environment)
    }
    let markedRuns = Set(archive.attempts.filter(\.inkDispatchPossible).map { $0.intent.runID })
    state.blockedPlanRecords = archive.records.filter {
      !archive.confirmedNoInkRunIDs.contains($0.runID) && $0.paper == paper && ($0.executionFrontiers.commandedStrokeCount > 0 || markedRuns.contains($0.runID))
    }
    state.blockedPlanHashes = Set(state.blockedPlanRecords.map(\.plan.contentHash))
    state.blockedPlanIntents = archive.attempts.filter {
      !archive.confirmedNoInkRunIDs.contains($0.intent.runID) && $0.intent.context.paper == paper && $0.inkDispatchPossible
    }.map(\.intent)
    state.blockedPlanHashes.formUnion(state.blockedPlanIntents.map { $0.plan.contentHash })
    state.evidenceArchiveAvailability = .available(revision: archive.revision)
    if case .archiveUnavailable = state.noRedraw {
      state.noRedraw = .clear
    }
    advance(&state)
    states[environment] = state
    return publish(state, environment: environment)
  }

  public func restoreNoRedrawTruth(
    from loadResult: DrawingRunEvidenceStoreLoadResult,
    paper: PaperRevisionContext,
    environment: PlotterEnvironment
  ) -> PlotterDrawingRunEvidenceArchiveRestoreResult {
    switch loadResult {
    case .absent:
      let archive = DrawingRunEvidenceArchive()
      return PlotterDrawingRunEvidenceArchiveRestoreResult(
        disposition: .available(archive),
        snapshot: restoreNoRedrawTruth(
          from: archive,
          paper: paper,
          environment: environment
        )
      )
    case .loaded(let archive):
      return PlotterDrawingRunEvidenceArchiveRestoreResult(
        disposition: .available(archive),
        snapshot: restoreNoRedrawTruth(
          from: archive,
          paper: paper,
          environment: environment
        )
      )
    case .rejected(let rejection):
      let detail = String(describing: rejection)
      var state = states[environment] ?? SourceState()
      if case .appending = state.evidencePersistence {
        return PlotterDrawingRunEvidenceArchiveRestoreResult(
          disposition: .rejected(detail: detail),
          snapshot: snapshot(state, environment: environment)
        )
      }
      state.evidenceArchiveAvailability = .rejected(detail: detail)
      state.noRedraw = .archiveUnavailable(detail: detail)
      state.lastRefusal = nil
      advance(&state)
      states[environment] = state
      let value = publish(state, environment: environment)
      return PlotterDrawingRunEvidenceArchiveRestoreResult(
        disposition: .rejected(detail: detail),
        snapshot: value
      )
    }
  }

  public func beginShutdown(
    environment: PlotterEnvironment
  ) async -> PlotterDrawingRunSnapshot {
    closeAdmissionAndCancel()
    var state = states[environment] ?? SourceState()
    if var active = state.active {
      active.cancellationRequested = true
      state.active = active
      advance(&state)
      states[environment] = state
      _ = publish(state, environment: environment)
      if state.pending == nil, state.phase == .positioningForBaseline || state.phase == .executingPlan
        || state.phase == .positioningForPostObservation {
        _ = await interpreter.requestStop(.shutdown)
      }
    }
    if let pending = states[environment]?.pending { await cancelPending(pending, environment: environment) }
    if let task = states[environment]?.retainedTask { await task.value }
    await waitForQuiescence(environment: environment)
    return snapshot(states[environment] ?? state, environment: environment)
  }

  public func snapshots(
    environment: PlotterEnvironment
  ) -> AsyncStream<PlotterDrawingRunSnapshot> {
    let subscriptionID = UUID()
    let pair = AsyncStream<PlotterDrawingRunSnapshot>.makeStream()
    snapshotContinuations[environment, default: [:]][subscriptionID] = pair.continuation
    pair.continuation.yield(
      snapshot(states[environment] ?? SourceState(), environment: environment)
    )
    pair.continuation.onTermination = { [weak self] _ in
      Task { await self?.removeSnapshotContinuation(subscriptionID, environment: environment) }
    }
    return pair.stream
  }

  public func currentSnapshot(environment: PlotterEnvironment) -> PlotterDrawingRunSnapshot {
    snapshot(states[environment] ?? SourceState(), environment: environment)
  }
  public func snapshot(
    environment: PlotterEnvironment
  ) async -> PlotterDrawingRunSnapshot {
    let polled = states[environment] ?? SourceState()
    guard polled.phase == .executingPlan else {
      return snapshot(polled, environment: environment)
    }
    let progress = await interpreter.snapshot()?.drawingPlanProgress
    // The lower poll can suspend across Stop, evidence settlement or a new-run
    // handoff. Merge progress only into the exact state that requested it.
    var current = states[environment] ?? SourceState()
    guard current.phase == .executingPlan,
      current.active?.runID == polled.active?.runID,
      current.revision == polled.revision
    else { return snapshot(current, environment: environment) }
    if let progress, let previous = current.progress,
      !progress.isExecutionFrontier(atLeastAsAdvancedAs: previous) {
      return snapshot(current, environment: environment)
    }
    current.progress = progress ?? current.progress
    states[environment] = current
    return publish(current, environment: environment)
  }

  public func submit(
    _ submission: PlotterDrawingRunSubmission,
    preparation: (any PlotterDrawingRunIssuancePreparation)? = nil
  ) async -> PlotterDrawingRunSubmissionResult {
    let environment = submission.projection.environment
    if submission.intent == .start {
      return await submitNative(submission, preparation: preparation ?? defaultPreparation)
    }
    if case .stop(let capability) = submission.intent,
      let pending = states[environment]?.pending, pending.stopCapabilityID == capability {
      await cancelPending(pending, environment: environment)
      return .init(disposition: .applied, snapshot: snapshot(states[environment] ?? SourceState(), environment: environment))
    }
    let existingState = states[environment] ?? SourceState()
    guard !admissionClosed else {
      return refuse(
        submission,
        state: existingState,
        owner: Authority.run,
        reason: .admissionClosed,
        remedy: .restartApplication
      )
    }
    let currentFacts = await readFacts(for: environment)
    guard !admissionClosed else {
      return refuse(
        submission,
        state: states[environment] ?? existingState,
        owner: Authority.run,
        reason: .admissionClosed,
        remedy: .restartApplication
      )
    }
    var state = states[environment] ?? SourceState()
    if case .appending = state.evidencePersistence {
      // Publication owns the exact projection until its result is committed.
    } else {
      state.currentPlanIdentity = currentFacts.plan?.identity
    }
    states[environment] = state
    _ = publish(state, environment: environment)
    guard submission.projection == projection(state, environment: environment) else {
      return refuse(
        submission,
        state: state,
        owner: Authority.run,
        reason: .staleProjection,
        remedy: .useCurrentProjection
      )
    }

    guard !state.confirmingNoInk else {
      return refuse(submission, state: state, owner: Authority.evidence,
        reason: .evidencePublicationInProgress, remedy: .waitForEvidencePublication)
    }
    switch submission.intent {
    case .start:
      return refuse(submission, state: state, owner: Authority.run, reason: .exactPlanUnavailable, remedy: .reviewExactPlan)
    case .stop(let capabilityID):
      return await stop(submission, capabilityID: capabilityID, state: state)
    case .pinReview(let runID):
      return changeReview(submission, runID: runID, pin: true, state: state)
    case .unpinReview(let runID):
      return changeReview(submission, runID: runID, pin: false, state: state)
    case .confirmNoInkAndPrepareRetry(let runID):
      return await confirmNoInkAndPrepareRetry(submission, runID: runID, facts: currentFacts, state: state)
    case .beginNewRun(let runID):
      return beginNewRun(submission, runID: runID, state: state)
    case .recoverPublication(let capabilityID):
      let result = await recoverPublication(submission, capabilityID: capabilityID, state: state)
      await completeJobSettlement(environment: environment)
      return .init(disposition: result.disposition, snapshot: snapshot(states[environment] ?? state, environment: environment))
    }
  }

  public func replayNativeRequest(_ id: PlotterDrawingRunRequestID, stamp: ExchangeDigest,
    environment: PlotterEnvironment) async -> PlotterDrawingRunSubmissionResult? {
    guard let state = states[environment], state.nativeRequestID == id else { return nil }
    guard state.nativeRequestStamp == stamp else {
      return .init(disposition: .refused(.init(requestID: id,
        projection: projection(state, environment: environment), owner: Authority.run,
        reason: .staleProjection, remedy: .useCurrentProjection)), snapshot: snapshot(state, environment: environment))
    }
    if let result = state.nativeResult { return result }
    return await withCheckedContinuation { continuation in
      var current = states[environment] ?? state
      current.admissionWaiters.append(continuation); states[environment] = current
    }
  }
  private func submitNative(_ submission: PlotterDrawingRunSubmission,
    preparation: (any PlotterDrawingRunIssuancePreparation)?) async -> PlotterDrawingRunSubmissionResult {
    let environment = submission.projection.environment
    var state = states[environment] ?? SourceState()
    if let preparation, state.nativeRequestID == submission.requestID,
      state.nativeRequestStamp == preparation.requestStamp,
      let replay = await replayNativeRequest(submission.requestID, stamp: preparation.requestStamp, environment: environment) { return replay }
    guard !admissionClosed, state.pending == nil, state.active == nil, state.retainedTask == nil,
      submission.projection == projection(state, environment: environment), let preparation else {
      return refuse(submission, state: state, owner: Authority.run,
        reason: admissionClosed ? .admissionClosed : (state.pending != nil || state.active != nil ? .activeRunOwnsWorkflow : .staleProjection),
        remedy: admissionClosed ? .restartApplication : .useCurrentProjection)
    }
    // No facts/interpreter/retention await precedes this owner and exact Stop.
    let projectedPlot = state.preparation.preparedPlot.flatMap { plot -> PlotterDrawingPreparedPlot? in
      guard let identity = submission.projection.planIdentity,
        plot.plan.revisionID == identity.planRevisionID, plot.plan.contentHash == identity.planContentHash,
        plot.placementID == identity.placementID else { return nil }
      return plot
    }
    let pending = PendingRun(id: UUID(), submission: submission, preparation: preparation,
      stopCapabilityID: PlotterDrawingRunStopCapabilityID(), projectedPreparation: projectedPlot)
    state.pending = pending; state.nativeRequestID = submission.requestID
    state.nativeRequestStamp = preparation.requestStamp; state.nativeResult = nil
    state.phase = .validating; state.lastRefusal = nil
    advance(&state); states[environment] = state; _ = publish(state, environment: environment)
    let task = Task {
      await withTaskCancellationHandler(operation: {
        await self.performNative(pending.id, environment: environment)
      }, onCancel: {
        // This only signals the SAME runtime's retained cancellation owner.
        // It neither drops the lower handle nor claims physical settlement.
        Task { await self.drivePendingStop(pending.id, environment: environment) }
      })
    }
    state = states[environment] ?? state; state.retainedTask = task; states[environment] = state
    let closed = admissionLatch.withLock { latch in latch.task = task; return latch.closed }
    if closed { task.cancel() }
    return await withTaskCancellationHandler(operation: {
      await withCheckedContinuation { continuation in
        var current = states[environment] ?? state
        if let result = current.nativeResult { continuation.resume(returning: result) }
        else { current.admissionWaiters.append(continuation); states[environment] = current }
      }
    }, onCancel: { task.cancel() })
  }
  private func acknowledgeNative(_ environment: PlotterEnvironment, result: PlotterDrawingRunSubmissionResult) {
    guard var state = states[environment] else { return }
    state.nativeResult = result
    let waiting = state.admissionWaiters; state.admissionWaiters.removeAll(); states[environment] = state
    waiting.forEach { $0.resume(returning: result) }
  }
  private func pendingIsCurrent(_ id: UUID, environment: PlotterEnvironment) -> Bool {
    !admissionClosed && !Task.isCancelled && states[environment]?.pending?.id == id
      && states[environment]?.pending?.cancellationRequested == false
  }
  private func requireCurrentPendingFacts(_ id: UUID, environment: PlotterEnvironment,
    expected: PlotterDrawingRunExternalFacts) async throws {
    guard pendingIsCurrent(id, environment: environment) else { throw PreparationFailure.cancelled("Drawing preparation stopped.") }
    let controller = await interpreter.snapshot()
    let current = await readFacts(for: environment)
    guard pendingIsCurrent(id, environment: environment) else { throw PreparationFailure.cancelled("Drawing preparation stopped.") }
    if let failure = effectFactRefusal(captured: CapturedEffectFacts(expected), current: current) {
      states[environment]?.pending?.refusal = failure
      throw PreparationFailure.factRefusal(failure)
    }
    guard states[environment]?.pending?.preparedPlot?.preparation.isCurrent(controller?.machine) == true else {
      let failure = PreEffectRefusal(owner: Authority.interpreter, reason: .drawingDeviceAdmissionRefused,
        remedy: .restoreControllerReadiness)
      states[environment]?.pending?.refusal = failure
      throw PreparationFailure.factRefusal(failure)
    }
  }
  private func performNative(_ id: UUID, environment: PlotterEnvironment) async {
    guard let pending = states[environment]?.pending, pending.id == id else { return }
    do {
      let currentFacts = await readFacts(for: environment)
      guard pendingIsCurrent(id, environment: environment),
        currentFacts.plan?.identity == pending.submission.projection.planIdentity else { throw PreparationFailure.cancelled("Drawing preparation changed.") }
      let controller = await interpreter.snapshot()
      guard pendingIsCurrent(id, environment: environment) else { throw PreparationFailure.cancelled("Drawing preparation was stopped.") }
      var checking = states[environment] ?? SourceState(); checking.pending = nil
      checking.preparation = preparation(for: currentFacts, machine: controller?.machine)
      let readiness = readiness(state: checking, facts: currentFacts, controller: controller)
      states[environment]?.readiness = readiness
      states[environment]?.preparation = checking.preparation
      states[environment]?.preparationPlanID = currentFacts.preparationTarget?.plan.revisionID
      if case .unavailable(let issue) = readiness { throw PreparationFailure.ownerRefusal(issue) }
      guard case .ready = readiness, let preparedPlot = checking.preparation.preparedPlot,
        let position = controller?.machine.position else {
        throw PreparationFailure.refused("Drawing readiness is synchronizing.")
      }
      guard pending.projectedPreparation == preparedPlot else {
        throw PreparationFailure.ownerRefusal(.init(owner: Authority.run, reason: .staleProjection,
          remedy: .useCurrentProjection, detail: "Plot preparation changed. Check the current schedule before drawing."))
      }
      let prepared = preparedPlot.preparation
      let observation: DrawingRunObservationPlan
      do {
        observation = try nominalTravel(for: prepared, plan: preparedPlot.plan, from: position)
      } catch {
        throw PreparationFailure.ownerRefusal(.init(owner: Authority.run, reason: .drawingDeviceAdmissionRefused,
          remedy: .reviewExactPlan, detail: error.localizedDescription))
      }
      // Only a genuinely new admissible attempt replaces these volatile
      // per-attempt buffers. Raw history, failure recovery and no-redraw roots
      // remain authoritative and are never cleared by a refused request.
      var admitted = states[environment] ?? SourceState()
      admitted.baselineFrame = nil; admitted.postFrame = nil
      admitted.observation = nil; admitted.presentationObservation = nil; admitted.progress = nil
      admitted.evidencePersistence = .none; admitted.pendingRecord = nil; admitted.stagedIntent = nil
      admitted.baselineMedia = []; admitted.terminalMedia = []; admitted.progressFrames = []
      admitted.terminalMediaBytes = [:]; admitted.mediaCoverage = nil; admitted.missingCoverageReason = nil
      admitted.inkDispatchPossible = false; admitted.publicationRecoveryOwner = nil
      admitted.jobPublicationContext = nil; admitted.jobSettlementPublished = false
      admitted.review = .livePreview
      admitted.pending?.initialFacts = currentFacts
      admitted.pending?.preparedPlot = preparedPlot
      admitted.pending?.observationPlan = observation
      advance(&admitted); states[environment] = admitted; _ = publish(admitted, environment: environment)
      let reply = try await pending.preparation.prepareAndSubmit(pendingID: id, submission: pending.submission,
        device: prepared.capture)
      guard let state = states[environment] else { throw PreparationFailure.cancelled("Drawing owner closed.") }
      if case .decision(let decision) = reply, decision.reason == nil {
        acknowledgeNative(environment, result: .init(disposition: .applied, snapshot: snapshot(state, environment: environment)))
        if let active = state.active, state.dispatchPermission, pendingIsCurrent(id, environment: environment) {
          states[environment]?.dispatchPermission = false
          await run(active, initialFacts: currentFacts)
        } else if let active = state.active {
          states[environment]?.dispatchPermission = false
          await finishPreparationFailure(active, error: PreparationFailure.cancelled("Stop before dispatch."))
        }
      } else if let refusal = state.pending?.refusal {
        throw PreparationFailure.factRefusal(refusal)
      } else { throw PreparationFailure.refused("Drawing admission did not accept this request.") }
    } catch {
      if let active = states[environment]?.active {
        await finishPreparationFailure(active, error: error)
      }
      if states[environment]?.nativeResult == nil {
        let result: PlotterDrawingRunSubmissionResult
        if case PreparationFailure.factRefusal(let failure) = error {
          result = refuse(pending.submission, state: states[environment] ?? SourceState(), owner: failure.owner,
            reason: failure.reason, remedy: failure.remedy)
        } else if case PreparationFailure.ownerRefusal(let issue) = error {
          result = refuse(pending.submission, state: states[environment] ?? SourceState(), owner: issue.owner,
            reason: issue.reason, remedy: issue.remedy, detail: issue.detail)
        } else {
          result = refuse(pending.submission, state: states[environment] ?? SourceState(), owner: Authority.run,
            reason: admissionClosed ? .admissionClosed : .staleProjection,
            remedy: admissionClosed ? .restartApplication : .useCurrentProjection,
            detail: (error as? DrawingDevicePreparation.Refusal)?.errorDescription
              ?? ((error as? DrawingDestinationRefusal) == .unsupportedDrawing ? "This drawing is not admitted for plotting." : nil))
        }
        acknowledgeNative(environment, result: result)
      }
    }
    await completeJobSettlement(environment: environment)
    if let stopTask = states[environment]?.stopTask { _ = await stopTask.value }
    if var state = states[environment], state.pending?.id == id {
      state.pending = nil; state.retainedTask = nil; state.dispatchPermission = false; state.stopTask = nil
      if state.active == nil && state.terminal == nil { state.phase = .idle }
      advance(&state); states[environment] = state; _ = publish(state, environment: environment)
    }
    admissionLatch.withLock { $0.task = nil }
  }
  /// Re-entry is only continuation of this runtime's exact retained pending
  /// task. The service has released its short transition before invoking it.
  public func continuePreparedIssuance(pendingID: UUID, binding: DrawingJobIssuance,
    candidate: DrawingRunCandidateReference, authoredWidth: DrawingRunAuthoredWidth? = nil,
    publication: any DrawingJobPublication) async throws {
    let environment = states.first(where: { $0.value.pending?.id == pendingID })?.key ?? .live
    guard let pending = states[environment]?.pending, pending.id == pendingID,
      let initialFacts = pending.initialFacts, let originalPlan = initialFacts.plan,
      let preparedPlot = pending.preparedPlot, let observation = pending.observationPlan,
      preparedPlot.placementID == originalPlan.placementID, preparedPlot.plan.contentHash == originalPlan.plan.contentHash,
      binding.key.request == pending.submission.requestID.rawValue,
      candidate.authoredDrawing == binding.drawing, candidate.matches(originalPlan.program) else { throw DrawingRunEvidenceError.invalidAttemptContext }
    states[environment]?.pending?.binding = binding; states[environment]?.pending?.publication = publication
    states[environment]?.jobPublicationContext = .init(binding: binding, publication: publication)
    states[environment]?.jobSettlementPublished = false
    do {
      guard pendingIsCurrent(pendingID, environment: environment), !(try await publication.cancellationRequested(binding)) else { throw PreparationFailure.cancelled("Stop before raw stage.") }
      let plan = PlotterDrawingRunPlan(draftRevision: originalPlan.identity.draftRevision,
        program: originalPlan.program, placementID: originalPlan.placementID, plan: originalPlan.plan,
        evidenceRole: originalPlan.evidenceRole, paperCoverage: originalPlan.paperCoverage,
        registration: originalPlan.registration, candidate: candidate, materialProfile: originalPlan.materialProfile,
        materialApplicability: originalPlan.materialApplicability, paperStock: originalPlan.paperStock,
        frameStrokeIDs: originalPlan.frameStrokeIDs)
      let body = try proposalBody(plan: plan, facts: initialFacts, prepared: preparedPlot.preparation, observation: observation,
        requestID: pending.submission.requestID.rawValue, authoredWidth: authoredWidth)
      guard pendingIsCurrent(pendingID, environment: environment) else { throw PreparationFailure.cancelled("Stop before proposal publication.") }
      try await requireCurrentPendingFacts(pendingID, environment: environment, expected: initialFacts)
      let proposal = try DrawingRunIssuanceProposal(body: body, binding: binding)
      _ = try await publication.retainProposal(DrawingArtifactCoding.encoder().encode(proposal), for: binding)
      guard pendingIsCurrent(pendingID, environment: environment), !(try await publication.cancellationRequested(binding)) else { throw PreparationFailure.cancelled("Stop before raw stage.") }
      try await requireCurrentPendingFacts(pendingID, environment: environment, expected: initialFacts)
      let staged = try await evidence.stageIssuance(proposal)
      var state = states[environment] ?? SourceState()
      state.stagedIntent = staged.intent; state.phase = .stagingIntent
      if case .newlyStaged = staged.disposition {
        state.active = ActiveRun(runID: staged.intent.runID, requestID: body.requestID, plan: plan,
          capturedEffectFacts: CapturedEffectFacts(initialFacts), preparedPlot: preparedPlot,
          stopCapabilityID: pending.stopCapabilityID,
          cancellationRequested: !pendingIsCurrent(pendingID, environment: environment))
      } else {
        state.evidencePersistence = .intentPublicationIncomplete(runID: staged.intent.runID, detail: "Existing staged attempt requires reconciliation; no dispatch permission was recovered.")
      }
      advance(&state); states[environment] = state; _ = publish(state, environment: environment)
      try await publication.staged(binding, run: staged.intent.runID.rawValue)
      try await facts.retainCandidateForAttempt(staged.intent)
      _ = try await publication.acceptedLink(binding, run: staged.intent.runID.rawValue)
      let cancelled = try await publication.cancellationRequested(binding)
      guard !cancelled else { throw PreparationFailure.cancelled("Stop after accepted link.") }
      try await requireCurrentPendingFacts(pendingID, environment: environment, expected: initialFacts)
      if case .newlyStaged = staged.disposition { states[environment]?.dispatchPermission = true }
    } catch {
      if states[environment]?.stagedIntent?.issuance == binding { throw error }
      do {
        if try await evidence.lookupIssuance(binding) == nil {
          _ = try await publication.refuseBeforeStage(binding, reason: Task.isCancelled || admissionClosed ? .cancelled : ((error as? DrawingDestinationRefusal) ?? .preparationUnavailable))
        }
      } catch { /* Unavailable storage or publication is uncertainty, not absence. */ }
      throw error
    }
  }
  private func proposalBody(plan: PlotterDrawingRunPlan, facts initialFacts: PlotterDrawingRunExternalFacts,
    prepared: DrawingDevicePreparation, observation: DrawingRunObservationPlan, requestID: UUID,
    authoredWidth: DrawingRunAuthoredWidth?) throws -> DrawingRunIntentBody {
    let context = try DrawingRunAttemptContext(program: plan.program, registration: plan.registration,
      materialProfile: plan.materialProfile, materialApplicability: plan.materialApplicability, paperStock: plan.paperStock,
      drawingFeedMMPerMinute: PlotterMotionThroughput.applicationXYFeedMMPerMinute,
      penActuationProfile: initialFacts.penActuationProfile, paper: plan.paperCoverage.paper, candidate: plan.candidate,
      motionRecipe: prepared.motionRecipe, deviceCapture: prepared.capture, authoredWidth: authoredWidth)
    return try .init(requestID: requestID, plan: plan.plan, placementID: plan.placementID, role: plan.evidenceRole,
      context: context, observationPlan: observation, recordedAt: RuntimeTimestamp(monotonicNanoseconds: clock.nowNanoseconds()),
      devicePreparation: prepared)
  }
  private func completeJobSettlement(environment: PlotterEnvironment) async {
    guard let state = states[environment], !state.jobSettlementPublished,
      let context = state.jobPublicationContext,
      let terminal = state.terminal, terminal.record.attemptEvidence?.intent.issuance == context.binding,
      case .persisted = state.evidencePersistence else { return }
    let binding = context.binding, publication = context.publication
    do {
      try await publication.settle(binding, run: terminal.runID.rawValue)
      acknowledgeJobSettlement(binding, run: terminal.runID.rawValue)
    }
    catch {
      guard var current = states[environment], !current.jobSettlementPublished,
        current.jobPublicationContext?.binding == binding,
        current.terminal?.runID == terminal.runID,
        current.terminal?.record.recordID == terminal.record.recordID,
        case .persisted(let recordID, _) = current.evidencePersistence,
        recordID == terminal.record.recordID else { return }
      current.jobPublicationRecoveryOwner = .init(capability: .init(), binding: binding, run: terminal.runID,
        publication: publication, detail: "The run evidence is saved; its job link still needs publication.")
      advance(&current); states[environment] = current; _ = publish(current, environment: environment)
    }
  }
  private func drivePendingStop(_ id: UUID, environment: PlotterEnvironment, force: Bool = false) async {
    guard var state = states[environment], state.pending?.id == id else { return }
    let physicalPhase = state.pending?.stoppingFromPhase ?? state.phase
    if state.pending?.cancellationRequested == false {
      state.pending?.stoppingFromPhase = physicalPhase
      state.pending?.cancellationRequested = true; state.active?.cancellationRequested = true
      state.phase = .stopping
      advance(&state); states[environment] = state; _ = publish(state, environment: environment)
    }
    guard state.active != nil,
      physicalPhase == .positioningForBaseline || physicalPhase == .executingPlan || physicalPhase == .positioningForPostObservation else { return }
    if let prior = state.stopTask {
      _ = await prior.value
      if !force { return }
    }
    guard states[environment]?.pending?.id == id, states[environment]?.active?.runID == state.active?.runID else { return }
    let interpreter = self.interpreter, intent: JogCancelIntent = admissionClosed ? .shutdown : .operatorStop
    let task = Task { await interpreter.requestStop(intent) }
    states[environment]?.stopTask = task
    _ = await task.value
  }
  private func cancelPending(_ pending: PendingRun, environment: PlotterEnvironment) async {
    states[environment]?.retainedTask?.cancel()
    await drivePendingStop(pending.id, environment: environment)
  }
  public func cancelIssuance(_ binding: DrawingJobIssuance) async -> DrawingJobCancellation {
    guard let entry = states.first(where: { $0.value.pending?.binding == binding }), let pending = entry.value.pending else {
      return .init(acknowledged: true, settled: states.values.contains { $0.stagedIntent?.issuance == binding && $0.terminal != nil })
    }
    await cancelPending(pending, environment: entry.key)
    return .init(acknowledged: true, settled: states[entry.key]?.terminal != nil)
  }
  public func acknowledgeJobSettlement(_ binding: DrawingJobIssuance, run: UUID) {
    guard let environment = states.first(where: { $0.value.jobPublicationContext?.binding == binding })?.key,
      var state = states[environment], let terminal = state.terminal,
      terminal.runID.rawValue == run,
      let intent = terminal.record.attemptEvidence?.intent,
      intent.issuance == binding, intent.runID == terminal.runID,
      terminal.record.runID == terminal.runID,
      case .persisted(let recordID, _) = state.evidencePersistence,
      recordID == terminal.record.recordID else { return }
    if let recovery = state.jobPublicationRecoveryOwner {
      guard recovery.binding == binding, recovery.run == terminal.runID else { return }
    }
    guard !state.jobSettlementPublished || state.jobPublicationRecoveryOwner != nil else { return }
    // Only the Library terminal-link acknowledgement changes. Raw publication
    // recovery, immutable attempt evidence and dispatch permission are untouched.
    state.jobSettlementPublished = true; state.jobPublicationRecoveryOwner = nil
    advance(&state); states[environment] = state; _ = publish(state, environment: environment)
  }
  public func lookupIssuance(_ binding: DrawingJobIssuance) async -> DrawingRawIssuanceLookup {
    // A live original continuation may still be between Library reservation
    // and raw stage. Never certify absence across that same-owner window.
    if states.values.contains(where: { state in
      guard let pending = state.pending else { return false }
      return pending.submission.requestID.rawValue == binding.key.request
        && (pending.binding == nil || pending.binding == binding)
    }) { return .unknown }
    do {
      if let receipt = try await evidence.lookupIssuance(binding) {
        try await facts.retainCandidateForAttempt(receipt.intent)
        return .staged(receipt.intent.runID.rawValue, settled: receipt.archive.records.contains { $0.runID == receipt.intent.runID })
      }
      return .absent
    } catch { return .unknown }
  }

  private enum PreparationFailure: Error {
    case ownerRefusal(PlotterDrawingRunReadinessIssue)
    case factRefusal(PreEffectRefusal)
    case cancelled(String)
    case refused(String)
    case ambiguous(String)
  }

  private func run(_ owner: ActiveRun, initialFacts: PlotterDrawingRunExternalFacts) async {
    let environment = initialFacts.environment
    guard let intent = states[environment]?.stagedIntent, intent.runID == owner.runID,
      let observationPlan = intent.observationPlan, let motionRecipe = intent.context.motionRecipe,
      intent.context.deviceCapture == owner.devicePreparation.capture else {
      await finishPreparationFailure(owner, error: DrawingRunEvidenceError.invalidAttemptContext); return
    }
    if let refusal = await preEffectRefusal(for: owner, requiresPenUp: false) {
      await finishPreparationFailure(owner, error: PreparationFailure.refused("Attempt facts changed before preparation: \(refusal.reason)")); return
    }
    setPhase(.normalizingPenUp, owner: owner, environment: environment)
    let penOutcome = await interpreter.normalizePenUp(profile: owner.capturedEffectFacts.penActuationProfile,
      device: owner.devicePreparation.capture)
    guard isCurrent(owner, environment: environment) else { return }
    if admissionClosed || cancellationWasRequested(owner, environment: environment) {
      await finishPreparationFailure(owner, error: PreparationFailure.cancelled("Stop during Pen Up normalization."))
      return
    }
    guard case .commandedAndSettled(command: .raise, commandedState: .up) = penOutcome else {
      let failure: PreparationFailure
      if case .ambiguous = penOutcome { failure = .ambiguous(String(describing: penOutcome)) }
      else { failure = .refused(String(describing: penOutcome)) }
      await finishPreparationFailure(owner, error: failure)
      return
    }

    guard await revalidate(owner, requiringControllerReady: true) else {
      await finishPreparationFailure(owner,
        error: PreparationFailure.refused("Run facts changed after Pen Up normalization."))
      return
    }
    var baselines: [SamePoseFrameSample] = []
    var newestCapture = initialFacts.displayedFrame?.frame.captureNanoseconds ?? 0
    do {
      for pose in observationPlan.poses {
        let settled = try await reachObservationPose(pose.position, owner: owner, phase: .positioningForBaseline)
        guard await revalidate(owner, requiringControllerReady: true) else {
          throw PreparationFailure.cancelled("Stop or stale facts before baseline capture.")
        }
        let captureAfter = max(clock.nowNanoseconds(), newestCapture)
        setPhase(.capturingBaseline, owner: owner, environment: environment)
        let baseline = try await camera.captureFrame(newerThan: captureAfter)
        guard isCurrent(owner, environment: environment) else { return }
        update(owner, environment: environment) { $0.baselineFrame = baseline }
        guard baseline.frame.captureNanoseconds > captureAfter,
          baseline.source == initialFacts.displayedFrame?.source else {
          throw DrawingRunEvidenceError.invalidFramePair
        }
        newestCapture = baseline.frame.captureNanoseconds
        baselines.append(SamePoseFrameSample(displayedFrame: baseline, controllerPosition: settled))
        setPhase(.stagingBaseline, owner: owner, environment: environment)
        _ = try await evidence.installMedia(frame: baseline.frame, source: baseline.source)
        let media = DrawingRunMediaReference(frame: baseline.frame, source: baseline.source,
          controllerPosition: settled, captureAfterNanoseconds: captureAfter)
        update(owner, environment: environment) { $0.baselineMedia.append(media) }
        _ = try await evidence.stageBaseline(runID: owner.runID, media: media)
        guard await revalidate(owner, requiringControllerReady: true) else {
          throw PreparationFailure.cancelled("Stop or stale facts after baseline persistence.")
        }
      }
    } catch {
      await finishPreparationFailure(owner, error: error)
      return
    }

    let request: DrawingPlanRequest
    do {
      request = try DrawingPlanRequest(
        operationID: DrawingPlanOperationID(rawValue: owner.requestID), plan: owner.plan.plan,
        travelFeedMMPerMinute: motionRecipe.policy.travelFeedMMPerMinute,
        drawingFeedMMPerMinute: motionRecipe.policy.drawingFeedMMPerMinute,
        penActuationProfile: owner.capturedEffectFacts.penActuationProfile, motionRecipe: motionRecipe,
        acceptedMovementBounds: owner.capturedEffectFacts.acceptedMovementBounds,
        devicePreparation: owner.devicePreparation)
      guard await revalidate(owner, requiringControllerReady: true) else {
        throw PreparationFailure.cancelled("Stop or stale facts before durable dispatch marker.")
      }
      update(owner, environment: environment) {
        $0.phase = .markingInkDispatchPossible
        // A failed save can be an uncertain acknowledgement of a durable marker.
        $0.inkDispatchPossible = true
        $0.blockedPlanHashes.insert(owner.plan.plan.contentHash)
      }
      _ = try await evidence.markInkDispatchPossible(runID: owner.runID)
      guard await revalidate(owner, requiringControllerReady: true) else {
        throw PreparationFailure.cancelled("Stop or stale facts before plan admission.")
      }
    } catch {
      await finishPreparationFailure(owner, error: error)
      return
    }

    setPhase(.executingPlan, owner: owner, environment: environment)
    let admission = await interpreter.beginDrawingPlan(request,
      checkpointObserver: ProgressObserver(runtime: self, owner: owner))
    let outcome: DrawingPlanOutcome
    let frontier: DrawingRunRequestFrontier
    switch admission {
    case .admitted(let operation):
      // Keep the actual accepted lower owner even when admission returned after
      // Stop/root closure. Cancellation of our waiter never settles this handle.
      states[environment]?.lowerDrawingPlan = operation
      if admissionClosed || Task.isCancelled || cancellationWasRequested(owner, environment: environment),
        let pending = states[environment]?.pending {
        await drivePendingStop(pending.id, environment: environment, force: true)
      }
      frontier = .admitted
      outcome = await operation.outcome()
      if states[environment]?.lowerDrawingPlan?.id == operation.id { states[environment]?.lowerDrawingPlan = nil }
    case .rejected(let rejected): frontier = .validated; outcome = rejected
    }
    guard isCurrent(owner, environment: environment) else { return }
    update(owner, environment: environment) { $0.progress = outcome.progress }
    if admissionClosed || cancellationWasRequested(owner, environment: environment) {
      await preserveAvailableTerminalFrame(owner)
      await finish(owner, frontier: frontier, progress: outcome.progress,
        execution: .cancelled(reason: admissionClosed ? "Application shutdown" : "Operator Stop"),
        evidenceDisposition: .cancelled,
        observation: .notAttempted(.executionCancelledBeforeObservation))
      return
    }
    guard case .completed(_, let completedPosition) = outcome else {
      await preserveAvailableTerminalFrame(owner)
      let mapped = Self.executionDisposition(for: outcome)
      await finish(owner, frontier: frontier, progress: outcome.progress,
        execution: mapped.execution, evidenceDisposition: mapped.evidence,
        observation: Self.notAttempted(for: outcome))
      return
    }

    guard let endpoint = owner.plan.plan.strokes.last?.path.points.last,
      MachinePositionAcceptancePolicy.accepts(completedPosition, target: MachinePosition(point: endpoint)) else {
      await preserveAvailableTerminalFrame(owner)
      await finish(owner, frontier: frontier, progress: outcome.progress,
        execution: .ambiguous(reason: "Completed drawing reported an unexpected final position."),
        evidenceDisposition: .possibleInk, observation: .notAttempted(.executionFailedBeforeObservation))
      return
    }
    // Save the finished drawing at its current position before any optional
    // reveal travel. A photo is useful even if matched-pose analysis is refused.
    // This read-only camera effect never relaxes the motion revalidation below.
    newestCapture = max(newestCapture, states[environment]?.progressFrames.last?.media.frame.captureNanoseconds ?? 0)
    await captureCompletionPhoto(owner, newerThan: newestCapture)
    if let post = states[environment]?.postFrame {
      newestCapture = max(newestCapture, post.frame.captureNanoseconds)
    }
    var results: [SamePoseFrameSample] = []
    do {
      for (index, pose) in observationPlan.poses.enumerated() {
        // This branch exists only after successful, uncancelled execution; every
        // suspension rechecks that the same run still owns safe pen-up travel.
        let settled = try await reachObservationPose(
          pose.position, owner: owner, phase: .positioningForPostObservation)
        guard await revalidate(owner, requiringControllerReady: true) else {
          throw PreparationFailure.cancelled("Stop or stale facts before result capture.")
        }
        let captureAfter = max(clock.nowNanoseconds(), newestCapture)
        setPhase(.capturingPostFrame, owner: owner, environment: environment)
        let post = try await camera.captureFrame(newerThan: captureAfter)
        guard isCurrent(owner, environment: environment) else { return }
        guard post.source == baselines[index].drawingRunDisplayedFrame.source,
          post.frame.cameraConfigurationID == baselines[index].drawingRunDisplayedFrame.frame.cameraConfigurationID
        else { throw DrawingRunEvidenceError.invalidFramePair }
        update(owner, environment: environment) { $0.postFrame = post }
        guard post.frame.captureNanoseconds > captureAfter else {
          // Keep stale available bytes, but never bind them to the settled pose.
          throw DrawingRunEvidenceError.invalidFramePair
        }
        let media = DrawingRunMediaReference(frame: post.frame, source: post.source,
          controllerPosition: settled, captureAfterNanoseconds: captureAfter)
        update(owner, environment: environment) {
          $0.terminalMedia.append(media)
          $0.terminalMediaBytes[media] = post
        }
        // Failure retains exact bytes and reference for publication-only retry.
        _ = try await evidence.installMedia(frame: post.frame, source: post.source)
        newestCapture = post.frame.captureNanoseconds
        results.append(SamePoseFrameSample(displayedFrame: post, controllerPosition: settled))
        guard await revalidate(owner, requiringControllerReady: true) else {
          throw PreparationFailure.cancelled("Stop or stale facts after result capture.")
        }
      }
    } catch {
      await preserveAvailableTerminalFrame(owner)
      update(owner, environment: environment) {
        let detail = String(describing: error)
        $0.missingCoverageReason = $0.missingCoverageReason.map { $0 + " " + detail } ?? detail
      }
      await finish(owner, frontier: frontier, progress: outcome.progress,
        execution: .completed, evidenceDisposition: .visionUnclear,
        observation: .notAttempted(.frameEvidenceUnavailable))
      return
    }

    guard let baseline = baselines.first, let post = results.first else {
      await finish(owner, frontier: frontier, progress: outcome.progress,
        execution: .completed, evidenceDisposition: .visionUnclear,
        observation: .notAttempted(.frameEvidenceUnavailable))
      return
    }
    do {
      let views = try zip(baselines, results).enumerated().map { index, pair in
        try DrawingRunCoverageView(viewID: observationPlan.poses[index].id,
          baseline: pair.0, result: pair.1, registration: owner.plan.registration)
      }
      let intended = try TipApplicabilityEvidencePolicy.project(
        paths: owner.plan.plan.strokes.map(\.path), using: owner.plan.registration)
        .attributableCameraPolylines ?? []
      let coverage = try await DrawingRunMediaCoverage.compose(views: views,
        region: Self.observationRegion(intended, frameWidth: post.drawingRunDisplayedFrame.frame.width,
          frameHeight: post.drawingRunDisplayedFrame.frame.height))
      update(owner, environment: environment) {
        $0.mediaCoverage = coverage
        if coverage.uncoveredMask.contains(true) {
          let detail = "Exact armature/occlusion visibility is unavailable; uncovered pixels remain unknown."
          $0.missingCoverageReason = $0.missingCoverageReason.map { $0 + " " + detail } ?? detail
        }
      }
    } catch {
      update(owner, environment: environment) {
        let detail = "Coverage comparison unavailable: \(error)"
        $0.missingCoverageReason = $0.missingCoverageReason.map { $0 + " " + detail } ?? detail
      }
    }
    let (observation, disposition) = await observePrimaryView(owner,
      baseline: baseline.drawingRunDisplayedFrame, post: post.drawingRunDisplayedFrame,
      observationPosition: baseline.controllerPosition, finalPosition: post.controllerPosition)
    await finish(owner, frontier: frontier, progress: outcome.progress,
      execution: .completed, evidenceDisposition: disposition, observation: observation)
  }

  private func reachObservationPose(_ target: MachinePosition, owner: ActiveRun,
    phase: PlotterDrawingRunPhase) async throws -> MachinePosition {
    if let reason = await revalidationFailure(owner, requiringControllerReady: true) {
      throw PreparationFailure.cancelled("Result positioning unavailable: \(reason)")
    }
    let device = owner.devicePreparation
    guard let current = await interpreter.freshObservationPosition(capability: device.capture.capability) else {
      throw PreparationFailure.cancelled("Fresh settled controller position unavailable for observation travel.")
    }
    guard !admissionClosed, isCurrent(owner, environment: .live),
      !cancellationWasRequested(owner, environment: .live) else {
      throw PreparationFailure.cancelled("Stop before observation travel.")
    }
    guard let request = try device.observationTravel(from: current, to: target) else { return current }
    setPhase(phase, owner: owner, environment: .live)
    guard await revalidate(owner, requiringControllerReady: true) else {
      throw PreparationFailure.cancelled("Stop or stale facts before observation travel.")
    }
    let travel = await interpreter.travelToObservationPosition(request)
    guard isCurrent(owner, environment: .live), !admissionClosed,
      !cancellationWasRequested(owner, environment: .live) else {
      throw PreparationFailure.cancelled("Stop during observation travel.")
    }
    switch travel {
    case .acceptedThenCompleted(let final):
      guard DrawingRegionContainmentPolicy.contains(final.point, in: device.capture.target.acceptedMovementBounds),
        MachinePositionAcceptancePolicy.accepts(final, target: target) else {
        throw PreparationFailure.ambiguous("Observation travel settled outside the accepted movement bounds or target tolerance.")
      }
      return final
    case .cancelled: throw PreparationFailure.cancelled("Observation travel cancelled.")
    case .refused(let reason): throw PreparationFailure.refused(String(describing: reason))
    case .ambiguous(let reason): throw PreparationFailure.ambiguous(String(describing: reason))
    }
  }

  private func finishPreparationFailure(_ owner: ActiveRun, error: any Error) async {
    if states[.live]?.inkDispatchPossible == true { await preserveAvailableTerminalFrame(owner) }
    update(owner, environment: .live) { $0.missingCoverageReason = String(describing: error) }
    let execution: DrawingRunExecutionDisposition
    let disposition: BorderValidationEvidenceDisposition
    switch error {
    case PreparationFailure.cancelled(let detail): execution = .cancelled(reason: detail); disposition = .cancelled
    case PreparationFailure.ambiguous(let detail): execution = .ambiguous(reason: detail); disposition = .ambiguous
    default: execution = .refused(reason: String(describing: error)); disposition = .refused
    }
    await finishBeforePlan(owner, execution: execution, evidenceDisposition: disposition,
      observation: disposition == .refused ? .notAttempted(.requestRefused) : .notAttempted(.frameEvidenceUnavailable))
  }

  private func observePrimaryView(
    _ owner: ActiveRun, baseline: DisplayedFrame, post: DisplayedFrame,
    observationPosition: MachinePosition, finalPosition: MachinePosition
  ) async -> (DrawingRunObservationOutcome, BorderValidationEvidenceDisposition) {
    let environment = PlotterEnvironment.live
    let observation: DrawingRunObservationOutcome
    let evidenceDisposition: BorderValidationEvidenceDisposition
    do {
      let projection = try TipApplicabilityEvidencePolicy.project(
        paths: owner.plan.plan.strokes.map(\.path),
        using: owner.plan.registration
      )
      guard let intended = projection.attributableCameraPolylines else {
        return (.notAttempted(.projectionOutsideTipApplicability), .nonAttributable)
      }
      guard await revalidate(owner, requiringControllerReady: false) else {
        return (.notAttempted(.frameEvidenceUnavailable), .visionUnclear)
      }
      setPhase(.observingInk, owner: owner, environment: environment)
      let framePair = try DrawingObservationFramePair(
        source: post.source,
        baseline: ExactFrameProvenance(frame: baseline.frame),
        post: ExactFrameProvenance(frame: post.frame)
      )
      let result = await vision.observePlannedDrawingInk(
        PlannedDrawingObservationRequest(
          frames: framePair,
          localPreDrawingBaseline: SamePoseFrameSample(
            displayedFrame: baseline,
            controllerPosition: observationPosition
          ),
          postDrawing: SamePoseFrameSample(
            displayedFrame: post,
            controllerPosition: finalPosition
          ),
          region: Self.observationRegion(
            intended,
            frameWidth: post.frame.width,
            frameHeight: post.frame.height
          ),
          intendedCameraPolylines: intended,
          thresholds: InkPixelThresholds(minimumLuminanceDecrease: 20),
          controllerPositionToleranceMM: MachinePositionAcceptancePolicy.toleranceMM,
          alignmentSearchRadiusPixels: 8,
          maximumAlignmentShiftPixels: 4,
          maximumBackgroundMeanAbsoluteDifference: 12,
          observerRevision: try AlgorithmRevisionEvidence(
            component: "planned-drawing-observer",
            revision: VisionWorker.plannedDrawingObserverRevision
          ),
          additionalAlgorithmRevisions: [
            try AlgorithmRevisionEvidence(
              component: "drawing-plan-runner",
              revision: "checkpointed-multistroke-v1"
            )
          ]
        )
      )
      guard !admissionClosed, isCurrent(owner, environment: environment) else {
        return (.notAttempted(.frameEvidenceUnavailable), .visionUnclear)
      }
      switch result {
      case .observed(let value):
        update(owner, environment: environment) { state in
          state.presentationObservation = value
        }
        if owner.plan.evidenceRole != .ordinaryDrawing,
          value.evidence.residual == nil
        {
          observation = .rejected(try DrawingObservationRejection(
            frames: value.evidence.frames,
            reason: .correspondenceUnavailable,
            algorithmRevisions: value.evidence.algorithmRevisions
          ))
          evidenceDisposition = .visionUnclear
        } else {
          observation = .observed(value.evidence)
          evidenceDisposition = .attributable
        }
      case .rejected(let rejection):
        observation = .rejected(rejection)
        evidenceDisposition = .visionUnclear
      }
    } catch {
      observation = .notAttempted(.frameEvidenceUnavailable)
      evidenceDisposition = .visionUnclear
    }
    return (observation, evidenceDisposition)
  }

  private func finishBeforePlan(
    _ owner: ActiveRun,
    execution: DrawingRunExecutionDisposition,
    evidenceDisposition: BorderValidationEvidenceDisposition,
    observation: DrawingRunObservationOutcome
  ) async {
    await finish(
      owner,
      frontier: .validated,
      progress: nil,
      execution: execution,
      evidenceDisposition: evidenceDisposition,
      observation: observation
    )
  }

  private func finish(
    _ owner: ActiveRun,
    frontier: DrawingRunRequestFrontier,
    progress: DrawingPlanProgressSnapshot?,
    execution: DrawingRunExecutionDisposition,
    evidenceDisposition: BorderValidationEvidenceDisposition,
    observation: DrawingRunObservationOutcome
  ) async {
    let environment = PlotterEnvironment.live
    guard isCurrent(owner, environment: environment) else { return }
    if let post = states[environment]?.postFrame {
      let available = DrawingRunMediaReference(frame: post.frame, source: post.source)
      let reference = states[environment]?.terminalMedia.first(where: {
        $0.frame == available.frame && $0.source == available.source
      }) ?? available
      update(owner, environment: environment) {
        if !$0.terminalMedia.contains(reference) { $0.terminalMedia.append(reference) }
        $0.terminalMediaBytes[reference] = post
      }
    }
    let stopped = admissionClosed || cancellationWasRequested(owner, environment: environment)
    let execution = stopped
      ? DrawingRunExecutionDisposition.cancelled(reason: admissionClosed ? "Application shutdown" : "Operator Stop")
      : execution
    let evidenceDisposition = stopped ? BorderValidationEvidenceDisposition.cancelled : evidenceDisposition
    let observation = stopped
      ? DrawingRunObservationOutcome.notAttempted(.executionCancelledBeforeObservation) : observation
    do {
      let record = try makeRecord(
        owner: owner,
        frontier: frontier,
        progress: progress,
        execution: execution,
        evidenceDisposition: evidenceDisposition,
        observation: observation
      )
      update(owner, environment: environment) { state in
        state.phase = .appendingEvidence
        state.observation = observation
        state.pendingRecord = record
        state.evidencePersistence = .appending(record.recordID)
        state.noRedraw = (progress?.commandedStrokeCount ?? 0 > 0 || state.inkDispatchPossible)
          ? .planMayContainInk(runID: owner.runID, planIdentity: owner.plan.identity)
          : .newPlanRequired(runID: owner.runID, planIdentity: owner.plan.identity)
      }
      await append(record, owner: owner, proposed: Self.terminalDisposition(
        execution: execution,
        evidence: evidenceDisposition
      ))
    } catch {
      // Preserve the durable attempt and explicit diagnostic when a terminal
      // record cannot be constructed. There is no fabricated successful record
      // and no new-run admission from this incomplete publication state.
      update(owner, environment: environment) { state in
        state.phase = .terminal
        state.active = nil
        state.evidencePersistence = .intentPublicationIncomplete(runID: owner.runID,
          detail: "Terminal evidence construction failed; retained attempt requires recovery: \(error)")
        state.noRedraw = state.inkDispatchPossible || (progress?.commandedStrokeCount ?? 0) > 0
          ? .planMayContainInk(runID: owner.runID, planIdentity: owner.plan.identity)
          : .newPlanRequired(runID: owner.runID, planIdentity: owner.plan.identity)
      }
    }
  }

  private func append(
    _ record: DrawingRunEvidenceRecord,
    owner: ActiveRun,
    proposed: PlotterDrawingRunTerminalDisposition
  ) async {
    let environment = PlotterEnvironment.live
    // Closing admission cannot cancel publication owned by this exact run.
    // Shutdown joins its durable terminal append before quiescence is released.
    do {
      let archive = try await appendExactEvidence(record)
      guard isCurrent(owner, environment: environment) else { return }
      update(owner, environment: environment) { state in
        state.blockedPlanIntents = archive.attempts.filter {
          !archive.confirmedNoInkRunIDs.contains($0.intent.runID) && $0.intent.context.paper == record.paper && $0.inkDispatchPossible
        }.map(\.intent)
        let markedRuns = Set(state.blockedPlanIntents.map(\.runID))
        state.blockedPlanRecords = archive.records.filter {
          !archive.confirmedNoInkRunIDs.contains($0.runID) && $0.paper == record.paper && ($0.executionFrontiers.commandedStrokeCount > 0 || markedRuns.contains($0.runID))
        }
        state.blockedPlanHashes.formUnion(state.blockedPlanRecords.map(\.plan.contentHash))
        state.phase = .terminal
        state.active = nil
        state.pendingRecord = nil
        state.terminalMediaBytes = [:]
        state.evidencePersistence = .persisted(
          recordID: record.recordID,
          archiveRevision: archive.revision
        )
        state.terminal = PlotterDrawingRunTerminal(
          runID: owner.runID,
          planIdentity: owner.plan.identity,
          disposition: proposed,
          record: record
        )
        if let post = state.postFrame {
          state.review = .available(
            runID: owner.runID,
            frame: post.plotterExactFrameReference
          )
        }
      }
    } catch {
      guard isCurrent(owner, environment: environment) else { return }
      let recoveryID = PlotterDrawingRunPublicationRecoveryCapabilityID()
      update(owner, environment: environment) { state in
        state.phase = .terminal
        state.active = nil
        state.pendingRecord = record
        state.evidencePersistence = .failed(
          recordID: record.recordID,
          recoveryCapabilityID: recoveryID,
          detail: String(describing: error)
        )
        state.terminal = PlotterDrawingRunTerminal(
          runID: owner.runID,
          planIdentity: owner.plan.identity,
          disposition: .publicationIncomplete,
          record: record
        )
        if let post = state.postFrame {
          state.review = .available(
            runID: owner.runID,
            frame: post.plotterExactFrameReference
          )
        }
      }
    }
  }

  /// Replays only idempotent persistence, never controller or camera work.
  /// A save acknowledgement can fail after installation; retain and retry the
  /// exact intent/baseline identities before sealing the immutable terminal.
  private func appendExactEvidence(_ record: DrawingRunEvidenceRecord) async throws -> DrawingRunEvidenceArchive {
    if let attempt = record.attemptEvidence {
      // Raw bytes remain owned by this run even while active == nil during
      // publication recovery. Installation has no capture or motion authority.
      let retainedBytes = states[.live]?.terminalMediaBytes ?? [:]
      for reference in attempt.progressFrames.map(\.media) + attempt.terminalFrames {
        if let frame = retainedBytes[reference] {
          _ = try await evidence.installMedia(frame: frame.frame, source: frame.source)
        }
      }
      if let binding = attempt.intent.issuance {
        // Publication can only recover the already staged canonical attempt.
        // Staging here could allocate a new RunID after a lost acknowledgement.
        guard let receipt = try await evidence.lookupIssuance(binding),
          receipt.intent == attempt.intent
        else { throw DrawingRunEvidenceError.invalidAttemptContext }
      } else {
        _ = try await evidence.stageIntent(attempt.intent)
      }
      for baseline in attempt.baselines {
        _ = try await evidence.stageBaseline(runID: record.runID, media: baseline)
      }
      for frame in attempt.progressFrames {
        _ = try await evidence.stageProgressFrame(runID: record.runID, frame: frame)
      }
    }
    return try await evidence.append(record)
  }

  private func stop(
    _ submission: PlotterDrawingRunSubmission,
    capabilityID: PlotterDrawingRunStopCapabilityID,
    state initialState: SourceState
  ) async -> PlotterDrawingRunSubmissionResult {
    let environment = submission.projection.environment
    guard var active = initialState.active,
      active.stopCapabilityID == capabilityID
    else {
      return refuse(
        submission,
        state: initialState,
        owner: Authority.run,
        reason: .stopCapabilityMismatch,
        remedy: .useExactStopCapability
      )
    }
    var state = initialState
    active.cancellationRequested = true
    state.active = active
    advance(&state)
    states[environment] = state
    _ = publish(state, environment: environment)
    if state.phase == .positioningForBaseline || state.phase == .executingPlan
        || state.phase == .positioningForPostObservation {
      _ = await interpreter.requestStop(.operatorStop)
    }
    return PlotterDrawingRunSubmissionResult(
      disposition: .applied,
      snapshot: snapshot(states[environment] ?? state, environment: environment)
    )
  }

  private func changeReview(
    _ submission: PlotterDrawingRunSubmission,
    runID: RunID,
    pin: Bool,
    state initialState: SourceState
  ) -> PlotterDrawingRunSubmissionResult {
    let environment = submission.projection.environment
    if case .appending = initialState.evidencePersistence {
      return refuse(
        submission,
        state: initialState,
        owner: Authority.evidence,
        reason: .evidencePublicationInProgress,
        remedy: .waitForEvidencePublication
      )
    }
    guard let terminal = initialState.terminal, terminal.runID == runID,
      let post = initialState.postFrame
    else {
      return refuse(
        submission,
        state: initialState,
        owner: Authority.run,
        reason: .reviewUnavailable,
        remedy: .retainExactPostFrame
      )
    }
    var state = initialState
    state.review = pin
      ? .pinned(runID: runID, frame: post.plotterExactFrameReference)
      : .available(runID: runID, frame: post.plotterExactFrameReference)
    advance(&state)
    states[environment] = state
    _ = publish(state, environment: environment)
    return PlotterDrawingRunSubmissionResult(
      disposition: .applied,
      snapshot: snapshot(state, environment: environment)
    )
  }

  private func confirmNoInkAndPrepareRetry(
    _ submission: PlotterDrawingRunSubmission, runID: RunID,
    facts currentFacts: PlotterDrawingRunExternalFacts, state initial: SourceState
  ) async -> PlotterDrawingRunSubmissionResult {
    let environment = submission.projection.environment
    if initial.active != nil || initial.pending != nil || initial.retainedTask != nil {
      return refuse(submission, state: initial, owner: Authority.run,
        reason: .activeRunOwnsWorkflow, remedy: .waitForActiveRun)
    }
    if initial.jobPublicationRecoveryOwner != nil {
      return refuse(submission, state: initial, owner: Authority.evidence,
        reason: .evidencePublicationInProgress, remedy: .retryEvidencePublication)
    }
    guard let terminal = initial.terminal, terminal.runID == runID,
      terminal.record.allowsNoInkConfirmation,
      terminal.record.paper == currentFacts.plan?.paperCoverage.paper,
      case .persisted = initial.evidencePersistence else {
      return refuse(submission, state: initial, owner: Authority.run,
        reason: .runIdentityMismatch, remedy: .useExactRunIdentity)
    }
    var state = initial
    state.confirmingNoInk = true
    state.evidencePersistence = .appending(terminal.record.recordID)
    advance(&state)
    states[environment] = state
    _ = publish(state, environment: environment)
    let controller = await interpreter.snapshot()
    state = states[environment] ?? state
    guard !admissionClosed, state.terminal?.runID == runID,
      Self.controllerIsReady(controller) else {
      state.confirmingNoInk = false
      state.evidencePersistence = initial.evidencePersistence
      states[environment] = state
      return refuse(submission, state: state, owner: Authority.interpreter,
        reason: .controllerUnavailable, remedy: .restoreControllerReadiness,
        detail: "Wait for the controller to settle Idle with Pen Up before preparing this drawing again.")
    }
    do {
      let archive = try await evidence.confirmNoInk(.init(runID: runID))
      state = states[environment] ?? state
      state.confirmingNoInk = false
      state.evidencePersistence = initial.evidencePersistence
      states[environment] = state
      // Rebuild from all retained attempts; another run at the same geometry
      // must continue to block a retry. The original records remain immutable.
      _ = restoreNoRedrawTruth(from: archive, paper: terminal.record.paper, environment: environment)
      state = states[environment] ?? state
      guard !admissionClosed, state.terminal?.runID == runID else {
        return refuse(submission, state: state, owner: Authority.run,
          reason: .admissionClosed, remedy: .restartApplication)
      }
      return beginNewRun(submission, runID: runID, state: state)
    } catch {
      state = states[environment] ?? state
      state.confirmingNoInk = false
      state.evidencePersistence = initial.evidencePersistence
      states[environment] = state
      return refuse(submission, state: state, owner: Authority.evidence,
        reason: .evidenceArchiveUnavailable, remedy: .restoreEvidenceArchive,
        detail: "The no-ink confirmation could not be saved. The original attempt is retained. Restore evidence storage and retry. \(error)")
    }
  }

  /// Metadata-only completion of an already committed paper replacement.
  /// The retained artifact/reset effect verifies durability before calling;
  /// ordinary public admission remains closed throughout shutdown.
  package func completeCommittedPaperReplacement(_ submission: PlotterDrawingRunSubmission,
    transition: PaperReplacementTransition) -> PlotterDrawingRunSubmissionResult {
    let environment = submission.projection.environment
    let state = states[environment] ?? SourceState()
    guard environment == .live, submission.projection == projection(state, environment: environment),
      case .beginNewRun(let runID) = submission.intent,
      let terminal = state.terminal, terminal.runID == runID,
      terminal.record.paper == transition.previous,
      transition.current.instance != transition.previous.instance,
      !state.confirmingNoInk, state.publicationRecoveryOwner == nil
    else {
      return refuse(submission, state: state, owner: Authority.run,
        reason: .runIdentityMismatch, remedy: .useExactRunIdentity)
    }
    // Existing handoff guards retain every active/pending task and failed raw
    // or job publication owner. This path cannot stage, mint permission or run.
    return beginNewRun(submission, runID: runID, state: state)
  }

  private func beginNewRun(
    _ submission: PlotterDrawingRunSubmission,
    runID: RunID,
    state initialState: SourceState
  ) -> PlotterDrawingRunSubmissionResult {
    let environment = submission.projection.environment
    if initialState.active != nil || initialState.pending != nil || initialState.retainedTask != nil {
      return refuse(submission, state: initialState, owner: Authority.run,
        reason: .activeRunOwnsWorkflow, remedy: .waitForActiveRun)
    }
    if initialState.jobPublicationRecoveryOwner != nil {
      return refuse(submission, state: initialState, owner: Authority.evidence,
        reason: .evidencePublicationInProgress, remedy: .retryEvidencePublication)
    }
    if case .appending = initialState.evidencePersistence {
      return refuse(
        submission,
        state: initialState,
        owner: Authority.evidence,
        reason: .evidencePublicationInProgress,
        remedy: .waitForEvidencePublication
      )
    }
    guard initialState.active == nil,
      let terminal = initialState.terminal,
      terminal.runID == runID
    else {
      return refuse(
        submission,
        state: initialState,
        owner: Authority.run,
        reason: .runIdentityMismatch,
        remedy: .useExactRunIdentity
      )
    }
    if case .failed = initialState.evidencePersistence {
      return refuse(
        submission,
        state: initialState,
        owner: Authority.evidence,
        reason: .terminalRequiresNewRunHandoff,
        remedy: .retryEvidencePublication
      )
    }
    var state = initialState
    state.phase = .idle
    state.terminal = nil
    state.readiness = .synchronizing
    state.baselineFrame = nil
    state.postFrame = nil
    state.observation = nil
    state.presentationObservation = nil
    state.progress = nil
    state.evidencePersistence = .none
    state.pendingRecord = nil
    state.review = .livePreview
    state.noRedraw = .clear
    advance(&state)
    states[environment] = state
    _ = publish(state, environment: environment)
    return PlotterDrawingRunSubmissionResult(
      disposition: .applied,
      snapshot: snapshot(state, environment: environment)
    )
  }

  private func recoverPublication(
    _ submission: PlotterDrawingRunSubmission,
    capabilityID: PlotterDrawingRunPublicationRecoveryCapabilityID,
    state initialState: SourceState
  ) async -> PlotterDrawingRunSubmissionResult {
    let environment = submission.projection.environment
    if let recovery = initialState.jobPublicationRecoveryOwner, recovery.capability == capabilityID {
      do {
        guard let receipt = try await evidence.lookupIssuance(recovery.binding), receipt.intent.runID == recovery.run else {
          throw DrawingRunEvidenceError.invalidAttemptContext
        }
        try await facts.retainCandidateForAttempt(receipt.intent)
        _ = try await recovery.publication.acceptedLink(recovery.binding, run: recovery.run.rawValue)
        try await recovery.publication.settle(recovery.binding, run: recovery.run.rawValue)
        var state = states[environment] ?? initialState
        guard state.jobPublicationRecoveryOwner?.capability == capabilityID else {
          return refuse(submission, state: state, owner: Authority.evidence, reason: .publicationRecoveryMismatch, remedy: .retryEvidencePublication)
        }
        state.jobPublicationRecoveryOwner = nil; state.jobSettlementPublished = true
        advance(&state); states[environment] = state; let value = publish(state, environment: environment)
        return .init(disposition: .applied, snapshot: value)
      } catch {
        return refuse(submission, state: states[environment] ?? initialState, owner: Authority.evidence,
          reason: .evidencePublicationInProgress, remedy: .retryEvidencePublication,
          detail: "The run job link still needs publication. No drawing was reissued.")
      }
    }
    guard case .failed(_, let currentCapabilityID, _) = initialState.evidencePersistence,
      currentCapabilityID == capabilityID,
      let record = initialState.pendingRecord,
      let terminal = initialState.terminal,
      initialState.publicationRecoveryOwner == nil
    else {
      return refuse(
        submission,
        state: initialState,
        owner: Authority.evidence,
        reason: .publicationRecoveryMismatch,
        remedy: .retryEvidencePublication
      )
    }
    var state = initialState
    let recoveryOwner = PublicationRecoveryOwner(
      capabilityID: capabilityID,
      recordID: record.recordID,
      runID: terminal.runID
    )
    state.phase = .appendingEvidence
    state.evidencePersistence = .appending(record.recordID)
    state.publicationRecoveryOwner = recoveryOwner
    advance(&state)
    states[environment] = state
    _ = publish(state, environment: environment)
    do {
      guard !admissionClosed else {
        state.phase = .terminal
        state.evidencePersistence = .failed(
          recordID: record.recordID,
          recoveryCapabilityID: capabilityID,
          detail: "Application shutdown closed drawing evidence publication."
        )
        state.publicationRecoveryOwner = nil
        advance(&state)
        states[environment] = state
        _ = publish(state, environment: environment)
        return PlotterDrawingRunSubmissionResult(
          disposition: .applied,
          snapshot: snapshot(state, environment: environment)
        )
      }
      let archive = try await appendExactEvidence(record)
      state = states[environment] ?? state
      guard publicationRecoveryIsCurrent(recoveryOwner, state: state) else {
        return refuse(
          submission,
          state: state,
          owner: Authority.evidence,
          reason: .publicationRecoveryMismatch,
          remedy: .retryEvidencePublication
        )
      }
      state.blockedPlanIntents = archive.attempts.filter {
        !archive.confirmedNoInkRunIDs.contains($0.intent.runID) && $0.intent.context.paper == record.paper && $0.inkDispatchPossible
      }.map(\.intent)
      let markedRuns = Set(state.blockedPlanIntents.map(\.runID))
      state.blockedPlanRecords = archive.records.filter {
        !archive.confirmedNoInkRunIDs.contains($0.runID) && $0.paper == record.paper && ($0.executionFrontiers.commandedStrokeCount > 0 || markedRuns.contains($0.runID))
      }
      state.blockedPlanHashes.formUnion(state.blockedPlanRecords.map(\.plan.contentHash))
      state.phase = .terminal
      state.pendingRecord = nil
      state.terminalMediaBytes = [:]
      state.evidencePersistence = .persisted(
        recordID: record.recordID,
        archiveRevision: archive.revision
      )
      state.publicationRecoveryOwner = nil
      state.terminal = PlotterDrawingRunTerminal(
        runID: terminal.runID,
        planIdentity: terminal.planIdentity,
        disposition: Self.terminalDisposition(
          execution: record.executionDisposition,
          evidence: record.evidenceDisposition
        ),
        record: record
      )
      advance(&state)
      states[environment] = state
      _ = publish(state, environment: environment)
      return PlotterDrawingRunSubmissionResult(
        disposition: .applied,
        snapshot: snapshot(state, environment: environment)
      )
    } catch {
      state = states[environment] ?? state
      guard publicationRecoveryIsCurrent(recoveryOwner, state: state) else {
        return refuse(
          submission,
          state: state,
          owner: Authority.evidence,
          reason: .publicationRecoveryMismatch,
          remedy: .retryEvidencePublication
        )
      }
      state.phase = .terminal
      state.evidencePersistence = .failed(
        recordID: record.recordID,
        recoveryCapabilityID: capabilityID,
        detail: String(describing: error)
      )
      state.publicationRecoveryOwner = nil
      advance(&state)
      states[environment] = state
      _ = publish(state, environment: environment)
      return PlotterDrawingRunSubmissionResult(
        disposition: .applied,
        snapshot: snapshot(state, environment: environment)
      )
    }
  }

  private func publicationRecoveryIsCurrent(
    _ owner: PublicationRecoveryOwner,
    state: SourceState
  ) -> Bool {
    guard state.publicationRecoveryOwner == owner,
      state.pendingRecord?.recordID == owner.recordID,
      state.terminal?.runID == owner.runID,
      case .appending(let recordID) = state.evidencePersistence
    else { return false }
    return recordID == owner.recordID
  }

  private func preEffectRefusal(
    for owner: ActiveRun,
    requiresPenUp: Bool = true
  ) async -> PreEffectRefusal? {
    let firstFacts = await readFacts(for: .live)
    if let refusal = effectFactRefusal(owner: owner, current: firstFacts) {
      return refusal
    }
    guard !admissionClosed,
      isCurrent(owner, environment: .live),
      !cancellationWasRequested(owner, environment: .live)
    else {
      return PreEffectRefusal(
        owner: Authority.run,
        reason: admissionClosed ? .admissionClosed : .activeRunOwnsWorkflow,
        remedy: admissionClosed ? .restartApplication : .waitForActiveRun
      )
    }

    let interpreterSnapshot = await interpreter.snapshot()
    let currentFacts = await readFacts(for: .live)
    if let refusal = effectFactRefusal(owner: owner, current: currentFacts) {
      return refusal
    }
    guard !admissionClosed,
      isCurrent(owner, environment: .live),
      !cancellationWasRequested(owner, environment: .live)
    else {
      return PreEffectRefusal(
        owner: Authority.run,
        reason: admissionClosed ? .admissionClosed : .activeRunOwnsWorkflow,
        remedy: admissionClosed ? .restartApplication : .waitForActiveRun
      )
    }
    guard owner.devicePreparation.isCurrent(interpreterSnapshot?.machine) else {
      return PreEffectRefusal(owner: Authority.interpreter, reason: .drawingDeviceAdmissionRefused,
        remedy: .restoreControllerReadiness)
    }
    guard Self.controllerIsReady(interpreterSnapshot, requiresPenUp: requiresPenUp) else {
      return PreEffectRefusal(
        owner: Authority.interpreter,
        reason: .controllerUnavailable,
        remedy: .restoreControllerReadiness
      )
    }
    return nil
  }

  private func effectFactRefusal(
    owner: ActiveRun,
    current: PlotterDrawingRunExternalFacts
  ) -> PreEffectRefusal? {
    effectFactRefusal(captured: owner.capturedEffectFacts, current: current)
  }

  private func effectFactRefusal(captured: CapturedEffectFacts,
    current: PlotterDrawingRunExternalFacts) -> PreEffectRefusal? {
    if current.environment != captured.environment {
      return PreEffectRefusal(
        owner: Authority.run,
        reason: .effectEnvironmentChanged,
        remedy: .useCurrentProjection
      )
    }
    if current.physicalPositionUnavailableReason != nil {
      return PreEffectRefusal(owner: Authority.learning,
        reason: .physicalPositionUnverified, remedy: .reestablishPositionFromCamera)
    }
    if current.interactiveLearningIsComplete != captured.interactiveLearningIsComplete {
      return PreEffectRefusal(
        owner: Authority.learning,
        reason: .learningIncomplete,
        remedy: .restoreLearningAuthority
      )
    }
    if current.plan != captured.plan || current.acceptedMovementBounds != captured.acceptedMovementBounds {
      return PreEffectRefusal(
        owner: Authority.draft,
        reason: .exactPlanChanged,
        remedy: .reviewExactPlan
      )
    }
    if current.paperCoverageIsCurrent != captured.paperCoverageIsCurrent {
      return PreEffectRefusal(
        owner: Authority.paper,
        reason: .paperCoverageNotCurrent,
        remedy: .assertCurrentPaperCoverage
      )
    }
    if current.penActuationProfile != captured.penActuationProfile {
      return PreEffectRefusal(
        owner: Authority.interpreter,
        reason: .penActuationProfileChanged,
        remedy: .reviewPenActuationProfile
      )
    }
    return nil
  }

  private func revalidate(_ owner: ActiveRun, requiringControllerReady: Bool) async -> Bool {
    await revalidationFailure(owner, requiringControllerReady: requiringControllerReady) == nil
  }

  private func revalidationFailure(_ owner: ActiveRun, requiringControllerReady: Bool) async -> String? {
    let current = await readFacts(for: .live)
    guard !admissionClosed, isCurrent(owner, environment: .live),
      !cancellationWasRequested(owner, environment: .live) else { return "Run stopped or superseded." }
    let actualInterpreter = await interpreter.snapshot()
    let settledFacts = await readFacts(for: .live)
    guard !admissionClosed, isCurrent(owner, environment: .live),
      !cancellationWasRequested(owner, environment: .live) else { return "Run stopped or superseded." }
    for value in [current, settledFacts] {
      if let reason = value.physicalPositionUnavailableReason { return reason }
      if let change = effectFactRefusal(owner: owner, current: value) {
        switch change.reason {
        case .effectEnvironmentChanged: return "The active camera/controller environment changed."
        case .learningIncomplete: return "Accepted Learning changed during the drawing."
        case .exactPlanChanged: return "The drawing plan or accepted movement bounds changed."
        case .paperCoverageNotCurrent: return "The current sheet no longer has matching paper coverage."
        case .penActuationProfileChanged: return "The Pen Up/Down profile changed during the drawing."
        default: return "The run's required context is no longer current."
        }
      }
    }
    guard owner.devicePreparation.isCurrent(actualInterpreter?.machine) else {
      return "The controller configuration changed since drawing preparation."
    }
    return requiringControllerReady ? Self.controllerReadinessDetail(actualInterpreter, requiresPenUp: true) : nil
  }

  private struct ProgressObserver: DrawingPlanCheckpointObserver {
    weak var runtime: PlotterDrawingRunRuntime?
    let owner: ActiveRun
    func reachedCheckpoint(_ progress: DrawingPlanProgressSnapshot, position: MachinePosition) async {
      await runtime?.captureProgressPhoto(owner, progress: progress, position: position)
    }
  }

  private func captureProgressPhoto(_ owner: ActiveRun,
    progress: DrawingPlanProgressSnapshot, position: MachinePosition) async {
    guard !admissionClosed, isCurrent(owner, environment: .live),
      !cancellationWasRequested(owner, environment: .live) else { return }
    // Publish every settled stroke, independently of the sparse photo schedule.
    update(owner, environment: .live) { $0.progress = progress }
    let count = progress.completedStrokeIDs.count
    guard DrawingRunProgressFrame.checkpointCounts(plannedStrokeCount: owner.plan.plan.strokes.count).contains(count),
      !admissionClosed, isCurrent(owner, environment: .live),
      !cancellationWasRequested(owner, environment: .live),
      states[.live]?.progressFrames.contains(where: { $0.progress.completedStrokeIDs.count == count }) != true,
      let intent = states[.live]?.stagedIntent else { return }
    let baselines = states[.live]?.baselineMedia ?? []
    let previous = states[.live]?.progressFrames ?? []
    let boundary = max(clock.nowNanoseconds(), previous.last?.media.frame.captureNanoseconds
      ?? baselines.map { $0.frame.captureNanoseconds }.max() ?? 0)
    // Phase remains executingPlan: Stop must reach the interpreter while its
    // one plan operation waits at this pen-up checkpoint.
    do {
      let captured = try await camera.captureFrame(newerThan: boundary)
      guard isCurrent(owner, environment: .live) else { return }
      let sealed = await Self.sealPhoto(captured)
      guard isCurrent(owner, environment: .live) else { return }
      let media = DrawingRunMediaReference(frame: sealed.frame, source: sealed.source,
        controllerPosition: position, captureAfterNanoseconds: boundary)
      let frame = DrawingRunProgressFrame(media: media, progress: progress)
      try DrawingRunProgressFrame.validate(previous + [frame], intent: intent, baselines: baselines)
      update(owner, environment: .live) {
        $0.progress = progress
        $0.progressFrames.append(frame)
        $0.terminalMediaBytes[media] = sealed
      }
      // Persist references immediately, not just at terminal append. If an
      // earlier save failed, preserve ordering by retrying its exact bytes first.
      for retained in states[.live]?.progressFrames ?? [] {
        if let bytes = states[.live]?.terminalMediaBytes[retained.media] {
          _ = try await evidence.installMedia(frame: bytes.frame, source: bytes.source)
        }
        _ = try await evidence.stageProgressFrame(runID: owner.runID, frame: retained)
      }
    } catch {
      update(owner, environment: .live) {
        let detail = "Progress photo after \(count) strokes: \(error)"
        $0.missingCoverageReason = $0.missingCoverageReason.map { $0 + " " + detail } ?? detail
      }
    }
  }

  private func captureCompletionPhoto(_ owner: ActiveRun, newerThan newestCapture: UInt64) async {
    guard !admissionClosed, isCurrent(owner, environment: .live),
      !cancellationWasRequested(owner, environment: .live) else { return }
    let boundary = max(clock.nowNanoseconds(), newestCapture)
    setPhase(.capturingPostFrame, owner: owner, environment: .live)
    do {
      let frame = try await camera.captureFrame(newerThan: boundary)
      guard isCurrent(owner, environment: .live) else { return }
      guard frame.source == owner.plan.paperCoverage.source,
        frame.frame.cameraConfigurationID == (states[.live]?.baselineFrame?.frame.cameraConfigurationID
          ?? owner.plan.paperCoverage.frame.cameraConfigurationID),
        frame.frame.captureNanoseconds > boundary else { throw DrawingRunEvidenceError.invalidFramePair }
      let sealed = await Self.sealPhoto(frame)
      guard isCurrent(owner, environment: .live) else { return }
      // No pose or matched visibility is asserted by this completion photograph.
      let media = DrawingRunMediaReference(frame: sealed.frame, source: sealed.source,
        completionCaptureAfterNanoseconds: boundary)
      update(owner, environment: .live) {
        $0.postFrame = sealed
        $0.terminalMedia.append(media)
        $0.terminalMediaBytes[media] = sealed
      }
      _ = try await evidence.installMedia(frame: sealed.frame, source: sealed.source)
    } catch {
      update(owner, environment: .live) {
        let detail = "Completion photo: \(error)"
        $0.missingCoverageReason = $0.missingCoverageReason.map { $0 + " " + detail } ?? detail
      }
    }
  }

  private static func sealPhoto(_ frame: DisplayedFrame) async -> DisplayedFrame {
    await Task.detached(priority: .utility) {
      DisplayedFrame(source: frame.source, frame: frame.frame.materializingEvidenceContentHash())
    }.value
  }

  /// Read-only retention of the available terminal view. Failure and Stop must
  /// never travel or initiate another camera acquisition to improve coverage.
  private func preserveAvailableTerminalFrame(_ owner: ActiveRun) async {
    let current = await readFacts(for: .live)
    guard isCurrent(owner, environment: .live) else { return }
    let available: DisplayedFrame?
    if let frame = current.displayedFrame,
      frame.source == owner.plan.paperCoverage.source,
      frame.frame.cameraConfigurationID == (states[.live]?.baselineFrame?.frame.cameraConfigurationID
          ?? owner.plan.paperCoverage.frame.cameraConfigurationID) {
      available = await Self.sealPhoto(frame)
    } else { available = nil }
    guard isCurrent(owner, environment: .live) else { return }
    update(owner, environment: .live) { state in
      if state.missingCoverageReason == nil {
        state.missingCoverageReason = "Matched result observation did not complete. No automatic photo repositioning was authorized; available images may predate completion and visibility remains unknown."
      }
      if let frame = available,
        frame.frame.captureNanoseconds > (state.postFrame?.frame.captureNanoseconds ?? 0) {
        state.postFrame = frame
      }
    }
  }

  private func makeRecord(
    owner: ActiveRun,
    frontier: DrawingRunRequestFrontier,
    progress: DrawingPlanProgressSnapshot?,
    execution: DrawingRunExecutionDisposition,
    evidenceDisposition: BorderValidationEvidenceDisposition,
    observation: DrawingRunObservationOutcome
  ) throws -> DrawingRunEvidenceRecord {
    let planned = UInt32(owner.plan.plan.strokes.count)
    let commanded = UInt32(progress?.commandedStrokeCount ?? 0)
    let completed = UInt32(progress?.controllerCompletedStrokeCount ?? 0)
    let verified = evidenceDisposition == .attributable ? completed : 0
    let provenance = owner.plan.plan.provenance
    return try DrawingRunEvidenceRecord(
      runID: owner.runID,
      requestID: owner.requestID,
      role: owner.plan.evidenceRole,
      evidenceDisposition: evidenceDisposition,
      requestFrontier: frontier,
      executionFrontiers: DrawingRunExecutionFrontiers(
        plannedStrokeCount: planned,
        commandedStrokeCount: commanded,
        controllerCompletedStrokeCount: completed,
        inkVerifiedStrokeCount: verified
      ),
      executionDisposition: execution,
      program: DrawingProgramEvidenceReference(program: owner.plan.program),
      placement: DrawingPlacementEvidenceReference(
        placementID: owner.plan.placementID,
        placement: owner.plan.plan.placement
      ),
      plan: DrawingExecutionPlanEvidenceReference(plan: owner.plan.plan),
      planningProvenance: provenance,
      tipCalibration: DrawingTipCalibrationEvidenceReference(
        acceptedRevisionID: owner.plan.registration.acceptedRevisionID,
        registrationEvidenceSHA256: provenance.registrationContentHash.description,
        applicability: owner.plan.registration.applicability,
        estimatorRevision: owner.plan.registration.estimatorRevision
      ),
      paper: owner.plan.paperCoverage.paper,
      observation: observation,
      recordedAt: RuntimeTimestamp(monotonicNanoseconds: clock.nowNanoseconds()),
      attemptEvidence: states[.live]?.stagedIntent.map { intent in
        let state = states[.live] ?? SourceState()
        return DrawingRunAttemptEvidence(intent: intent, baselines: state.baselineMedia,
          terminalFrames: state.terminalMedia, mediaCoverage: state.mediaCoverage,
          missingCoverageReason: state.missingCoverageReason
            ?? (state.mediaCoverage == nil ? "Matched observation coverage was not completed." : nil),
          executionProgress: progress, progressFrames: state.progressFrames)
      }
    )
  }

  private func projection(
    _ state: SourceState,
    environment: PlotterEnvironment
  ) -> PlotterDrawingRunProjectionReference {
    PlotterDrawingRunProjectionReference(
      environment: environment,
      runRevision: state.revision,
      planIdentity: state.currentPlanIdentity
    )
  }

  private func snapshot(
    _ state: SourceState,
    environment: PlotterEnvironment
  ) -> PlotterDrawingRunSnapshot {
    let stagedIntent: ImmutablePayload<DrawingRunIntent>?
    if state.terminal == nil, let holder = state.retainedStagedIntent {
      if state.active?.runID == holder.value.runID || state.pending?.submission.requestID.rawValue == holder.value.requestID {
        stagedIntent = holder
      } else if case .intentPublicationIncomplete(let runID, _) = state.evidencePersistence, holder.value.runID == runID {
        stagedIntent = holder
      } else { stagedIntent = nil }
    } else { stagedIntent = nil }
    let projectedPreparation: PlotterDrawingPreparationProjection
    if let plot = state.active?.preparedPlot ?? state.pending?.preparedPlot ?? state.pending?.projectedPreparation {
      projectedPreparation = .prepared(plot)
    } else if state.terminal != nil || stagedIntent != nil {
      // History reads its captured intent. Current device changes cannot
      // repaint the previous attempt from a new preparation.
      projectedPreparation = .unavailable
    } else {
      projectedPreparation = state.preparation
    }
    return PlotterDrawingRunSnapshot(
      projection: projection(state, environment: environment),
      phase: state.phase,
      activeRunID: state.active?.runID,
      pendingRequestID: state.pending?.submission.requestID,
      planIdentity: state.active?.plan.identity ?? state.currentPlanIdentity,
      retainedExecutionPlan: state.active?.plan.plan ?? state.pending?.preparedPlot?.plan
        ?? state.pending?.projectedPreparation?.plan ?? state.terminal?.record.plan.executionPlan ?? stagedIntent?.value.plan,
      preparation: projectedPreparation,
      preparationPlanID: projectedPreparation.preparedPlot?.plan.revisionID
        ?? (state.terminal == nil && stagedIntent == nil ? state.preparationPlanID : nil),
      retainedStagedIntent: stagedIntent,
      progress: state.progress,
      executionDisposition: state.terminal?.record.executionDisposition ?? state.pendingRecord?.executionDisposition,
      stopCapabilityID: state.active?.stopCapabilityID ?? state.pending?.stopCapabilityID,
      terminal: state.terminal,
      noRedraw: state.noRedraw,
      baselineFrame: state.baselineFrame,
      postFrame: state.postFrame,
      observation: state.observation,
      presentationObservation: state.presentationObservation,
      evidencePersistence: state.evidencePersistence,
      evidenceArchiveAvailability: state.evidenceArchiveAvailability,
      review: state.review,
      lastRefusal: state.lastRefusal,
      jobPublicationRecoveryCapabilityID: state.jobPublicationRecoveryOwner?.capability,
      jobPublicationDetail: state.jobPublicationRecoveryOwner?.detail,
      physicalEvidenceClaimed: environment == .live
        && state.terminal?.disposition == .succeeded,
      readiness: lifecycleReadiness(state) ?? state.readiness
    )
  }

  private func refuse(
    _ submission: PlotterDrawingRunSubmission,
    state initialState: SourceState,
    owner: EpisodeAuthorityID,
    reason: PlotterDrawingRunRefusalReason,
    remedy: PlotterDrawingRunRemedy,
    detail: String? = nil
  ) -> PlotterDrawingRunSubmissionResult {
    let environment = submission.projection.environment
    var state = initialState
    let previousReadiness = snapshot(state, environment: environment).readiness
    if let detail {
      state.readiness = .unavailable(.init(owner: owner, reason: reason, remedy: remedy, detail: detail))
    }
    if snapshot(state, environment: environment).readiness != previousReadiness {
      advance(&state)
    }
    let refusal = PlotterDrawingRunRefusal(
      requestID: submission.requestID,
      projection: projection(
        state,
        environment: environment
      ),
      owner: owner,
      reason: reason,
      remedy: remedy,
      detail: detail
    )
    state.lastRefusal = refusal
    states[environment] = state
    _ = publish(state, environment: environment)
    return PlotterDrawingRunSubmissionResult(
      disposition: .refused(refusal),
      snapshot: snapshot(state, environment: environment)
    )
  }

  private func update(
    _ owner: ActiveRun,
    environment: PlotterEnvironment,
    mutation: (inout SourceState) -> Void
  ) {
    guard var state = states[environment], state.active?.runID == owner.runID else { return }
    mutation(&state)
    advance(&state)
    states[environment] = state
    _ = publish(state, environment: environment)
  }

  private func publish(
    _ state: SourceState,
    environment: PlotterEnvironment
  ) -> PlotterDrawingRunSnapshot {
    let value = snapshot(state, environment: environment)
    if let continuations = snapshotContinuations[environment] {
      for continuation in continuations.values {
        continuation.yield(value)
      }
    }
    if state.active == nil, state.pending == nil, state.retainedTask == nil,
      let continuations = quiescenceContinuations.removeValue(forKey: environment)
    {
      for continuation in continuations.values {
        continuation.resume()
      }
    }
    return value
  }

  private func waitForQuiescence(environment: PlotterEnvironment) async {
    guard states[environment]?.active != nil || states[environment]?.pending != nil || states[environment]?.retainedTask != nil else { return }
    let continuationID = UUID()
    await withCheckedContinuation { continuation in
      guard states[environment]?.active != nil || states[environment]?.pending != nil || states[environment]?.retainedTask != nil else {
        continuation.resume()
        return
      }
      quiescenceContinuations[environment, default: [:]][continuationID] = continuation
    }
  }

  private func removeSnapshotContinuation(
    _ subscriptionID: UUID,
    environment: PlotterEnvironment
  ) {
    snapshotContinuations[environment]?[subscriptionID] = nil
    if snapshotContinuations[environment]?.isEmpty == true {
      snapshotContinuations[environment] = nil
    }
  }

  private func setPhase(
    _ phase: PlotterDrawingRunPhase,
    owner: ActiveRun,
    environment: PlotterEnvironment
  ) {
    update(owner, environment: environment) { state in
      state.phase = state.pending?.cancellationRequested == true && phase != .appendingEvidence ? .stopping : phase
    }
  }

  private func isCurrent(
    _ owner: ActiveRun,
    environment: PlotterEnvironment
  ) -> Bool {
    states[environment]?.active?.runID == owner.runID
  }

  private func cancellationWasRequested(
    _ owner: ActiveRun,
    environment: PlotterEnvironment
  ) -> Bool {
    guard let active = states[environment]?.active, active.runID == owner.runID else {
      return true
    }
    return active.cancellationRequested
  }

  private func advance(_ state: inout SourceState) {
    state.revision = PlotterDrawingRunRevision(rawValue: state.revision.rawValue &+ 1)
  }

  private func indexEquivalentPhysicalPlan(in state: inout SourceState, facts: PlotterDrawingRunExternalFacts) {
    guard facts.physicalPositionUnavailableReason == nil, let current = facts.plan,
      !state.blockedPlanHashes.contains(current.plan.contentHash) else { return }
    let epsilon = DrawingRegionContainmentPolicy.numericalEpsilonMM
    func close(_ left: Double, _ right: Double) -> Bool { abs(left - right) <= epsilon }
    let region = current.plan.drawableRegion.bounds
    let applicability = current.registration.applicability
    let source = current.program.source
    let sourceIdentity = source.sourceIdentifier.components(separatedBy: "|draw-border-v1").first
    let permitsCheckpointTranslation: Bool
    if case .checkpointRevalidated = current.registration.derivation { permitsCheckpointTranslation = true }
    else { permitsCheckpointTranslation = false }
    let candidates: [(ExecutionPlanRevision, DrawingSourceProvenance?, TipCalibrationApplicabilityContext)] =
      state.blockedPlanRecords.compactMap { record in
        guard let plan = record.plan.executionPlan else { return nil }
        return (plan, record.program.source, record.tipCalibration.applicability)
      } + state.blockedPlanIntents.map { ($0.plan, $0.context.program.source, $0.context.registration.applicability) }
    for (prior, priorSource, previous) in candidates {
      let old = prior.drawableRegion.bounds
      guard previous.machineGeometry == applicability.machineGeometry,
        prior.strokes.count == current.plan.strokes.count else { continue }
      let sameCoordinates = previous.machineCoordinateFrame == applicability.machineCoordinateFrame
      // Ink location survives changes to generator IDs, pen/material styling,
      // optical provenance and registration revision within the same machine
      // coordinate frame. None of those changes establishes clean paper.
      if sameCoordinates && Self.equivalentInkPaths(prior.strokes, current.plan.strokes) {
        state.blockedPlanHashes.insert(current.plan.contentHash)
        return
      }
      // Retain the existing stricter checkpoint-relative translation proof for
      // a changed coordinate frame; do not generalize arbitrary translations.
      guard permitsCheckpointTranslation, let priorSource,
        previous.toolAssembly == applicability.toolAssembly,
        previous.penContactProfile == applicability.penContactProfile,
        previous.paperContactPlane == applicability.paperContactPlane,
        previous.opticalConfiguration == applicability.opticalConfiguration,
        priorSource.kind == source.kind,
        priorSource.sourceIdentifier.components(separatedBy: "|draw-border-v1").first == sourceIdentity,
        close(old.maxX - old.minX, region.maxX - region.minX),
        close(old.maxY - old.minY, region.maxY - region.minY) else { continue }
      if Self.equivalentInkPaths(prior.strokes, current.plan.strokes,
        previousOrigin: (old.minX, old.minY), currentOrigin: (region.minX, region.minY),
        requiresMatchingStyle: true) {
        state.blockedPlanHashes.insert(current.plan.contentHash)
        return
      }
    }
  }

  /// Ink is a multiset of paths, independent of generated IDs or execution order.
  /// A perfect one-to-one match preserves duplicate-path multiplicity. The
  /// augmenting step handles ambiguous epsilon matches without a greedy miss.
  static func equivalentInkPaths(
    _ previous: [PlannedMachineStroke], _ current: [PlannedMachineStroke],
    previousOrigin: (Double, Double) = (0, 0), currentOrigin: (Double, Double) = (0, 0),
    requiresMatchingStyle: Bool = false
  ) -> Bool {
    guard previous.count == current.count else { return false }
    let epsilon = DrawingRegionContainmentPolicy.numericalEpsilonMM
    func matches(_ before: PlannedMachineStroke, _ after: PlannedMachineStroke) -> Bool {
      (!requiresMatchingStyle || before.style == after.style && before.semanticRole == after.semanticRole)
        && before.path.points.count == after.path.points.count
        && zip(before.path.points, after.path.points).allSatisfy { a, b in
          abs((a.x - previousOrigin.0) - (b.x - currentOrigin.0)) <= epsilon
            && abs((a.y - previousOrigin.1) - (b.y - currentOrigin.1)) <= epsilon
        }
    }
    if zip(previous, current).allSatisfy({ matches($0, $1) }) { return true }
    // Index by point count and starting X to avoid a quadratic scan over
    // unrelated retained portrait paths during ordinary draft synchronization.
    let grouped = Dictionary(grouping: current.indices, by: { current[$0].path.points.count })
      .mapValues { indices in indices.sorted { current[$0].path.start.x < current[$1].path.start.x } }
    var candidates: [[Int]] = []
    for before in previous {
      guard let group = grouped[before.path.points.count] else { return false }
      let x = before.path.start.x - previousOrigin.0
      var lower = 0, upper = group.count
      while lower < upper {
        let middle = lower + (upper - lower) / 2
        if current[group[middle]].path.start.x - currentOrigin.0 < x - epsilon {
          lower = middle + 1
        } else { upper = middle }
      }
      var found: [Int] = []
      while lower < group.count,
        current[group[lower]].path.start.x - currentOrigin.0 <= x + epsilon {
        if matches(before, current[group[lower]]) { found.append(group[lower]) }
        lower += 1
      }
      guard !found.isEmpty else { return false }
      candidates.append(found)
    }
    var matchedPrevious = Array(repeating: -1, count: current.count)
    func assign(_ index: Int, seen: inout Set<Int>) -> Bool {
      // Consume free matches first; duplicate paths need no recursive chain.
      for candidate in candidates[index] where matchedPrevious[candidate] == -1 {
        matchedPrevious[candidate] = index
        return true
      }
      for candidate in candidates[index] where seen.insert(candidate).inserted {
        if assign(matchedPrevious[candidate], seen: &seen) {
          matchedPrevious[candidate] = index
          return true
        }
      }
      return false
    }
    for index in previous.indices {
      var seen: Set<Int> = []
      if !assign(index, seen: &seen) { return false }
    }
    return true
  }

  private func preparation(for facts: PlotterDrawingRunExternalFacts,
    machine: MachineSnapshot?) -> PlotterDrawingPreparationProjection {
    guard facts.environment == .live, let target = facts.preparationTarget,
      let movement = facts.acceptedMovementBounds else { return .unavailable }
    guard target.plan.sourceProgramID == target.program.id,
      target.plan.sourceProgramContentHash == target.program.contentHash,
      target.frameStrokeIDs.count <= 1,
      target.frameStrokeIDs.allSatisfy({ frame in target.plan.strokes.contains { $0.logicalStrokeID == frame } }) else {
      return .refused(.programPlanMismatch)
    }
    guard let configuration = machine?.drawingDeviceCapabilities?.configuration else {
      cachedDevicePreparation = nil
      return .refused(.configurationUnavailable)
    }
    let feed = PlotterMotionThroughput.applicationXYFeedMMPerMinute
    let pen = facts.penActuationProfile
    let key = DevicePreparationKey(placementID: target.placementID, planHash: target.plan.contentHash,
      configuration: configuration, registration: target.registration, frameStrokeIDs: target.frameStrokeIDs,
      movement: movement, pen: pen, materialProfile: target.materialProfile,
      materialApplicability: target.materialApplicability, paperStock: target.paperStock)
    if let cached = cachedDevicePreparation, cached.key == key,
      cached.projection.preparedPlot?.preparation.isCurrent(machine) != false {
      return cached.projection
    }
    let projection: PlotterDrawingPreparationProjection
    do {
      let materialHash = try target.materialProfile.map {
        try DrawingRunAttemptContext.materialContextHash(profile: $0, applicability: target.materialApplicability)
      }
      let provenance = try PlotterDrawingPlanningAdapter.planningProvenance(for: target.registration,
        materialContextHash: materialHash)
      guard provenance == target.plan.provenance else { throw DrawingDevicePreparation.Refusal.programPlanMismatch }
      let material = DrawingRunAttemptContext.targetMaterial(profile: target.materialProfile,
        applicability: target.materialApplicability, paperStock: target.paperStock, registration: target.registration,
        drawingFeed: feed, pen: pen, referenceProgram: target.program)
      devicePreparationBuildCount += 1
      let prepared = try DrawingDevicePreparation(program: target.program, plan: target.plan, machine: machine,
        acceptedMovementBounds: movement, material: material, travelFeedMMPerMinute: feed,
        drawingFeedMMPerMinute: feed, penActuationProfile: pen)
      projection = .prepared(.init(program: target.program, plan: target.plan, placementID: target.placementID,
        registration: target.registration, frameStrokeIDs: target.frameStrokeIDs, preparation: prepared))
    } catch let refusal as DrawingDevicePreparation.Refusal {
      projection = .refused(refusal)
    } catch {
      projection = .refused(.invalidWireGeometry)
    }
    cachedDevicePreparation = (key, projection)
    return projection
  }

  private func nominalTravel(for prepared: DrawingDevicePreparation, plan: ExecutionPlanRevision,
    from position: MachinePosition) throws -> DrawingRunObservationPlan {
    let key = NominalTravelKey(capture: prepared.capture, position: position)
    if let cachedNominalTravel, cachedNominalTravel.key == key {
      return try cachedNominalTravel.result.get()
    }
    let result = Result {
      let observation: DrawingRunObservationPlan
      do {
        observation = try DrawingRunObservationPlan(executionPlan: plan,
          acceptedMovementBounds: prepared.capture.target.acceptedMovementBounds, currentPosition: position)
      } catch DrawingRunObservationPlanError.currentPositionOutsideAcceptedBounds,
        DrawingRunObservationPlanError.drawingOutsideAcceptedBounds {
        throw DrawingDevicePreparation.Refusal.outsideAcceptedMovementBounds
      }
      try prepared.validateNominalTravel(observation)
      return observation
    }
    cachedNominalTravel = (key, result)
    return try result.get()
  }

  private func readiness(
    state: SourceState,
    facts: PlotterDrawingRunExternalFacts,
    controller: RunInterpreterSnapshot?
  ) -> PlotterDrawingRunReadiness {
    func unavailable(_ owner: EpisodeAuthorityID, _ reason: PlotterDrawingRunRefusalReason,
                     _ remedy: PlotterDrawingRunRemedy, _ detail: String) -> PlotterDrawingRunReadiness {
      .unavailable(.init(owner: owner, reason: reason, remedy: remedy, detail: detail))
    }
    if let lifecycle = lifecycleReadiness(state) { return lifecycle }
    if facts.environment != .live {
      return unavailable(Authority.run, .simulatedRunIsNonphysical, .switchToLiveSource, "Select the plotter camera and LIVE controller to draw.")
    }
    guard case .available = state.evidenceArchiveAvailability else {
      return unavailable(Authority.evidence, .evidenceArchiveUnavailable, .restoreEvidenceArchive, "The drawing archive could not be loaded. Open Diagnostics for the file error.")
    }
    // Accumulate independent prerequisites in the same evaluation that admits
    // Draw. The first typed issue remains the execution refusal authority.
    var issues: [PlotterDrawingRunReadinessIssue] = []
    func block(_ owner: EpisodeAuthorityID, _ reason: PlotterDrawingRunRefusalReason,
               _ remedy: PlotterDrawingRunRemedy, _ detail: String) {
      issues.append(.init(owner: owner, reason: reason, remedy: remedy, detail: detail))
    }
    if !facts.interactiveLearningIsComplete {
      block(Authority.learning, .learningIncomplete, .restoreLearningAuthority,
        "Use Saved Learning or complete Guided Learning/Setup before drawing.")
    }
    if let reason = facts.physicalPositionUnavailableReason {
      block(Authority.learning, .physicalPositionUnverified, .reestablishPositionFromCamera, reason)
    } else if facts.acceptedMovementBounds == nil {
      block(Authority.learning, .physicalPositionUnverified, .reestablishPositionFromCamera,
        "Accepted machine movement bounds are unavailable for the observation plan.")
    }
    if !facts.paperCoverageIsCurrent {
      block(Authority.paper, .paperCoverageNotCurrent, .assertCurrentPaperCoverage,
        "Open Paper… and confirm that the current sheet covers the highlighted drawing area.")
    }
    if let plan = facts.plan {
      let geometry = plan.registration.applicability.machineGeometry
      let unmappedMarkedPaper = state.blockedPlanRecords.contains {
        $0.tipCalibration.applicability.machineGeometry != geometry
      } || state.blockedPlanIntents.contains {
        $0.context.registration.applicability.machineGeometry != geometry
      }
      if unmappedMarkedPaper {
        block(Authority.run, .planMayAlreadyContainInk, .replaceMarkedPaper,
          "This sheet has possible ink under different machine geometry. Replace it and confirm a new sheet in Paper…; moving the drawing does not locate the old ink.")
      } else if state.blockedPlanHashes.contains(plan.plan.contentHash) {
        block(Authority.run, .planMayAlreadyContainInk, .movePlanAwayFromPossibleInk,
          "This plan may already contain ink. Replace the sheet, then choose ‘I installed a new sheet’ in Paper… and confirm coverage.")
      }
    } else if facts.interactiveLearningIsComplete && facts.paperCoverageIsCurrent {
      block(Authority.draft, .exactPlanUnavailable, .reviewExactPlan,
        "Show the portrait on the plotter video and fit its target inside the current drawing area.")
    }
    if let detail = Self.controllerReadinessDetail(controller, requiresPenUp: false) {
      block(Authority.interpreter, .controllerUnavailable, .restoreControllerReadiness, detail)
    } else if facts.plan != nil, facts.acceptedMovementBounds != nil, let position = controller?.machine.position {
      switch state.preparation {
      case .prepared(let plot):
        do { _ = try nominalTravel(for: plot.preparation, plan: plot.plan, from: position) }
        catch { block(Authority.run, .drawingDeviceAdmissionRefused, .reviewExactPlan, error.localizedDescription) }
      case .refused(.configurationUnavailable), .unavailable:
        block(Authority.interpreter, .drawingDeviceAdmissionRefused, .restoreControllerReadiness,
          DrawingDevicePreparation.Refusal.configurationUnavailable.localizedDescription)
      case .refused(let refusal):
        block(Authority.run, .drawingDeviceAdmissionRefused, .reviewExactPlan, refusal.localizedDescription)
      }
    }
    if let first = issues.first {
      return unavailable(first.owner, first.reason, first.remedy,
        issues.map(\.detail).joined(separator: "\n"))
    }
    return .ready
  }

  private func lifecycleReadiness(_ state: SourceState) -> PlotterDrawingRunReadiness? {
    if case .intentPublicationIncomplete(_, let detail) = state.evidencePersistence {
      return .unavailable(.init(owner: Authority.evidence, reason: .evidenceArchiveUnavailable,
        remedy: .restoreEvidenceArchive, detail: detail))
    }
    if admissionClosed {
      return .unavailable(.init(owner: Authority.run, reason: .admissionClosed,
        remedy: .restartApplication, detail: "The application is shutting down."))
    }
    if state.active != nil || state.pending != nil {
      return .unavailable(.init(owner: Authority.run, reason: .activeRunOwnsWorkflow,
        remedy: .waitForActiveRun, detail: "The current drawing is still running. Stop it or wait for completion."))
    }
    if state.jobPublicationRecoveryOwner != nil {
      return .unavailable(.init(owner: Authority.evidence, reason: .evidencePublicationInProgress,
        remedy: .retryEvidencePublication, detail: "The run job link still needs publication."))
    }
    if state.terminal != nil {
      return .unavailable(.init(owner: Authority.run, reason: .terminalRequiresNewRunHandoff,
        remedy: .beginNewPlan, detail: "Choose Prepare Next Drawing to prepare the next drawing."))
    }
    return nil
  }

  private static func controllerIsReady(
    _ snapshot: RunInterpreterSnapshot?, requiresPenUp: Bool = true
  ) -> Bool {
    controllerReadinessDetail(snapshot, requiresPenUp: requiresPenUp) == nil
  }

  private static func controllerReadinessDetail(
    _ snapshot: RunInterpreterSnapshot?, requiresPenUp: Bool
  ) -> String? {
    guard let snapshot else { return "Connect the plotter controller before drawing." }
    let machine = snapshot.machine
    if snapshot.currentOperation != .idle || machine.operationInFlight {
      return "The controller is busy. Stop or finish its current operation."
    }
    if machine.connection != .connected { return "Connect the plotter controller before drawing." }
    if machine.controllerState != .idle { return "The controller must report Idle before drawing." }
    if machine.motionGuardState != .active { return "Enable Motion before drawing." }
    if requiresPenUp && machine.penState != .up { return "Pen Up did not settle; inspect the pen before continuing." }
    if machine.position == nil { return "Refresh the controller position before drawing." }
    if machine.stickyAmbiguity != nil { return "Controller settlement is uncertain. Inspect the machine and reconnect." }
    if machine.pins.hasRelevantLimitAsserted { return "A controller limit input is asserted. Clear the limit before drawing." }
    return nil
  }

  private static func executionDisposition(
    for outcome: DrawingPlanOutcome
  ) -> (
    execution: DrawingRunExecutionDisposition,
    evidence: BorderValidationEvidenceDisposition
  ) {
    switch outcome {
    case .completed:
      (.completed, .visionUnclear)
    case .refused(_, let reason):
      (.refused(reason: String(describing: reason)), .refused)
    case .cancelled:
      (.cancelled(reason: "Operator Stop"), .cancelled)
    case .ambiguous(_, let reason):
      (.ambiguous(reason: String(describing: reason)), .ambiguous)
    case .possibleInk(_, let reason, _):
      (.ambiguous(reason: String(describing: reason)), .possibleInk)
    }
  }

  private static func notAttempted(
    for outcome: DrawingPlanOutcome
  ) -> DrawingRunObservationOutcome {
    switch outcome {
    case .refused:
      .notAttempted(.requestRefused)
    case .cancelled:
      .notAttempted(.executionCancelledBeforeObservation)
    case .ambiguous, .possibleInk:
      .notAttempted(.executionFailedBeforeObservation)
    case .completed:
      .notAttempted(.frameEvidenceUnavailable)
    }
  }

  private static func terminalDisposition(
    execution: DrawingRunExecutionDisposition,
    evidence: BorderValidationEvidenceDisposition
  ) -> PlotterDrawingRunTerminalDisposition {
    switch evidence {
    case .attributable: .succeeded
    case .nonAttributable: .nonAttributable
    case .visionUnclear: .visionRejected
    case .possibleInk: .possibleInk
    case .ambiguous: .ambiguous
    case .cancelled: .cancelled
    case .refused: .refused
    }
  }

  private static func observationRegion(
    _ intended: [Polyline<CameraPixelSpace>],
    frameWidth: Int,
    frameHeight: Int
  ) -> PixelRect {
    let points = intended.flatMap(\.points)
    let margin = 8
    let minX = max(0, Int(floor(points.map(\.x).min() ?? 0)) - margin)
    let minY = max(0, Int(floor(points.map(\.y).min() ?? 0)) - margin)
    let maxX = min(frameWidth - 1, Int(ceil(points.map(\.x).max() ?? 0)) + margin)
    let maxY = min(frameHeight - 1, Int(ceil(points.map(\.y).max() ?? 0)) + margin)
    return PixelRect(
      x: minX,
      y: minY,
      width: max(1, maxX - minX + 1),
      height: max(1, maxY - minY + 1)
    )
  }
}

private extension SamePoseFrameSample {
  var drawingRunDisplayedFrame: DisplayedFrame { DisplayedFrame(source: source, frame: frame) }
}


extension PlotterDrawingRunRuntime.ImmutablePayload: Equatable where Value: Equatable {
  static func == (lhs: PlotterDrawingRunRuntime.ImmutablePayload<Value>,
                  rhs: PlotterDrawingRunRuntime.ImmutablePayload<Value>) -> Bool {
    lhs === rhs || lhs.value == rhs.value
  }
}

extension PlotterDrawingRunRuntime.ImmutablePayload: Hashable where Value: Hashable {
  func hash(into hasher: inout Hasher) { hasher.combine(value) }
}
