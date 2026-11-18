import Foundation
import DrawingLibrary
import PortraitCore
import PortraitArtists
import PlotterModel

struct FlowPendingRetainedWrite: Sendable {
  let prepared: [DrawingLibraryPreparedRetention]
  let next: FlowPortfolioSnapshot
  let records: [DrawingLibraryRecord]
  let assets: [DrawingLibraryClosureAsset]
  let publishedBlobs: [FlowPortfolioBlob]
  let feedback: FlowPreparedFeedback?
  let feedbackIntent: DrawingLibraryCommitIntent
  var authoredCommitted = false
}

struct FlowPreparedDrawing {
  let retentions: [DrawingLibraryPreparedRetention]
  let publicationAssets: FlowRetainedAssets?
}

struct FlowRetainedAssets {
  let blobs: Set<FlowPortfolioBlob>
  let supportDigests: Set<ExchangeDigest>
  let capsuleIDs: Set<UUID>
  let assets: [DrawingLibraryClosureAsset]
}

extension FlowPortfolioStore {
  @discardableResult package func applyPrune(candidateID: UUID, action: FlowPruneAction,
    indices: [Int] = [], modelID: String? = nil, inheritedFromRevisionID: UUID? = nil,
    probabilities: [Double]? = nil, threshold: Double? = nil, policy: String? = nil) async throws -> FlowPortfolioPruneRevision {
    let value = try candidate(candidateID), prior = state.latestPrune(candidateID: candidateID)
    guard Set(indices).count == indices.count, indices.allSatisfy({ (0..<value.strokeCount).contains($0) }) else {
      throw FlowPortfolioError.invalid("Pruning must name distinct original stroke indices.")
    }
    var removed = Set(prior?.removedIndices ?? []), affected = Set(indices)
    var undo = prior?.undoOperationIDs ?? [], redo = prior?.redoOperationIDs ?? []
    var operationID: UUID?
    let id = UUID()
    switch action {
    case .remove:
      guard modelID == nil, !affected.isEmpty, affected.isDisjoint(with: removed) else {
        throw FlowPortfolioError.invalid("Removal must name visible lines and be attributed to the human.")
      }
      removed.formUnion(affected); undo.append(id); redo = []
    case .restore:
      guard modelID == nil, !affected.isEmpty, affected.isSubset(of: removed) else {
        throw FlowPortfolioError.invalid("Restoration must name removed original lines.")
      }
      removed.subtract(affected); undo.append(id); redo = []
    case .modelProposal:
      guard prior == nil, let modelID, !modelID.isEmpty else {
        throw FlowPortfolioError.invalid("A learned mask is the initial proposal, before human pruning.")
      }
      guard let probabilities, probabilities.count == value.strokeCount,
        probabilities.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
        let threshold, threshold.isFinite, (0.5...1).contains(threshold), policy == "threshold-keep-one-v1" else {
        throw FlowPortfolioError.invalid("Learned pruning requires its exact probabilities, threshold and policy.")
      }
      var proposed = Set(probabilities.indices.filter { probabilities[$0] >= threshold })
      if proposed.count == probabilities.count, let keep = probabilities.indices.min(by: { probabilities[$0] < probabilities[$1] }) { proposed.remove(keep) }
      guard proposed == affected else { throw FlowPortfolioError.invalid("Learned mask differs from its retained inference policy.") }
      removed = affected; undo = []; redo = []
    case .inheritedSelection:
      guard prior == nil, modelID == nil, let inheritedFromRevisionID,
        let inherited = state.pruneRevisions.first(where: { $0.id == inheritedFromRevisionID }),
        let parent = state.candidates.first(where: { $0.id == inherited.candidateID }),
        parent.programHash == value.programHash, parent.sourceID == value.sourceID,
        inherited.removedIndices == affected.sorted() else {
        throw FlowPortfolioError.invalid("An inherited selection requires the exact earlier drawing and mask.")
      }
      removed = affected; undo = []; redo = []
    case .completeTarget:
      guard indices.isEmpty, modelID == nil else { throw FlowPortfolioError.invalid("A completed target is an explicit human judgment of the current mask.") }
      affected = []
    case .undo, .redo:
      guard indices.isEmpty, modelID == nil else { throw FlowPortfolioError.invalid("Undo and redo select their recorded operation automatically.") }
      let targetID = action == .undo ? undo.popLast() : redo.popLast()
      guard let targetID, let target = state.pruneRevisions.first(where: { $0.id == targetID && $0.candidateID == candidateID }),
        target.action == .remove || target.action == .restore else { throw FlowPortfolioError.unavailable("There is no edit to undo or redo.") }
      operationID = targetID; affected = Set(target.affectedIndices)
      let shouldRemove = (target.action == .remove) == (action == .redo)
      if shouldRemove { removed.formUnion(affected) } else { removed.subtract(affected) }
      if action == .undo { redo.append(targetID) } else { undo.append(targetID) }
    }
    // An empty target is valid curation evidence; export refuses it as a plot.
    let revision = FlowPortfolioPruneRevision(id: id, createdAt: Date(), candidateID: candidateID,
      parentRevisionID: prior?.id, action: action, affectedIndices: affected.sorted(), removedIndices: removed.sorted(),
      modelID: modelID, operationID: operationID, inheritedFromRevisionID: inheritedFromRevisionID,
      historicalRecord: nil, probabilities: probabilities, threshold: threshold, policy: policy, undoOperationIDs: undo, redoOperationIDs: redo)
    let isHumanEdit = action != .modelProposal && action != .inheritedSelection
    if isHumanEdit {
      let began = DispatchTime.now().uptimeNanoseconds
      _ = try await captureFeatures(candidateID: candidateID, id: revision.id, removedIndices: revision.removedIndices)
      DrawingLibraryDiagnostics.shared.recordDuration("prune.features", since: began)
    }
    var next = state; next.pruneRevisions.append(revision)
    if isHumanEdit {
      next.currentCandidateID = candidateID; next.selectedSourceID = value.sourceID
      next.currentRoundID = value.roundID; next.currentPruneRevisionID = id
    }
    if isHumanEdit && removed.count < value.strokeCount {
      let began = DispatchTime.now().uptimeNanoseconds
      let prepared = try await prepareDrawing(candidateID: candidateID, revision: revision, next: &next,
        bundlesPublicationAssets: true)
      DrawingLibraryDiagnostics.shared.recordDuration("prune.prepare", since: began)
      let commitBegan = DispatchTime.now().uptimeNanoseconds
      try await commitPrepared(prepared, next: next)
      DrawingLibraryDiagnostics.shared.recordDuration("prune.commit", since: commitBegan)
    } else { try await commit(next) }
    return revision
  }

  package func retainedDrawing(candidateID: UUID, revisionID: UUID? = nil) async throws -> Drawing {
    guard let candidate = state.candidates.first(where: { $0.id == candidateID }) else { throw FlowPortfolioError.unavailable("Choose a drawing first.") }
    let revision = revisionID.flatMap { id in state.pruneRevisions.first { $0.id == id && $0.candidateID == candidateID } }
    if revisionID != nil, revision == nil { throw FlowPortfolioError.invalid("The exact edit is unavailable.") }
    if let ref = revision?.drawing ?? (revision == nil || revision?.removedIndices.isEmpty == true ? candidate.drawing : nil) {
      return try await storage.library.drawing(ref)
    }
    var next = state
    let prepared = try await prepareDrawing(candidateID: candidateID, revision: revision, next: &next)
    try await commitPrepared(prepared, next: next)
    let reference: DrawingRef?
    if let revisionID { reference = state.pruneRevisions.first { $0.id == revisionID && $0.candidateID == candidateID }?.drawing }
    else { reference = state.candidates.first { $0.id == candidateID }?.drawing }
    guard let reference else { throw DrawingExchangeError.mismatchedParent }
    return try await storage.library.drawing(reference)
  }

  /// Prepare exact parent and child refs before publishing their domain action.
  func prepareDrawing(candidateID: UUID, revision: FlowPortfolioPruneRevision?, next: inout FlowPortfolioSnapshot,
    bundlesPublicationAssets: Bool = false) async throws -> FlowPreparedDrawing {
    pinCandidate(candidateID); defer { unpinCandidate(candidateID) }
    guard let index = next.candidates.firstIndex(where: { $0.id == candidateID }) else { throw FlowPortfolioError.unavailable("Drawing unavailable.") }
    let candidate = next.candidates[index]
    let existing: DrawingRef?
    if let revision {
      let prior = state.latestPrune(candidateID: candidateID)
      // Only an unchanged membership target can reuse the prior revision.
      existing = revision.drawing
        ?? (revision.removedIndices.isEmpty ? candidate.drawing : nil)
        ?? (prior?.removedIndices == revision.removedIndices ? prior?.drawing : nil)
    } else { existing = candidate.drawing }
    if let existing {
      _ = try await storage.library.drawing(existing)
      if let revision, let revisionIndex = next.pruneRevisions.firstIndex(where: { $0.id == revision.id }) {
        next.pruneRevisions[revisionIndex].drawing = existing
      } else { next.candidates[index].drawing = existing }
      return .init(retentions: [], publicationAssets: nil)
    }
    try await restoreHistoryCandidate(candidateID)
    if candidate.drawing == nil, temporaryDrawings[candidateID] == nil,
      let historical = try await historicalDrawing(candidateID) {
      let photo = try await sourcePhoto(candidate.sourceID)
      let raster = try await candidateRaster(candidateID), bytes = try await sourceData(candidate.sourceID)
      let input = try PortraitDrawingImages.input(result: .init(raster: raster, program: historical.program),
        data: bytes, photo: photo, identity: .init(issuer: photo.reference.issuer, revision: candidateID))
      let prepared = try Drawing(program: historical.program, input: input.map { .present($0.reference) } ?? historical.input,
        parent: historical.parent, producer: historical.producer, units: historical.units)
      try admitTemporaryDrawing(prepared, input: input)
      temporaryDrawings[candidateID] = prepared
      if let input { drawingInputs[candidateID] = input }
    }
    // The retained base already supplies its input closure.
    let closure: DrawingLibraryRetainedClosure = candidate.drawing == nil
      ? (drawingInputs[candidateID].map { DrawingLibraryRetainedClosure(input: $0) } ?? .empty) : .empty
    var prepared: [DrawingLibraryPreparedRetention] = []
    let drawing: Drawing
    if let revision, !revision.removedIndices.isEmpty {
      guard revision.removedIndices.count < candidate.strokeCount else { throw DrawingExchangeError.allStrokesRemoved }
      let base: Drawing
      if let reference = candidate.drawing { base = try await storage.library.drawing(reference) }
      else {
        let available: Drawing?
        if let temporary = temporaryDrawings[candidateID] { available = temporary }
        else { available = try await historicalDrawing(candidateID) }
        guard let temporary = available else { throw FlowPortfolioError.unavailable("This generated drawing was temporary; its geometry is unavailable.") }
        let parent = try await storage.library.prepareRetention(temporary, title: candidate.title, reason: "required-edit-parent", closure: closure, intent: .init(id: candidateID))
        prepared.append(parent); base = parent.drawing; next.candidates[index].drawing = parent.reference
      }
      guard let reference = base.reference else { throw DrawingExchangeError.mismatchedParent }
      let removed = Set(revision.removedIndices)
      let kept = base.program.strokes.enumerated().filter { !removed.contains($0.offset) }.map { $0.element.id }
      drawing = try base.applying(.membership(kept), to: reference, programID: ProgramID(revision.id))
    } else if let reference = candidate.drawing { drawing = try await storage.library.drawing(reference) }
    else if let temporary = temporaryDrawings[candidateID] { drawing = temporary }
    else if let historical = try await historicalDrawing(candidateID) { drawing = historical }
    else { throw FlowPortfolioError.unavailable("This generated drawing was temporary; its geometry is unavailable.") }
    let assetsBegan = DispatchTime.now().uptimeNanoseconds
    let publicationAssets = bundlesPublicationAssets && drawing.reference == nil
      ? try await retainedAssets(durableAssets(next)) : nil
    if bundlesPublicationAssets { DrawingLibraryDiagnostics.shared.recordDuration("prune.prepare.assets", since: assetsBegan) }
    let childBegan = DispatchTime.now().uptimeNanoseconds
    let retained = try await storage.library.prepareRetention(drawing, title: candidate.title,
      reason: revision == nil ? "chosen" : "committed-stroke-edit", closure: closure,
      publicationAssets: publicationAssets?.assets ?? [], intent: .init(id: revision?.id ?? candidateID))
    if bundlesPublicationAssets { DrawingLibraryDiagnostics.shared.recordDuration("prune.prepare.child", since: childBegan) }
    prepared.append(retained)
    if let revision, let index = next.pruneRevisions.firstIndex(where: { $0.id == revision.id }) { next.pruneRevisions[index].drawing = retained.reference }
    else { next.candidates[index].drawing = retained.reference }
    return .init(retentions: prepared, publicationAssets: publicationAssets)
  }

  private func retainedAssets(_ blobs: [FlowPortfolioBlob]) async throws -> FlowRetainedAssets {
    let support = Set(featureSupportingAssets.keys), capsules = Set(featureCapsules.keys)
    let features = try featureClosureAssets()
    return .init(blobs: Set(blobs), supportDigests: support, capsuleIDs: capsules,
      assets: try await storage.closureAssets(blobs) + features)
  }

  func commitPrepared(_ prepared: FlowPreparedDrawing, next: FlowPortfolioSnapshot) async throws {
    if prepared.retentions.isEmpty {
      if next != state { try await commit(next) }
      return
    }
    guard !writeAdmissionActive, pendingGraphWrite == nil, pendingRetainedWrite == nil else { throw FlowPortfolioError.conflict("Recover the pending Library action before accepting another action.") }
    guard next.revision == state.revision else { throw FlowPortfolioError.conflict("The authoring session changed while this action was being prepared.") }
    if FlowPortfolioSelection(next) != FlowPortfolioSelection(state) { selectionOwner = UUID() }
    writeAdmissionActive = true; defer { writeAdmissionActive = false; trimTransientCaches() }
    var next = next; next.revision = state.revision + 1
    try FlowPortfolioValidation.validate(next)
    let feedback = try await prepareFeedback(next: &next)
    let records = try graphRecords(next), publishedBlobs = durableAssets(next)
    let assets: [DrawingLibraryClosureAsset]
    if let reused = prepared.publicationAssets, reused.blobs == Set(publishedBlobs),
      reused.supportDigests == Set(featureSupportingAssets.keys), reused.capsuleIDs == Set(featureCapsules.keys) {
      assets = reused.assets
    } else {
      assets = try await retainedAssets(publishedBlobs).assets
    }
    pendingRetainedWrite = .init(prepared: prepared.retentions, next: next, records: records, assets: assets, publishedBlobs: publishedBlobs, feedback: feedback, feedbackIntent: .init())
    try await finishPendingRetainedWrite()
  }
  func finishPendingRetainedWrite() async throws {
    guard var write = pendingRetainedWrite else { return }
    if let feedback = write.feedback {
      if !write.authoredCommitted {
        // Explicit authored fact is independent of the human judgment. Its
        // stable retention tokens are distinct from the feedback commit intent.
        _ = try await storage.library.commitRetentions(write.prepared, assets: write.assets)
        write.authoredCommitted = true; pendingRetainedWrite = write
      }
      _ = try await storage.library.commitFeedback(feedback.package, records: write.records, intent: write.feedbackIntent)
      try? FileManager.default.removeItem(at: feedback.temporaryRoot)
    } else {
      _ = try await storage.library.commitRetentions(write.prepared, records: write.records, assets: write.assets)
    }
    markPublished(write.records, assets: write.assets)
    storage.markPublished(write.publishedBlobs)
    state = write.next; pendingRetainedWrite = nil
  }
  package func closeLibrary() async { await storage.library.closeLibrary() }
}
