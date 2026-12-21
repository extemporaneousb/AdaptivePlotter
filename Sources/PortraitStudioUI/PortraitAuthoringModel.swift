import DrawingLibrary
import Foundation
import Observation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary

/// A window owns presentation and serializes admitted work. The Library owns
/// durable identity, inputs, drawings, projections and crash recovery.
@Observable @MainActor
package final class PortraitAuthoringModel {
  package nonisolated static var defaultDirectory: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/PortraitStudio/DrawingLibrary", isDirectory: true)
  }

  package let directory: URL
  @ObservationIgnored private let owner: DrawingLibrary
  @ObservationIgnored private let ownsLibrary: Bool
  package private(set) var photoStore: StudioPhotoStore?
  package private(set) var populationStore: StudioPopulationStore?
  package var drawingLibrary: DrawingLibrary? { closed ? nil : owner }
  package internal(set) var loadedPhoto: StudioPhoto?
  package internal(set) var currentPhotoRef: PhotoRef?
  package internal(set) var photoCatalogRevision: UInt64 = 0
  package var sourceData: Data? { loadedPhoto?.data }
  package func hasLoadedPhoto(_ reference: PhotoRef) -> Bool {
    currentPhotoRef == reference && loadedPhoto?.reference == reference
  }
  package var committedAnalysisOptions: PortraitAnalysisOptions {
    loadedPhoto?.options ?? PortraitAuthoringRenderer.analysisOptions
  }

  @ObservationIgnored var acquisitionRevision: UInt64 = 0
  @ObservationIgnored var navigationRevision: UInt64 = 0
  @ObservationIgnored var photoSelectionRevision: UInt64 = 0
  @ObservationIgnored var generationRevision: UInt64 = 0
  @ObservationIgnored package var publicationDidPublish: (@MainActor (PhotoRef?) -> Void)?
  @ObservationIgnored package var publicationBarrier: (@MainActor (StudioPhotoBoundary) async -> Void)?
  package var generationIntentRevision: UInt64 { generationRevision }
  var generationActive = false
  var earlierGenerations: DrawingLibraryRecordCursor?
  var generationIndexRequired = false
  var loadingGenerations = false
  package internal(set) var regionPreviewPending = false
  @ObservationIgnored let renderer: PortraitAuthoringRenderer
  package let population: PopulationWorkspace
  package let corpusCaptureStatus = PortraitCorpusCaptureStatus()
  nonisolated static let defaultStrokeStyle = try! StrokeStyle(nominalLineWidth: 0.4,
    penProfileID: PenProfileID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!))
  package private(set) var strokeStyle: StrokeStyle
  package private(set) var nominalPenWidthMM: Double?

  package init(directory: URL = PortraitAuthoringModel.defaultDirectory, library: DrawingLibrary? = nil,
    strokeStyle: StrokeStyle? = nil, nominalPenWidthMM: Double? = nil) {
    let renderer = PortraitAuthoringRenderer()
    self.renderer = renderer
    population = PopulationWorkspace(worker: renderer)
    self.directory = library?.directoryURL ?? directory
    owner = library ?? DrawingLibrary(directoryURL: directory)
    ownsLibrary = library == nil
    self.nominalPenWidthMM = nominalPenWidthMM
    self.strokeStyle = strokeStyle ?? Self.defaultStrokeStyle
  }

  package private(set) var isBusy = false
  package internal(set) var progress = "Opening Library…"
  package internal(set) var error: String?
  package private(set) var needsRecovery = false
  private var closed = false
  var closing = false
  package var acceptsChanges: Bool { !closed && !closing }
  package var canNavigatePhotos: Bool { acceptsChanges && !needsRecovery && (!isBusy || generationActive) }
  package var autosaveStatus: String {
    if needsRecovery { return error ?? "Recover the pending Library write." }
    if let error { return error }
    if isBusy { return progress }
    return "All changes saved"
  }

  @ObservationIgnored private var opening = false
  package func open(forFraming _: Bool = false) async {
    if opening { await work?.value; return }
    guard photoStore == nil, acceptsChanges, !needsRecovery else { return }
    opening = true
    defer { opening = false }
    await perform("Opening Library…", kind: .open) {
      try await self.owner.open()
      let identity = try await self.owner.recordRevision().identity
      guard self.acceptsChanges else { return }
      self.photoStore = StudioPhotoStore(library: self.owner)
      self.populationStore = StudioPopulationStore(library: self.owner)
      do { try await self.restoreBookmark(identity: identity) }
      catch {
        self.photoStore = nil
        self.populationStore = nil
        throw error
      }
    }
  }

  package func invalidateRegionPreview() { invalidateGeneration(); regionPreviewPending = true }
  package func commitRegion(_ region: PortraitNormalizedRegion?) async {
    guard let photoStore, let photo = loadedPhoto?.reference, acceptsChanges else { return }
    invalidateGeneration()
    let request = generationRevision, navigation = photoSelectionRevision
    var options = committedAnalysisOptions
    options.manualRegion = region?.bounded
    let intent = DrawingLibraryCommitIntent()
    await perform("Saving photo region…") {
      try await photoStore.setAuthoringOptions(photo, options: options, intent: intent)
      let saved = try await photoStore.load(photo)
      guard self.currentPhotoRef == photo, navigation == self.photoSelectionRevision else { return }
      self.loadedPhoto = saved
      if request == self.generationRevision { self.regionPreviewPending = false; self.population.setup(saved.options ?? options) }
    }
  }

  package func updateStrokeStyle(_ style: StrokeStyle, nominalPenWidthMM: Double? = nil) {
    guard acceptsChanges else { return }
    if strokeStyle != style {
      if population.ranking != nil { population.working?.cancel() }
      population.invalidateRanking("Stroke appearance changed.")
    }
    strokeStyle = style
    self.nominalPenWidthMM = nominalPenWidthMM
  }
  func invalidateGeneration(includingAcquisition: Bool = true) {
    if includingAcquisition { navigationRevision &+= 1; invalidatePhotoAcquisition() }
    if population.fitting != nil { population.endRanking("Fit cancelled.") }
    if population.working != nil { population.invalidateRanking("Birth cancelled.") }
    population.working?.cancel()
    generationRevision &+= 1
    generationActive = false
  }
  package func cancel() {
    invalidateGeneration()
    population.invalidateRanking("Ranking cancelled.")
  }
  package func closeMutationAdmission() { closing = true; population.stopClock() }
  package func prepareForShutdown() async -> Bool {
    if closed { return true }
    closeMutationAdmission()
    cancel()
    await population.stopSwiftSketch()
    for fit in population.rankingJobs.values { _ = await fit.result }
    await work?.value
    if hasPendingWrites { closing = false; return false }
    return true
  }
  @discardableResult package func shutdown() async -> Bool {
    guard await prepareForShutdown() else { return false }
    if ownsLibrary { await owner.closeLibrary() }
    blocked.removeAll()
    closed = true
    photoStore = nil
    populationStore = nil
    return true
  }

  enum Operation { case open, read, write }
  // Loss of catalog ownership also blocks writes, but a failed open or
  // read must allow quitting to acquire a fresh owner on the next launch.
  package var hasPendingWrites: Bool { blocked.contains { $0.kind == .write } }
  private struct Intent {
    let status: String
    let kind: Operation
    let current: @MainActor () -> Bool
    let apply: @MainActor () async throws -> Void
  }
  @ObservationIgnored private var work: Task<Void, Never>?
  @ObservationIgnored private var lastWorkID: UUID?
  @ObservationIgnored private var blocked: [Intent] = []

  /// Each mutation captures its own stable occurrence, generation, decision or
  /// retention ID before admission. Never infer completion from another write.
  func perform(_ status: String, kind: Operation = .write,
    isStillCurrent: @escaping @MainActor () -> Bool = { true },
    operation: @escaping @MainActor () async throws -> Void) async {
    guard acceptsChanges else { return }
    let intent = Intent(status: status, kind: kind, current: isStillCurrent, apply: operation)
    await serialize {
      if self.needsRecovery {
        if intent.kind != .read { self.blocked.append(intent) }
        return
      }
      await self.apply(intent)
    }
  }

  private func serialize(_ operation: @escaping @MainActor () async -> Void) async {
    let predecessor = work, id = UUID()
    isBusy = true
    lastWorkID = id
    let task = Task { @MainActor in
      await predecessor?.value
      await operation()
    }
    work = task
    await task.value
    if lastWorkID == id { work = nil; isBusy = false }
  }

  nonisolated static func isOwnershipFailure(_ error: Error) -> Bool {
    switch error {
    case is DrawingLibraryDatabaseError, DrawingLibraryError.ownership, DrawingLibraryError.writerBusy,
      DrawingLibraryError.quarantinedConflict, DrawingLibraryError.closed: true
    default: false
    }
  }

  @discardableResult func blockOnOwnershipFailure(_ failure: Error) -> Bool {
    guard Self.isOwnershipFailure(failure) else { return false }
    needsRecovery = true
    error = failure.localizedDescription
    return true
  }

  private func apply(_ intent: Intent) async {
    if intent.current() { progress = intent.status; error = nil }
    do { try await intent.apply() }
    catch is CancellationError { if intent.current() { progress = "Cancelled" } }
    catch {
      let uncertain: Bool
      switch error {
      case is StudioDecisionError, is StudioPhotoError, is StudioFlowArchive.BeforeAdmission,
           StudioPopulationHistoryError.requiresRegeneration:
        uncertain = false
      default: uncertain = intent.kind != .read || Self.isOwnershipFailure(error)
      }
      if uncertain {
        if intent.kind != .read { blocked.insert(intent, at: 0) }
        needsRecovery = true
      }
      if uncertain || intent.current() { self.error = error.localizedDescription }
    }
  }

  package func recoverAutosave() async {
    guard acceptsChanges, !isBusy, needsRecovery else { return }
    await serialize {
      do { try await self.owner.recover() }
      catch { self.error = error.localizedDescription; return }
      self.needsRecovery = false
      self.error = nil
      while !self.needsRecovery && !self.blocked.isEmpty {
        await self.apply(self.blocked.removeFirst())
      }
    }
  }
}
