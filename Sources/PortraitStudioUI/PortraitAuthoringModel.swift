import AppKit
import Foundation
import Observation
import os
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
import DrawingLibrary

@Observable @MainActor
package final class PortraitAuthoringModel {
  package enum Stage: String, CaseIterable { case explore = "Population", history = "Earlier sets", prune = "Prune", rank = "Rank", fit = "Flow training" }
  package nonisolated static var defaultDirectory: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/PortraitStudio/DrawingLibrary", isDirectory: true)
  }
  package private(set) var directory: URL
  package private(set) var document: FlowPortfolioSnapshot? { didSet { cachedPresentationIndex = nil } }
  @ObservationIgnored private var cachedPresentationIndex: FlowAuthoringPresentationIndex?
  package var presentationIndex: FlowAuthoringPresentationIndex? {
    guard let document else { return nil }
    if let cachedPresentationIndex { return cachedPresentationIndex }
    let index = FlowAuthoringPresentationIndex(document)
    cachedPresentationIndex = index
    return index
  }
  package private(set) var sourceData: Data?
  package private(set) var program: DrawingProgram?
  package private(set) var candidateLoadError: String?
  package private(set) var candidateUnavailableReasons: [UUID: String] = [:]
  package internal(set) var pendingExplorationParentID: UUID?
  package internal(set) var pendingBroadAnchorID: UUID?
  package internal(set) var pendingBroadAnchorPreview: Data?
  package private(set) var regionPreviewPending = false
  package var verifiedRecommendationIDs: Set<UUID> = []
  package var unavailableRecommendationIDs: Set<UUID> = []
  package private(set) var recommendationError: String?
  package var generationIntentRevision: UInt64 { generationRevision }
  package var isPreparingGeneration: Bool { proposing != nil }
  package var isRenderingGeneration: Bool { rendering != nil }
  package func reportRecommendationFailure(_ id: UUID, reason: String, excludeTemporary: Bool) {
    if excludeTemporary { unavailableRecommendationIDs.insert(id) }
    verifiedRecommendationIDs.remove(id); recommendationError = reason
  }
  package func clearRecommendationFailure() { recommendationError = nil }
  @ObservationIgnored var generationRevision: UInt64 = 0
  // Navigation becomes available when the queued operation starts cancellable work.
  var generationActive = false
  @ObservationIgnored var explorationAdmission: String?
  package private(set) var previews: [UUID: Data] = [:]
  package private(set) var rankingPreviews: [UUID: Data] = [:]
  package private(set) var isBusy = false
  package internal(set) var progress = "Opening portfolio…"
  package internal(set) var error: String?
  package private(set) var needsRecovery = false
  package private(set) var pendingMetadataCount = 0
  package var stage: Stage = .explore {
    didSet {
      if stage != .explore { population.stopClock() }
      if stage == .prune { returnToEditing() }
      if oldValue != stage {
        flowCorpusCapture = nil
        flowRankAdmission = stage == .rank ? (store?.library.corpusAdmissionSnapshot() ?? .disabled) : nil
      }
    }
  }
  package var count = 6
  package var tool: PortraitLineEditModel.Tool = .erase
  package var selection: Set<StrokeID> = []
  package var zoom = 1.0
  package var showsOriginal = false
  package var showsPhoto = false
  package private(set) var presentation: FlowPortfolioPresentation?
  package private(set) var ranks: [UUID: Int] = [:]
  package var reportSummary: String? { fitReport?.summary }
  package private(set) var fitReport: FlowArtistFitReport?
  package private(set) var activeModelIssue: String?
  package private(set) var activeCheckpoint: FlowArtistCheckpoint?
  package private(set) var trainingProgress: FlowAuthoringTrainingProgress?
  /// Actual expensive refresh work; derived diagnostics, never persisted.
  package private(set) var checkpointDecodeCount = 0
  package private(set) var trainingSummaryBuildCount = 0
  @ObservationIgnored private let library: DrawingLibrary?
  @ObservationIgnored private let historyPolicy: FlowAuthoringHistoryPolicy
  @ObservationIgnored package private(set) var store: FlowPortfolioStore?
  /// Optional offscreen acceptance barrier after real durable/read boundaries.
  @ObservationIgnored package var publicationDidPublish: (@MainActor (UUID?) -> Void)?
  @ObservationIgnored package var publicationBarrier: (@MainActor (FlowAuthoringPublicationBoundary) async -> Void)?
  @ObservationIgnored let renderer: PortraitAuthoringRenderer
  package let population: PopulationWorkspace
  package let corpusCaptureStatus = PortraitCorpusCaptureStatus()
  private struct FlowCorpusExposure {
    let presentation: UUID
    let comparison: UUID
    let writer: StudioCorpusWriter
  }
  @ObservationIgnored private var flowRankAdmission: CorpusAdmission?
  @ObservationIgnored private var flowCorpusCapture: (
    presentation: UUID, token: UUID, task: Task<FlowCorpusExposure?, Never>)?
  @ObservationIgnored private var work: Task<Void, Never>?
  @ObservationIgnored private var openingPortfolio = false
  @ObservationIgnored private var recoveryWork: Task<Void, Never>?
  @ObservationIgnored var rendering: Task<PortraitAuthoringRenderer.GeneratedCandidate, Error>?
  @ObservationIgnored var proposing: Task<[FlowArtistRecipe], Error>?
  @ObservationIgnored private var fitting: Task<FlowArtistFitReport, Error>?
  @ObservationIgnored private var lastWorkID: UUID?
  @ObservationIgnored var cancelRequested = false
  @ObservationIgnored private var closed = false
  @ObservationIgnored var closing = false
  @ObservationIgnored private var failedIntent: (status: String, baseline: Int, replayPartial: Bool, isStillCurrent: @MainActor () -> Bool, reconcile: (@MainActor () async throws -> Void)?, clearsRegionOnRecovery: Bool, operation: @MainActor () async throws -> Void)?
  @ObservationIgnored private var blockedIntents: [(String, Bool, Bool, @MainActor () -> Bool, (@MainActor () async throws -> Void)?, Bool, @MainActor () async throws -> Void)] = []
  @ObservationIgnored private var loadedSourceHash: String?
  @ObservationIgnored private var nameDebounce: Task<Void, Never>?
  @ObservationIgnored private var nameFlush: Task<Void, Never>?
  @ObservationIgnored private var nameFlushID: UUID?
  /// One-shot deterministic join seam for persistence tests; absent in the product.
  @ObservationIgnored private var metadataJoinHook: (@MainActor () async -> Void)?
  @ObservationIgnored private var pendingNames: [(id: UUID, title: String, store: FlowPortfolioStore)] = []
  @ObservationIgnored private var fittedDocument: FlowPortfolioSnapshot?
  @ObservationIgnored private var activeTrainingDocument: FlowPortfolioSnapshot?
  @ObservationIgnored private var fittedSnapshot: FlowPortfolioTrainingSnapshot?
  @ObservationIgnored private var activeSnapshot: FlowPortfolioTrainingSnapshot?
  @ObservationIgnored private var trainingProgressKey: FlowAuthoringTrainingProgressKey?
  private struct CheckpointKey: Equatable {
    let portfolio: UUID
    let fit: FlowPortfolioFit
    let snapshot: FlowPortfolioTrainingSnapshot?
  }
  @ObservationIgnored private var checkpointKey: CheckpointKey?
  @ObservationIgnored private var loadedProgramID: UUID?
  @ObservationIgnored private var verifiedAvailabilityIDs: Set<UUID> = []
  @ObservationIgnored private var previewKeys: [UUID: String] = [:]
  @ObservationIgnored private let purpose: FlowPortfolioPurpose?
  @ObservationIgnored let renderOverride: (@Sendable (Data, FlowArtistRecipe, StrokeStyle) async throws -> PortraitRenderResult)?
  @ObservationIgnored private let fitOverride: (@Sendable ([FlowArtistExample], [FlowArtistRanking]) async throws -> FlowArtistFitReport)?
  nonisolated static let defaultStrokeStyle = try! StrokeStyle(nominalLineWidth: 0.4,
    penProfileID: PenProfileID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!))
  package private(set) var strokeStyle: StrokeStyle
  package private(set) var nominalPenWidthMM: Double?

  package init(directory: URL = PortraitAuthoringModel.defaultDirectory, library: DrawingLibrary? = nil,
    strokeStyle: StrokeStyle? = nil, nominalPenWidthMM: Double? = nil, purpose: FlowPortfolioPurpose? = nil,
    render: (@Sendable (Data, FlowArtistRecipe, StrokeStyle) async throws -> PortraitRenderResult)? = nil,
    fit: (@Sendable ([FlowArtistExample], [FlowArtistRanking]) async throws -> FlowArtistFitReport)? = nil,
    metadataJoinHook: (@MainActor () async -> Void)? = nil, historyPolicy: FlowAuthoringHistoryPolicy = .init()) {
    let renderer = PortraitAuthoringRenderer()
    self.renderer = renderer
    population = PopulationWorkspace(worker: renderer)
    self.historyPolicy = historyPolicy
    self.directory = library?.directoryURL ?? directory; self.library = library; self.purpose = purpose
    self.nominalPenWidthMM = nominalPenWidthMM
    self.strokeStyle = strokeStyle ?? Self.defaultStrokeStyle
    renderOverride = render; fitOverride = fit; self.metadataJoinHook = metadataJoinHook
  }
  package var selectedSource: FlowPortfolioSource? { document?.selectedSourceID.flatMap { presentationIndex?.sources[$0] } }
  package var round: FlowPortfolioRound? { document?.currentRoundID.flatMap { presentationIndex?.rounds[$0] } }
  package var candidate: FlowPortfolioCandidate? { document?.currentCandidateID.flatMap { presentationIndex?.candidates[$0] } }
  package var prune: FlowPortfolioPruneRevision? { candidate.flatMap { presentationIndex?.latestPrunes[$0.id] } }
  package var removedIndices: Set<Int> { Set(prune?.removedIndices ?? []) }
  package var removedIDs: Set<StrokeID> {
    guard let program else { return [] }
    return Set((prune?.removedIndices ?? []).compactMap { index in
      program.strokes.indices.contains(index) ? program.strokes[index].id : nil
    })
  }
  package var roundCandidates: [FlowPortfolioCandidate] {
    guard let round, let index = presentationIndex else { return [] }
    let ids = round.displayedCandidateIDs.isEmpty ? round.candidateIDs : round.displayedCandidateIDs
    return ids.compactMap { index.candidates[$0] }
  }
  package var autosaveStatus: String {
    if needsRecovery, error == nil { return "Autosave recovery is required for an admitted write." }
    if let error { return (needsRecovery ? "Not saved: " : "Action unavailable: ") + error }
    if isBusy { return progress }
    if pendingMetadataCount > 0 { return "Saving names…" }
    return "All changes saved · revision \(document?.revision ?? 0)"
  }

  package func open(forFraming: Bool = false) async {
    // The window and its child views may request the same session on launch.
    // Publishing a store alone doesn't mean the initial presentation is ready.
    if openingPortfolio { await work?.value; return }
    guard store == nil, !isBusy, acceptsChanges else { return }
    openingPortfolio = true
    defer { openingPortfolio = false }
    await perform("Opening portfolio…", autosave: false) {
      let store = FlowPortfolioStore(directory: self.directory, purpose: self.purpose,
        library: self.library, historyPolicy: self.historyPolicy)
      try await store.loadRecords()
      try await store.markInterruptedRounds()
      guard self.acceptsChanges else { return }
      self.store = store
      // A missing bookmarked original must not hide other photos’ generations.
      do {
        let history = try await store.populationHistory()
        self.population.rounds = history.summaries
        self.population.memberCounts = history.counts
        if history.unavailable > 0 {
          self.population.historyIssue = "\(history.unavailable) saved generations could not be read."
        }
      } catch { self.population.historyIssue = "Generation history unavailable. " + error.localizedDescription }
      try await self.refresh(includeRoundPreviews: !forFraming)
      self.setupPhotoCrop()
      try await self.restoreRanking()
    }
  }

  /// Presentation authority is frozen before acquisition starts. Retention never
  /// depends on this lease; moving away and back cannot revive it.
  @MainActor package struct PhotoAcquisitionIntent {
    fileprivate let revision: UInt64
    fileprivate let navigation: UInt64
    fileprivate let generation: UInt64
    fileprivate let source: PhotoRef?
    fileprivate let routeIsCurrent: @MainActor () -> Bool
  }
  @ObservationIgnored private var acquisitionRevision: UInt64 = 0
  @ObservationIgnored private var navigationRevision: UInt64 = 0
  /// Disclosure follows new requests, rather than internal adoption completion
  /// or a window publishing/revoking its route after the request has finished.
  package var navigationIntentRevision: UInt64 { navigationRevision }
  /// Read-only presentation lease for tree navigation that changes Photo itself.
  package var photoPresentationRevision: UInt64 { acquisitionRevision }
  package func beginPhotoAcquisition(isStillCurrent: @escaping @MainActor () -> Bool = { true }) -> PhotoAcquisitionIntent {
    navigationRevision &+= 1
    acquisitionRevision &+= 1
    return PhotoAcquisitionIntent(revision: acquisitionRevision, navigation: photoSelectionRevision,
      generation: generationRevision, source: currentPhotoRef, routeIsCurrent: isStillCurrent)
  }
  package func acquisitionIsCurrent(_ intent: PhotoAcquisitionIntent) -> Bool {
    acceptsChanges && intent.revision == acquisitionRevision && intent.navigation == photoSelectionRevision
      && intent.generation == generationRevision && intent.source == currentPhotoRef && intent.routeIsCurrent()
  }
  package func photoAcquisitionOwnsPresentation(_ intent: PhotoAcquisitionIntent) -> Bool {
    acceptsChanges && intent.revision == acquisitionRevision && intent.routeIsCurrent()
  }
  package func invalidatePhotoAcquisition() {
    acquisitionRevision &+= 1
    population.stopClock()
  }

  /// Each operation reports its own exact retained references and failures. A
  /// failed file cannot accidentally reveal a previously selected photograph.
  package func addPhoto(data: Data, title: String, mediaType: String = "image/png") async {
    _ = await addPhoto(data: data, title: title, mediaType: mediaType, intent: beginPhotoAcquisition())
  }
  @discardableResult package func addPhoto(data: Data, title: String, mediaType: String = "image/png",
    intent: PhotoAcquisitionIntent, adopting: Bool = true) async -> PortraitPhotoAcquisitionResult {
    return await retainPhoto(intent: intent, adopting: adopting) { store in
      [try await store.addSource(data: data, title: title, mediaType: mediaType, selecting: false)]
    }
  }
  package func addCapturedPhoto(_ photo: PortraitPhoto, title: String) async {
    _ = await addCapturedPhoto(photo, title: title, intent: beginPhotoAcquisition())
  }
  @discardableResult package func addCapturedPhoto(_ photo: PortraitPhoto, title: String,
    intent: PhotoAcquisitionIntent) async -> PortraitPhotoAcquisitionResult {
    return await retainPhoto(intent: intent) { store in
      [try await store.addCapturedSource(photo: photo, title: title, selecting: false)]
    }
  }
  package func importPhotoCollection(_ directory: URL) async {
    _ = await importPhotoCollection(directory, intent: beginPhotoAcquisition())
  }
  @discardableResult package func importPhotoCollection(_ directory: URL,
    intent: PhotoAcquisitionIntent, adopting: Bool = true,
    load: @escaping @Sendable (URL) async throws -> FlowPhotoCollection = { try await PortraitPhotoAcquisition.loadCollection($0) }) async -> PortraitPhotoAcquisitionResult {
    do {
      let collection = try await load(directory)
      return await retainPhoto(intent: intent, adopting: adopting) { store in
        try await store.importPhotoCollection(collection)
      }
    } catch {
      if acquisitionIsCurrent(intent) { self.error = error.localizedDescription }
      return .init(failures: [error.localizedDescription], presentationIsCurrent: { self.photoAcquisitionOwnsPresentation(intent) })
    }
  }
  private func retainPhoto(intent: PhotoAcquisitionIntent, adopting: Bool = true,
    operation: @escaping @MainActor (FlowPortfolioStore) async throws -> [FlowPortfolioSource]) async -> PortraitPhotoAcquisitionResult {
    let current: @MainActor @Sendable () -> Bool = { self.photoAcquisitionOwnsPresentation(intent) }
    guard let store, acceptsChanges else {
      return .init(failures: [error ?? "The drawing session is unavailable."], presentationIsCurrent: current)
    }
    var result = PortraitPhotoAcquisitionResult(presentationIsCurrent: current)
    let adoption = PhotoAdoptionState()
    await perform("Retaining photo…", isStillCurrent: { self.photoAcquisitionOwnsPresentation(intent) }, reconcile: {
      if let lease = adoption.lease { _ = try await store.restoreSelectionIfUnchanged(lease) }
    }, clearsRegionOnRecovery: false) {
      do {
        result.photos = try await operation(store).compactMap(\.photo)
        if adopting, let reference = result.photos.last {
          result.adopted = try await self.adoptAcquiredPhoto(reference, intent: intent, state: adoption)
        }
      } catch {
        result.failures.append(error.localizedDescription)
        throw error
      }
    }
    if result.adopted == nil { adoption.presentationAllowed = false }
    return result
  }
  private final class PhotoAdoptionState {
    var lease: FlowPortfolioSourceAdoption?
    var presentationAllowed = true
  }
  package func adoptRetainedPhoto(_ reference: PhotoRef, intent: PhotoAcquisitionIntent) async -> PortraitPhotoAcquisitionResult {
    var result = PortraitPhotoAcquisitionResult(presentationIsCurrent: { self.photoAcquisitionOwnsPresentation(intent) })
    let adoption = PhotoAdoptionState()
    await perform("Opening imported photo…", isStillCurrent: { self.photoAcquisitionOwnsPresentation(intent) }, reconcile: {
      if let store = self.store, let lease = adoption.lease { _ = try await store.restoreSelectionIfUnchanged(lease) }
    }, clearsRegionOnRecovery: false) {
      do { result.adopted = try await self.adoptAcquiredPhoto(reference, intent: intent, state: adoption) }
      catch { result.failures.append(error.localizedDescription); throw error }
    }
    if result.adopted == nil { adoption.presentationAllowed = false }
    return result
  }
  private func adoptAcquiredPhoto(_ reference: PhotoRef, intent: PhotoAcquisitionIntent,
    state: PhotoAdoptionState, clearingFailedPhoto: Bool = false) async throws -> PhotoRef? {
    guard state.presentationAllowed, acquisitionIsCurrent(intent), let store else { return nil }
    let sources = await store.snapshot().sources
    guard state.presentationAllowed, acquisitionIsCurrent(intent), let source = sources.first(where: { $0.photo == reference }) else { return nil }
    if state.lease == nil { state.lease = try await store.prepareSourceAdoption(source.id) }
    guard state.presentationAllowed, acquisitionIsCurrent(intent), let lease = state.lease else { return nil }
    try await store.selectSourceForPresentation(lease)
    guard state.presentationAllowed, acquisitionIsCurrent(intent) else {
      _ = try await store.restoreSelectionIfUnchanged(lease); state.lease = nil; return nil
    }
    // Loading is atomic. An unpublished acquisition cannot clear the prior
    // region draft, selection or render/navigation identity on read failure.
    let revision = photoSelectionRevision, acquisition = acquisitionRevision
    let current: @MainActor () -> Bool = {
      state.presentationAllowed && self.acceptsChanges && self.photoSelectionRevision == revision
        && self.acquisitionRevision == acquisition && intent.routeIsCurrent()
    }
    do { try await refresh(photoRevision: revision, atomicPresentation: true, isStillCurrent: current) }
    catch {
      if current(), clearingFailedPhoto {
        // An explicit caller may already own the requested Photo route. Publish
        // only its admitted failed identity, never the preceding pixels.
        let failedSnapshot = await store.snapshot()
        guard current(), failedSnapshot.selectedSourceID == source.id else {
          _ = try await store.restoreSelectionIfUnchanged(lease); state.lease = nil
          throw CancellationError()
        }
        publishUnavailablePhoto(failedSnapshot)
        state.lease = nil
        throw FlowPortfolioError.invalid(error.localizedDescription)
      }
      // Capture/import/sidebar do not own a new route until complete load.
      // Failed or revoked adoption restores only navigation; the Photo remains
      // retained. A throwing compensation keeps its lease for recovery.
      _ = try await store.restoreSelectionIfUnchanged(lease); state.lease = nil
      if current() { throw FlowPortfolioError.invalid(error.localizedDescription) }
      throw CancellationError()
    }
    guard current() else {
      _ = try await store.restoreSelectionIfUnchanged(lease); state.lease = nil; return nil
    }
    state.lease = nil
    invalidateGeneration(includingAcquisition: false); regionPreviewPending = false; returnToEditing()
    photoSelectionRevision &+= 1; stage = .explore
    setupPhotoCrop()
    return reference
  }

  func setupPhotoCrop() {
    let saved = currentPhotoRef.flatMap { photo in population.rounds.first { $0.photo == photo } }
    population.setup(saved?.options ?? committedAnalysisOptions)
  }

  private func publishUnavailablePhoto(_ snapshot: FlowPortfolioSnapshot) {
    document = snapshot; sourceData = nil; loadedSourceHash = nil
    program = nil; loadedProgramID = nil; candidateLoadError = nil
    previews = [:]; previewKeys = [:]
    candidateUnavailableReasons = [:]; verifiedAvailabilityIDs = []
    returnToEditing(); regionPreviewPending = false
    setupPhotoCrop(); stage = .explore
  }

  @ObservationIgnored var photoSelectionRevision: UInt64 = 0
  package var currentPhotoRef: PhotoRef? { selectedSource?.photo }
  package func hasLoadedPhoto(_ reference: PhotoRef) -> Bool {
    currentPhotoRef == reference && sourceData != nil
  }
  package var drawingLibrary: DrawingLibrary? { library ?? store?.library }
  @discardableResult package func selectPhoto(_ reference: PhotoRef, preservingPreviousPhotoOnFailure: Bool = false, isStillCurrent: @escaping @MainActor () -> Bool = { true }) async -> String? {
    let stale = "The Photo selection changed before opening completed."
    guard !Task.isCancelled, isStillCurrent() else { return stale }
    if store == nil || openingPortfolio {
      let opening = beginPhotoAcquisition(isStillCurrent: isStillCurrent)
      await open(forFraming: true)
      guard !Task.isCancelled, photoAcquisitionOwnsPresentation(opening) else { return stale }
    }
    guard let store, acceptsChanges, !needsRecovery else { return error ?? "Recover or reopen Studio before opening this photo." }
    invalidateGeneration()
    if !preservingPreviousPhotoOnFailure { regionPreviewPending = false; returnToEditing() }
    photoSelectionRevision &+= 1
    // Freeze after this action's own invalidation. The window's route binding
    // revokes this same token for tabs, retained drawings and leave-and-return.
    // perform serializes durable work in its own task. Revoke only the caller's
    // presentation on cancellation so an admitted selection can be rolled back.
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    let intent = beginPhotoAcquisition(isStillCurrent: { !cancelled.withLock { $0 } && isStillCurrent() })
    let adoption = PhotoAdoptionState()
    var adopted: PhotoRef?
    await withTaskCancellationHandler {
      await perform("Opening photo…", isStillCurrent: { self.photoAcquisitionOwnsPresentation(intent) }, reconcile: {
        if let lease = adoption.lease {
          _ = try await store.restoreSelectionIfUnchanged(lease)
        }
      }, clearsRegionOnRecovery: !preservingPreviousPhotoOnFailure) {
        guard self.acquisitionIsCurrent(intent) else { return }
        _ = try await store.adoptExistingPhoto(reference, selecting: false)
        guard self.acquisitionIsCurrent(intent) else { return }
        adopted = try await self.adoptAcquiredPhoto(reference, intent: intent, state: adoption, clearingFailedPhoto: !preservingPreviousPhotoOnFailure)
      }
    } onCancel: {
      cancelled.withLock { $0 = true }
    }
    if preservingPreviousPhotoOnFailure, adopted == nil { adoption.presentationAllowed = false }
    guard !Task.isCancelled, photoAcquisitionOwnsPresentation(intent) else { return stale }
    if let error { return error }
    guard adopted == reference, hasLoadedPhoto(reference) else { return "The exact Photo could not be opened for authoring." }
    return nil
  }
  package func selectSource(_ id: UUID) async {
    invalidateGeneration(); regionPreviewPending = false; returnToEditing()
    photoSelectionRevision &+= 1
    guard let store else { return }
    await perform("Opening photo…", autosave: false) {
      try await store.selectSource(id); try await self.refresh()
      self.setupPhotoCrop(); self.stage = .explore
    }
  }
  package func selectRound(_ id: UUID) async {
    invalidateGeneration(); regionPreviewPending = false; returnToEditing(); photoSelectionRevision &+= 1
    guard let store else { return }
    await perform("Opening round…", autosave: false) {
      try await store.selectRound(id); try await self.refresh(); self.population.setup(self.committedAnalysisOptions); self.stage = .history
    }
  }
  package func selectCandidate(_ id: UUID, prune: Bool = false) async {
    if let candidate = document?.candidates.first(where: { $0.id == id }),
      let reason = candidateUnavailableReason(candidate) { error = reason; return }
    invalidateGeneration(); regionPreviewPending = false; returnToEditing(); photoSelectionRevision &+= 1
    guard let store else { return }
    await perform("Retaining choice…") {
      try await store.chooseCandidate(id); try await self.refresh()
      self.population.setup(self.committedAnalysisOptions)
      self.stage = prune ? .prune : .history
    }
  }

  /// Navigation supplies no judgment. Only Choose direction records a weak preference.
  package func browseCandidate(_ id: UUID, prune: Bool = false) async {
    invalidateGeneration(); regionPreviewPending = false; returnToEditing(); photoSelectionRevision &+= 1
    guard let store else { return }
    await perform("Opening drawing…", autosave: false) {
      try await store.selectCandidate(id); try await self.refresh()
      self.population.setup(self.committedAnalysisOptions)
      self.stage = prune ? .prune : .history
    }
  }

  package func candidateUnavailableReason(_ candidate: FlowPortfolioCandidate) -> String? {
    if let reason = candidateUnavailableReasons[candidate.id] { return reason }
    if self.candidate?.id == candidate.id, let candidateLoadError { return candidateLoadError }
    return nil
  }
  package func candidateRefinementUnavailableReason(_ candidate: FlowPortfolioCandidate) -> String? {
    if let reason = candidateUnavailableReason(candidate) { return reason }
    guard candidate.sourceID == selectedSource?.id,
      document?.rounds.first(where: { $0.id == candidate.roundID })?.analysisOptions == committedAnalysisOptions else {
      return "Open this drawing's exact photo and region before refining."
    }
    if (document?.latestPrune(candidateID: candidate.id)?.removedIndices.count ?? 0) >= candidate.strokeCount {
      return "Restore at least one stroke before refining this drawing."
    }
    return nil
  }
  package func canRefineCandidate(_ candidate: FlowPortfolioCandidate) -> Bool {
    canNavigateExploration && candidateRefinementUnavailableReason(candidate) == nil
  }

  package var committedAnalysisOptions: PortraitAnalysisOptions { round?.analysisOptions ?? selectedSource?.authoringOptions ?? PortraitAuthoringRenderer.analysisOptions }
  package var editingUnavailableReason: String? {
    if needsRecovery { return "Recover the unsaved local edit before editing." }
    if isBusy { return progress }
    if closed || closing { return "The authoring session is closing." }
    if let candidateLoadError { return candidateLoadError }
    if program == nil || candidate?.id != loadedProgramID { return "Choose an available drawing to edit." }
    if showsOriginal { return "Original is a read-only comparison. Return to editing to change lines." }
    if showsPhoto { return "Photo is a read-only comparison. Return to editing to change lines." }
    return nil
  }
  package var canEdit: Bool { editingUnavailableReason == nil }
  package func returnToEditing() { showsOriginal = false; showsPhoto = false; selection = [] }
  package func beginPruning() { stage = .prune }
  package func retryCandidateLoad() async {
    guard !isBusy, !needsRecovery else { return }
    loadedProgramID = nil
    await perform("Retrying drawing load…", autosave: false) { try await self.refresh() }
  }
  package var sendUnavailableReason: String? {
    if !acceptsChanges { return "The authoring session is closing." }
    if needsRecovery { return "Recover unsaved changes before sending." }
    if isBusy || generationActive || regionPreviewPending { return "Wait for the current drawing to finish." }
    guard let candidate, candidate.sourceID == selectedSource?.id, candidate.id == loadedProgramID,
      let sourceRound = document?.rounds.first(where: { $0.id == candidate.roundID }),
      sourceRound.analysisOptions == committedAnalysisOptions,
      let program else { return candidateLoadError ?? "Choose an available drawing for this photo and region." }
    if removedIndices.count >= program.strokes.count { return "Restore at least one stroke before sending." }
    return nil
  }
  package var canSendToPlotter: Bool { sendUnavailableReason == nil }
  /// Expensive generation can be replaced; durable edits/recovery must settle.
  package var canNavigateExploration: Bool {
    acceptsChanges && !needsRecovery && (!isBusy || generationActive || rendering != nil || proposing != nil)
  }
  package func invalidateRegionPreview() { invalidateGeneration(); regionPreviewPending = true }
  package func discardRegionPreview() { regionPreviewPending = false }
  package func commitRegion(_ region: PortraitNormalizedRegion?) async {
    guard let store, let source = selectedSource, acceptsChanges else { return }
    invalidateGeneration(); let request = generationRevision, navigation = photoSelectionRevision; returnToEditing()
    var options = committedAnalysisOptions; options.manualRegion = region?.bounded
    await perform("Saving photo region…") {
      try await store.setAuthoringOptions(sourceID: source.id, options: options)
      // A newer draft invalidates rendering, not the already committed source
      // preference. Publish that durable head for the same navigation epoch;
      // otherwise discarding the draft could resurrect the preceding round.
      if navigation == self.photoSelectionRevision { try await self.refresh() }
      if request == self.generationRevision { self.regionPreviewPending = false; self.population.setup(options) }
    }
  }

  package func renameSource(_ id: UUID, title: String) async {
    guard let store, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    await perform("Saving photo name…") { try await store.renameSource(sourceID: id, title: title); try await self.refresh() }
  }

  package func renameCandidate(_ id: UUID, title: String) async {
    guard let store, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    await perform("Saving drawing name…") { try await store.renameCandidate(candidateID: id, title: title); try await self.refresh() }
  }

  /// Valid name edits are admitted immediately, coalesced while typing, and
  /// drained on dismissal, portfolio switching and application shutdown.
  package func queueDrawingName(_ id: UUID, title: String) {
    guard acceptsChanges, let store else { return }
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.utf8.count <= 1024 else { return }
    pendingNames.removeAll { $0.id == id }
    pendingNames.append((id, name, store))
    pendingMetadataCount = pendingNames.count
    nameDebounce?.cancel()
    nameDebounce = Task {
      do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
      await flushMetadataEdits()
    }
  }
  package func flushMetadataEdits() async {
    while true {
      nameDebounce?.cancel(); nameDebounce = nil
      if let running = nameFlush {
        await running.value
        await afterMetadataJoin()
        // Joining is not proof that a later admitted edit was included.
        continue
      }
      guard !pendingNames.isEmpty else { return }
      let id = UUID()
      let task = Task { @MainActor in
        defer {
          // Clear before completion, and only our handle. A late joiner must
          // never clear a newer worker or mistake this completed one for it.
          if self.nameFlushID == id { self.nameFlush = nil; self.nameFlushID = nil }
        }
        while !self.pendingNames.isEmpty {
          let edit = self.pendingNames.removeFirst()
          self.pendingMetadataCount = self.pendingNames.count
          await self.perform("Saving name…", alreadyAdmitted: true) {
            try await edit.store.renameCandidate(candidateID: edit.id, title: edit.title)
            try await self.refresh()
          }
        }
      }
      nameFlushID = id; nameFlush = task
      await task.value
      await afterMetadataJoin()
    }
  }
  private func afterMetadataJoin() async {
    let hook = metadataJoinHook; metadataJoinHook = nil
    await hook?()
  }

  package func updateStrokeStyle(_ style: StrokeStyle, nominalPenWidthMM: Double? = nil) {
    guard !closed, !closing else { return }
    strokeStyle = style
    self.nominalPenWidthMM = nominalPenWidthMM
  }

  package func edit(_ action: FlowPruneAction, ids: Set<StrokeID> = []) async {
    guard let store, let candidate, let program else { return }
    let indices = program.strokes.enumerated().filter { ids.contains($0.element.id) }.map(\.offset)
    let admitted = DispatchTime.now().uptimeNanoseconds
    let writer: StudioCorpusWriter?
    switch action {
    case .remove, .restore, .undo, .redo:
      writer = StudioCorpusWriter.begin(store.library, status: corpusCaptureStatus)
    case .modelProposal, .inheritedSelection, .completeTarget:
      writer = nil
    }
    var observation: (previous: UUID?, writer: StudioCorpusWriter)?
    await perform("Saving line selection…", reconcile: {
      guard let observation, let exact = await store.snapshot().latestPrune(candidateID: candidate.id),
        exact.id != observation.previous, exact.parentRevisionID == observation.previous,
        exact.action == action,
        (action != .remove && action != .restore) || exact.affectedIndices == indices.sorted() else { return }
      await self.retainFlowCorrection(exact, store: store, writer: observation.writer)
    }) {
      let began = DispatchTime.now().uptimeNanoseconds
      DrawingLibraryDiagnostics.shared.recordDuration("prune.ui.queueWait", since: admitted)
      if observation == nil, let writer {
        let previous = await store.snapshot().latestPrune(candidateID: candidate.id)?.id
        observation = (previous, writer)
      }
      let revision = try await store.applyPrune(candidateID: candidate.id, action: action, indices: indices)
      if let observation { await self.retainFlowCorrection(revision, store: store, writer: observation.writer) }
      DrawingLibraryDiagnostics.shared.recordDuration("prune.ui.store", since: began)
      let committed = DispatchTime.now().uptimeNanoseconds
      self.selection = []
      try await self.refresh(prunedCandidateID: self.needsRecovery ? nil : candidate.id)
      DrawingLibraryDiagnostics.shared.recordDuration("prune.ui.refresh", since: committed)
    }
  }

  private func retainFlowCorrection(_ revision: FlowPortfolioPruneRevision, store: FlowPortfolioStore,
    writer: StudioCorpusWriter) async {
    let snapshot = await store.snapshot()
    guard let exact = snapshot.pruneRevisions.first(where: { $0.id == revision.id }),
      let source = snapshot.candidates.first(where: { $0.id == exact.candidateID }),
      let rootRef = source.drawing, let assessment = exact.feedback?.assessment,
      let childRef = exact.drawing ?? (exact.removedIndices.isEmpty ? rootRef : nil) else { return }
    let basisRef: DrawingRef?
    if let previous = exact.parentRevisionID {
      guard let basis = snapshot.pruneRevisions.first(where: { $0.id == previous && $0.candidateID == exact.candidateID }) else { return }
      basisRef = basis.drawing ?? (basis.removedIndices.isEmpty ? rootRef : nil)
    } else { basisRef = rootRef }
    guard let basisRef, basisRef != childRef else { return }
    do {
      var unchangedBasis: [AssessmentRef] = []
      if basisRef != rootRef {
        var priorID = exact.parentRevisionID
        while let id = priorID, let prior = snapshot.pruneRevisions.first(where: { $0.id == id && $0.candidateID == exact.candidateID }),
          prior.action == .completeTarget {
          guard unchangedBasis.count < CorpusFlowPruneProof.maximumUnchangedBasis,
            let marker = prior.feedback?.assessment, !unchangedBasis.contains(marker) else {
            throw CorpusError.invalid("The exact earlier Flow completion could not be retained.")
          }
          unchangedBasis.append(marker)
          priorID = prior.parentRevisionID
        }
      }
      let basis = try await store.library.drawing(basisRef)
      let child = try await store.library.drawing(childRef)
      await writer.recordCorrection(id: exact.id, basis: basis, child: child, predecessor: exact.parentRevisionID,
        exchangeAssessment: assessment, flowPruneBase: rootRef, unchangedFlowBasis: unchangedBasis)
    } catch { corpusCaptureStatus.reportWrite(error) }
  }

  package func presentRanking(scope: FlowRankingScope, count: Int? = nil) async {
    guard let store else { return }
    await perform("Preparing comparison…", autosave: false) {
      self.presentation = try await store.presentRanking(scope: scope, count: count ?? self.count, seed: UInt64.random(in: 1...UInt64.max))
      self.ranks = [:]; self.rankingPreviews = [:]; self.stage = .rank
      try await self.loadRankingPreviews(); try await self.refresh()
      await self.retainFlowExposure(renewing: true)
    }
  }
  package func rankCurrentSet() async {
    guard let store, let round else { return }
    await perform("Preparing full-set ranking…", autosave: false) {
      self.presentation = try await store.presentRoundRanking(round.id, seed: UInt64.random(in: 1...UInt64.max))
      self.ranks = [:]; self.rankingPreviews = [:]; self.stage = .rank
      try await self.loadRankingPreviews(); try await self.refresh()
      await self.retainFlowExposure(renewing: true)
    }
  }
  package func selectPresentation(_ id: UUID) async {
    guard let store else { return }
    await perform("Opening comparison…", autosave: false) {
      try await store.selectPresentation(id)
      try await self.refresh(); try await self.restoreRanking()
      self.stage = .rank
      await self.retainFlowExposure(renewing: true)
    }
  }
  package func rank(item: UUID, position: Int) async {
    guard let presentation, presentation.items.contains(where: { $0.id == item }) else { return }
    await submitFlowRanking(for: presentation, change: .rank(item, position))
  }

  package func compare(preferred itemID: UUID?) async {
    guard let presentation, presentation.items.count == 2,
      itemID.map({ id in presentation.items.contains(where: { $0.id == id }) }) ?? true else { return }
    await submitFlowRanking(for: presentation, change: .compare(itemID))
  }

  package func declineRanking(neither: Bool) async {
    guard let presentation else { return }
    await submitFlowRanking(for: presentation, change: .decline(neither: neither))
  }

  private enum FlowRankingChange {
    case rank(UUID, Int), compare(UUID?), decline(neither: Bool)
    var status: String {
      switch self {
      case .rank: "Saving artistic ranking…"
      case .compare: "Saving artistic comparison…"
      case .decline: "Saving comparison outcome…"
      }
    }
    var advances: Bool {
      if case .rank = self { return false }
      return true
    }
  }

  private func submitFlowRanking(for presentation: FlowPortfolioPresentation, change: FlowRankingChange) async {
    guard let store else { return }
    let exposure = await retainFlowExposure()
    let ids = presentation.items.map(\.id)
    var submission: (previous: UUID?, groups: [[UUID]], skipped: Bool, neither: Bool, ranks: [UUID: Int])?
    await perform(change.status, reconcile: {
      guard let submission, exposure != nil,
        let rank = await store.snapshot().rankings.last(where: { $0.presentationID == presentation.id }),
        rank.id != submission.previous, rank.supersedesID == submission.previous,
        rank.orderedGroups == submission.groups, rank.skipped == submission.skipped,
        rank.neither == submission.neither else { return }
      await self.retainFlowAnswer(rank, presentation: presentation, store: store, exposure: exposure)
    }) {
      guard self.presentation?.id == presentation.id, self.store === store else { return }
      if submission == nil {
        let previous = await store.snapshot().rankings.last { $0.presentationID == presentation.id }?.id
        switch change {
        case .rank(let item, let position):
          var next = self.ranks
          if position <= 0 { next.removeValue(forKey: item) } else { next[item] = position }
          let groups = Set(next.values).sorted().map { rank in ids.filter { next[$0] == rank } }
          submission = (previous, groups, false, false, next)
        case .compare(let choice):
          let groups = choice.map { chosen in [[chosen], ids.filter { $0 != chosen }] } ?? [ids]
          let ranks = Dictionary(uniqueKeysWithValues: groups.enumerated().flatMap { offset, group in
            group.map { ($0, offset + 1) }
          })
          submission = (previous, groups, false, false, ranks)
        case .decline(let neither):
          submission = (previous, [], !neither, neither, [:])
        }
      }
      guard let submission else { return }
      let rank = try await store.recordRanking(presentationID: presentation.id, orderedGroups: submission.groups,
        skipped: submission.skipped, neither: submission.neither)
      await self.retainFlowAnswer(rank, presentation: presentation, store: store, exposure: exposure)
      self.ranks = submission.ranks
      try await self.refresh()
      if change.advances { try await self.advanceComparison(after: presentation) }
    }
  }

  private func advanceComparison(after previous: FlowPortfolioPresentation) async throws {
    guard let store, previous.items.count == 2 else { return }
    do {
      let next = try await store.presentRanking(scope: previous.scope, count: 2, seed: UInt64.random(in: 1...UInt64.max))
      presentation = next; ranks = [:]; rankingPreviews = [:]
      try await loadRankingPreviews(); try await refresh()
      await retainFlowExposure(renewing: true)
    } catch FlowPortfolioError.unavailable { progress = "Comparison saved. Every available pair has a current ranking." }
  }
  func mountedFlowRanking() async {
    await retainFlowExposure()
  }

  @discardableResult
  private func retainFlowExposure(renewing: Bool = false) async -> FlowCorpusExposure? {
    guard stage == .rank, let store, let presentation else { return nil }
    if !renewing, let captured = flowCorpusCapture, captured.presentation == presentation.id {
      return await captured.task.value
    }
    let token = UUID()
    let admission = renewing ? store.library.corpusAdmissionSnapshot() : flowRankAdmission
    let writer = StudioCorpusWriter.begin(store.library, status: corpusCaptureStatus, admission: admission)
    let task = Task { await captureFlowExposure(presentation, store: store, token: token, writer: writer) }
    flowCorpusCapture = (presentation.id, token, task)
    return await task.value
  }

  private func captureFlowExposure(_ presentation: FlowPortfolioPresentation, store: FlowPortfolioStore,
    token: UUID, writer: StudioCorpusWriter?) async -> FlowCorpusExposure? {
    guard let writer else { return nil }
    let snapshot = await store.snapshot()
    guard flowCorpusCapture?.token == token, self.presentation?.id == presentation.id,
      self.store === store, stage == .rank else { return nil }
    let sources = Dictionary(uniqueKeysWithValues: snapshot.sources.map { ($0.id, $0) })
    let candidates = Dictionary(uniqueKeysWithValues: snapshot.candidates.map { ($0.id, $0) })
    let revisions = Dictionary(uniqueKeysWithValues: snapshot.pruneRevisions.map { ($0.id, $0) })
    let offered = presentation.items.map { item in
      let preview = rankingPreviews[item.id]
      let drawing: DrawingRef?
      if let revision = item.revisionID { drawing = revisions[revision]?.drawing }
      else { drawing = candidates[item.candidateID]?.drawing }
      return CorpusPresentedCandidate(id: item.id, drawing: drawing, previewPNG: preview,
        missing: preview == nil ? "Studio displayed an unavailable preview for this item." : nil,
        source: sources[item.sourceID]?.photo)
    }
    let scope: String
    switch presentation.scope {
    case .round: scope = "set"
    case .source: scope = "photo"
    case .candidate: scope = "revisions"
    case .portfolio: scope = "portfolio"
    }
    var conditions = [
      "surface": "Earlier Flow sets",
      "scope": scope,
      "sourcePresentation": presentation.id.uuidString.lowercased(),
      "order": "left to right, then top to bottom",
      "mode": offered.count == 2 ? "pair and optional ranks" : "ranks and ties"
    ]
    for (index, item) in presentation.items.enumerated() {
      let side = "alternative.\(index + 1)"
      conditions[side + ".label"] = item.revisionID == nil ? "Generated drawing" : "Pruned revision · \(item.removedIndices.count) removed"
      conditions[side + ".rankDisclosed"] = ranks[item.id].map { String($0) } ?? "Unranked"
    }
    let id = UUID()
    let comparison = CorpusComparison(id: id, candidates: offered,
      prompt: "Which offered directions do you prefer?", conditions: conditions)
    guard await writer.record(comparison), flowCorpusCapture?.token == token else { return nil }
    return .init(presentation: presentation.id, comparison: id, writer: writer)
  }

  private func retainFlowAnswer(_ rank: FlowPortfolioRanking, presentation: FlowPortfolioPresentation,
    store: FlowPortfolioStore, exposure: FlowCorpusExposure?) async {
    guard let exposure, exposure.presentation == presentation.id,
      let feedback = try? await store.feedbackReference(for: rank.id) else { return }
    let ids = presentation.items.map(\.id)
    let answer: CorpusAssessmentAnswer
    if rank.skipped { answer = .abstained(reason: "Skip") }
    else if rank.neither { answer = .rejected(ids) }
    else {
      let answered = Set(rank.orderedGroups.flatMap { $0 })
      answer = .ranking(groups: rank.orderedGroups, unranked: ids.filter { !answered.contains($0) })
    }
    _ = await exposure.writer.record(id: rank.id, target: .comparison(exposure.comparison), answer: answer,
      superseding: rank.supersedesID, exchangeRanking: feedback.ranking)
  }

  package func curateSource(sourceID: UUID? = nil, subject: String, session: String, excluded: Bool) async {
    guard let store, let id = sourceID ?? selectedSource?.id else { return }
    await perform("Saving source curation…") {
      try await store.setSourceGroups(sourceID: id, subjectID: subject.isEmpty ? nil : subject,
        sessionID: session.isEmpty ? nil : session, excluded: excluded)
      try await self.refresh()
    }
  }
  package func excludeCandidate(_ candidate: FlowPortfolioCandidate, excluded: Bool) async {
    guard let store else { return }
    await perform("Saving curation…") { try await store.setExcluded(candidateID: candidate.id, excluded: excluded); try await self.refresh() }
  }

  package func fit() async {
    guard let store else { return }
    await flushMetadataEdits()
    let requestID = UUID()
    var retainedReport: FlowArtistFitReport?
    await perform("Freezing training dataset…", replayAfterPartialCommit: true) {
      let frozen = try await store.freezeTrainingSnapshot(id: requestID)
      if retainedReport == nil {
        let snapshot = try await store.trainingDocument(snapshotID: frozen.id)
        self.progress = "Fitting parameter preference and line deletion…"
        let fitter = self.fitOverride
        let worker = Task.detached(priority: .userInitiated) {
          let dataset = try await FlowAuthoringTraining.dataset(store: store, document: snapshot)
          if let fitter { return try await fitter(dataset.examples, dataset.rankings) }
          return FlowArtistTraining.fit(examples: dataset.examples, rankings: dataset.rankings, seed: dataset.seed,
            configuration: dataset.configuration, frozenHoldoutGroupIDs: dataset.holdoutGroupIDs)
        }
        self.fitting = worker
        if self.closing { worker.cancel() }
        do {
          retainedReport = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        } catch is CancellationError {
          retainedReport = .unavailable("Training cancelled; the frozen dataset remains available.")
        } catch {
          retainedReport = .unavailable("Training failed: " + error.localizedDescription)
        }
        self.fitting = nil
      }
      guard let report = retainedReport else { return }
      self.fitReport = report
      let encoder = DrawingArtifactCoding.encoder()
      _ = try await store.installFit(checkpoint: try report.checkpoint.map { try encoder.encode($0) },
        report: encoder.encode(report), snapshotID: frozen.id)
      try await self.refresh()
    }
  }
  package func activate(_ fitID: UUID?) async {
    invalidateGeneration()
    guard let store else { return }
    await perform("Activating artist checkpoint…", autosave: false) {
      if let fitID {
        let bytes = try await store.checkpointData(fitID: fitID)
        let checkpoint = try JSONDecoder().decode(FlowArtistCheckpoint.self, from: bytes)
        try checkpoint.validateForInference()
      }
      try await store.activateModel(fitID); try await self.refresh()
    }
  }
  package func showReport(_ fitID: UUID) async {
    guard let store else { return }
    await perform("Loading fit report…", autosave: false) {
      let report = try JSONDecoder().decode(FlowArtistFitReport.self, from: await store.fitReportData(fitID: fitID))
      self.fitReport = report
    }
  }
  package func retainedDrawing() async throws -> Drawing {
    if let reason = sendUnavailableReason { throw FlowPortfolioError.unavailable(reason) }
    guard let store, let candidate else { throw FlowPortfolioError.unavailable("Choose a drawing first.") }
    let navigation = photoSelectionRevision
    let drawing = try await store.retainedDrawing(candidateID: candidate.id, revisionID: prune?.id)
    // Retention is durable even if navigation changed while it settled. Only
    // the admitting navigation epoch may publish or return its drawing to Send.
    guard navigation == photoSelectionRevision, !closed, !closing else { throw CancellationError() }
    try await refresh(photoRevision: navigation)
    return drawing
  }
  package func exportDrawing(to url: URL) async throws {
    guard let store else { throw FlowPortfolioError.unavailable("Library is unavailable.") }
    let drawing = try await retainedDrawing()
    try await store.exportDrawing(drawing, to: url)
  }

  @ObservationIgnored var terminalPublicationRevision: UInt64 = 0
  func invalidateGeneration(includingAcquisition: Bool = true) {
    if includingAcquisition { navigationRevision &+= 1; invalidatePhotoAcquisition() }
    population.working?.cancel()
    terminalPublicationRevision &+= 1
    generationRevision &+= 1; cancelRequested = true; rendering?.cancel(); proposing?.cancel()
    generationActive = false; pendingExplorationParentID = nil
    pendingBroadAnchorID = nil; pendingBroadAnchorPreview = nil
  }
  package func cancel() {
    // Renderer cancellation revokes expensive work, while the same navigation
    // still owns publication of its durable terminal round.
    let terminal = terminalPublicationRevision
    invalidateGeneration(); terminalPublicationRevision = terminal; fitting?.cancel()
  }
  package var acceptsChanges: Bool { !closed && !closing }
  package func closeMutationAdmission() { closing = true; population.stopClock() }

  package func prepareForShutdown() async -> Bool {
    if closed { return true }
    closing = true
    cancel()
    await flushMetadataEdits()
    await recoveryWork?.value; await work?.value
    if needsRecovery { closing = false; return false }
    return true
  }
  @discardableResult package func shutdown() async -> Bool {
    guard await prepareForShutdown() else { return false }
    if library == nil { await store?.closeLibrary() }
    closed = true; store = nil
    return true
  }
  package func clearError() { error = nil }

  func perform(_ status: String, replayAfterPartialCommit: Bool = false, autosave: Bool = true, alreadyAdmitted: Bool = false, replayingRecovery: Bool = false, isStillCurrent: @escaping @MainActor () -> Bool = { true }, reconcile: (@MainActor () async throws -> Void)? = nil, clearsRegionOnRecovery: Bool = true, operation: @escaping @MainActor () async throws -> Void) async {
    guard !closed, !closing || alreadyAdmitted else { return }
    if recoveryWork != nil && !replayingRecovery {
      blockedIntents.append((status, replayAfterPartialCommit, autosave, isStillCurrent, reconcile, clearsRegionOnRecovery, operation))
      return
    }
    // Freeze input at admission and chain durable mutations in exact arrival order.
    // Cancellation stops expensive work, never drops an admitted autosave.
    let predecessor = work, id = UUID()
    isBusy = true; lastWorkID = id
    let task = Task { @MainActor in
      await predecessor?.value
      if self.needsRecovery {
        self.blockedIntents.append((status, replayAfterPartialCommit, autosave, isStillCurrent, reconcile, clearsRegionOnRecovery, operation)); return
      }
      if isStillCurrent() { self.progress = status; self.error = nil }
      // Selection-neutral retention need not refresh the visible document.
      // Recovery compares against the actual serialized store head.
      let baseline = await self.store?.snapshot().revision ?? self.document?.revision ?? -1
      do { try await operation() }
      catch is CancellationError { if isStillCurrent() { self.progress = "Cancelled; committed work is retained." } }
      catch {
        if isStillCurrent() { self.error = error.localizedDescription }
        var rejected = false
        if case FlowPortfolioError.invalid = error { rejected = true }
        // Raw command/image validation is classified by the domain before
        // mutation. Core admission failures can instead originate in storage.
        if autosave && !rejected {
          self.failedIntent = (status, baseline, replayAfterPartialCommit, isStillCurrent, reconcile, clearsRegionOnRecovery, operation); self.needsRecovery = true
        }
      }
    }
    work = task; await task.value
    if lastWorkID == id { work = nil; isBusy = recoveryWork != nil }
  }
  /// Reconcile the durable head before retrying. A commit which reached disk is
  /// never replayed as a second vote or edit. Later admitted inputs stay queued.
  package func recoverAutosave() async {
    guard !isBusy, !closed, !closing, let failure = failedIntent else { return }
    isBusy = true
    let task = Task { @MainActor in
      do {
        try await self.store?.reloadCommittedState()
        try await failure.reconcile?()
        let durableRevision = await self.store?.snapshot().revision ?? -1
        if durableRevision == failure.baseline || failure.replayPartial { try await failure.operation() }
        else {
          try await self.store?.markInterruptedRounds()
          if failure.isStillCurrent() { try await self.refresh(isStillCurrent: failure.isStillCurrent); try await self.restoreRanking() }
          if failure.isStillCurrent() { self.progress = "Recovered committed work; an incomplete generation is retained as interrupted." }
        }
        self.failedIntent = nil; self.needsRecovery = false
        if failure.isStillCurrent() {
          self.error = nil
          if failure.clearsRegionOnRecovery { self.regionPreviewPending = false }
        }
        while !self.needsRecovery && !self.blockedIntents.isEmpty {
          let pending = self.blockedIntents; self.blockedIntents = []
          for (status, replay, autosave, current, reconcile, clearsRegion, operation) in pending {
            await self.perform(status, replayAfterPartialCommit: replay, autosave: autosave,
              alreadyAdmitted: true, replayingRecovery: true, isStillCurrent: current, reconcile: reconcile, clearsRegionOnRecovery: clearsRegion, operation: operation)
          }
        }
      } catch { self.error = error.localizedDescription }
    }
    recoveryWork = task
    await task.value
    recoveryWork = nil
    if work == nil { isBusy = false }
  }
  func refresh(photoRevision: UInt64? = nil, atomicPresentation: Bool = false, includeRoundPreviews: Bool = true, prunedCandidateID: UUID? = nil, isStillCurrent: @MainActor () -> Bool = { true }) async throws {
    guard let store else { return }
    func assertCurrent() throws {
      guard !closed, isStillCurrent() else { throw CancellationError() }
      // Admitted recovery/edit work must finish while shutdown joins it. Only
      // navigation requests lose publication authority when closing begins.
      if let photoRevision {
        guard !closing, photoRevision == photoSelectionRevision else { throw CancellationError() }
      }
    }
    try assertCurrent()
    try await store.refreshPhotoMetadata(); try assertCurrent()
    let snapshot = await store.snapshot(); try assertCurrent()
    await publicationBarrier?(.snapshotRead(snapshot.currentRoundID)); try assertCurrent()
    let source = snapshot.sources.first { $0.id == snapshot.selectedSourceID }
    let candidate = snapshot.candidates.first { $0.id == snapshot.currentCandidateID }
    let lastFit = snapshot.fits.last(where: \.hasCheckpoint)
    let activeFit = snapshot.fits.first { $0.id == snapshot.activeFitID }
    let nextFittedSnapshot = snapshot.trainingSnapshots.first { $0.id == lastFit?.snapshotID }
    let nextActiveSnapshot = snapshot.trainingSnapshots.first { $0.id == activeFit?.snapshotID }
    guard lastFit == nil || nextFittedSnapshot != nil,
      activeFit == nil || nextActiveSnapshot != nil else {
      throw FlowPortfolioError.unavailable("The exact frozen training snapshot is unavailable.")
    }
    var fitted = fittedDocument, active = activeTrainingDocument
    if fittedSnapshot != nextFittedSnapshot {
      if let lastFit { fitted = try await store.trainingDocument(snapshotID: lastFit.snapshotID); try assertCurrent() }
      else { fitted = nil }
    }
    if activeSnapshot != nextActiveSnapshot {
      if nextActiveSnapshot == nextFittedSnapshot { active = fitted }
      else if let activeFit { active = try await store.trainingDocument(snapshotID: activeFit.snapshotID); try assertCurrent() }
      else { active = nil }
    }
    // Large histories are projected off the main actor. Publish only after the
    // same navigation/close barrier as the exact source and program reads.
    let priorKey = trainingProgressKey, priorSummary = trainingProgress
    let frozenFitted = fitted, frozenActive = active
    let preparation = Task.detached(priority: .userInitiated) {
      let index = FlowAuthoringPresentationIndex(snapshot)
      let key = FlowAuthoringTrainingProgressKey(snapshot)
      if priorKey == key, let priorSummary {
        return (index, key, priorSummary.atRevision(snapshot.revision), false)
      }
      return (index, key, FlowAuthoringTrainingProgress(document: snapshot,
        fittedDocument: frozenFitted, activeDocument: frozenActive), true)
    }
    let (index, summaryKey, summary, builtSummary) = await preparation.value
    try assertCurrent()
    if builtSummary { trainingSummaryBuildCount += 1 }
    var pixels = sourceData, sourceHash = loadedSourceHash
    if let source {
      if sourceHash != source.image.sha256 {
        // Never expose a new Photo reference before its bytes are available.
        // A failed explicit open still owns its unavailable identity. Atomic
        // sidebar/import adoptions handle rollback in adoptAcquiredPhoto.
        do { pixels = try await store.sourceData(source.id) }
        catch {
          try assertCurrent()
          if !atomicPresentation { publishUnavailablePhoto(snapshot) }
          throw error
        }
        try assertCurrent(); sourceHash = source.image.sha256
      }
    } else { pixels = nil; sourceHash = nil }
    var selectedProgram = program, programID = loadedProgramID, selectedProgramError = candidateLoadError
    if let candidate {
      if programID != candidate.id {
        do {
          selectedProgram = try await store.candidateProgram(candidate.id); try assertCurrent()
          programID = candidate.id; selectedProgramError = nil
        } catch is CancellationError { throw CancellationError() }
        catch {
          try assertCurrent(); selectedProgram = nil; programID = nil
          selectedProgramError = "Drawing unavailable: " + error.localizedDescription
        }
      }
      await publicationBarrier?(.candidateRead(candidate.id)); try assertCurrent()
    } else { selectedProgram = nil; programID = nil; selectedProgramError = nil }
    var checkpoint = activeCheckpoint, issue = activeModelIssue
    let nextCheckpointKey = activeFit.map { CheckpointKey(portfolio: snapshot.id, fit: $0, snapshot: nextActiveSnapshot) }
    if let fitID = snapshot.activeFitID {
      guard nextCheckpointKey != nil else { throw FlowPortfolioError.unavailable("Model checkpoint is unavailable.") }
      if checkpointKey != nextCheckpointKey {
        let bytes = try await store.checkpointData(fitID: fitID); try assertCurrent()
        checkpointDecodeCount += 1
        checkpoint = try JSONDecoder().decode(FlowArtistCheckpoint.self, from: bytes)
        try checkpoint?.validateArchive()
        do { try checkpoint?.validateForInference(); issue = nil }
        catch { issue = error.localizedDescription }
      }
    } else { checkpoint = nil; issue = nil }
    let round = snapshot.rounds.first { $0.id == snapshot.currentRoundID }
    // Opening a photo leads to framing. Defer reading sibling previews until
    // the user actually opens the historical set.
    let ids = atomicPresentation || !includeRoundPreviews ? [] : round.map { $0.displayedCandidateIDs.isEmpty ? $0.candidateIDs : $0.displayedCandidateIDs } ?? []
    let visibleIDs = Set(ids)
    let availabilityIDs = visibleIDs.union(candidate.map { [$0.id] } ?? [])
    let existing = prunedCandidateID != nil ? Set(verifiedAvailabilityIDs.filter {
      $0 != prunedCandidateID && cachedPresentationIndex?.candidates[$0] == index.candidates[$0]
    }).intersection(availabilityIDs) : []
    var unavailable = candidateUnavailableReasons.filter { existing.contains($0.key) }
    let availabilityStart = DispatchTime.now().uptimeNanoseconds
    let checked = try await store.candidateUnavailableReasons(Array(availabilityIDs.subtracting(existing))); try assertCurrent()
    unavailable.merge(checked) { _, latest in latest }
    if prunedCandidateID != nil {
      DrawingLibraryDiagnostics.shared.recordDuration("prune.ui.availability", since: availabilityStart)
      DrawingLibraryDiagnostics.shared.record("prune.ui.availabilityReused", count: UInt64(existing.count))
    }
    var nextPreviews = previews.filter { visibleIDs.contains($0.key) }
    var nextKeys = previewKeys.filter { visibleIDs.contains($0.key) }
    for candidate in ids.compactMap({ index.candidates[$0] }) {
      let revision = index.latestPrunes[candidate.id]
      let key = candidate.programHash + ":" + (revision?.id.uuidString ?? candidate.preview.sha256)
      guard nextKeys[candidate.id] != key else { continue }
      let item = FlowPortfolioPresentationItem(id: revision?.id ?? candidate.id, candidateID: candidate.id,
        revisionID: revision?.id, sourceID: candidate.sourceID, removedIndices: revision?.removedIndices ?? [])
      nextPreviews[candidate.id] = try? await store.presentationPreview(item); try assertCurrent()
      nextKeys[candidate.id] = key
    }
    // Publish prepared state only after every exact read has settled. A late
    // photo/close completion cannot pair old pixels, checkpoint or geometry with
    // a newer visible identity.
    try assertCurrent()
    document = snapshot; cachedPresentationIndex = index; sourceData = pixels; loadedSourceHash = sourceHash
    program = selectedProgram; loadedProgramID = programID; candidateLoadError = selectedProgramError
    fittedDocument = fitted; activeTrainingDocument = active
    fittedSnapshot = nextFittedSnapshot; activeSnapshot = nextActiveSnapshot
    trainingProgress = summary; trainingProgressKey = summaryKey
    activeCheckpoint = checkpoint; activeModelIssue = issue; checkpointKey = nextCheckpointKey
    previews = nextPreviews; previewKeys = nextKeys
    candidateUnavailableReasons = unavailable; verifiedAvailabilityIDs = availabilityIDs
    publicationDidPublish?(snapshot.currentRoundID)
  }

  private func restoreRanking() async throws {
    guard let document, let latest = document.presentations.first(where: { $0.id == document.currentPresentationID }) ?? document.presentations.last else { return }
    presentation = latest
    ranks = [:]
    if let rank = document.latestRankings.last(where: { $0.presentationID == latest.id }) {
      for (index, tier) in rank.orderedGroups.enumerated() { for id in tier { ranks[id] = index + 1 } }
    }
    try await loadRankingPreviews()
  }
  private func loadRankingPreviews() async throws {
    guard let store, let presentation else { return }
    let visible = Set(presentation.items.map(\.id))
    var previews = rankingPreviews.filter { visible.contains($0.key) }
    for item in presentation.items where previews[item.id] == nil {
      let data = try? await store.presentationPreview(item)
      guard !closed, self.presentation?.id == presentation.id else { return }
      previews[item.id] = data
    }
    guard !closed, self.presentation?.id == presentation.id else { return }
    rankingPreviews = previews
  }
}
