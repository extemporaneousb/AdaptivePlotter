import DrawingLibrary
import CoreGraphics
import Foundation
import Observation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary

/// The sheet shares each admitted pool mark across its visible and reserve
/// members. The canvas reads ordered membership and only applies a viewport.
struct PopulationSheet: Sendable {
  let record: PopulationRecord
  let field: AxisAlignedBounds<FieldSpace>
  private let paths: [Int: DrawingRenderPath<FieldSpace>]
  private let membership: [UUID: [Int]]
  let appearance: DrawingStrokeAppearance
  let requiresRegeneration: Bool
  var isReviewOnly: Bool { record.pool.isHistorical || requiresRegeneration }

  func geometry(for member: PopulationMember) -> DrawingRenderGeometry<FieldSpace>? {
    guard let indices = membership[member.id], indices == member.lines else { return nil }
    return DrawingRenderGeometry(paths: indices.compactMap { paths[$0] })
  }

  init(_ record: PopulationRecord, useRetainedGeometry: Bool = false) throws {
    self.record = record
    let raster = record.pool.raster
    let ratio = raster.sourceCropExtent?.aspectRatio ?? Double(raster.width) / Double(raster.height)
    let extent = try Size2<FieldSpace>(width: 100 * ratio, height: 100)
    field = try AxisAlignedBounds(minX: 0, minY: 0, maxX: extent.width, maxY: extent.height)
    let ink = DrawingStrokeAppearance(source: .nominal, widthMM: record.pool.fieldWidth)
    appearance = ink
    var shared = [Int: DrawingRenderPath<FieldSpace>]()
    var members = [UUID: [Int]]()
    var unproven = false
    for member in record.search.reviewable where members[member.id] == nil {
      try Task.checkCancellation()
      let lines: [[CGPoint]]
      if record.pool.isHistorical {
        lines = try record.index.paths(for: member)
      } else if useRetainedGeometry {
        if let checked = try? record.index.checkedPaths(for: member) {
          lines = checked
        } else {
          try Task.checkCancellation()
          lines = try record.index.paths(for: member)
          unproven = true
        }
      } else {
        lines = try record.index.checkedPaths(for: member)
      }
      members[member.id] = member.lines
      for (index, line) in zip(member.lines, lines) where shared[index] == nil {
        let points: [Point2<FieldSpace>] = try line.map {
          try Point2(x: $0.x * extent.width, y: (1 - $0.y) * extent.height)
        }
        let id = StrokeID(PortraitVectorizer.stableID("population|\(record.poolDigest)|mark=\(index)"))
        shared[index] = DrawingRenderPath(id: id, points: points, appearance: ink, width: ink.widthMM)
      }
    }
    paths = shared
    membership = members
    requiresRegeneration = unproven
  }
}

@MainActor @Observable
package final class PopulationWorkspace {
  package var options = PortraitAuthoringRenderer.analysisOptions
  package var study = PopulationStudy.styles
  // nil rounds ask the renderer to use the current fit, including any
  // exclusion changes that have not yet reached the displayed summary.
  var adaptive = true
  package var fixedRounds = 0 { didSet { adaptive = false } }
  package var usePreference = true
  var requestedRounds: Int? { adaptive ? nil : fixedRounds }
  var displayedRounds: Int { requestedRounds ?? training?.recommendedRounds ?? 0 }
  var training: PortraitPreference?
  private(set) var trainingPhoto: PhotoRef?
  private(set) var trainingExcluded = false
  var trainingIssue: String?
  @ObservationIgnored private(set) var reviewedPairs = Set<Set<UUID>>()
  @ObservationIgnored private var trainingRequest: UUID?
  package var rounds: [PopulationSummary] = []
  var historyIssue: String?
  package var memberCounts: [UUID: Int] = [:]
  var seconds = 3
  var runStep = 0
  // Killing a previous winner can retire several comparisons. Use the revised
  // fit for the next birth, but honor the budget set when playback started.
  var runLimit: Int { playback?.limit ?? (12 * (adaptive ? max(1, displayedRounds) : 1)) }
  var clock: Task<Void, Never>?
  var playback: PopulationPlayback?
  var clockID: UUID? { playback?.id }
  var playing: Bool { playback != nil }
  var liveRun: PopulationPlayback? { playback?.singleStep == false ? playback : nil }
  var isReviewOnly: Bool { sheet?.isReviewOnly == true }
  var canContinue: Bool { !isReviewOnly && sheet?.record.search.lineage != nil && !playing }

  func pause() {
    if playing { working?.cancel() }
    clock?.cancel()
    playback?.cancel()
    playback = nil
    clock = nil
  }

  func stopClock() {
    pause()
    runStep = 0
  }

  // The trained model used at birth belongs to a historical search. This
  // summary instead reflects current, corrected, non-excluded evidence.
  func refreshTraining(from store: FlowPortfolioStore, photo: PhotoRef?) async {
    let request = UUID()
    trainingRequest = request
    // Never show a previous portrait's fit or use its playback budget
    // while the selected Photo's review records are still loading.
    if trainingPhoto != photo || photo == nil {
      trainingPhoto = nil
      trainingExcluded = false
      training = nil
      reviewedPairs = []
      trainingIssue = nil
    }
    guard let photo else { return }
    do {
      let snapshot = try await store.populationTraining(for: photo)
      guard request == trainingRequest, !Task.isCancelled else { return }
      trainingPhoto = photo
      trainingExcluded = snapshot.excluded
      training = snapshot.fit
      reviewedPairs = snapshot.seen
      trainingIssue = nil
    } catch is CancellationError { return }
    catch {
      guard request == trainingRequest, !Task.isCancelled else { return }
      trainingPhoto = nil
      trainingExcluded = false
      training = nil
      reviewedPairs = []
      trainingIssue = error.localizedDescription
    }
  }

  func remember(_ summary: PopulationSummary) {
    if let n = summary.drawingCount { memberCounts[summary.id] = n }
    if !rounds.contains(where: { $0.id == summary.id }) { rounds.insert(summary, at: 0) }
  }
  var guidePresented = false
  var openRevision: UInt64 = 0
  package var retentionRevision: UInt64 = 0
  package var selectedID: UUID? { sheet?.record.summary.id }
  var gallery = PopulationGallery()
  package var review: PopulationReview? {
    didSet {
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
    stopClock()
    openRevision &+= 1
    sheet = nil
    review = nil
    gallery = PopulationGallery()
    self.options = options
  }

  func display(_ next: PopulationSheet, followingBirth: Bool = false) {
    let continuing = followingBirth && selectedID != nil && next.record.summary.previous == selectedID
    sheet = next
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
    stage = .explore
  }

  package func generatePopulation(evolving: Bool = false, seed: UInt64 = .random(in: 1...UInt64.max),
    clockID: UUID? = nil, automatic: Bool = false) async {
    await generatePopulation(evolving: evolving, seed: seed, clockID: clockID, automatic: automatic, retained: nil)
  }

  func regenerateRetainedPopulation(seed: UInt64 = .random(in: 1...UInt64.max)) async {
    guard let sheet = population.sheet, sheet.requiresRegeneration else { return }
    await generatePopulation(evolving: false, seed: seed, clockID: nil, automatic: false, retained: sheet.record)
  }

  private func generatePopulation(evolving: Bool, seed: UInt64, clockID: UUID?, automatic: Bool,
    retained: PopulationRecord?
  ) async {
    guard !Task.isCancelled, acceptsChanges, !isBusy, !needsRecovery,
      let photo = currentPhotoRef, let data = sourceData, let store, stage == .explore else { return }
    if let retained {
      guard population.selectedID == retained.summary.id, retained.summary.photo == photo,
        population.sheet?.requiresRegeneration == true else { return }
    }
    let parent = evolving ? population.current : nil
    if let clockID {
      guard population.clockID == clockID else { return }
    } else if automatic || population.playing { return }
    if evolving && (parent == nil || population.isReviewOnly) { return }
    let width = strokeStyle.nominalLineWidth
    let options = retained?.summary.options ?? population.options, study = retained?.search.study ?? population.study
    let rounds = population.requestedRounds
    let visible = population.gallery.panel.map(\.id)
    let worker = population.worker, learn = population.adaptive || population.usePreference
    let roundID = UUID(), corpusStatus = corpusCaptureStatus
    let corpusAdmission = store.library.corpusAdmissionSnapshot()
    await runPopulation(photo: photo, clockID: clockID, followingBirth: evolving, status: evolving ? "Breeding a drawing…" : "Preparing the shared line pool…") {
      let corpus = study == .models && parent == nil
        ? await PortraitCorpusCapture.begin(store.library, id: roundID, source: photo, status: corpusStatus, admission: corpusAdmission) : nil
      try Task.checkCancellation()
      return try await worker.population(photo: photo, data: data, options: options, study: study,
        rounds: rounds, learn: learn, parent: parent, store: store, seed: seed, width: width, automatic: automatic,
        visibleIDs: visible, retainedCrop: retained?.pool.raster, id: roundID, corpus: corpus)
    }
  }

  @discardableResult package func openPopulation(_ id: UUID, photo: PhotoRef) async -> Bool {
    guard let summary = population.rounds.first(where: { $0.id == id && $0.photo == photo }),
      let store, acceptsChanges, !needsRecovery else { return false }
    population.stopClock()
    population.openRevision &+= 1
    if currentPhotoRef != photo || stage != .explore {
      guard await selectPhoto(photo, preservingPreviousPhotoOnFailure: true) == nil else { return false }
    }
    guard currentPhotoRef == photo, !Task.isCancelled else { return false }
    let worker = population.worker
    let published = await runPopulation(photo: photo, status: "Opening generation…") {
      try await worker.restore(summary, store: store)
    }
    return published && currentPhotoRef == photo && population.selectedID == id && error == nil && !Task.isCancelled
  }

  @discardableResult private func runPopulation(photo: PhotoRef, clockID: UUID? = nil, followingBirth: Bool = false, status: String,
    operation: @escaping @Sendable () async throws -> PopulationSheet) async -> Bool {
    var published = false
    invalidateGeneration(includingAcquisition: clockID == nil)
    let intent = generationIntentRevision, presentation = photoPresentationRevision
    let current: @MainActor () -> Bool = {
      self.acceptsChanges && self.currentPhotoRef == photo && self.generationIntentRevision == intent && self.stage == .explore
        && self.photoPresentationRevision == presentation && (clockID == nil || self.population.clockID == clockID)
    }
    await perform(status, autosave: false, isStillCurrent: current) {
      guard current() else { return }
      self.generationActive = true
      let task = Task.detached(priority: .userInitiated, operation: operation)
      self.population.working = task
      defer {
        self.population.working = nil
        self.generationActive = false
      }
      let output = try await task.value
      // Navigation can race the final Library transaction. Preserve committed
      // history, but never replace a more recent photo or crop on screen.
      guard current(), !task.isCancelled else {
        self.population.remember(output.record.summary)
        return
      }
      self.population.display(output, followingBirth: followingBirth)
      published = true
      await PopulationTrace.shared.panel(self.population.gallery.panel, round: output.record.summary.id)
    }
    return published && current()
  }

  func canRejectPopulationMember(_ id: UUID) -> Bool {
    guard acceptsChanges, !needsRecovery, stage == .explore, let sheet = population.sheet,
      sheet.record.summary.photo == currentPhotoRef, !sheet.isReviewOnly,
      population.review?.killed.contains(id) == false else { return false }
    if let live = population.liveRun { return !live.pending.contains(id) }
    return !isBusy
  }

  package func judgePopulation(_ vote: PopulationVote, targets: [UUID]) async {
    _ = await judgePopulation(vote, targets: targets, exposure: nil)
  }

  @discardableResult
  func judgePopulation(_ vote: PopulationVote, targets: [UUID],
    exposure: StudioPopulationExposure?, superseding prior: UUID? = nil) async -> PopulationDecision? {
    let live = vote == .reject ? population.liveRun : nil
    guard acceptsChanges, !needsRecovery, !isBusy || live != nil, let store, let record = population.current,
      stage == .explore, record.summary.photo == currentPhotoRef, !population.isReviewOnly, vote != .save,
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
    await perform("Saving your judgment…", replayAfterPartialCommit: true) {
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
            ? destination.review.events.last(where: { $0.vote == .reject && $0.targets == targets })?.id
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
      await self.population.refreshTraining(from: store, photo: self.currentPhotoRef)
      await PopulationTrace.shared.vote(event, round: next.round, fit: self.population.training)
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
    guard acceptsChanges, !needsRecovery, !isBusy, let store, let record = population.current,
      stage == .explore, record.summary.photo == currentPhotoRef, let data = sourceData,
      let member = record.search.population.first(where: { $0.id == id }) else { return nil }
    population.stopClock()
    if let saved = record.review.savedDrawing(for: id) { return saved }
    guard !record.review.killed.contains(id) else { return nil }
    guard !record.pool.isHistorical, record.pool.fieldWidth == strokeStyle.nominalLineWidth else {
      error = PopulationError.archived.localizedDescription
      return nil
    }
    let style = strokeStyle, width = nominalPenWidthMM, intent = photoPresentationRevision
    let maySaveNewGeometry = !population.isReviewOnly
    // Recovery replays the same transaction and exact review bytes.
    let eventID = UUID(), eventDate = Date()
    var saved: DrawingRef?
    var captureAdmitted = false
    var corpusParents: [UUID] = []
    var modelLineageUnavailable: String?
    let corpusAdmission = store.library.corpusAdmissionSnapshot()
    var corpus: PortraitCorpusCapture?
    await perform("Saving drawing…", replayAfterPartialCommit: true) {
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
      if let next = try await store.reusePopulationSave(id, in: record) {
        if self.population.selectedID == next.round { self.population.review = next }
        saved = next.savedDrawing(for: id)
        if let saved, let corpus, await corpus.started,
          let drawing = try? await store.library.drawing(saved) {
          await corpus.finish(drawing: saved, boundInput: drawing.input, previewRecipe: .init(drawing), parents: corpusParents, lineageUnavailable: modelLineageUnavailable)
        }
        return
      }
      guard maySaveNewGeometry, let paths = try? record.index.checkedPaths(for: member) else {
        try Task.checkCancellation()
        throw FlowPortfolioError.invalid(
          "This study needs a current population geometry check. Regenerate from this crop to save new drawings.")
      }
      let prepared: DrawingLibraryPreparedRetention
      do {
        prepared = try await PopulationNativeDrawing.prepare(in: store.library, photo: record.summary.photo,
          source: data, raster: record.pool.raster, paths: paths,
          style: style, nominalPenWidthMM: width, title: member.name,
          provenance: record.provenance(member), candidateID: member.id, inputID: record.summary.root,
          populationSeed: record.search.seed, capture: corpus?.sink)
      } catch {
        await corpus?.finish(rejecting: error)
        throw error
      }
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
