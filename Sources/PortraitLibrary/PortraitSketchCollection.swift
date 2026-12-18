import Foundation
import Observation
import DrawingLibrary
import PortraitCore
import PlotterModel
import PlotterRuntime

/// A selection is the complete immutable ref, or a fresh temporary intent.
/// Geometry equality and renderer hashes never select an authored occurrence.
package enum DrawingSelectionID: Hashable, Sendable {
  case temporary(UUID)
  case retained(DrawingRef)
}

@Observable @MainActor
package final class PortraitSketchCollection {
  package let library: DrawingLibrary
  package private(set) var selectionID: DrawingSelectionID?
  package private(set) var selected: Drawing?
  package private(set) var entries: [DrawingLibraryEntry] = []
  package private(set) var error: String?
  package private(set) var isLoading = false
  private var cursor: DrawingLibraryCursor?
  private var selectionRevision: UInt64 = 0
  private var closing = false
  @ObservationIgnored package private(set) var inFlight = 0
  @ObservationIgnored private var redrawCancellation: (@MainActor () -> Void)?
  @ObservationIgnored private var photoMetadataWork: Task<String?, Never>?
  @ObservationIgnored private var drainWaiters: [CheckedContinuation<Void, Never>] = []
  private func admit() throws {
    guard !closing else { throw DrawingLibraryError.closed }; inFlight += 1
  }
  private func finished() {
    inFlight -= 1
    if inFlight == 0 { let waiters = drainWaiters; drainWaiters = []; for waiter in waiters { waiter.resume() } }
  }
  package init(library: DrawingLibrary) { self.library = library }
  package var hasMore: Bool { cursor != nil }
  package var selectionEpoch: UInt64 { selectionRevision }
  package var isClosing: Bool { closing }
  package func setRedrawCancellation(_ cancel: (@MainActor () -> Void)?) {
    redrawCancellation = cancel
  }
  private func advanceSelection() {
    selectionRevision &+= 1
    redrawCancellation?()
  }
  package func clearSelection() {
    advanceSelection(); selected = nil; selectionID = nil
  }

  package func selectTemporary(_ drawing: Drawing) {
    guard !closing else { return }
    advanceSelection()
    selectionID = .temporary(UUID()); selected = drawing
  }
  /// Only an already-validated bound value may enter this synchronous path.
  /// Publishing it invalidates any older asynchronous selection request.
  package func selectLoaded(_ drawing: Drawing) throws {
    guard !closing else { throw DrawingLibraryError.closed }
    guard let reference = drawing.reference else { throw DrawingExchangeError.mismatchedParent }
    advanceSelection()
    selected = drawing; selectionID = .retained(reference)
  }
  package func select(_ reference: DrawingRef) async throws {
    try admit(); defer { finished() }
    advanceSelection()
    let revision = selectionRevision
    let drawing = try await library.drawing(reference)
    guard !closing, revision == selectionRevision, !Task.isCancelled else { throw CancellationError() }
    try selectLoaded(drawing)
  }
  package func retain(_ drawing: Drawing, reason: String) async throws -> Drawing {
    try admit(); defer { finished() }
    guard !closing else { throw DrawingLibraryError.closed }
    try await library.open()
    let receipt = try await library.retain(drawing, reason: reason)
    return try await library.drawing(receipt.reference)
  }
  package func retainAuthoredStroke(_ drawing: Drawing, intent: DrawingLibraryRetentionIntent,
    reason: String = "hand-authored-stroke", preparedCrop: FrozenImageInputRecord? = nil,
    approval: StudioCodexProof? = nil) async throws -> Drawing {
    try admit(); defer { finished() }
    if let preparedCrop, drawing.input != .present(preparedCrop.reference) { throw DrawingExchangeError.mismatchedParent }
    let closure: DrawingLibraryRetainedClosure = preparedCrop.map { .init(input: $0) } ?? .empty
    let receipt: DrawingLibraryRetention
    if let approval {
      receipt = try await approval.retain(drawing, reason: reason, closure: closure, intent: intent, in: library)
    } else {
      guard !StudioCodexProof.hasApprovalDigest(drawing) else { throw DrawingExchangeError.mismatchedParent }
      receipt = try await library.retainUnlessCancelled(drawing, reason: reason, closure: closure, intent: intent)
    }
    return try await library.drawing(receipt.reference)
  }
  package func retainRedrawnDrawing(_ drawing: Drawing, dependencies: [DrawingRef],
    intent: DrawingLibraryRetentionIntent) async throws -> Drawing {
    try admit(); defer { finished() }
    return try await library.retainStudioRedraw(drawing, dependencies: dependencies, intent: intent)
  }
  package enum StrokeEdit: Sendable {
    case membership([StrokeID])
    case artwork(DrawingArtworkEdit, DrawingProgram)
  }

  package func saveStrokeEdit(base: Drawing, keptStrokeIDs: [StrokeID],
    parentIntentID: UUID, editIntentID: UUID) async throws -> Drawing {
    try await saveStrokeEdit(base: base, edit: .membership(keptStrokeIDs),
      parentIntentID: parentIntentID, editIntentID: editIntentID)
  }

  /// Explicit completion is one admitted operation. Persistence never changes
  /// selection; its caller owns any guarded visible adoption.
  package func saveStrokeEdit(base: Drawing, edit: StrokeEdit,
    parentIntentID: UUID, editIntentID: UUID) async throws -> Drawing {
    try admit(); defer { finished() }
    try base.capabilities.require(.edit)
    let started = DispatchTime.now().uptimeNanoseconds
    defer { DrawingLibraryDiagnostics.shared.recordDuration("retainedEdit.save", since: started) }
    let unchanged: Bool
    switch edit {
    case .membership(let keptStrokeIDs):
      let all = Set(base.program.strokes.map(\.id)), kept = Set(keptStrokeIDs)
      guard !kept.isEmpty else { throw DrawingExchangeError.allStrokesRemoved }
      guard kept.count == keptStrokeIDs.count else { throw DrawingExchangeError.duplicateStroke }
      unchanged = kept == all
    case .artwork:
      unchanged = false
    }
    let parentBegan = DispatchTime.now().uptimeNanoseconds
    try await library.open()
    let exact: Drawing
    if let ref = base.reference {
      exact = try await library.drawing(ref)
      guard exact.reference == ref, exact.program == base.program else { throw DrawingExchangeError.mismatchedParent }
    } else { exact = base }
    try exact.capabilities.require(.edit)
    // Cancellation may refuse before preparation. Once prepared, settle this
    // admitted transaction through reload so abandoned drafts leave no pending roots.
    try Task.checkCancellation()
    let parent = try await library.prepareRetention(exact, reason: unchanged ? "save" : "required-edit-parent",
      intent: .init(id: parentIntentID))
    DrawingLibraryDiagnostics.shared.recordDuration("retainedEdit.parent", since: parentBegan)
    let selected: DrawingRef
    if unchanged {
      _ = try await library.commitRetention(parent)
      selected = parent.reference
    } else {
      let childBegan = DispatchTime.now().uptimeNanoseconds
      let child: Drawing
      switch edit {
      case .membership(let keptStrokeIDs):
        child = try parent.drawing.applying(.membership(keptStrokeIDs), to: parent.reference,
          programID: ProgramID(editIntentID))
      case .artwork(let action, let program):
        child = try parent.drawing.applyingArtwork(action, program: program, to: parent.reference)
      }
      let prepared = try await library.prepareRetention(child, reason: "committed-stroke-edit", intent: .init(id: editIntentID))
      DrawingLibraryDiagnostics.shared.recordDuration("retainedEdit.child", since: childBegan)
      _ = try await library.commitRetentions([parent, prepared])
      selected = prepared.reference
    }
    let reopenBegan = DispatchTime.now().uptimeNanoseconds
    let saved = try await library.drawing(selected)
    DrawingLibraryDiagnostics.shared.recordDuration("retainedEdit.readBack", since: reopenBegan)
    guard saved.reference == selected else { throw DrawingExchangeError.mismatchedParent }
    try saved.capabilities.require(.edit)
    return saved
  }
  /// Cache-only release of abandoned local preparations. Register before
  /// spawning the task so owner shutdown drains abandonment too. This never
  /// opens/recovers a Library or removes a durable journal/committed object.
  @discardableResult package func discardRetentionPreparations(_ intents: Set<UUID>,
    after settlement: Task<Void, Never>? = nil) -> Task<Void, Never> {
    inFlight += 1
    return Task {
      defer { finished() }
      if let settlement { await settlement.value }
      for intent in intents { await library.discardPending(intent) }
    }
  }
  package private(set) var scope: DrawingLibraryDrawingScope = .all
  private var loadRevision: UInt64 = 0
  /// Invalidate the previously displayed page before asynchronous route
  /// validation. Late page completions belong to the old browse request.
  package func invalidateBrowse() {
    loadRevision &+= 1
    entries = []; cursor = nil; error = nil; isLoading = false
  }
  package func load(scope: DrawingLibraryDrawingScope? = nil) async {
    guard !closing else { return }
    if let scope, scope != self.scope { self.scope = scope; entries = []; cursor = nil }
    loadRevision &+= 1; let revision = loadRevision; let requestedScope = self.scope
    inFlight += 1
    isLoading = true; defer { if revision == loadRevision { isLoading = false }; finished() }
    do { let page = try await library.drawings(in: requestedScope, limit: 100); guard !closing, revision == loadRevision else { return }; entries = page.entries; cursor = page.next; error = nil }
    catch { if !closing, revision == loadRevision { self.error = error.localizedDescription } }
  }
  package func loadMore() async throws {
    try admit(); defer { finished() }
    guard let cursor, !closing else { return }
    let revision = loadRevision
    let page = try await library.drawings(in: scope, limit: 100, after: cursor)
    guard !closing, revision == loadRevision else { return }
    entries += page.entries; self.cursor = page.next
  }
  /// Admit the field action synchronously, before any caller can dismiss its
  /// view or shut down this collection. Accepted patches settle in arrival order
  /// and share the same drain as edits and handoffs; no UI copy owns metadata.
  @discardableResult package func updatePhotoMetadata(_ reference: PhotoRef,
    patch: DrawingLibraryPhotoMetadataPatch, intent: DrawingLibraryCommitIntent = .init()) -> Task<String?, Never> {
    do { try admit() }
    catch { let message = error.localizedDescription; return Task { message } }
    let predecessor = photoMetadataWork
    let task = Task<String?, Never> { @MainActor in
      if let predecessor { _ = await predecessor.value }
      defer { finished() }
      do {
        try await library.updatePhotoMetadata(reference, patch: patch, intent: intent)
        return nil
      } catch { return error.localizedDescription }
    }
    photoMetadataWork = task
    return task
  }
  package func rename(_ reference: DrawingRef, title: String?) async throws {
    try admit(); defer { finished() }
    try await library.rename(reference, title: title)
    await load()
  }
  /// Register the accepted name edit before the UI can initiate shutdown. Name
  /// and Photo metadata edits use one ordered queue and the collection drain.
  @discardableResult package func updateDrawingName(_ reference: DrawingRef, title: String?) -> Task<String?, Never> {
    do { try admit() }
    catch { let message = error.localizedDescription; return Task { message } }
    let predecessor = photoMetadataWork
    let task = Task<String?, Never> { @MainActor in
      if let predecessor { _ = await predecessor.value }
      defer { finished() }
      do {
        try await library.rename(reference, title: title)
        return nil
      } catch { return error.localizedDescription }
    }
    photoMetadataWork = task
    return task
  }
  package func delete(_ reference: DrawingRef) async throws {
    try admit(); defer { finished() }
    try await library.delete(reference)
    if selected?.reference == reference { clearSelection() }
    await load()
  }
  package func importDrawings(from url: URL) async throws -> [DrawingRef] {
    try admit(); defer { finished() }
    try await library.open()
    return try await library.importDrawings(from: url)
  }
  package func exportDrawing(_ reference: DrawingRef, to url: URL) async throws {
    try admit(); defer { finished() }
    try await library.exportDrawing(reference, to: url)
  }

  /// Bind the exact authoring ref to the already-staged raw intent. This is an
  /// advisory authoring relation; the raw archive continues to own physical facts.
  package func bindDrawingAttempt(_ intent: DrawingRunIntent, drawing: Drawing,
    archive: DrawingRunEvidenceArchive, archiveURL: URL) async throws {
    try admit(); defer { finished() }
    guard let reference = drawing.reference,
      let candidate = intent.context.candidate,
      candidate.candidateID == reference.digest.description,
      candidate.contentHash.description == reference.digest.description,
      candidate.sourceProgram == drawing.program,
      candidate.matches(intent.context.program) else { throw DrawingExchangeError.mismatchedParent }
    let durable = try await library.drawing(reference)
    guard durable.program == drawing.program else { throw DrawingExchangeError.mismatchedParent }
    if let width = intent.context.authoredWidth, width.nominalWidthMM != durable.units.nominalPenWidthMM {
      throw DrawingExchangeError.mismatchedParent
    }
    let proof = try PortraitEvidenceSource.proveStagedAttempt(intent, archive: archive, url: archiveURL)
    if let existing = try await library.record(.init(kind: PortraitDrawingAttemptBinding.kind, id: intent.runID.rawValue)) {
      let bound = try PortraitDrawingAttemptBinding.decode(existing, for: reference)
      guard bound.archive == archive.archiveID, bound.run == intent.runID.rawValue,
        bound.request == intent.requestID else { throw DrawingExchangeError.mismatchedParent }
      // Preserve the ORIGINAL pre-motion generation. Later baseline/terminal
      // publication changes the current manifest, not that immutable binding.
      try proof.assertUnchanged()
      return
    }
    let record = PortraitDrawingAttemptBinding(profile: PortraitDrawingAttemptBinding.kind, drawing: reference,
      archive: archive.archiveID, run: intent.runID.rawValue, request: intent.requestID,
      stagedGeneration: proof.generation)
    let payload = try DrawingArtifactCoding.encoder().encode(record)
    try proof.assertUnchanged()
    try await library.commitRecords([.init(kind: PortraitDrawingAttemptBinding.kind, id: intent.runID.rawValue,
      payload: payload, drawings: [reference])], intent: .init(id: intent.issuance == nil ? intent.requestID : intent.runID.rawValue))
    try proof.assertUnchanged()
  }
  package func shutdown() async {
    closing = true; advanceSelection()
    if inFlight > 0 { await withCheckedContinuation { drainWaiters.append($0) } }
  }
}

private extension DrawingLibrary {
  func retainStudioRedraw(_ drawing: Drawing, dependencies: [DrawingRef],
    intent: DrawingLibraryRetentionIntent) throws -> Drawing {
    try Task.checkCancellation()
    // Opening reconciles any durable publication already admitted before a
    // later mutation. A new durable publication requires current dependencies.
    try open()
    try Task.checkCancellation()
    let prepared = try prepareRetention(drawing, reason: "redraw-at-size", intent: intent)
    if try preparedIntent(prepared.token, requestDigest: prepared.request, database: commonReadDatabase()) == nil {
      // Private prepared bytes can outlive a failed attempt. Recheck their
      // exact dependencies in the Library actor before any new publication.
      do {
        guard case .present(let inputRef) = drawing.input else { throw DrawingExchangeError.mismatchedParent }
        for dependency in dependencies {
          try Task.checkCancellation()
          guard try self.drawing(dependency).input == .present(inputRef) else {
            throw DrawingExchangeError.mismatchedParent
          }
        }
        _ = try input(inputRef)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        discardPending(intent.id)
        throw DrawingExchangeError.unsupportedFeature("The exact retained Flow lineage or input is unavailable")
      }
    }
    try Task.checkCancellation()
    // The matching committed intent reconciles its original occurrence.
    let receipt = try commitRetention(prepared)
    return try self.drawing(receipt.reference)
  }
}
