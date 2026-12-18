import Foundation
import PortraitCore
import DrawingLibrary
import PlotterModel

/// Validate recorded operations against their immutable original stroke positions.
/// Nothing in this replay proposes, scores, or fits new edits.
extension StudioFlowArchive {
  static func heads(_ edits: [FlowPortfolioPruneRevision],
    candidates: [UUID: FlowPortfolioCandidate]) throws -> [UUID: FlowPortfolioPruneRevision] {
    func require(_ valid: Bool, _ message: String) throws {
      guard valid else { throw FlowPortfolioError.invalid(message) }
    }
    var lastEdit: [UUID: FlowPortfolioPruneRevision] = [:]
    var applied: [UUID: FlowPortfolioPruneRevision] = [:]
    for edit in edits {
      try Task.checkCancellation()
      try require(applied[edit.id] == nil, "Duplicate pruning revision.")
      guard let candidate = candidates[edit.candidateID] else { throw FlowPortfolioError.invalid("Pruning candidate is missing.") }
      let prior = lastEdit[edit.candidateID]
      try require(edit.parentRevisionID == prior?.id, "Pruning must extend its exact current revision.")
      let affected = Set(edit.affectedIndices), removed = Set(edit.removedIndices)
      try require(edit.affectedIndices == affected.sorted() && edit.removedIndices == removed.sorted()
        && affected.union(removed).allSatisfy { (0..<candidate.strokeCount).contains($0) },
        "Pruning indices must identify original strokes in order.")
      var expected = Set(prior?.removedIndices ?? []), undo = prior?.undoOperationIDs ?? [], redo = prior?.redoOperationIDs ?? []
      switch edit.action {
      case .remove:
        try require(edit.modelID == nil && edit.operationID == nil && !affected.isEmpty && affected.isDisjoint(with: expected), "Invalid human removal.")
        expected.formUnion(affected); undo.append(edit.id); redo = []
      case .restore:
        try require(edit.modelID == nil && edit.operationID == nil && !affected.isEmpty && affected.isSubset(of: expected), "Invalid human restoration.")
        expected.subtract(affected); undo.append(edit.id); redo = []
      case .modelProposal:
        try require(prior == nil && edit.modelID?.isEmpty == false && edit.operationID == nil, "Generated pruning must remain an attributed initial proposal.")
        guard let probabilities = edit.probabilities, probabilities.count == candidate.strokeCount,
          probabilities.allSatisfy({ $0.isFinite && (0...1).contains($0) }), let threshold = edit.threshold,
          threshold.isFinite, (0.5...1).contains(threshold), edit.policy == "threshold-keep-one-v1" else {
          throw FlowPortfolioError.invalid("Generated pruning has no exact inference receipt.")
        }
        var proposed = Set(probabilities.indices.filter { probabilities[$0] >= threshold })
        if proposed.count == probabilities.count, let keep = probabilities.indices.min(by: { probabilities[$0] < probabilities[$1] }) { proposed.remove(keep) }
        try require(proposed == affected, "Generated mask differs from its retained probabilities.")
        expected = affected; undo = []; redo = []
      case .inheritedSelection:
        try require(prior == nil && edit.modelID == nil && edit.operationID == nil, "Inherited selection must be the initial attributed mask.")
        if let inheritedID = edit.inheritedFromRevisionID {
          guard let inherited = applied[inheritedID], let parent = candidates[inherited.candidateID] else {
            throw FlowPortfolioError.invalid("Inherited selection source is unavailable.")
          }
          try require(parent.programHash == candidate.programHash && parent.sourceID == candidate.sourceID
            && inherited.removedIndices == edit.removedIndices && edit.historicalRecord == nil,
            "Inherited mask differs from the exact earlier geometry.")
        } else { try require(edit.historicalRecord != nil, "Historical selection must retain its original provenance record.") }
        expected = affected; undo = []; redo = []
      case .completeTarget:
        try require(affected.isEmpty && edit.modelID == nil && edit.operationID == nil, "Target completion cannot change geometry or invent machine labels.")
      case .undo, .redo:
        let targetID = edit.action == .undo ? undo.popLast() : redo.popLast()
        guard let targetID, let target = applied[targetID] else { throw FlowPortfolioError.invalid("Undo or redo has no valid operation.") }
        try require(targetID == edit.operationID && target.candidateID == edit.candidateID
          && target.affectedIndices == edit.affectedIndices && edit.modelID == nil, "Undo or redo differs from its target operation.")
        let remove = (target.action == .remove) == (edit.action == .redo)
        if remove { expected.formUnion(affected) } else { expected.subtract(affected) }
        if edit.action == .undo { redo.append(targetID) } else { undo.append(targetID) }
      }
      if edit.action != .modelProposal {
        try require(edit.probabilities == nil && edit.threshold == nil && edit.policy == nil, "Human edits cannot impersonate a model inference receipt.")
      }
      if edit.action != .inheritedSelection {
        try require(edit.inheritedFromRevisionID == nil && edit.historicalRecord == nil, "Only an inherited selection can carry inherited provenance.")
      }
      try require(expected == removed && undo == edit.undoOperationIDs && redo == edit.redoOperationIDs, "Pruning mask or undo history differs from its operations.")
      lastEdit[edit.candidateID] = edit; applied[edit.id] = edit
    }
    return lastEdit
  }
}

extension StudioFlowArchive {
  /// Canonical locators name only an Assessment. A later row cannot be ruled out
  /// until every locator resolves. This index lives for one verified read only.
  func pruning(session: FlowPortfolioSession, selected: FlowPortfolioCandidate, drawing: Drawing) async throws
    -> (head: FlowPortfolioPruneRevision?, digest: ExchangeDigest) {
    var cursor: DrawingLibraryRecordCursor?
    var ordered: [Int: DrawingLibraryRecord] = [:]
    var remaining = 64 << 20
    repeat {
      try Task.checkCancellation()
      let page = try await library.records(kind: Self.kind("prune"), limit: 64, after: cursor, maximumPayloadBytes: 4 << 20)
      for row in page.entries {
        try Task.checkCancellation()
        guard ordered.count < 10_000, row.payload.count <= remaining else {
          throw FlowPortfolioError.unavailable("Archive pruning index exceeds its safe read limit.")
        }
        remaining -= row.payload.count
        let json = try ExchangeJSON.validate(row.payload)
        guard let order = json["ordinal"] as? Int, order >= 0, ordered[order] == nil,
          row.inputs.isEmpty, row.assets.isEmpty, row.photos.isEmpty else {
          throw FlowPortfolioError.invalid("Ambiguous pruning row or ordinal.")
        }
        ordered[order] = row
      }
      cursor = page.next
    } while cursor != nil

    var candidates = [selected.id: selected]
    if let current = session.currentCandidateID, current != selected.id {
      candidates[current] = try Self.candidate(await row("candidate", current))
    }
    var orderedBases: [UUID: ExchangeDigest] = [:]
    var inherited: ImportedMasks?
    var evidenceLengths: [ExchangeDigest: Int] = [:]
    var revisions: [FlowPortfolioPruneRevision] = []
    var digests: [ExchangeDigest] = []
    let budget = FlowFeatureReadBudget()
    var lastPublication: (DrawingLibraryFeedbackRef, ValidatedExchangePackage)?
    for ordinal in 0..<ordered.count {
      try Task.checkCancellation()
      guard let record = ordered[ordinal],
        let fields = try ExchangeJSON.validate(record.payload)["value"] as? [String: Any]
      else { throw FlowPortfolioError.invalid("Pruning history has a missing ordinal.") }
      var edit: FlowPortfolioPruneRevision
      var basis: FlowPortfolioFeatureCapsule?
      if fields["feedback"] != nil {
        guard Set(fields.keys).isSubset(of: ["id", "feedback", "drawing"]) else {
          throw FlowPortfolioError.invalid("Conflicting inline and canonical pruning history.")
        }
        let entity = try Self.decode(FlowFeedbackNavigation.self, record)
        let ref = entity.value.feedback
        guard entity.ordinal == ordinal, ref.assessment.issuer == session.id,
          ref.assessment.revision == record.id, ref.ranking == nil else {
          throw FlowPortfolioError.invalid("Pruning assessment locator belongs to another revision.")
        }
        let package: ValidatedExchangePackage
        if let previous = lastPublication, previous.0 == ref.publication { package = previous.1 }
        else {
          package = try await library.feedback(ref.publication)
          lastPublication = (ref.publication, package)
        }
        edit = try FlowFeedbackReader.value(FlowPortfolioPruneRevision.self, reference: ref,
          id: record.id, package: package, budget: budget)
        guard let target = package.assessments[ref.assessment]?.supportingAssets.first else {
          throw FlowPortfolioError.invalid("Pruning stroke basis is unavailable.")
        }
        basis = try FlowFeedbackReader.feature(target, package: package, budget: budget)
        edit.drawing = entity.value.drawing
      } else {
        let entity = try Self.decode(FlowPortfolioPruneRevision.self, record)
        edit = entity.value
        guard entity.ordinal == ordinal, edit.action == .modelProposal || edit.action == .inheritedSelection else {
          throw FlowPortfolioError.invalid("Human pruning has no canonical assessment.")
        }
        if let evidence = edit.historicalRecord {
          try Self.validate(evidence)
          guard edit.action == .inheritedSelection, edit.inheritedFromRevisionID == nil else {
            throw FlowPortfolioError.invalid("Contradictory inherited mask evidence.")
          }
          if inherited == nil { inherited = try await importedMasks(archive: session.id) }
          let digest = try ExchangeDigest(evidence.sha256)
          guard let inherited, inherited.assets.contains(digest), var recorded = inherited.edits[edit.id] else {
            throw FlowPortfolioError.invalid("Missing imported mask evidence.")
          }
          // The imported revision can acquire a local Drawing pointer later.
          recorded.drawing = edit.drawing
          guard recorded == edit else { throw FlowPortfolioError.invalid("Imported mask differs from the archived selection.") }
          if evidenceLengths[digest] == nil {
            guard evidence.byteCount <= remaining else { throw FlowPortfolioError.unavailable("Historical mask evidence exceeds its safe read limit.") }
            let bytes = try await library.asset(digest, maximumBytes: evidence.byteCount)
            remaining -= bytes.count
            evidenceLengths[digest] = bytes.count
          }
          guard evidenceLengths[digest] == evidence.byteCount else {
            throw FlowPortfolioError.invalid("Imported mask evidence length mismatch.")
          }
        }
      }
      guard record.drawings == (edit.drawing.map { [$0] } ?? []) else {
        throw FlowPortfolioError.invalid("Pruning retention references disagree.")
      }
      if candidates[edit.candidateID] == nil {
        let item = try await row("candidate", edit.candidateID)
        guard item.payload.count <= remaining else {
          throw FlowPortfolioError.unavailable("Pruning candidate metadata exceeds its safe read limit.")
        }
        remaining -= item.payload.count
        candidates[edit.candidateID] = try Self.candidate(item)
      }
      if let basis {
        let order = try ExchangeDigest.hash(DrawingArtifactCoding.encoder().encode(basis.strokeIDs))
        guard orderedBases[edit.candidateID, default: order] == order, let candidate = candidates[edit.candidateID],
          basis.programDigest.description == candidate.programHash, basis.sourceID == candidate.sourceID,
          basis.recipe == candidate.recipe, basis.strokeIDs.count == candidate.strokeCount,
          candidate.id != selected.id || (basis.strokeIDs == drawing.program.strokes.map(\.id)
            && basis.producer.id == drawing.producer.id && basis.producer.version == drawing.producer.version
            && basis.producer.record.object == drawing.producer.record) else {
          throw FlowPortfolioError.invalid("Pruning answer does not match the ordered candidate stroke basis.")
        }
        orderedBases[edit.candidateID] = order
      }
      revisions.append(edit)
      if edit.candidateID == selected.id { digests.append(.hash(record.payload)) }
    }
    let heads = try Self.heads(revisions, candidates: candidates)
    if let current = session.currentPruneRevisionID {
      guard let owner = session.currentCandidateID, heads[owner]?.id == current else {
        throw FlowPortfolioError.invalid("The recorded current pruning revision cannot be verified.")
      }
    }
    return try (heads[selected.id], ExchangeDigest.hash(DrawingArtifactCoding.encoder().encode(digests)))
  }
}

extension StudioFlowArchive {
  private struct ImportedMasks {
    let edits: [UUID: FlowPortfolioPruneRevision]
    let assets: Set<ExchangeDigest>
  }

  /// Only pre-session imports can cite a blob instead of an earlier revision.
  /// Require both the exact imported edit and its referenced original bytes.
  private func importedMasks(archive: UUID) async throws -> ImportedMasks {
    struct Plan: Decodable {
      struct Snapshot: Decodable { let id: UUID; let pruneRevisions: [FlowPortfolioPruneRevision] }
      let profile: String
      let snapshot: Snapshot
    }
    let key = DrawingLibraryRecordKey(kind: "adaptiveplotter.flow-historical-archive/1", id: archive)
    guard let row = try await library.record(key, maximumPayloadBytes: 2 << 20), row.assets.count <= 10_001,
      row.drawings.isEmpty, row.photos.isEmpty, row.inputs.isEmpty else {
      throw FlowPortfolioError.unavailable("The imported mask archive is missing.")
    }
    let json = try ExchangeJSON.validate(row.payload)
    guard json["profile"] as? String == key.kind, let hash = json["plan"] as? String,
      row.assets.contains(try ExchangeDigest(hash)) else { throw FlowPortfolioError.invalid("Invalid imported mask inventory.") }
    let bytes = try await library.asset(ExchangeDigest(hash), maximumBytes: 16 << 20)
    let plan = try JSONDecoder().decode(Plan.self, from: bytes)
    guard plan.profile == "adaptiveplotter.personal-flow-recovery/1", plan.snapshot.id == archive,
      plan.snapshot.pruneRevisions.count <= 10_000 else {
      throw FlowPortfolioError.invalid("Missing or inconsistent imported pruning history.")
    }
    var edits: [UUID: FlowPortfolioPruneRevision] = [:]
    for revision in plan.snapshot.pruneRevisions where revision.historicalRecord != nil {
      try Task.checkCancellation()
      guard edits.updateValue(revision, forKey: revision.id) == nil else {
        throw FlowPortfolioError.invalid("Duplicate imported mask.")
      }
    }
    return ImportedMasks(edits: edits, assets: Set(row.assets))
  }
}
