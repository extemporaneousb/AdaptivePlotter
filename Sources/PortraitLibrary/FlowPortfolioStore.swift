import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
import DrawingLibrary

/// Authoring session and typed domain graph; the common Library owns persistence.
package actor FlowPortfolioStore {
  package nonisolated let library: DrawingLibrary
  let storage: FlowAuthoringArtifacts
  let history: FlowAuthoringHistory
  var historyFault: (@Sendable (FlowAuthoringHistoryBoundary) throws -> Void)?
  var state: FlowPortfolioSnapshot
  var committedRecords = Set<DrawingLibraryRecordKey>()
  var inFlightCandidates: [UUID: Int] = [:]
  var recentTransientRoundIDs: [UUID] = []
  var observedTransientRoundID: UUID?
  var observedTransientSourceID: UUID?
  var observedTransientOptions: PortraitAnalysisOptions?
  var temporaryDrawings: [UUID: Drawing] = [:]
  var drawingInputs: [UUID: FrozenImageInputRecord] = [:]
  var sourcePhotoRecords: [UUID: FrozenPhotoRecord] = [:]
  var publishedPhotoIDs = Set<UUID>()
  var newPhotoMetadataSources = Set<UUID>()
  var photoMetadataProjectionRevision: Int64?
  var photoMetadataProjectionRefs = Set<PhotoRef>()
  var photoMetadataProjectionValues: [PhotoRef: DrawingLibraryPhotoMetadata] = [:]
  var selectionOwner = UUID()
  package var sourceAdoptionDidPersist: (@Sendable () async -> Void)?
  var writeAdmissionActive = false
  var pendingGraphWrite: FlowPendingGraphWrite?
  var pendingRetainedWrite: FlowPendingRetainedWrite?
  var previewArtifacts: [UUID: FlowPortfolioPreviewArtifact] = [:]
  var frozenTrainingViews: [UUID: Data] = [:]
  var featureSupportingAssets: [ExchangeDigest: Data] = [:]
  var featureCapsules: [UUID: FlowPortfolioFeatureCapsule] = [:]
  var populationTrainingCache: PopulationTrainingCache?
  package var lastFeedbackReadStatistics = FlowFeatureReadStatistics()
  let requestedPurpose: FlowPortfolioPurpose?
  package nonisolated let directory: URL

  package init(directory: URL, purpose: FlowPortfolioPurpose? = nil, library: DrawingLibrary? = nil, historyPolicy: FlowAuthoringHistoryPolicy = .init()) {
    let owner = library ?? DrawingLibrary(directoryURL: directory)
    self.library = owner
    storage = FlowAuthoringArtifacts(library: owner)
    history = FlowAuthoringHistory(directory: owner.directoryURL, policy: historyPolicy)
    self.directory = owner.directoryURL; requestedPurpose = purpose
    state = .empty(purpose: purpose ?? .artist)
  }
  package func snapshot() -> FlowPortfolioSnapshot { state }
  package func reloadCommittedState() async throws {
    try await finishPendingGraphWrite(); try await finishPendingRetainedWrite(); try await loadRecords()
    trimTransientCaches()
  }
  func commit(_ next: FlowPortfolioSnapshot, photoMetadata: [DrawingLibraryPhotoMetadataUpdate] = [], feedback: FlowPreparedFeedback? = nil, selectionOwner: UUID? = nil, additionalAssets: [DrawingLibraryClosureAsset] = []) async throws {
    guard next.revision == state.revision else { throw FlowPortfolioError.conflict("The authoring session changed while this action was being prepared.") }
    guard !writeAdmissionActive, pendingGraphWrite == nil, pendingRetainedWrite == nil else {
      throw FlowPortfolioError.conflict("Recover the pending Library action before accepting another action.")
    }
    let priorOwner = self.selectionOwner
    let priorSelection = FlowPortfolioSelection(state)
    let admittedOwner = (priorSelection != FlowPortfolioSelection(next) || selectionOwner != nil)
      ? (selectionOwner ?? UUID()) : priorOwner
    self.selectionOwner = admittedOwner
    do {
      var next = next; next.revision = state.revision + 1
      try FlowPortfolioValidation.validate(next)
      state = try await publishRecords(next, photoMetadata: photoMetadata, feedbackOverride: feedback, additionalAssets: additionalAssets)
      trimTransientCaches()
    } catch {
      // An exact pending publication owns this token through reconciliation.
      // A failure before admission has no such owner and must remain retryable.
      if pendingGraphWrite == nil, pendingRetainedWrite == nil,
        self.selectionOwner == admittedOwner, FlowPortfolioSelection(state) == priorSelection {
        self.selectionOwner = priorOwner
      }
      throw error
    }
  }

  /// Browsing a historical round records no preference.
  package func selectRound(_ id: UUID) async throws {
    selectionOwner = UUID()
    let value = try round(id)
    var next = state; next.selectedSourceID = value.sourceID; next.currentRoundID = id
    next.currentCandidateID = next.choices.last(where: { $0.roundID == id })?.candidateID
    next.currentPruneRevisionID = next.currentCandidateID.flatMap { next.latestPrune(candidateID: $0)?.id }
    try await commit(next)
  }

  @discardableResult package func beginRound(sourceID: UUID, recipes: [FlowArtistRecipe],
    parentCandidateID: UUID? = nil, modelID: String? = nil, seed: UInt64 = 0,
    analysisOptions: PortraitAnalysisOptions = .init(), explorationDepth: Int? = nil,
    refinementRadius: Double? = nil, explorationPolicy: String? = nil) async throws -> FlowPortfolioRound {
    _ = try source(sourceID)
    guard (1...24).contains(recipes.count), recipes.allSatisfy({ $0.values.allSatisfy { $0.isFinite && (0...1).contains($0) } }) else {
      throw FlowPortfolioError.invalid("A round requires one to twenty-four bounded Flow Edge recipes.")
    }
    if let parentCandidateID, try candidate(parentCandidateID).sourceID != sourceID {
      throw FlowPortfolioError.invalid("A refinement must retain its parent's source photograph.")
    }
    if explorationPolicy != nil, let parentCandidateID {
      let parent = try candidate(parentCandidateID)
      guard try self.round(parent.roundID).analysisOptions == analysisOptions else {
        throw FlowPortfolioError.invalid("The refinement parent belongs to a different source region.")
      }
    }
    let round = FlowPortfolioRound(id: UUID(), createdAt: Date(), sourceID: sourceID,
      parentCandidateID: parentCandidateID, recipes: recipes, analysisOptions: analysisOptions, seed: seed, modelID: modelID,
      status: .generating, candidateIDs: [], displayedCandidateIDs: [], recommendedCandidateID: nil, failures: [], explorationDepth: explorationDepth,
      refinementRadius: refinementRadius, explorationPolicy: explorationPolicy)
    var next = state; next.rounds.append(round); next.selectedSourceID = sourceID
    next.currentRoundID = round.id; next.currentCandidateID = parentCandidateID
    next.currentPruneRevisionID = parentCandidateID.flatMap { next.latestPrune(candidateID: $0)?.id }
    try await commit(next)
    return round
  }

  @discardableResult package func completeCandidate(roundID: UUID, slot: Int,
    production: DrawingProduction<PortraitRenderResult>, previewPNG: Data) async throws -> FlowPortfolioCandidate {
    try requireArtifactMutationAdmission()
    defer { trimTransientCaches() }
    try admitTemporaryDrawing(production.drawing, input: production.artifacts.drawingInput)
    let program = production.drawing.program, raster = production.artifacts.raster
    let round = try round(roundID); try checkSlot(round, slot)
    guard program.source.kind == "portrait", !program.strokes.isEmpty,
      program.strokes.count <= DrawingArtifactLimits.maximumStrokes else {
      throw FlowPortfolioError.invalid("A candidate must be a bounded nonempty portrait drawing.")
    }
    let previewAsset = try Self.validatedSourceAsset(previewPNG)
    guard previewAsset.mediaType == "image/png" else { throw FlowPortfolioError.invalid("Candidate preview must be PNG.") }
    let rasterBytes = try encode(raster)
    try admitTemporaryArtifacts([rasterBytes, previewPNG])
    var result = FlowPortfolioCandidate(id: UUID(), createdAt: Date(), sourceID: round.sourceID,
      roundID: roundID, slot: slot, parentCandidateID: round.parentCandidateID, recipe: round.recipes[slot],
      modelID: round.modelID,
      raster: try storage.retain(rasterBytes, mediaType: "application/json"),
      preview: try storage.retain(previewPNG, mediaType: "image/png"),
      programHash: program.contentHash.description, strokeCount: program.strokes.count)
    try historyFault?(.beforeWrite)
    let preparedHistory = try history.prepare(candidate: result, source: source(round.sourceID), round: round,
      drawing: production.drawing, input: production.artifacts.drawingInput, raster: rasterBytes, preview: previewPNG, issuer: state.id)
    try historyFault?(.afterParts); try historyFault?(.beforePublish)
    result.authoringClosure = preparedHistory.reference; result.authoringClosureLocation = preparedHistory.location
    temporaryDrawings[result.id] = production.drawing
    if let input = production.artifacts.drawingInput { drawingInputs[result.id] = input }
    var next = state; next.candidates.append(result)
    next.rounds[next.rounds.firstIndex { $0.id == roundID }!].candidateIDs.append(result.id)
    try await commit(next, additionalAssets: preparedHistory.assets)
    return result
  }

  package func failCandidate(roundID: UUID, slot: Int, message: String) async throws {
    let round = try round(roundID); try checkSlot(round, slot)
    guard !message.isEmpty, message.utf8.count <= 8192 else { throw FlowPortfolioError.invalid("Generation failure needs a bounded explanation.") }
    var next = state
    next.rounds[next.rounds.firstIndex { $0.id == roundID }!].failures.append(
      .init(slot: slot, message: message, recordedAt: Date()))
    try await commit(next)
  }

  package func finishRound(_ id: UUID, cancelled: Bool = false, displayOrder: [UUID]? = nil,
    recommendedCandidateID: UUID? = nil, recommendedRemovedIndices: [Int]? = nil) async throws {
    let round = try round(id)
    guard round.status == .generating else { throw FlowPortfolioError.conflict("This round has already settled.") }
    guard cancelled || round.candidateIDs.count + round.failures.count == round.recipes.count else {
      throw FlowPortfolioError.invalid("Every requested candidate must settle before the round completes.")
    }
    let order = displayOrder ?? round.candidateIDs
    guard Set(order) == Set(round.candidateIDs), order.count == round.candidateIDs.count,
      recommendedCandidateID == nil || order.contains(recommendedCandidateID!) else {
      throw FlowPortfolioError.invalid("Round presentation must contain every completed candidate exactly once.")
    }
    var next = state
    let index = next.rounds.firstIndex { $0.id == id }!
    next.rounds[index].status = cancelled ? .cancelled : .completed
    next.rounds[index].displayedCandidateIDs = order
    next.rounds[index].recommendedCandidateID = recommendedCandidateID
    next.rounds[index].recommendedRemovedIndices = recommendedRemovedIndices
    try await commit(next)
  }

  package func markInterruptedRounds() async throws {
    guard state.rounds.contains(where: { $0.status == .generating }) else { return }
    var next = state
    for index in next.rounds.indices where next.rounds[index].status == .generating { next.rounds[index].status = .interrupted }
    try await commit(next)
  }

  package func chooseCandidate(_ id: UUID, offeredItems frozenItems: [FlowPortfolioPresentationItem]? = nil) async throws {
    selectionOwner = UUID()
    let value = try candidate(id), round = try round(value.roundID)
    let declared = round.displayedCandidateIDs.isEmpty ? round.candidateIDs : round.displayedCandidateIDs
    let pinned = frozenItems?.map(\.candidateID) ?? declared
    for candidateID in pinned { pinCandidate(candidateID) }
    defer { for candidateID in pinned { unpinCandidate(candidateID) } }
    if let reason = try await candidateUnavailableReason(id) { throw FlowPortfolioError.invalid(reason) }
    var offered: [UUID] = []
    if let frozenItems {
      offered = frozenItems.map(\.candidateID)
      for item in frozenItems {
        let candidate = try candidate(item.candidateID)
        guard item.removedIndices.count < candidate.strokeCount else {
          throw FlowPortfolioError.invalid("An empty drawing was not an enabled exploration choice.")
        }
        if let reason = try await candidateUnavailableReason(item.candidateID) { throw FlowPortfolioError.invalid(reason) }
      }
    } else {
      for candidateID in declared {
        let candidate = try candidate(candidateID)
        if (state.latestPrune(candidateID: candidateID)?.removedIndices.count ?? 0) < candidate.strokeCount,
          try await candidateUnavailableReason(candidateID) == nil { offered.append(candidateID) }
      }
    }
    guard Set(offered).isSubset(of: Set(round.candidateIDs)), Set(offered).count == offered.count,
      offered.contains(id) else {
      throw FlowPortfolioError.invalid("The offered drawings must be enabled members of the selected round.")
    }
    let currentItems = try offered.map { offeredID -> FlowPortfolioPresentationItem in
      let value = try candidate(offeredID), edit = state.latestPrune(candidateID: offeredID)
      return .init(id: edit?.id ?? offeredID, candidateID: offeredID, revisionID: edit?.id,
        sourceID: value.sourceID, removedIndices: edit?.removedIndices ?? [])
    }
    let items = frozenItems ?? currentItems
    guard items.map(\.candidateID) == offered, items.contains(where: { $0.candidateID == id }) else {
      throw FlowPortfolioError.invalid("The exploration choice differs from the exact offered set.")
    }
    let selectedItem = items.first(where: { $0.candidateID == id })!.id
    let alreadyRecorded = state.choices.contains {
      $0.roundID == round.id && $0.selectedItemID == selectedItem && $0.offeredItems == items
        && $0.purpose == "refine-or-prune"
    }
    var next = state
    if !alreadyRecorded {
      next.choices.append(.init(id: UUID(), createdAt: Date(), roundID: round.id, candidateID: id,
        offeredCandidateIDs: offered, selectedItemID: selectedItem, offeredItems: items, purpose: "refine-or-prune"))
    }
    next.selectedSourceID = value.sourceID
    next.currentRoundID = value.roundID; next.currentCandidateID = id
    next.currentPruneRevisionID = next.latestPrune(candidateID: id)?.id
    if !alreadyRecorded {
      for item in items {
        _ = try await featureCapsule(candidateID: item.candidateID)
        if let revision = item.revisionID { _ = try await featureCapsule(candidateID: item.candidateID, revisionID: revision) }
      }
    }
    let prepared = try await prepareDrawing(candidateID: id, revision: next.latestPrune(candidateID: id), next: &next)
    try await commitPrepared(prepared, next: next)
  }

  package func setExcluded(candidateID: UUID, excluded: Bool) async throws {
    _ = try candidate(candidateID); var next = state
    next.candidates[next.candidates.firstIndex { $0.id == candidateID }!].excluded = excluded
    try await commit(next)
  }

  @discardableResult package func installFit(checkpoint: Data?, report: Data, snapshotID: UUID) async throws -> FlowPortfolioFit {
    _ = try await trainingDocument(snapshotID: snapshotID)
    let frozenInputs = try await trainingInputs(snapshotID: snapshotID)
    if let existing = state.fits.first(where: { $0.snapshotID == snapshotID }) {
      guard existing.report.sha256 == DrawingArtifactCoding.sha256(report),
        existing.checkpoint?.sha256 == checkpoint.map(DrawingArtifactCoding.sha256) else {
        throw FlowPortfolioError.conflict("This frozen fit request already has a different result; create a new training snapshot for another fit.")
      }
      return existing
    }
    let decodedReport = try JSONDecoder().decode(FlowArtistFitReport.self, from: report)
    if let checkpoint {
      let decoded = try JSONDecoder().decode(FlowArtistCheckpoint.self, from: checkpoint)
      try decoded.validateArchive()
      guard Set(decoded.exampleIDs) == Set(frozenInputs.examples.map(\.id)),
        Set(decoded.rankingIDs) == Set(frozenInputs.rankings.map(\.id)), !decoded.exampleIDs.isEmpty,
        decoded.seed == frozenInputs.seed, decoded.fitConfiguration == frozenInputs.configuration,
        decoded.holdoutGroupIDs == frozenInputs.holdoutGroupIDs,
        decoded.sourceGroupIDs == Set(frozenInputs.examples.map(\.sourceGroupID)).sorted() else {
        throw FlowPortfolioError.invalid("Checkpoint inputs/configuration differ from the exact frozen task.")
      }
      guard decodedReport.checkpoint == decoded else { throw FlowPortfolioError.invalid("Checkpoint differs from its fit report.") }
    } else {
      guard decodedReport.checkpoint == nil else { throw FlowPortfolioError.invalid("Fit report has a checkpoint that was not retained.") }
    }
    let fit = FlowPortfolioFit(id: UUID(), createdAt: Date(), snapshotID: snapshotID,
      checkpoint: try checkpoint.map { try storage.retain($0, mediaType: "application/json") },
      report: try storage.retain(report, mediaType: "application/json"))
    var next = state; next.fits.append(fit)
    try await commit(next)
    return fit
  }

  package func activateModel(_ fitID: UUID?) async throws {
    if let fitID {
      let checkpoint = try JSONDecoder().decode(FlowArtistCheckpoint.self, from: await checkpointData(fitID: fitID))
      try checkpoint.validateForInference()
    }
    var next = state
    next.activations.append(.init(id: UUID(), createdAt: Date(), previousFitID: state.activeFitID, fitID: fitID))
    next.activeFitID = fitID
    try await commit(next)
  }

  package func checkpointData(fitID: UUID) async throws -> Data {
    guard let fit = state.fits.first(where: { $0.id == fitID }) else { throw FlowPortfolioError.unavailable("Model checkpoint is unavailable.") }
    guard let checkpoint = fit.checkpoint else { throw FlowPortfolioError.unavailable("This fit produced no deployable checkpoint; inspect its retained report.") }
    return try await storage.read(checkpoint)
  }
  package func fitReportData(fitID: UUID) async throws -> Data {
    guard let fit = state.fits.first(where: { $0.id == fitID }) else { throw FlowPortfolioError.unavailable("Fit report is unavailable.") }
    return try await storage.read(fit.report)
  }
  package func sourceData(_ id: UUID) async throws -> Data { try await storage.read(source(id).image) }
  package func candidateProgram(_ id: UUID) async throws -> DrawingProgram { try await candidateDrawing(id).program }
  /// Exact read only: a private history closure is not promoted into the gallery.
  package func candidateDrawing(_ id: UUID) async throws -> Drawing {
    let value = try candidate(id)
    if let reference = value.drawing { return try await storage.library.drawing(reference) }
    pinCandidate(id); defer { unpinCandidate(id) }
    try await restoreHistoryCandidate(id)
    if let drawing = temporaryDrawings[id] { return drawing }
    if let drawing = try await historicalDrawing(id) { return drawing }
    throw FlowPortfolioError.unavailable("This legacy drawing has no retained geometry or authoring history closure.")
  }
  package func candidateInput(_ id: UUID) async throws -> FrozenImageInputRecord? {
    pinCandidate(id); defer { unpinCandidate(id) }
    let drawing = try await candidateDrawing(id)
    if let input = drawingInputs[id] { return input }
    if case .present(let reference) = drawing.input { return try await library.input(reference) }
    return nil
  }
  package func candidateRaster(_ id: UUID) async throws -> PortraitRaster {
    if let historical = try await historicalCandidate(id) {
      return try JSONDecoder().decode(PortraitRaster.self, from: await historicalBytes(historical.raster))
    }
    let value = try candidate(id)
    if !storage.isAvailable(value.raster), value.authoringClosure != nil {
      return try JSONDecoder().decode(PortraitRaster.self, from: await history.bytes(candidate: value, source: source(value.sourceID), round: round(value.roundID), preview: false, library: library))
    }
    return try JSONDecoder().decode(PortraitRaster.self, from: await storage.read(value.raster))
  }
  package func candidatePreview(_ id: UUID) async throws -> Data {
    if let historical = try await historicalCandidate(id) { return try await historicalBytes(historical.preview) }
    let value = try candidate(id)
    if !storage.isAvailable(value.preview), value.authoringClosure != nil {
      return try await history.bytes(candidate: value, source: source(value.sourceID), round: round(value.roundID), preview: true, library: library)
    }
    return try await storage.read(value.preview)
  }

  func source(_ id: UUID) throws -> FlowPortfolioSource {
    guard let value = state.sources.first(where: { $0.id == id }) else { throw FlowPortfolioError.unavailable("Portfolio photograph is unavailable.") }
    return value
  }
  func candidate(_ id: UUID) throws -> FlowPortfolioCandidate {
    guard let value = state.candidates.first(where: { $0.id == id }) else { throw FlowPortfolioError.unavailable("Portfolio drawing is unavailable.") }
    return value
  }
  func round(_ id: UUID) throws -> FlowPortfolioRound {
    guard let value = state.rounds.first(where: { $0.id == id }) else { throw FlowPortfolioError.unavailable("Portfolio round is unavailable.") }
    return value
  }
  private func checkSlot(_ round: FlowPortfolioRound, _ slot: Int) throws {
    guard round.status == .generating, round.recipes.indices.contains(slot),
      !state.candidates.contains(where: { $0.roundID == round.id && $0.slot == slot }),
      !round.failures.contains(where: { $0.slot == slot }) else {
      throw FlowPortfolioError.conflict("This candidate slot is unavailable or already settled.")
    }
  }
  private func encode<T: Encodable>(_ value: T) throws -> Data { try DrawingArtifactCoding.encoder().encode(value) }
}
