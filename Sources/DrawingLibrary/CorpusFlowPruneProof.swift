import Foundation
import PlotterModel
import PortraitCore

/// A committed Flow judgment and the Drawing from which both visible masks
/// were projected. The operator's previous mask can be a sibling DX Drawing.
public struct CorpusFlowPruneProof: Codable, Equatable, Sendable {
  public let event: CorpusBlob
  public let rootFeatures: CorpusBlob
  public let root: DrawingRef
  public let rootProof: CorpusDrawingProof
  public let unchangedBasis: [BasisMarker]?

  public struct BasisMarker: Codable, Equatable, Sendable {
    public let reference: AssessmentRef
    public let record: CorpusBlob
  }

  package static let maximumUnchangedBasis = CorpusLimits.links

  private struct Action: Decodable {
    enum Kind: String, Decodable { case remove, restore, undo, redo, completeTarget }
    let id, candidateID: UUID
    let parentRevisionID, operationID: UUID?
    let action: Kind
    let affectedStrokeIDs, removedStrokeIDs: [StrokeID]
    let undoOperationIDs, redoOperationIDs: [UUID]
  }

  func verifyEvent(_ ref: AssessmentRef) throws {
    try rootFeatures.verify()
    let markers = unchangedBasis ?? []
    guard markers.count <= Self.maximumUnchangedBasis, Set(markers.map(\.reference)).count == markers.count,
      try action(ref, event: event).action != .completeTarget else {
      throw CorpusError.invalid("Invalid changed Flow mask or retained completion chain.")
    }
    for marker in markers {
      guard marker.reference.issuer == ref.issuer,
        try action(marker.reference, event: marker.record).action == .completeTarget else {
        throw CorpusError.invalid("Unchanged Flow edit basis is missing its exact completion marker.")
      }
    }
  }

  private func action(_ ref: AssessmentRef, event: CorpusBlob) throws -> Action {
    struct Wire: Decodable {
      struct Reviewer: Decodable { let kind, id: String }
      struct Answer: Decodable { let value: Action }
      let reviewer: Reviewer
      let answer: Answer
    }
    try event.verify()
    let assessment = try ExchangeAssessment(originalJSON: event.bytes)
    let wire = try JSONDecoder().decode(Wire.self, from: event.bytes)
    let action = wire.answer.value
    guard event.digest == ref.digest, assessment.identity == ref.identity, action.id == ref.revision,
      assessment.answerType == "adaptiveplotter.flow-pruning", assessment.unsupportedReasons.isEmpty,
      assessment.requiredFeatures.isEmpty, assessment.supersedes.isEmpty,
      wire.reviewer.kind == "human", wire.reviewer.id == "local-operator",
      assessment.supportingAssets.count == 2, assessment.targets.count == 1,
      case .asset(let target) = assessment.targets[0], target == assessment.supportingAssets[0],
      target.object == rootFeatures.digest, target.byteLength == UInt64(rootFeatures.bytes.count),
      target.mediaType == "application/json", target.encoding == "utf8-json" else {
      throw CorpusError.invalid("Flow correction differs from its admitted human operation.")
    }
    return action
  }

  func verify(_ ref: AssessmentRef, basis: CorpusAttempt, successor: CorpusAttempt) throws {
    struct Feature: Decodable {
      let id, candidateID: UUID
      let programDigest: ExchangeDigest
      let strokeIDs: [StrokeID]
      let removedIndices: [Int]
    }
    let action = try action(ref, event: event), original = try rootProof.verify(reference: root)
    let feature = try JSONDecoder().decode(Feature.self, from: rootFeatures.bytes)
    let universe = original.strokes.map(\.id)
    guard action.id == successor.id, feature.id == action.candidateID, feature.candidateID == action.candidateID,
      feature.removedIndices.isEmpty, feature.programDigest == ExchangeDigest(original.contentHash),
      feature.strokeIDs == universe else {
      throw CorpusError.invalid("Flow correction does not pin the original stroke universe.")
    }
    if let previous = action.parentRevisionID, basis.id != previous {
      throw CorpusError.invalid("Flow correction differs from its exact preceding prune revision.")
    }
    let before = try mask(basis, from: original), after = try mask(successor, from: original)
    try verifyProducingRevisions(action, basis: basis, successor: successor, removedFromBasis: universe.filter(before.contains))
    let affected = Set(action.affectedStrokeIDs)
    guard before != after, after == Set(action.removedStrokeIDs), affected == before.symmetricDifference(after),
      !affected.isEmpty, action.affectedStrokeIDs == universe.filter(affected.contains),
      action.removedStrokeIDs == universe.filter(after.contains), action.parentRevisionID != nil || before.isEmpty else {
      throw CorpusError.invalid("Flow correction does not replay the exact visible mask change.")
    }
    let valid: Bool
    switch action.action {
    case .remove: valid = after.subtracting(before) == affected && action.operationID == nil && action.undoOperationIDs.last == action.id
    case .restore: valid = before.subtracting(after) == affected && action.operationID == nil && action.undoOperationIDs.last == action.id
    case .undo: valid = action.operationID != nil && action.redoOperationIDs.last == action.operationID
    case .redo: valid = action.operationID != nil && action.undoOperationIDs.last == action.operationID
    case .completeTarget: valid = false
    }
    guard valid else { throw CorpusError.invalid("Flow mask action disagrees with the retained edit operation.") }
  }

  private func verifyProducingRevisions(_ latest: Action, basis: CorpusAttempt, successor: CorpusAttempt,
    removedFromBasis: [StrokeID]) throws {
    let markers = unchangedBasis ?? []
    guard successor.drawing == root || successor.program?.id == ProgramID(latest.id) else {
      throw CorpusError.invalid("The changed Flow mask does not bind its exact producing revision.")
    }
    if basis.drawing == root {
      guard markers.isEmpty else { throw CorpusError.invalid("The original Flow mask has no completion chain to replay.") }
      return
    }
    var producing = latest.parentRevisionID
    for marker in markers {
      let prior = try action(marker.reference, event: marker.record)
      guard prior.id == producing, prior.candidateID == latest.candidateID, prior.action == .completeTarget,
        prior.affectedStrokeIDs.isEmpty, prior.operationID == nil, prior.removedStrokeIDs == removedFromBasis else {
        throw CorpusError.invalid("The Flow completion chain does not prove unchanged membership.")
      }
      producing = prior.parentRevisionID
    }
    guard let producing, basis.program?.id == ProgramID(producing) else {
      throw CorpusError.invalid("The preceding Flow mask does not bind its exact producing revision.")
    }
  }

  private func mask(_ attempt: CorpusAttempt, from original: DrawingProgram) throws -> Set<StrokeID> {
    let mismatch = CorpusError.invalid("Flow mask is not an exact Drawing projection from the retained root.")
    guard let ref = attempt.drawing, let proof = attempt.drawingProof, let program = attempt.program,
      rootProof.input == proof.input else { throw mismatch }
    if ref == root {
      guard program == original, proof == rootProof else { throw mismatch }
      return []
    }
    struct Producer: Decodable {
      let profile, action: String
      let strokeIDs: [StrokeID]
      let parent, universe: DrawingRef
      let before, after: ExchangeDigest
    }
    let producer = try JSONDecoder().decode(Producer.self, from: proof.producer.bytes)
    let kept = program.strokes.map(\.id)
    guard proof.parent == .present(root), producer.profile == "adaptiveplotter.stroke-membership/1",
      producer.action == "membership", producer.parent == root, producer.universe == root,
      producer.before == ExchangeDigest(original.contentHash), producer.after == ExchangeDigest(program.contentHash),
      producer.strokeIDs == kept, program.fieldExtent == original.fieldExtent, program.source == original.source,
      try DrawingStrokeMembership.apply(.membership(kept), to: original, universe: original) == program.strokes else { throw mismatch }
    return Set(original.strokes.map(\.id)).subtracting(kept)
  }
}

extension DrawingLibrary {
  func corpusFlowPruneProof(assessment ref: AssessmentRef, root: DrawingRef,
    unchangedBasis: [AssessmentRef]) throws -> CorpusFlowPruneProof {
    guard unchangedBasis.count <= CorpusFlowPruneProof.maximumUnchangedBasis else {
      throw CorpusError.limit("Flow completion markers.")
    }
    guard let (_, proof) = try corpusDrawingProof(root), let db = try commonReadDatabase() else {
      throw CorpusError.invalid("Exact Flow source Drawing or judgment is unavailable.")
    }
    return try db.readSnapshot { db in
      func exactFiles(_ reference: AssessmentRef) throws -> VerifiedExchangeFiles {
        try assertSourceReference(.assessment(reference), database: db)
        guard let selected = try publicationCandidates(.assessment(reference), database: db).first else {
          throw CorpusError.invalid("Exact Flow judgment publication is unavailable.")
        }
        return try publicationFiles(selected, database: db)
      }
      let files = try exactFiles(ref)
      let bytes = try files.record(ref.digest)
      let event = try ExchangeAssessment(originalJSON: bytes)
      guard let target = event.targets.first, case .asset(let asset) = target else {
        throw CorpusError.invalid("Exact Flow stroke feature basis is unavailable.")
      }
      let features = try files.record(asset.object, maximumBytes: CorpusLimits.blobBytes)
      let markers = try unchangedBasis.map { reference in
        try CorpusFlowPruneProof.BasisMarker(reference: reference,
          record: .init(exactFiles(reference).record(reference.digest)))
      }
      return .init(event: .init(bytes), rootFeatures: .init(features), root: root, rootProof: proof,
        unchangedBasis: markers.isEmpty ? nil : markers)
    }
  }
}
