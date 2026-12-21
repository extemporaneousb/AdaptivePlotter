import CryptoKit
import Foundation
import PlotterModel
import PortraitCore

/// C2 identity crosses the App boundary without importing its candidate archive.
public struct DrawingRunCandidateReference: Codable, Hashable, Sendable {
  public let candidateID: String
  public let contentHash: PlotterModel.Digest
  public let programContentHash: PlotterModel.Digest
  public let sourceProgram: DrawingProgram
  /// Absent on legacy/native references; synthesized optional encoding omits nil.
  public let origin: DrawingOriginReference?
  public let authoredDrawing: DrawingRef?
  public init(candidateID: String, contentHash: PlotterModel.Digest, sourceProgram: DrawingProgram,
    origin: DrawingOriginReference? = nil, authoredDrawing: DrawingRef? = nil) {
    self.candidateID = candidateID
    self.contentHash = contentHash
    self.programContentHash = sourceProgram.contentHash
    self.sourceProgram = sourceProgram
    self.origin = origin; self.authoredDrawing = authoredDrawing
  }

  /// The one known compositor preserves all artwork stroke identities and maps
  /// every point with the same orientation-preserving transform. Legacy border
  /// programs require a similarity; camera-corrected compositions require affine.
  public func matches(_ executionProgram: DrawingProgram) -> Bool {
    let portraitIdentity = candidateID == contentHash.description
    let drawingIdentity = candidateID == "drawing-" + contentHash.description
      && contentHash == programContentHash
    let identityMatches: Bool
    if let authoredDrawing {
      identityMatches = candidateID == authoredDrawing.digest.description
        && contentHash.description == authoredDrawing.digest.description
    } else if let origin {
      identityMatches = (try? origin.validate()) != nil
        && candidateID == origin.drawingID && contentHash == origin.identityHash
        && origin.programHash == programContentHash
    } else { identityMatches = portraitIdentity || drawingIdentity }
    guard identityMatches,
      sourceProgram.contentHash == programContentHash else { return false }
    if executionProgram == sourceProgram { return true }
    let suffix = "|draw-border-v1|artwork=\(programContentHash)"
    let cameraComposition = executionProgram.source.sourceIdentifier
      == sourceProgram.source.sourceIdentifier + "|camera-geometry-v1" + suffix
    guard executionProgram.source.kind == sourceProgram.source.kind,
      cameraComposition || executionProgram.source.sourceIdentifier == sourceProgram.source.sourceIdentifier + suffix,
      executionProgram.strokes.count == sourceProgram.strokes.count + 1 else { return false }
    // The ordinary border compositor may place its one extra stroke first or
    // last. Match retained source identities, never assume execution order.
    let targets = Dictionary(uniqueKeysWithValues: executionProgram.strokes.map { ($0.id, $0) })
    var sourcePoints: [Point2<FieldSpace>] = []
    var targetPoints: [Point2<FieldSpace>] = []
    for source in sourceProgram.strokes {
      guard let target = targets[source.id], source.style == target.style,
        source.semanticRole == target.semanticRole,
        source.path.points.count == target.path.points.count else { return false }
      sourcePoints += source.path.points; targetPoints += target.path.points
    }
    guard let origin = sourcePoints.first, let targetOrigin = targetPoints.first,
      let anchor = sourcePoints.indices.first(where: {
        hypot(sourcePoints[$0].x - origin.x, sourcePoints[$0].y - origin.y) > 1e-9
      }) else { return false }
    let dx = sourcePoints[anchor].x - origin.x, dy = sourcePoints[anchor].y - origin.y
    let tx = targetPoints[anchor].x - targetOrigin.x, ty = targetPoints[anchor].y - targetOrigin.y
    let lengthSquared = dx * dx + dy * dy
    let a = (dx * tx + dy * ty) / lengthSquared
    let b = (dx * ty - dy * tx) / lengthSquared
    guard a.isFinite, b.isFinite, hypot(a, b) > 0 else { return false }
    var m11 = a, m12 = -b, m21 = b, m22 = a
    if cameraComposition, let second = sourcePoints.indices.first(where: {
      let x = sourcePoints[$0].x - origin.x, y = sourcePoints[$0].y - origin.y
      return abs(dx * y - dy * x) > 1e-9 * sqrt(lengthSquared) * hypot(x, y)
    }) {
      let x = sourcePoints[second].x - origin.x, y = sourcePoints[second].y - origin.y
      let u = targetPoints[second].x - targetOrigin.x, v = targetPoints[second].y - targetOrigin.y
      let determinant = dx * y - dy * x
      m11 = (tx * y - u * dy) / determinant; m12 = (dx * u - x * tx) / determinant
      m21 = (ty * y - v * dy) / determinant; m22 = (dx * v - x * ty) / determinant
      guard [m11, m12, m21, m22].allSatisfy(\.isFinite), m11 * m22 - m12 * m21 > 0 else { return false }
    }
    for index in sourcePoints.indices {
      let x = sourcePoints[index].x - origin.x, y = sourcePoints[index].y - origin.y
      guard hypot(targetOrigin.x + m11 * x + m12 * y - targetPoints[index].x,
        targetOrigin.y + m21 * x + m22 * y - targetPoints[index].y) <= 1e-7 else { return false }
    }
    return true
  }

}

/// Captured attempt conditions. Selected material applicability is historical
/// provenance and may differ from the actual conditions alongside it.
/// Authored width evidence bound to the exact Drawing admitted for this run.
/// A present value without a width records that the author declared none.
public struct DrawingRunAuthoredWidth: Codable, Hashable, Sendable {
  public let nominalWidthMM: Double?

  public init(nominalWidthMM: Double?) throws {
    guard nominalWidthMM.map({ $0.isFinite && $0 > 0 }) ?? true else {
      throw DrawingRunEvidenceError.invalidAttemptContext
    }
    self.nominalWidthMM = nominalWidthMM
  }

  private enum CodingKeys: String, CodingKey { case nominalWidthMM }

  public init(from decoder: Decoder) throws {
    let widths = try decoder.singleValueContainer().decode([String: Double].self)
    let key = CodingKeys.nominalWidthMM.rawValue
    guard widths.keys.allSatisfy({ $0 == key }) else { throw DrawingRunEvidenceError.invalidAttemptContext }
    try self.init(nominalWidthMM: widths[key])
  }
}

public struct DrawingRunAttemptContext: Codable, Hashable, Sendable {
  public let program: DrawingProgram
  public let registration: TipCameraRegistration
  public let materialProfile: DrawingMaterialProfileRevision?
  public let materialApplicability: DrawingMaterialApplicability?
  public let paperStock: String?
  public let drawingFeedMMPerMinute: Double
  public let penActuationProfile: PenActuationProfile
  public let paper: PaperRevisionContext
  public let candidate: DrawingRunCandidateReference?
  /// Nil is a historical attempt whose execution policy was not captured.
  public let motionRecipe: DrawingMotionRecipe?
  public let deviceCapture: DrawingDeviceCapture?
  /// Nil means a historical attempt did not capture the authorship width state.
  public let authoredWidth: DrawingRunAuthoredWidth?

  public init(program: DrawingProgram, registration: TipCameraRegistration,
    materialProfile: DrawingMaterialProfileRevision? = nil,
    materialApplicability: DrawingMaterialApplicability? = nil,
    paperStock: String? = nil, drawingFeedMMPerMinute: Double, penActuationProfile: PenActuationProfile,
    paper: PaperRevisionContext, candidate: DrawingRunCandidateReference? = nil,
    motionRecipe: DrawingMotionRecipe? = nil, deviceCapture: DrawingDeviceCapture? = nil,
    authoredWidth: DrawingRunAuthoredWidth? = nil) throws {
    self.program = program; self.registration = registration
    self.materialProfile = materialProfile; self.materialApplicability = materialApplicability
    self.paperStock = paperStock
    self.drawingFeedMMPerMinute = drawingFeedMMPerMinute
    self.penActuationProfile = penActuationProfile; self.paper = paper; self.candidate = candidate
    self.motionRecipe = motionRecipe
    self.deviceCapture = deviceCapture
    self.authoredWidth = authoredWidth
    try validate()
  }

  private enum CodingKeys: String, CodingKey {
    case program, registration, materialProfile, materialApplicability, paperStock, drawingFeedMMPerMinute
    case penActuationProfile, paper, candidate, motionRecipe, deviceCapture, authoredWidth
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let width = values.contains(.authoredWidth) ? try values.decode(DrawingRunAuthoredWidth.self, forKey: .authoredWidth) : nil
    try self.init(program: values.decode(DrawingProgram.self, forKey: .program),
      registration: values.decode(TipCameraRegistration.self, forKey: .registration),
      materialProfile: values.decodeIfPresent(DrawingMaterialProfileRevision.self, forKey: .materialProfile),
      materialApplicability: values.decodeIfPresent(DrawingMaterialApplicability.self, forKey: .materialApplicability),
      paperStock: values.decodeIfPresent(String.self, forKey: .paperStock),
      drawingFeedMMPerMinute: values.decode(Double.self, forKey: .drawingFeedMMPerMinute),
      penActuationProfile: values.decode(PenActuationProfile.self, forKey: .penActuationProfile),
      paper: values.decode(PaperRevisionContext.self, forKey: .paper),
      candidate: values.decodeIfPresent(DrawingRunCandidateReference.self, forKey: .candidate),
      motionRecipe: values.decodeIfPresent(DrawingMotionRecipe.self, forKey: .motionRecipe),
      deviceCapture: values.decodeIfPresent(DrawingDeviceCapture.self, forKey: .deviceCapture),
      authoredWidth: width)
  }

  /// Resolve the pen-relative targets from the same material conditions stored
  /// by ordinary preparation. A stale profile can still supply declared width.
  public static func targetMaterial(profile: DrawingMaterialProfileRevision?,
    applicability: DrawingMaterialApplicability?, paperStock: String?, registration: TipCameraRegistration,
    drawingFeed: Double, pen: PenActuationProfile, referenceProgram: DrawingProgram? = nil) -> DrawingTarget.Material {
    let measurementIsApplicable: Bool
    if let paperStock, let applicability,
      let current = try? DrawingMaterialApplicability(registration: registration,
        paperStock: paperStock, drawingFeedMMPerMinute: drawingFeed, penActuationProfile: pen) {
      measurementIsApplicable = current == applicability
    } else {
      measurementIsApplicable = false
    }
    let selected = profile.map {
      DrawingMaterialGeometryPolicy.selectWidth(profile: $0, measurementIsApplicable: measurementIsApplicable)
    }
    // When no material is selected, retain the compiled reference pen's
    // minimums without claiming a measured or declared physical width.
    let width = selected?.width ?? referenceProgram?.strokes.map(\.style.nominalLineWidth).max()
    return DrawingTarget.Material(profileKey: profile?.key, paperStock: paperStock,
      nominalWidthMM: profile?.nominalWidthMM, widthSource: selected?.source,
      applicableQualification: selected?.qualification, applicableDepositedWidth: selected?.depositedWidth,
      measurementEvidenceID: selected?.measurementEvidenceID,
      minimumUsefulLengthMM: width.map(DrawingMaterialGeometryPolicy.minimumUsefulLength(width:)),
      minimumClearGapMM: width.map(DrawingMaterialGeometryPolicy.minimumClearGap(width:)),
      minimumCenterlineSpacingMM: width.map(DrawingMaterialGeometryPolicy.minimumCenterlineSpacing(width:)))
  }

  public static func materialContextHash(profile: DrawingMaterialProfileRevision,
    applicability: DrawingMaterialApplicability?) throws -> PlotterModel.Digest {
    struct Basis: Encodable {
      let profile: DrawingMaterialProfileRevision
      let applicability: DrawingMaterialApplicability?
    }
    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
    return try PlotterModel.Digest(bytes: Array(SHA256.hash(data:
      encoder.encode(Basis(profile: profile, applicability: applicability)))))
  }

  private func validate() throws {
    guard drawingFeedMMPerMinute.isFinite, drawingFeedMMPerMinute > 0,
      (0...1000).contains(penActuationProfile.raisedSpindleValue),
      (0...1000).contains(penActuationProfile.loweredSpindleValue),
      penActuationProfile.settleSeconds.isFinite, penActuationProfile.settleSeconds >= 0,
      paper.contactPlane == registration.applicability.paperContactPlane,
      candidate == nil || candidate?.matches(program) == true,
      materialApplicability == nil || materialProfile != nil,
      authoredWidth == nil || candidate?.authoredDrawing != nil else {
      throw DrawingRunEvidenceError.invalidAttemptContext
    }
    if let recipe = motionRecipe {
      try recipe.policy.validate()
      guard recipe.policy.drawingFeedMMPerMinute == drawingFeedMMPerMinute,
        recipe.policy.pen.raisedSpindleValue == penActuationProfile.raisedSpindleValue,
        recipe.policy.pen.loweredSpindleValue == penActuationProfile.loweredSpindleValue,
        recipe.policy.pen.settleSeconds == penActuationProfile.settleSeconds else {
        throw DrawingRunEvidenceError.invalidAttemptContext
      }
    }
    try materialProfile?.validate()
    if let paperStock, paperStock.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      throw DrawingRunEvidenceError.invalidAttemptContext
    }
    if let selected = materialApplicability {
      guard !selected.paperStock.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        selected.registrationSHA256.utf8.count == 64,
        selected.registrationSHA256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
        selected.drawingFeedMMPerMinute.isFinite, selected.drawingFeedMMPerMinute > 0,
        (0...1000).contains(selected.penActuationProfile.raisedSpindleValue),
        (0...1000).contains(selected.penActuationProfile.loweredSpindleValue),
        selected.penActuationProfile.settleSeconds.isFinite,
        selected.penActuationProfile.settleSeconds >= 0 else {
        throw DrawingRunEvidenceError.invalidAttemptContext
      }
    }
  }
}

/// Durable preparation only; it is never an instruction to restore or replay motion.
public struct DrawingRunIntentBody: Codable, Hashable, Sendable {
  public let requestID: UUID
  public let plan: ExecutionPlanRevision
  public let placementID: UUID
  public let role: BorderValidationEvidenceRole
  public let context: DrawingRunAttemptContext
  public let observationPlan: DrawingRunObservationPlan?
  public let recordedAt: RuntimeTimestamp
  public init(requestID: UUID, plan: ExecutionPlanRevision, placementID: UUID,
    role: BorderValidationEvidenceRole, context: DrawingRunAttemptContext,
    observationPlan: DrawingRunObservationPlan? = nil, recordedAt: RuntimeTimestamp,
    devicePreparation: DrawingDevicePreparation? = nil) throws {
    self.requestID = requestID; self.plan = plan; self.placementID = placementID
    self.role = role; self.context = context; self.observationPlan = observationPlan; self.recordedAt = recordedAt
    try validate()
    try validateDeviceCapture(prepared: devicePreparation)
  }

  private enum CodingKeys: String, CodingKey {
    case requestID, plan, placementID, role, context, observationPlan, recordedAt
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(requestID: values.decode(UUID.self, forKey: .requestID),
      plan: values.decode(ExecutionPlanRevision.self, forKey: .plan),
      placementID: values.decode(UUID.self, forKey: .placementID),
      role: values.decode(BorderValidationEvidenceRole.self, forKey: .role),
      context: values.decode(DrawingRunAttemptContext.self, forKey: .context),
      observationPlan: values.decodeIfPresent(DrawingRunObservationPlan.self, forKey: .observationPlan),
      recordedAt: values.decode(RuntimeTimestamp.self, forKey: .recordedAt))
  }

  func validate() throws {
    // The context's typed and decoding initializers enforce its own invariants.
    // Here the sealed context is checked against the separately supplied plan.
    if let recipe = context.motionRecipe {
      try DrawingMotionPolicyContext.validate(recipe: recipe, plan: plan,
        travelFeedMMPerMinute: recipe.policy.travelFeedMMPerMinute,
        drawingFeedMMPerMinute: context.drawingFeedMMPerMinute,
        penActuationProfile: context.penActuationProfile, requireSupportedStrategy: false)
    }
    if let expected = plan.provenance.materialContextHash {
      guard let profile = context.materialProfile,
        try DrawingRunAttemptContext.materialContextHash(profile: profile,
          applicability: context.materialApplicability) == expected else {
        throw DrawingRunEvidenceError.invalidAttemptContext
      }
    }
    if let observationPlan {
      try observationPlan.validate(executionPlan: plan)
      guard observationPlan.executionPlanRevisionID == plan.revisionID,
        (1...3).contains(observationPlan.poses.count),
        Set(observationPlan.poses.map(\.id)).count == observationPlan.poses.count,
        observationPlan.requiredPenState == .up,
        observationPlan.poses.allSatisfy({ observationPlan.acceptedMovementBounds.contains($0.position.point) }) else {
        throw DrawingRunEvidenceError.invalidAttemptContext
      }
    }
    let registrationHash = try context.registration.drawingEvidenceContentHash()
    guard plan.sourceProgramID == context.program.id,
      plan.sourceProgramContentHash == context.program.contentHash,
      plan.provenance.modelRevisionID.rawValue == context.registration.acceptedRevisionID.rawValue,
      plan.provenance.modelContentHash == registrationHash,
      plan.provenance.registrationRevisionID.rawValue == context.registration.acceptedRevisionID.rawValue,
      plan.provenance.registrationContentHash.description
        == (try DrawingMaterialApplicability.registrationHash(context.registration)) else {
      throw DrawingRunEvidenceError.invalidAttemptContext
    }
  }

  /// Verify the immutable evidence once at the constructor or decoder. The
  /// ordinary owner can use the exact schedule it already proved for this plan.
  private func validateDeviceCapture(prepared: DrawingDevicePreparation?) throws {
    guard let device = context.deviceCapture else {
      guard prepared == nil else { throw DrawingRunEvidenceError.invalidAttemptContext }
      return
    }
    let material = DrawingRunAttemptContext.targetMaterial(profile: context.materialProfile,
      applicability: context.materialApplicability, paperStock: context.paperStock, registration: context.registration,
      drawingFeed: context.drawingFeedMMPerMinute, pen: context.penActuationProfile,
      referenceProgram: device.revision >= 2 ? context.program : nil)
    guard let recipe = context.motionRecipe, let observationPlan, device.planHash == plan.contentHash,
      device.target.field == context.program.fieldExtent, device.target.material == material,
      device.target.acceptedMovementBounds == observationPlan.acceptedMovementBounds,
      device.capability.observedAt.monotonicNanoseconds <= recordedAt.monotonicNanoseconds else {
      throw DrawingRunEvidenceError.invalidAttemptContext
    }
    if let prepared {
      guard prepared.capture == device, prepared.motionRecipe == recipe else {
        throw DrawingRunEvidenceError.invalidAttemptContext
      }
    }
    do {
      let proof = try prepared ?? DrawingDevicePreparation(plan: plan, recipe: recipe, capture: device,
        requiresCurrentPolicy: false)
      try proof.validateNominalTravel(observationPlan)
    } catch {
      throw DrawingRunEvidenceError.invalidAttemptContext
    }
  }
}
public struct DrawingRunIssuanceProposal: Codable, Hashable, Sendable {
  public let body: DrawingRunIntentBody
  public let binding: DrawingJobIssuance
  public init(body: DrawingRunIntentBody, binding: DrawingJobIssuance) throws {
    try body.validate()
    guard body.plan.revisionID == binding.physicalPlanID,
      body.plan.contentHash.description == binding.physicalPlanHash.description,
      body.requestID == binding.key.request,
      let candidate = body.context.candidate, candidate.authoredDrawing == binding.drawing,
      candidate.matches(body.context.program) else { throw DrawingRunEvidenceError.invalidAttemptContext }
    self.body = body; self.binding = binding
  }
}
public struct DrawingRunIntent: Codable, Hashable, Sendable {
  public let runID: RunID
  public let body: DrawingRunIntentBody
  public let issuance: DrawingJobIssuance?
  public var requestID: UUID { body.requestID }
  public var plan: ExecutionPlanRevision { body.plan }
  public var placementID: UUID { body.placementID }
  public var role: BorderValidationEvidenceRole { body.role }
  public var context: DrawingRunAttemptContext { body.context }
  public var observationPlan: DrawingRunObservationPlan? { body.observationPlan }
  public var recordedAt: RuntimeTimestamp { body.recordedAt }
  public init(runID: RunID, body: DrawingRunIntentBody, issuance: DrawingJobIssuance? = nil) throws {
    try body.validate(); self.runID = runID; self.body = body; self.issuance = issuance
    if let issuance { _ = try DrawingRunIssuanceProposal(body: body, binding: issuance) }
  }
  public init(runID: RunID, requestID: UUID, plan: ExecutionPlanRevision,
    placementID: UUID, role: BorderValidationEvidenceRole, context: DrawingRunAttemptContext,
    observationPlan: DrawingRunObservationPlan? = nil, recordedAt: RuntimeTimestamp) throws {
    try self.init(runID: runID, body: .init(requestID: requestID, plan: plan, placementID: placementID,
      role: role, context: context, observationPlan: observationPlan, recordedAt: recordedAt))
  }
  func validate() throws {
    try body.validate()
    if let issuance { _ = try DrawingRunIssuanceProposal(body: body, binding: issuance) }
  }
  private enum CodingKeys: String, CodingKey {
    case runID, requestID, plan, placementID, role, context, observationPlan, recordedAt, issuance
  }
  public init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(runID: c.decode(RunID.self, forKey: .runID),
      body: .init(requestID: c.decode(UUID.self, forKey: .requestID), plan: c.decode(ExecutionPlanRevision.self, forKey: .plan),
        placementID: c.decode(UUID.self, forKey: .placementID), role: c.decode(BorderValidationEvidenceRole.self, forKey: .role),
        context: c.decode(DrawingRunAttemptContext.self, forKey: .context),
        observationPlan: c.decodeIfPresent(DrawingRunObservationPlan.self, forKey: .observationPlan),
        recordedAt: c.decode(RuntimeTimestamp.self, forKey: .recordedAt)),
      issuance: c.decodeIfPresent(DrawingJobIssuance.self, forKey: .issuance))
  }
  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(runID, forKey: .runID); try c.encode(requestID, forKey: .requestID)
    try c.encode(plan, forKey: .plan); try c.encode(placementID, forKey: .placementID)
    try c.encode(role, forKey: .role); try c.encode(context, forKey: .context)
    try c.encodeIfPresent(observationPlan, forKey: .observationPlan); try c.encode(recordedAt, forKey: .recordedAt)
    try c.encodeIfPresent(issuance, forKey: .issuance)
  }
}

public enum DrawingRunInterruptionClassification: String, Codable, Hashable, Sendable {
  /// No ink-dispatch marker was persisted. Pen-up preparation may have moved.
  case preparedWithoutInkDispatch
  /// Dispatch may or may not have reached the controller. Do not infer a clean sheet.
  case possibleInk
}

public struct DrawingRunAttemptState: Codable, Hashable, Sendable {
  public let intent: DrawingRunIntent
  public let baselines: [DrawingRunMediaReference]
  public let progressFrames: [DrawingRunProgressFrame]
  public let inkDispatchPossible: Bool
  public var interruptionClassification: DrawingRunInterruptionClassification {
    inkDispatchPossible ? .possibleInk : .preparedWithoutInkDispatch
  }
  public init(intent: DrawingRunIntent, baselines: [DrawingRunMediaReference] = [],
    inkDispatchPossible: Bool = false, progressFrames: [DrawingRunProgressFrame] = []) {
    self.intent = intent; self.baselines = baselines; self.inkDispatchPossible = inkDispatchPossible
    self.progressFrames = progressFrames
  }
  private enum CodingKeys: String, CodingKey { case intent, baselines, inkDispatchPossible, progressFrames }
  public init(from decoder: any Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    self.init(intent: try v.decode(DrawingRunIntent.self, forKey: .intent),
      baselines: try v.decode([DrawingRunMediaReference].self, forKey: .baselines),
      inkDispatchPossible: try v.decode(Bool.self, forKey: .inkDispatchPossible),
      progressFrames: try v.decodeIfPresent([DrawingRunProgressFrame].self, forKey: .progressFrames) ?? [])
  }
}

public struct DrawingRunAttemptEvidence: Codable, Hashable, Sendable {
  public let intent: DrawingRunIntent
  public let baselines: [DrawingRunMediaReference]
  public let terminalFrames: [DrawingRunMediaReference]
  public let progressFrames: [DrawingRunProgressFrame]
  public let mediaCoverage: DrawingRunMediaCoverage?
  public let missingCoverageReason: String?
  /// Controller operation evidence, not physical-motion or ink measurements.
  /// Nil means execution timing/frontiers were not retained for this attempt.
  public let executionProgress: DrawingPlanProgressSnapshot?
  public init(intent: DrawingRunIntent, baselines: [DrawingRunMediaReference],
    terminalFrames: [DrawingRunMediaReference], mediaCoverage: DrawingRunMediaCoverage? = nil,
    missingCoverageReason: String? = nil, executionProgress: DrawingPlanProgressSnapshot? = nil,
    progressFrames: [DrawingRunProgressFrame] = []) {
    self.intent = intent; self.baselines = baselines; self.terminalFrames = terminalFrames
    self.progressFrames = progressFrames
    self.mediaCoverage = mediaCoverage; self.missingCoverageReason = missingCoverageReason
    self.executionProgress = executionProgress
  }
  private enum CodingKeys: String, CodingKey {
    case intent, baselines, terminalFrames, mediaCoverage, missingCoverageReason, executionProgress, progressFrames
  }
  public init(from decoder: any Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    self.init(intent: try v.decode(DrawingRunIntent.self, forKey: .intent),
      baselines: try v.decode([DrawingRunMediaReference].self, forKey: .baselines),
      terminalFrames: try v.decode([DrawingRunMediaReference].self, forKey: .terminalFrames),
      mediaCoverage: try v.decodeIfPresent(DrawingRunMediaCoverage.self, forKey: .mediaCoverage),
      missingCoverageReason: try v.decodeIfPresent(String.self, forKey: .missingCoverageReason),
      executionProgress: try v.decodeIfPresent(DrawingPlanProgressSnapshot.self, forKey: .executionProgress),
      progressFrames: try v.decodeIfPresent([DrawingRunProgressFrame].self, forKey: .progressFrames) ?? [])
  }
}
