import DrawingLibrary
import CoreGraphics
import Foundation
import Observation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary

/// The mark bank is authoring input only. Each displayed occurrence is bound
/// to the same receipt, style, IDs and ordered Stroke program as a fresh save.
struct PopulationSheet: Sendable {
  let record: PopulationRecord
  let field: AxisAlignedBounds<FieldSpace>
  let style: StrokeStyle
  let nominalPenWidthMM: Double?
  private struct Entry: Sendable {
    let member: PopulationMember
    let artwork: PopulationArtwork
    let fixedScore: Double
  }
  private let admitted: [UUID: Entry]
  let requiresRegeneration: Bool
  var nextRanking: PopulationRanking?
  var fallback: String?
  var isReviewOnly: Bool { record.pool.isHistorical || requiresRegeneration }
  var appearance: DrawingStrokeAppearance { .init(source: .nominal, widthMM: nominalPenWidthMM) }

  var referenceLabel: String {
    guard let width = record.pool.fieldWidth else { return "No reference pen recorded" }
    return "Reference · 100 mm high · \(width.formatted()) mm pen. Plot size and device unchecked."
  }

  func artwork(for member: PopulationMember) -> PopulationArtwork? {
    guard let entry = admitted[member.id], entry.member == member else { return nil }
    return entry.artwork
  }

  func fixedScore(for member: PopulationMember) -> Double? {
    guard let entry = admitted[member.id], entry.member == member else { return nil }
    return entry.fixedScore
  }

  func geometry(for member: PopulationMember) -> DrawingRenderGeometry<FieldSpace>? {
    artwork(for: member)?.geometry
  }

  init(_ record: PopulationRecord, useRetainedGeometry: Bool = false,
    profile: PenProfileID = PopulationIndex.referenceProfile, nominalPenWidthMM: Double? = nil) throws {
    self.record = record
    let extent = try PopulationNativeProducer.fieldExtent(for: record.pool.raster)
    field = try AxisAlignedBounds(minX: 0, minY: 0, maxX: extent.width, maxY: extent.height)
    let width = record.pool.fieldWidth ?? PortraitAuthoringModel.defaultStrokeStyle.nominalLineWidth
    style = try StrokeStyle(nominalLineWidth: width, penProfileID: profile)
    self.nominalPenWidthMM = nominalPenWidthMM
    guard record.pool.isHistorical || record.index.matches(record.pool) else { throw PopulationError.invalidHistory }
    var members = [UUID: Entry]()
    var unproven = record.pool.isHistorical
    for member in record.search.reviewable {
      try Task.checkCancellation()
      if let existing = members[member.id] {
        guard existing.member == member else { throw PopulationError.invalidHistory }
        continue
      }
      // Preserve the archive and recovery controls. Never paint unchecked paths.
      guard !record.pool.isHistorical else { continue }
      do {
        let receipt = try record.provenance(member, style: style, nominalPenWidthMM: nominalPenWidthMM)
        let artwork = try record.index.artwork(for: member, style: style, provenance: receipt)
        guard artwork.program.fieldExtent == extent, record.pool.fieldWidth == style.nominalLineWidth,
          nominalPenWidthMM == nil || nominalPenWidthMM == style.nominalLineWidth else {
          throw PopulationError.invalidHistory
        }
        let metrics = try record.index.metrics(for: artwork, member: member)
        members[member.id] = Entry(member: member, artwork: artwork, fixedScore: metrics.score)
      } catch {
        try Task.checkCancellation()
        guard useRetainedGeometry else { throw error }
        unproven = true
      }
    }
    admitted = members
    requiresRegeneration = unproven
  }
}

@MainActor @Observable
package final class PopulationWorkspace {
  package var options = PortraitAuthoringRenderer.analysisOptions
  package var study = PopulationStudy.styles
  var drawingCount = PopulationStudy.panelSize
  var customStudy: PopulationStudy?
  private(set) var editingCrop = false

  func editCrop() {
    guard let sheet, working == nil else { return }
    stopClock()
    options = sheet.record.summary.options
    editingCrop = true
    customStudy = nil
  }

  func returnToDrawings() {
    guard let sheet, editingCrop else { return }
    options = sheet.record.summary.options
    editingCrop = false
    customStudy = nil
  }

  package var fixedRounds = 0
  var ranking: PopulationRanking?
  var rankingIssue: String?
  var rankingRequest = UUID()
  var fitting: Task<StudioRankingPolicy, Error>?
  @ObservationIgnored var rankingJobs = [UUID: Task<StudioRankingPolicy, Error>]()
  package var rounds: [PopulationSummary] = []
  var historyIssue: String?
  var seconds = 3
  var runStep = 0
  let runLimit = 12
  var clock: Task<Void, Never>?
  var playback: PopulationPlayback?
  var clockID: UUID? { playback?.id }
  var playing: Bool { playback != nil }
  var liveRun: PopulationPlayback? { playback?.singleStep == false ? playback : nil }
  var isReviewOnly: Bool { sheet?.isReviewOnly == true }
  var canContinue: Bool { !isReviewOnly && sheet?.record.search.lineage != nil && !playing }

  func pause() {
    if playing, let working {
      working.cancel()
      invalidateRanking("Birth cancelled.")
    }
    clock?.cancel()
    playback?.cancel()
    playback = nil
    clock = nil
  }

  func stopClock() {
    pause()
    runStep = 0
  }

  func remember(_ summary: PopulationSummary) {
    if !rounds.contains(where: { $0.id == summary.id }) { rounds.insert(summary, at: 0) }
  }
  // One explicitly requested preview belongs to the window. Its identity is
  // independent of the visible gallery, the transient guide and navigation.
  struct SwiftSketchPreview {
    let id = UUID()
    let photo: PhotoRef
    let title: String?
    let options: PortraitAnalysisOptions
    let width: Double
    var result: Result<PopulationSheet, Error>?

    var sheet: PopulationSheet? {
      if case .success(let sheet) = result { return sheet }
      return nil
    }
  }
  fileprivate(set) var swiftSketch: SwiftSketchPreview?
  fileprivate(set) var swiftSketchTask: Task<Void, Never>?
  var revealSwiftSketch: UUID?

  func discardSwiftSketch() {
    swiftSketchTask?.cancel()
    swiftSketch = nil
    revealSwiftSketch = nil
  }

  func stopSwiftSketch() async {
    discardSwiftSketch()
    await swiftSketchTask?.value
  }

  var guidePresented = false
  var openRevision: UInt64 = 0
  package var retentionRevision: UInt64 = 0
  package var selectedID: UUID? { sheet?.record.summary.id }
  var gallery = PopulationGallery()
  package var review: PopulationReview? {
    didSet {
      if let review, review.round == oldValue?.round, review.events != oldValue?.events {
        invalidateRanking("Review changed. Fit again to include new answers.")
      }
      guard let review, review.round == oldValue?.round, let record = sheet?.record,
        !record.pool.isHistorical, review.killed != oldValue?.killed else { return }
      if record.search.reserve.isEmpty {
        // Undo restores the original side and position of a controlled pair.
        gallery.display(record.search, killed: review.killed, continuing: false)
      } else {
        gallery.reconcile(killed: review.killed)
      }
    }
  }
  /// Stored positions remain stable for breeding, history and controlled pairs.
  package var members: [PopulationMember] { sheet?.record.search.members ?? [] }
  package let worker: PortraitAuthoringRenderer
  var sheet: PopulationSheet?
  var working: Task<PopulationSheet, Error>?

  init(worker: PortraitAuthoringRenderer) { self.worker = worker }

  func resample() {
    guard let round = selectedID, !gallery.more.isEmpty else { return }
    pause()
    gallery.resample()
    let cards = gallery.panel
    Task { await PopulationTrace.shared.panel(cards, round: round, resampled: true) }
  }

  func setup(_ options: PortraitAnalysisOptions) {
    endRanking()
    stopClock()
    openRevision &+= 1
    editingCrop = false
    customStudy = nil
    sheet = nil
    review = nil
    gallery = PopulationGallery()
    self.options = options
  }

  func display(_ next: PopulationSheet, followingBirth: Bool = false) {
    let continuing = followingBirth && selectedID != nil && next.record.summary.previous == selectedID
    let previousRanking = ranking
    endRanking(next.fallback)
    if continuing, let updated = next.nextRanking, previousRanking?.policy.task == updated.policy.task {
      ranking = updated
    } else if continuing, previousRanking != nil, next.fallback == nil {
      endRanking("Policy expired. Fit again before using local ranking.")
    }
    if swiftSketch?.id == next.record.summary.id { discardSwiftSketch() }
    editingCrop = false
    customStudy = nil
    sheet = next
    sheet?.nextRanking = nil
    review = next.record.review
    gallery.display(next.record.search, killed: next.record.pool.isHistorical ? [] : next.record.review.killed,
      continuing: continuing, vacancy: continuing ? liveRun?.nextVacancy() : nil)
    options = next.record.summary.options
    study = next.record.search.study
    remember(next.record.summary)
  }

  var current: PopulationRecord? {
    guard var record = sheet?.record, let review, review.round == record.summary.id else { return nil }
    record.review = review
    return record
  }
}

extension PortraitAuthoringModel {
  package func newPopulation() {
    guard !isBusy, !needsRecovery else { return }
    population.setup(population.options)
  }

  package func generatePopulation(evolving: Bool = false, seed: UInt64 = .random(in: 1...UInt64.max),
    clockID: UUID? = nil, automatic: Bool = false) async {
    await generatePopulation(evolving: evolving, seed: seed, clockID: clockID, automatic: automatic, retained: nil)
  }

  func regenerateRetainedPopulation(seed: UInt64 = .random(in: 1...UInt64.max)) async {
    guard let sheet = population.sheet, sheet.requiresRegeneration else { return }
    await generatePopulation(evolving: false, seed: seed, clockID: nil, automatic: false, retained: sheet.record)
  }

  var currentSwiftSketch: PopulationWorkspace.SwiftSketchPreview? {
    guard let run = population.swiftSketch, hasLoadedPhoto(run.photo),
      population.options == run.options, strokeStyle.nominalLineWidth == run.width else { return nil }
    return run
  }

  func startSwiftSketch(inference: SwiftSketchInference = .shared) {
    guard acceptsChanges, !isBusy, !needsRecovery, population.swiftSketchTask == nil,
      population.swiftSketch == nil, let photo = loadedPhoto, hasLoadedPhoto(photo.reference),
      let store = populationStore else { return }
    let run = PopulationWorkspace.SwiftSketchPreview(photo: photo.reference, title: photo.metadata.title,
      options: population.options, width: strokeStyle.nominalLineWidth)
    population.swiftSketch = run
    let worker = population.worker, profile = strokeStyle.penProfileID, nominal = nominalPenWidthMM
    population.swiftSketchTask = Task { [weak population] in
      defer { population?.swiftSketchTask = nil }
      let result: Result<PopulationSheet, Error>
      do {
        let sheet = try await worker.population(photo: run.photo, data: photo.data, options: run.options,
          study: .models, rounds: 0, parent: nil, store: store, seed: 0, width: run.width,
          inference: inference, id: run.id, request: .artist(.swiftSketch), profile: profile, nominalPenWidthMM: nominal)
        result = .success(sheet)
      } catch { result = .failure(error) }
      if Task.isCancelled {
        await inference.waitForCancelledWorker()
        return
      }
      guard population?.swiftSketch?.id == run.id else { return }
      population?.swiftSketch?.result = result
    }
  }

  /// Restore the exact input only on explicit Show. Completion never takes
  /// over a newer photo, edited frame, or another artist's preview.
  package func returnToSwiftSketch(_ id: UUID, isStillCurrent: @escaping @MainActor () -> Bool) async -> PhotoRef? {
    guard let run = population.swiftSketch, run.id == id, acceptsChanges, !isBusy, !needsRecovery,
      strokeStyle.nominalLineWidth == run.width, isStillCurrent() else { return nil }
    population.pause()
    if !hasLoadedPhoto(run.photo) {
      guard await selectPhoto(run.photo, preservingPreviousPhotoOnFailure: true, isStillCurrent: { [weak self] in
        isStillCurrent() && self?.population.swiftSketch?.id == id
      }) == nil else { return nil }
    }
    guard isStillCurrent(), population.swiftSketch?.id == id, acceptsChanges, hasLoadedPhoto(run.photo),
      !Task.isCancelled, strokeStyle.nominalLineWidth == run.width else { return nil }
    if population.options != run.options {
      population.editCrop()
      population.options = run.options
    }
    population.revealSwiftSketch = id
    return run.photo
  }

  func previewArtist(_ artist: PopulationArtist) async throws -> PopulationSheet {
    guard artist != .swiftSketch, acceptsChanges, !isBusy, !needsRecovery, let photo = currentPhotoRef,
      let data = sourceData, let store = populationStore else { throw CancellationError() }
    let options = population.options
    let result = try await population.worker.population(photo: photo, data: data, options: options,
      study: .audition, rounds: 0, parent: nil, store: store,
      seed: 0, width: strokeStyle.nominalLineWidth, request: .artist(artist),
      profile: strokeStyle.penProfileID, nominalPenWidthMM: nominalPenWidthMM)
    try Task.checkCancellation()
    guard currentPhotoRef == photo, population.options == options else { throw CancellationError() }
    return result
  }

  func useArtist(_ sheet: PopulationSheet, selection: UUID) async -> Bool {
    let record = sheet.record
    guard acceptsChanges, !isBusy, !needsRecovery, let store = populationStore,
      record.summary.photo == currentPhotoRef, record.summary.options == population.options,
      sheet.style == strokeStyle, sheet.nominalPenWidthMM == nominalPenWidthMM, record.search.selectedArtist != nil,
      record.search.selectedArtist != .swiftSketch || currentSwiftSketch?.id == record.summary.id,
      record.summary.previous == nil, record.search.members.contains(where: { $0.id == selection })
    else { return false }
    let worker = population.worker
    return await runPopulation(photo: record.summary.photo, publishing: true, status: "Opening drawings…") {
      try await worker.publishArtist(sheet, store: store)
    }
  }

  func drawStyles(seed: UInt64 = .random(in: 1...UInt64.max)) async {
    let avoid = population.current.flatMap { prior -> [[Int]]? in
      guard prior.summary.options == population.options, prior.search.study == .audition else { return nil }
      return prior.search.members.map(\.lines)
    } ?? []
    await generatePopulation(evolving: false, seed: seed, clockID: nil, automatic: false, retained: nil,
      request: .styles(count: population.drawingCount, avoiding: avoid))
  }

  func drawVariations(of source: UUID, seed: UInt64 = .random(in: 1...UInt64.max)) async {
    guard !population.editingCrop, let current = population.current,
      current.summary.photo == currentPhotoRef, !current.review.killed.contains(source),
      current.search.population.contains(where: { $0.id == source }) else { return }
    await generatePopulation(evolving: true, seed: seed, clockID: nil, automatic: false, retained: nil,
      request: .variations(count: population.drawingCount, source: source))
  }

  private func generatePopulation(evolving: Bool, seed: UInt64, clockID: UUID?, automatic: Bool,
    retained: PopulationRecord?, request: StudioDrawingSet? = nil
  ) async {
    guard !Task.isCancelled, acceptsChanges, !isBusy, !needsRecovery,
      let photo = currentPhotoRef, let data = sourceData, let store = populationStore else { return }
    if let retained {
      guard population.selectedID == retained.summary.id, retained.summary.photo == photo,
        population.sheet?.requiresRegeneration == true else { return }
    }
    let parent = evolving ? population.current : nil
    if let clockID {
      guard population.clockID == clockID else { return }
    } else if automatic || population.playing { return }
    if evolving && (parent == nil || population.isReviewOnly || population.fitting != nil) { return }
    let width = strokeStyle.nominalLineWidth, profile = strokeStyle.penProfileID, nominal = nominalPenWidthMM
    let options = retained?.summary.options ?? population.options
    let study: PopulationStudy
    if case .styles = request { study = .audition }
    else { study = retained?.search.study ?? population.study }
    let rounds = request == nil ? population.fixedRounds : 0
    let ranking = evolving && request == nil ? population.ranking : nil
    let visible = population.gallery.panel.map(\.id)
    let worker = population.worker
    let roundID = UUID(), corpusStatus = corpusCaptureStatus
    let corpusAdmission = store.library.corpusAdmissionSnapshot()
    await runPopulation(photo: photo, clockID: clockID, followingBirth: evolving && request == nil, publishing: true,
      status: evolving ? "Drawing variations…" : "Drawing different styles…") {
      let corpus = study == .models && parent == nil
        ? await PortraitCorpusCapture.begin(store.library, id: roundID, source: photo, status: corpusStatus, admission: corpusAdmission) : nil
      try Task.checkCancellation()
      return try await worker.population(photo: photo, data: data, options: options, study: study,
        rounds: rounds, parent: parent, store: store, seed: seed, width: width, automatic: automatic,
        visibleIDs: visible, retainedCrop: retained?.pool.raster, id: roundID, corpus: corpus, ranking: ranking, request: request,
        profile: profile, nominalPenWidthMM: nominal)
    }
  }

  @discardableResult package func openPopulation(_ id: UUID, photo: PhotoRef) async -> Bool {
    guard let store = populationStore, acceptsChanges, !needsRecovery else { return false }
    population.stopClock()
    population.openRevision &+= 1
    let opening = population.openRevision, intent = photoPresentationRevision
    let summary: PopulationSummary
    if let visible = population.rounds.first(where: { $0.id == id && $0.photo == photo }) {
      summary = visible
    } else {
      do { summary = try await store.populationSummary(id: id, photo: photo) }
      catch {
        blockOnOwnershipFailure(error)
        return false
      }
      guard opening == population.openRevision, intent == photoPresentationRevision, !Task.isCancelled,
        acceptsChanges, !needsRecovery else { return false }
    }
    if currentPhotoRef != photo {
      guard await selectPhoto(photo, preservingPreviousPhotoOnFailure: true) == nil else { return false }
    }
    guard currentPhotoRef == photo, !Task.isCancelled else { return false }
    let worker = population.worker, profile = strokeStyle.penProfileID, nominal = nominalPenWidthMM
    let published = await runPopulation(photo: photo, status: "Opening drawings…") {
      try await worker.restore(summary, store: store, profile: profile, nominalPenWidthMM: nominal)
    }
    return published && currentPhotoRef == photo && population.selectedID == id && error == nil && !Task.isCancelled
  }

  @discardableResult private func runPopulation(photo: PhotoRef, clockID: UUID? = nil, followingBirth: Bool = false, publishing: Bool = false, status: String,
    operation: @escaping @Sendable () async throws -> PopulationSheet) async -> Bool {
    var published = false
    invalidateGeneration(includingAcquisition: clockID == nil)
    let intent = generationIntentRevision, presentation = photoPresentationRevision
    let priorSelection = population.selectedID
    let ownsPresentation: @MainActor () -> Bool = {
      self.acceptsChanges && self.currentPhotoRef == photo && self.generationIntentRevision == intent
        && self.photoPresentationRevision == presentation
    }
    let current: @MainActor () -> Bool = {
      ownsPresentation() && (clockID == nil || self.population.clockID == clockID)
    }
    // Retain the exact bytes and identity once the writer has been called.
    // Recovery must finish this publication even after the view has changed.
    var pending: PendingPopulationPublication?
    await perform(status, kind: publishing ? .write : .read, isStillCurrent: current) {
      if let pending {
        let recovered: PopulationSheet
        do { recovered = try await pending.retry() }
        catch let refusal as StudioRankingError {
          if ownsPresentation() { self.population.endRanking(refusal.localizedDescription) }
          return
        }
        // A failed Step or timer has already retired its clock. Preserve its
        // one committed birth on the same presentation, always paused.
        guard ownsPresentation(), self.population.selectedID == priorSelection else { return }
        if clockID != nil {
          self.population.pause()
          self.population.runStep += 1
        }
        self.population.display(recovered, followingBirth: followingBirth)
        published = true
        await PopulationTrace.shared.panel(self.population.gallery.panel, round: recovered.record.summary.id)
        return
      }
      guard current() else { return }
      self.generationActive = true
      let task = Task.detached(priority: .userInitiated, operation: operation)
      self.population.working = task
      defer {
        self.population.working = nil
        self.generationActive = false
      }
      let output: PopulationSheet
      do { output = try await task.value }
      catch let admission as PendingPopulationPublication {
        pending = admission
        throw admission.failure
      } catch is CancellationError { throw CancellationError() }
      catch {
        if self.blockOnOwnershipFailure(error) { return }
        guard publishing else { throw error }
        // No generation write was admitted yet.
        if current() {
          self.population.invalidateRanking(error.localizedDescription)
          self.error = error.localizedDescription
        }
        return
      }
      // A concurrent navigation can outlive the final Library transaction.
      // Only a fresh history read may present that superseded result.
      guard current(), !task.isCancelled else { return }
      self.population.display(output, followingBirth: followingBirth)
      published = true
      await PopulationTrace.shared.panel(self.population.gallery.panel, round: output.record.summary.id)
    }
    return published && current()
  }

  func canRejectPopulationMember(_ id: UUID) -> Bool {
    guard acceptsChanges, !needsRecovery, let sheet = population.sheet,
      sheet.record.summary.photo == currentPhotoRef, !sheet.isReviewOnly,
      population.review?.killed.contains(id) == false else { return false }
    if let live = population.liveRun { return !live.pending.contains(id) }
    return !isBusy
  }

  /// The ledger writes the judgment and its roster projection together.
  /// A blocked autosave retains the original event ID, order and proof.
  func recordPopulationPair(_ pair: StudioComparison, exposure: StudioPresentation.Exposure,
    vote: PopulationVote, predecessor: UUID?, mirror: StudioPopulationExposure?,
    signal: StudioDecision.Signal = .answer, admit: @escaping @Sendable () -> Bool) async -> StudioDecision? {
    guard acceptsChanges, !needsRecovery, !isBusy, !population.isReviewOnly, !population.guidePresented,
      let store = populationStore, let record = population.current,
      record.summary.photo == currentPhotoRef, pair.presentation.context.photo == currentPhotoRef,
      pair.presentation.candidates.allSatisfy({ candidate in
        guard case let .member(round, id, pool, _) = candidate.source else { return false }
        return round == record.summary.id && pool == record.poolDigest && !record.review.killed.contains(id)
      }) else { return nil }
    let id = UUID()
    let ledger = StudioDecisionStore(library: store.library)
    var accepted: StudioDecision?
    await perform("Saving comparison…") {
      let receipt: StudioDecision
      do {
        receipt = try await ledger.record(pair: pair, exposure: exposure, vote: vote,
          predecessor: predecessor, id: id, signal: signal, admit: admit)
      } catch let failure as StudioDecisionError {
        // Refused before admission. A stale predecessor can never succeed
        // by repeatedly submitting it through autosave recovery.
        self.error = failure.localizedDescription
        return
      }
      if signal == .answer {
        let review = try await store.currentReview(in: record)
        // A later correction can already have removed this judgment from
        // the active roster. Its own receipt remains the exact mirror basis.
        let event = receipt.response
        if self.population.selectedID == review.round { self.population.review = review }
        await mirror?.record(event, superseding: predecessor)
        await PopulationTrace.shared.vote(event, round: review.round)
      }
      accepted = receipt
    }
    return accepted
  }

  package func judgePopulation(_ vote: PopulationVote, targets: [UUID]) async {
    _ = await judgePopulation(vote, targets: targets, exposure: nil)
  }

  @discardableResult
  func judgePopulation(_ vote: PopulationVote, targets: [UUID],
    exposure: StudioPopulationExposure?, superseding prior: UUID? = nil) async -> PopulationDecision? {
    let live = vote == .reject ? population.liveRun : nil
    guard acceptsChanges, !needsRecovery, !isBusy || live != nil, let store = populationStore, let record = population.current,
      record.summary.photo == currentPhotoRef, !population.isReviewOnly, vote != .save,
      targets.count == vote.targetCount,
      Set(targets).count == targets.count,
      targets.allSatisfy({ id in record.search.reviewable.contains { $0.id == id } }) else { return nil }
    let killed = record.review.killed
    if vote == .reject || vote == .neither {
      guard targets.allSatisfy({ id in record.search.population.contains { $0.id == id } }) else { return nil }
    }
    guard vote == .clear || Set(targets).isDisjoint(with: killed) else { return nil }
    guard exposure.map({
      $0.targets == targets && $0.photo == record.summary.photo &&
        ($0.round == record.summary.id || (live != nil && $0.round == record.summary.previous))
    }) ?? true else { return nil }
    if let live {
      guard live.beginKill(targets[0]) else { return nil }
    } else { population.pause() }
    let undoKill = vote == .clear && killed.contains(targets[0])
    let event = PopulationDecision(vote, targets, undoKill: undoKill)
    let opening = population.openRevision
    var destination: PopulationRecord?
    var vacancy: Int?
    var recorded = false
    await perform("Saving your judgment…") {
      // The previous operation may have completed a birth while this exact
      // drawing was clicked. Follow its ID into that child, including the
      // reserve. Freeze the chosen record for any autosave retry.
      if destination == nil {
        if live != nil, self.population.openRevision == opening, let child = self.population.current,
          child.summary.previous == record.summary.id, child.summary.photo == record.summary.photo,
          child.search.population.contains(where: { $0.id == targets[0] }) {
          destination = child
        } else { destination = record }
      }
      guard let destination else { return }
      let next = try await store.recordDecision(event, in: destination)
      recorded = true
      if let exposure {
        let supersedes = vote == .skip ? nil : prior
          ?? (undoKill
            ? destination.review.rejectionSource(for: targets[0])
            : nil)
        await exposure.record(event, superseding: supersedes, restoringKill: undoKill)
      }
      if self.population.selectedID == next.round {
        let before = self.population.gallery.panel
        self.population.review = next
        if self.population.gallery.panel.count < before.count {
          vacancy = before.firstIndex { $0.id == targets[0] }
        }
      }
      await PopulationTrace.shared.vote(event, round: next.round)
      if self.population.selectedID == next.round, destination.review.killed != next.killed {
        await PopulationTrace.shared.panel(self.population.gallery.panel, round: next.round)
      }
    }
    if let live {
      if population.playback === live, error != nil || needsRecovery { population.pause() }
      live.finishKill(targets[0], vacancy: vacancy)
      return recorded ? event : nil
    }
    if error == nil, population.selectedID == record.summary.id,
       vote == .reject || vote == .neither, let review = population.review,
       record.search.population.allSatisfy({ review.killed.contains($0.id) }) {
      await generatePopulation(evolving: true)
    }
    return recorded ? event : nil
  }

  package func savePopulationMember(_ id: UUID) async -> DrawingRef? {
    guard acceptsChanges, !needsRecovery, !isBusy, let store = populationStore, let record = population.current,
      record.summary.photo == currentPhotoRef, let data = sourceData,
      let member = record.search.population.first(where: { $0.id == id }) else { return nil }
    population.stopClock()
    if let saved = record.review.savedDrawing(for: id) { return saved }
    guard !record.review.killed.contains(id) else { return nil }
    guard !record.pool.isHistorical, record.pool.fieldWidth == strokeStyle.nominalLineWidth else {
      error = PopulationError.archived.localizedDescription
      return nil
    }
    let style = strokeStyle, width = nominalPenWidthMM, intent = photoPresentationRevision
    let reviewed = population.sheet?.artwork(for: member)?.program
    let maySaveNewGeometry = !population.isReviewOnly
    // Recovery replays the same transaction and exact review bytes.
    let eventID = UUID(), eventDate = Date()
    var saved: DrawingRef?
    var attemptedRetention = false
    var admittedDraft: PopulationNativeDrawing.Draft?
    var captureAdmitted = false
    var corpusParents: [UUID] = []
    var modelLineageUnavailable: String?
    let corpusAdmission = store.library.corpusAdmissionSnapshot()
    var corpus: PortraitCorpusCapture?
    await perform("Saving drawing…") {
      if !captureAdmitted {
        captureAdmitted = true
        corpus = await PortraitCorpusCapture.begin(store.library, id: eventID,
          source: record.summary.photo, createdAt: eventDate, status: self.corpusCaptureStatus, admission: corpusAdmission)
        if corpus != nil, record.index.usesSwiftSketch(member) {
          do {
            if let basis = try await self.populationModelBasis(record: record, source: data, in: store.library) {
              corpusParents = [basis]
            } else {
              modelLineageUnavailable = "The retained population bank has no verified private founding invocation."
            }
          } catch {
            modelLineageUnavailable = "The private founding invocation could not be verified."
            self.corpusCaptureStatus.reportWrite(error)
          }
        }
      }
      if let next = try await store.reusePopulationSave(id, in: record, eventID: eventID, eventDate: eventDate) {
        if self.population.selectedID == next.round { self.population.review = next }
        saved = next.savedDrawing(for: id)
        // The original transaction may have committed despite its error.
        if attemptedRetention { self.population.retentionRevision &+= 1 }
        if let saved, let corpus, await corpus.started,
          let drawing = try? await store.library.drawing(saved) {
          await corpus.finish(drawing: saved, boundInput: drawing.input, previewRecipe: .init(drawing), parents: corpusParents, lineageUnavailable: modelLineageUnavailable)
        }
        return
      }
      guard maySaveNewGeometry else {
        try Task.checkCancellation()
        throw StudioPopulationHistoryError.requiresRegeneration
      }
      let prepared: DrawingLibraryPreparedRetention
      do {
        if admittedDraft == nil {
          admittedDraft = try await PopulationNativeDrawing.draft(in: store.library, record: record, member: member,
            source: data, style: style, nominalPenWidthMM: width, capture: corpus?.sink)
        }
      } catch {
        await corpus?.finish(rejecting: error)
        throw error
      }
      guard let admittedDraft, reviewed == admittedDraft.drawing.program else { throw PopulationError.invalidHistory }
      prepared = try await PopulationNativeDrawing.prepare(in: store.library, draft: admittedDraft, title: member.name)
      attemptedRetention = true
      let next = try await store.retainPopulationMember(member.id, prepared: prepared,
        eventID: eventID, eventDate: eventDate, in: record)
      self.population.retentionRevision &+= 1
      if self.population.selectedID == next.round { self.population.review = next }
      saved = prepared.reference
      await corpus?.finish(drawing: prepared.reference, boundInput: prepared.drawing.input,
        previewRecipe: .init(prepared.drawing), parents: corpusParents, lineageUnavailable: modelLineageUnavailable)
    }
    guard intent == photoPresentationRevision, population.selectedID == record.summary.id, acceptsChanges, error == nil else { return nil }
    return saved
  }

  private func populationModelBasis(record: PopulationRecord, source: Data, in library: DrawingLibrary) async throws -> UUID? {
    guard let receipt = record.pool.swiftSketchReceipt, receipt.hasPinnedInvocation,
      let width = record.pool.fieldWidth,
      case .attempt(let basis)? = try await library.corpusRecord(record.summary.root),
      basis.outcome == .accepted, case .library(let admittedPhoto, _, let original) = basis.custody,
      admittedPhoto == record.summary.photo, original == .hash(source),
      let retained = basis.evidence.first(where: { $0.role == .modelReceipt }),
      try JSONDecoder().decode(SwiftSketchInferenceReceipt.self, from: retained.blob.bytes) == receipt else { return nil }
    let request = try PopulationSwiftSketch.request(raster: record.pool.raster, width: width, source: source)
    guard basis.provenance == (try ArtistProvenance(request)) else { return nil }
    return basis.id
  }
}
