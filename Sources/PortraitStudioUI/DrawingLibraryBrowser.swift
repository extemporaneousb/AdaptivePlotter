import AppKit
import Foundation
import Observation
import DrawingLibrary
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
import SwiftUI
import UniformTypeIdentifiers

/// A transient UI request, not a new selection or persistence authority. Its
/// full-ref predicate tolerates the handoff's own expected selection publication.
@MainActor
package struct DrawingBrowserHandoffRequest {
  package let drawing: Drawing
  private let current: @MainActor () -> Bool
  package var isCurrent: Bool { current() }
  fileprivate init(drawing: Drawing, current: @escaping @MainActor () -> Bool) {
    self.drawing = drawing; self.current = current
  }
}
package typealias DrawingBrowserHandoff = @MainActor (Drawing, DrawingBrowserHandoffRequest) async -> String?

package struct DrawingRedrawSizing: Sendable {
  let field: Size2<FieldSpace>
  package let initialHeight: Double
  package let hasWidthEvidence: Bool

  package func size(atHeight height: Double) -> Size2<MachineSpace>? {
    try? Size2(width: height * field.width / field.height, height: height)
  }
}

@Observable @MainActor
package final class DrawingLibraryBrowserModel {
  package let sketches: PortraitSketchCollection
  package private(set) var editor: PortraitLineEditModel?
  package private(set) var strokeDraft: StrokeAuthoringDraft?
  private(set) var codexDraft: StudioCodexDraft?
  private(set) var codexInBackground = false
  package var isAuthoringStroke: Bool {
    strokeDraft != nil || (codexDraft != nil && !codexInBackground) || comparisonDrawing != nil
  }
  package private(set) var comparisonDrawing: DrawingRef?
  let codexTransport: (any DrawingModelProvider)?
  package private(set) var isBusy = false
  package private(set) var redrawPhase: RedrawPhase?
  package enum RedrawPhase { case verifyingAndGenerating, retaining }
  private struct PendingRedraw {
    let parent: DrawingRef
    let size: Size2<MachineSpace>
    let intent: DrawingLibraryRetentionIntent
    let draft: StudioArtistDraft<PortraitRenderResult>
    let corpus: PortraitCorpusCapture?
  }
  private let redrawProducer: PortraitFlowDrawingProducer?
  package let corpusCaptureStatus: PortraitCorpusCaptureStatus
  @ObservationIgnored private var redrawTask: Task<Void, Never>?
  @ObservationIgnored private var redrawOperation: UUID?
  @ObservationIgnored package var redrawInputWillLoad: (@MainActor () async -> Void)?
  @ObservationIgnored private var pendingRedraw: PendingRedraw?
  package private(set) var isClosed = false
  package private(set) var error: String?
  private var editedNames: [DrawingRef: String] = [:]
  package func editedName(of drawing: DrawingRef) -> String? { editedNames[drawing] }
  func rename(_ drawing: DrawingRef, to name: String) {
    let pending = sketches.updateDrawingName(drawing, title: name.isEmpty ? nil : name)
    Task {
      if let failure = await pending.value { report(failure) }
      else { editedNames[drawing] = name }
    }
  }
  @ObservationIgnored private var requestRevision: UInt64 = 0
  @ObservationIgnored private var selectionTask: Task<Void, Never>?
  @ObservationIgnored private var strokeTask: Task<Void, Never>?
  @ObservationIgnored private var codexTask: Task<Void, Never>?
  @ObservationIgnored private var codexSettlement: Task<Void, Never>?
  package init(sketches: PortraitSketchCollection) {
    self.sketches = sketches; redrawProducer = nil; codexTransport = nil
    corpusCaptureStatus = PortraitCorpusCaptureStatus()
  }
  private init(sketches: PortraitSketchCollection, redrawProducer: PortraitFlowDrawingProducer,
    corpusCaptureStatus: PortraitCorpusCaptureStatus, codexTransport: (any DrawingModelProvider)?) {
    self.sketches = sketches
    self.redrawProducer = redrawProducer
    self.corpusCaptureStatus = corpusCaptureStatus
    self.codexTransport = codexTransport
  }
  package static func portraitStudio(sketches: PortraitSketchCollection,
    redrawProducer: PortraitFlowDrawingProducer = StudioArtists.flow.make(),
    corpusCaptureStatus: PortraitCorpusCaptureStatus? = nil,
    codexTransport: (any DrawingModelProvider)? = nil) -> DrawingLibraryBrowserModel {
    .init(sketches: sketches, redrawProducer: redrawProducer, corpusCaptureStatus: corpusCaptureStatus ?? .init(),
      codexTransport: codexTransport)
  }
  private func current(_ revision: UInt64) -> Bool { !isClosed && !sketches.isClosing && revision == requestRevision }
  package func load() async {
    guard !isClosed else { return }
    await sketches.load()
    if !isClosed { error = sketches.error }
  }
  package func restore(_ route: DrawingLibraryRoute, loadBrowseEntries: Bool = true, isStillCurrent: @escaping @MainActor () -> Bool = { true }) async {
    guard !isClosed, !sketches.isClosing, !Task.isCancelled, isStillCurrent() else { return }
    cancelRedraw()
    let selected = route.drawing
    requestRevision &+= 1; let revision = requestRevision
    selectionTask?.cancel(); dismissEditor()
    // Save & Compare and the newly mounted browser can both restore the
    // same route. A different selection always retires the comparison.
    dismissStrokeAuthoring(preservingComparisonFor: selected)
    sketches.clearSelection(); sketches.invalidateBrowse()
    isBusy = true
    defer {
      if current(revision) {
        isBusy = false
        if let comparisonDrawing, sketches.selected?.reference != comparisonDrawing { dismissComparison() }
      }
    }
    do {
      if loadBrowseEntries {
        let scope = try await route.validatedScope(in: sketches.library)
        guard current(revision), isStillCurrent(), !Task.isCancelled else { return }
        await sketches.load(scope: scope)
        guard current(revision), isStillCurrent(), !Task.isCancelled else { return }
        if let failure = sketches.error { error = failure; return }
      }
      if let ref = selected {
        let value = try await sketches.library.drawing(ref)
        try await route.validate(value, in: sketches.library)
        guard current(revision), isStillCurrent(), !Task.isCancelled else { return }
        try sketches.selectLoaded(value)
      }
      error = nil
    } catch { if current(revision), isStillCurrent(), !Task.isCancelled { self.error = error.localizedDescription } }
  }
  @discardableResult package func select(_ reference: DrawingRef?) -> Task<Void, Never> {
    cancelRedraw()
    requestRevision &+= 1
    let revision = requestRevision
    selectionTask?.cancel(); dismissEditor(); dismissStrokeAuthoring()
    guard current(revision) else { return Task {} }
    if reference == nil { sketches.clearSelection(); isBusy = false; return Task {} }
    isBusy = true
    sketches.clearSelection()
    let task = Task { [weak self] in
      guard let self else { return }
      defer { if self.current(revision) { self.isBusy = false } }
      guard self.current(revision), let reference else { return }
      do {
        try await self.sketches.select(reference)
        guard self.current(revision), !Task.isCancelled else { return }
        self.error = nil
      } catch {
        if self.current(revision), !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
    selectionTask = task
    return task
  }
  @discardableResult package func beginEdit() -> PortraitLineEditModel? {
    guard !isClosed, !isBusy, !sketches.isClosing, strokeDraft == nil, let drawing = sketches.selected else { return nil }
    guard PortraitLineEditModel.supports(drawing) else {
      error = "Editing unavailable: this drawing requires unsupported features."; return nil
    }
    requestRevision &+= 1; dismissEditor()
    let draft = PortraitLineEditModel(base: drawing, sketches: sketches, corpusCaptureStatus: corpusCaptureStatus)
    editor = draft; error = nil
    return draft
  }
  /// Persistence has already completed. Only this still-open sheet can adopt its
  /// result, and only before any other collection selection has taken place.
  @discardableResult package func finishEdit(_ draft: PortraitLineEditModel) -> Bool {
    guard !isClosed, !sketches.isClosing, editor === draft, !draft.isClosed, !draft.isBusy else { return false }
    guard draft.openingSelectionEpoch == sketches.selectionEpoch, !draft.hasUnsavedChanges, let saved = draft.savedDrawing else {
      error = "The selection changed. Reopen the drawing to edit it."; dismissEditor(); return false
    }
    do {
      try sketches.selectLoaded(saved)
      requestRevision &+= 1; dismissEditor(); error = nil
      return true
    } catch { self.error = error.localizedDescription; return false }
  }
  package func dismissEditor() { editor?.close(); editor = nil }
  package func close() {
    cancelRedraw()
    isClosed = true; requestRevision &+= 1
    selectionTask?.cancel(); dismissEditor(); dismissStrokeAuthoring(); isBusy = false
  }
  package var canSendSelected: Bool {
    !isClosed && !isBusy && !sketches.isClosing && editor == nil && !isAuthoringStroke && !sketches.isLoading
      && sketches.selected.map { $0.reference != nil && !$0.program.strokes.isEmpty && $0.capabilities.supported.contains(.plot) } == true
  }
  package func makeHandoffRequest() -> DrawingBrowserHandoffRequest? {
    guard canSendSelected, let drawing = sketches.selected, let ref = drawing.reference else { return nil }
    do { try drawing.capabilities.require(.plot) }
    catch { self.error = "Send unavailable: this drawing requires unsupported features."; return nil }
    requestRevision &+= 1; dismissEditor()
    let revision = requestRevision
    return .init(drawing: drawing, current: { [weak self] in
      guard let self else { return false }
      return self.current(revision) && self.sketches.selected?.reference == ref
    })
  }
  package func sendSelected(using handoff: DrawingBrowserHandoff) async {
    guard let request = makeHandoffRequest() else { return }
    let revision = requestRevision
    isBusy = true
    defer { if current(revision) { isBusy = false } }
    let failure = await handoff(request.drawing, request)
    if request.isCurrent { error = failure }
  }
  package func redrawSizing(for drawing: Drawing) async throws -> DrawingRedrawSizing {
    guard redrawProducer != nil else { throw RedrawUnavailable.studioOnly }
    let lineage = try await redrawLineage(from: drawing)
    let recipe = lineage.last ?? drawing
    return .init(field: recipe.program.fieldExtent,
      initialHeight: drawing.units.intendedPhysicalFieldMM?.height ?? 100,
      hasWidthEvidence: PortraitFlowDrawingProducer.hasRedrawWidthEvidence(recipe))
  }

  @discardableResult package func redrawSelected(_ ref: DrawingRef, at size: Size2<MachineSpace>,
    route: Binding<DrawingLibraryRoute>) -> Task<Void, Never>? {
    let opening = route.wrappedValue
    guard !isClosed, !isBusy, !sketches.isClosing, editor == nil, !isAuthoringStroke,
      let redrawProducer, sketches.selected?.reference == ref,
      opening.drawing == ref else { return nil }
    if let pendingRedraw, pendingRedraw.parent != ref || pendingRedraw.size != size { cancelRedraw() }
    let selection = sketches.selectionEpoch
    let operation = UUID()
    let corpusAdmission = sketches.library.corpusAdmissionSnapshot()
    redrawOperation = operation
    redrawPhase = pendingRedraw == nil ? .verifyingAndGenerating : .retaining
    isBusy = true
    error = nil
    sketches.setRedrawCancellation { [weak self] in self?.cancelRedraw() }
    let task = Task { [weak self] in
      guard let self else { return }
      @MainActor func checkCurrent() throws {
        guard self.redrawOperation == operation, !self.isClosed, !self.sketches.isClosing,
          self.sketches.selectionEpoch == selection, self.sketches.selected?.reference == ref,
          route.wrappedValue == opening, !Task.isCancelled else { throw CancellationError() }
      }
      defer {
        if self.redrawOperation == operation {
          if (try? checkCurrent()) == nil { self.cancelRedraw() }
          else { self.finishRedraw() }
        }
      }
      var captureBeforeStaging: PortraitCorpusCapture?
      do {
        try checkCurrent()
        let pending: PendingRedraw
        if let prepared = self.pendingRedraw { pending = prepared }
        else {
          let exact = try await self.sketches.library.drawing(ref)
          try checkCurrent()
          guard exact.reference == ref else { throw RedrawUnavailable.lineage }
          let lineage = try await self.redrawLineage(from: exact, checkCurrent: checkCurrent)
          try checkCurrent()
          guard case .present(let inputRef) = exact.input else { throw RedrawUnavailable.source }
          let input: FrozenImageInputRecord
          await self.redrawInputWillLoad?()
          try checkCurrent()
          do { input = try await self.sketches.library.input(inputRef) }
          catch { throw RedrawUnavailable.source }
          try checkCurrent()
          if let photo = opening.photo, input.photo.reference != photo { throw RedrawUnavailable.source }
          let library = self.sketches.library
          let corpus = await PortraitCorpusCapture.begin(library, id: operation, source: input.photo.reference,
            status: self.corpusCaptureStatus, admission: corpusAdmission)
          captureBeforeStaging = corpus
          try checkCurrent()
          let produced = try await redrawProducer.redraw(parent: exact, recipeLineage: lineage,
            retainedInput: input, size: size, loadDrawing: { try await library.drawing($0) },
            attempt: .sample(operation), capture: corpus?.sink)
          try checkCurrent()
          pending = .init(parent: ref, size: size, intent: .init(), draft: produced, corpus: corpus)
          self.pendingRedraw = pending
          captureBeforeStaging = nil
        }
        self.redrawPhase = .retaining
        let retained = try await self.sketches.retainRedrawnDrawing(pending.draft.drawing,
          dependencies: pending.draft.dependencies, intent: pending.intent)
        guard let child = retained.reference else { throw RedrawUnavailable.lineage }
        await pending.corpus?.finish(drawing: child, boundInput: retained.input, previewRecipe: .init(retained))
        try checkCurrent()
        self.pendingRedraw = nil
        if opening.activeCollection != .children {
          await self.sketches.load()
          try checkCurrent()
        }
        var destination = opening
        destination.drawing = child
        if opening.activeCollection == .children { destination.branchParent = ref }
        self.finishRedraw()
        try self.sketches.selectLoaded(retained)
        route.wrappedValue = destination
      } catch is CancellationError {
        await captureBeforeStaging?.finish(rejecting: CancellationError())
        // A Library commit already admitted on its actor can finish. A
        // cancelled request never publishes that result as current selection.
      } catch {
        await captureBeforeStaging?.finish(rejecting: error)
        if (try? checkCurrent()) != nil { self.error = Self.redrawMessage(for: error) }
      }
    }
    redrawTask = task
    return task
  }

  package func cancelRedraw() {
    guard redrawTask != nil || pendingRedraw != nil else { return }
    let settling = redrawTask
    settling?.cancel()
    if let pendingRedraw {
      var drained = settling
      if let corpus = pendingRedraw.corpus {
        let intent = pendingRedraw.intent, drawing = pendingRedraw.draft.drawing
        drained = Task {
          await settling?.value
          await corpus.settleAbandonedSave(intent, drawing: drawing)
        }
      }
      sketches.discardRetentionPreparations([pendingRedraw.intent.id], after: drained)
    }
    pendingRedraw = nil
    finishRedraw()
  }

  private func finishRedraw() {
    redrawOperation = nil
    redrawTask = nil
    if redrawPhase != nil { isBusy = false }
    redrawPhase = nil
    if pendingRedraw == nil { sketches.setRedrawCancellation(nil) }
  }

  private func redrawLineage(from drawing: Drawing,
    checkCurrent: @MainActor () throws -> Void = { try Task.checkCancellation() }) async throws -> [Drawing] {
    guard case .present = drawing.input else { throw RedrawUnavailable.source }
    var recipe = drawing
    var lineage: [Drawing] = []
    while !PortraitFlowDrawingProducer.supportsRedraw(recipe) {
      try checkCurrent()
      guard PortraitFlowDrawingProducer.isRedrawLineageEdit(recipe) else { throw RedrawUnavailable.artist }
      guard lineage.count < 64, case .present(let parentRef) = recipe.parent else { throw RedrawUnavailable.lineage }
      do { recipe = try await sketches.library.drawing(parentRef) }
      catch { throw RedrawUnavailable.lineage }
      try checkCurrent()
      guard recipe.reference == parentRef, recipe.input == drawing.input else { throw RedrawUnavailable.lineage }
      lineage.append(recipe)
    }
    return lineage
  }

  fileprivate static func redrawMessage(for error: any Error) -> String {
    switch error {
    case DrawingExchangeError.unsupportedFeature(let reason), DrawingExchangeError.digestMismatch(let reason):
      "Redraw unavailable. \(reason)."
    default: error.localizedDescription
    }
  }

  private enum RedrawUnavailable: LocalizedError {
    case studioOnly, source, artist, lineage
    var errorDescription: String? {
      switch self {
      case .studioOnly: "Redraw at Size is available in Portrait Studio."
      case .source: "Redraw requires an accessible retained photo and exact crop."
      case .artist: "This drawing has no supported Flow recipe for redraw."
      case .lineage: "The exact retained Flow lineage is unavailable."
      }
    }
  }

  package func importDrawings(from url: URL, route: Binding<DrawingLibraryRoute>) async {
    guard !isClosed, !isBusy, !sketches.isClosing, !Task.isCancelled else { return }
    let opening = route.wrappedValue
    requestRevision &+= 1; let revision = requestRevision
    dismissEditor(); isBusy = true
    defer { if current(revision) { isBusy = false } }
    do {
      let refs = try await sketches.importDrawings(from: url)
      guard current(revision), route.wrappedValue == opening, !Task.isCancelled else { return }
      guard let first = refs.first else { error = "The package contains no authored Drawings."; return }
      var next = opening; next.showDrawing(first)
      let destination = next
      route.wrappedValue = destination
      await restore(destination, isStillCurrent: { route.wrappedValue == destination })
    } catch {
      if current(revision), route.wrappedValue == opening, !Task.isCancelled { self.error = error.localizedDescription }
    }
  }
  package func importResult(from url: URL, route: Binding<DrawingLibraryRoute>) async {
    guard !isClosed, !isBusy, !sketches.isClosing, !Task.isCancelled else { return }
    let opening = route.wrappedValue
    requestRevision &+= 1; let revision = requestRevision
    dismissEditor(); isBusy = true
    defer { if current(revision) { isBusy = false } }
    let writer = StudioCorpusWriter.begin(sketches.library, status: corpusCaptureStatus)
    do {
      let mounted = try await sketches.library.mountResult(from: url)
      let result = try await sketches.library.result(mounted.reference)
      if let writer {
        do { try await sketches.library.retainCorpusResult(result, consent: writer.consent) }
        catch { corpusCaptureStatus.reportWrite(error) }
      }
      guard current(revision), route.wrappedValue == opening, !Task.isCancelled else { return }
      guard let reference = result.index.known?.roots.first else {
        error = "The returned result is preserved, but has no supported Drawing to reveal."; return
      }
      var next = opening; next.showDrawing(reference); next.workspace = .library
      let destination = next
      route.wrappedValue = destination
      await restore(destination, isStillCurrent: { route.wrappedValue == destination })
    } catch {
      if current(revision), route.wrappedValue == opening, !Task.isCancelled { self.error = error.localizedDescription }
    }
  }
  package func exportDrawing(_ ref: DrawingRef, to url: URL) async {
    guard !isClosed, !isBusy, !sketches.isClosing else { return }
    requestRevision &+= 1; let revision = requestRevision
    isBusy = true; defer { if current(revision) { isBusy = false } }
    do {
      try await sketches.exportDrawing(ref, to: url)
      if current(revision) { error = nil }
    } catch { if current(revision) { self.error = error.localizedDescription } }
  }
  package func exportResult(_ reference: DrawingLibraryResultRef, to url: URL) async {
    guard !isClosed, !isBusy, !sketches.isClosing else { return }
    requestRevision &+= 1; let revision = requestRevision
    isBusy = true; defer { if current(revision) { isBusy = false } }
    do {
      try await sketches.library.exportResult(reference, to: url)
      if current(revision) { error = nil }
    } catch { if current(revision) { self.error = error.localizedDescription } }
  }
  package func loadMore() async {
    guard !isClosed, !isBusy else { return }
    let revision = requestRevision
    do { try await sketches.loadMore() }
    catch { if current(revision), !Task.isCancelled { self.error = error.localizedDescription } }
  }
  @discardableResult package func beginStrokeAuthoring() -> StrokeAuthoringDraft? {
    guard !isClosed, !isBusy, !sketches.isClosing, editor == nil, !isAuthoringStroke else { return nil }
    requestRevision &+= 1
    let draft = StrokeAuthoringDraft()
    strokeDraft = draft
    error = nil
    return draft
  }

  package func dismissStrokeAuthoring() {
    dismissStrokeAuthoring(preservingComparisonFor: nil)
  }

  private func dismissStrokeAuthoring(preservingComparisonFor reference: DrawingRef?) {
    let task = strokeTask
    task?.cancel()
    if let draft = strokeDraft, draft.submitted != nil {
      sketches.discardRetentionPreparations([draft.intentID], after: task)
    }
    strokeTask = nil
    strokeDraft = nil
    if isClosed || !codexInBackground { dismissCodexAuthoring() }
    if let comparisonDrawing, comparisonDrawing != reference { dismissComparison() }
  }

  @discardableResult func beginCodexAuthoring(route: DrawingLibraryRoute,
    observation: DrawingDestinationAuthoringTarget? = nil) -> StudioCodexDraft? {
    guard codexDraft == nil, let codexTransport, !isClosed, !isBusy, !sketches.isClosing, editor == nil, !isAuthoringStroke else { return nil }
    requestRevision &+= 1
    let selected = sketches.selected.flatMap { $0.reference == route.drawing && route.drawing != nil ? $0 : nil }
    let input: ImageInputRef?
    if let reference = route.input { input = reference }
    else if case .present(let reference) = selected?.input { input = reference }
    else { input = nil }
    let target = observation.flatMap { $0.drawing == selected?.reference ? $0 : nil }
    let draft = StudioCodexDraft(photoReference: input, photoOwner: route.photo,
      observation: target, model: codexTransport.identity, catalog: codexTransport.catalog, savedDrawing: selected)
    codexDraft = draft
    error = nil
    return draft
  }

  /// Opening a crop draft neither publishes an input nor submits a request.
  @discardableResult
  func beginCodexForDrawing(_ authoring: PortraitAuthoringModel, route: DrawingLibraryRoute,
    observation: DrawingDestinationAuthoringTarget? = nil) -> StudioCodexDraft? {
    guard !authoring.isBusy, !authoring.needsRecovery else { return nil }
    guard let photo = route.photo, route.drawing == nil else {
      return beginCodexAuthoring(route: route, observation: observation)
    }
    guard authoring.hasLoadedPhoto(photo), let data = authoring.sourceData,
      let draft = beginCodexAuthoring(route: route) else { return nil }
    let worker = authoring.renderer, options = authoring.population.options
    let raster = authoring.population.editingCrop ? nil : authoring.population.sheet?.record.pool.raster
    let library = sketches.library
    codexTask = draft.prepareCrop {
      let original = try await library.photo(photo)
      try Task.checkCancellation()
      return try await worker.codexCrop(photo: original, data: data, options: options, displayedRaster: raster)
    }
    return draft
  }

  func reviseCodex(_ draft: StudioCodexDraft) {
    guard codexDraft === draft, !isClosed, !sketches.isClosing, let old = draft.beginRevision() else { return }
    let running = codexTask
    let settlement = Task {
      await running?.value
      await old.capture?.settleAbandonedSave(old.intent, drawing: old.value.drawing,
        preview: old.value.preview, parents: old.parents, lineageUnavailable: old.lineageUnavailable)
    }
    trackCodexSettlement(sketches.discardRetentionPreparations([old.intent.id], after: settlement))
    codexTask = nil
  }

  func dismissCodexAuthoring() {
    let running = codexTask
    let draft = codexDraft
    let candidate = draft?.candidate
    running?.cancel()
    if let candidate {
      let settlement = Task {
        await running?.value
        if draft?.candidate?.intent.id == candidate.intent.id {
          await candidate.capture?.settleAbandonedSave(candidate.intent, drawing: candidate.value.drawing,
            preview: candidate.value.preview, parents: candidate.parents, lineageUnavailable: candidate.lineageUnavailable)
        }
      }
      trackCodexSettlement(sketches.discardRetentionPreparations([candidate.intent.id], after: settlement))
    } else if let running {
      trackCodexSettlement(running)
    }
    codexTask = nil
    codexDraft = nil
    codexInBackground = false
  }

  private func trackCodexSettlement(_ next: Task<Void, Never>) {
    let prior = codexSettlement
    codexSettlement = Task {
      await prior?.value
      await next.value
    }
  }

  package func stopCodexWork() async {
    dismissCodexAuthoring()
    dismissComparison()
    await codexSettlement?.value
  }

  private func codexRequest(_ draft: StudioCodexDraft, route: Binding<DrawingLibraryRoute>) -> @MainActor () -> Bool {
    let opening = route.wrappedValue
    let revision = requestRevision
    let epoch = sketches.selectionEpoch
    return { [weak self, weak draft] in
      guard let self, let draft else { return false }
      return self.current(revision) && self.sketches.selectionEpoch == epoch
        && route.wrappedValue == opening && self.codexDraft === draft && !Task.isCancelled
    }
  }

  @discardableResult func generateCodex(_ draft: StudioCodexDraft, correcting: Bool,
    route: Binding<DrawingLibraryRoute>) -> Task<Void, Never> {
    // Admission freezes the requested photo, model, direction and approval.
    // Only the draft and Studio lifetime own the response after that point.
    guard codexRequest(draft, route: route)(), let codexTransport,
      let task = draft.run(correcting: correcting, transport: codexTransport, library: sketches.library,
        status: corpusCaptureStatus, current: { [weak self, weak draft] in
          guard let self, let draft else { return false }
          return !self.isClosed && !self.sketches.isClosing && self.codexDraft === draft && !Task.isCancelled
        }) else { return Task {} }
    codexInBackground = true
    codexTask = task
    return task
  }

  @discardableResult func saveCodexAndCompare(_ draft: StudioCodexDraft,
    route: Binding<DrawingLibraryRoute>) -> Task<Void, Never> {
    guard draft.canSaveAndCompare, redrawProducer != nil, !isBusy, editor == nil,
      comparisonDrawing == nil, strokeDraft == nil else { return Task {} }
    return saveCodex(draft, route: route, compare: true)
  }

  @discardableResult func saveCodex(_ draft: StudioCodexDraft, route: Binding<DrawingLibraryRoute>) -> Task<Void, Never> {
    saveCodex(draft, route: route, compare: false)
  }

  private func saveCodex(_ draft: StudioCodexDraft, route: Binding<DrawingLibraryRoute>,
    compare: Bool) -> Task<Void, Never> {
    let current = codexRequest(draft, route: route)
    guard current(), let candidate = draft.beginSave() else { return Task {} }
    let task = Task {
      do {
        let retained = try await sketches.retainAuthoredStroke(candidate.value.drawing,
          intent: candidate.intent, reason: "codex-authored-stroke",
          preparedCrop: candidate.value.draft.pendingInput, approval: candidate.proof)
        draft.saved()
        if let reference = retained.reference {
          await candidate.capture?.finish(drawing: reference, boundInput: retained.input,
            previewRecipe: candidate.value.preview,
            parents: candidate.parents, corrected: !candidate.parents.isEmpty, lineageUnavailable: candidate.lineageUnavailable)
          guard codexDraft === draft else { return }
          let present = current()
          codexTask = nil
          codexDraft = nil
          codexInBackground = false
          guard present else { return }
          var destination = route.wrappedValue
          destination.showDrawing(reference, forPhoto: candidate.value.photo?.frozen.photo.reference)
          route.wrappedValue = destination
          if compare, route.wrappedValue == destination {
            // Retention has already verified the approval and loaded this
            // bound revision. Use the same gate as Compare on a saved Drawing.
            try sketches.selectLoaded(retained)
            compareCodex(retained)
          }
          await restore(destination, isStillCurrent: { route.wrappedValue == destination })
        }
      } catch {
        if codexDraft === draft { draft.saveFailed(error) }
      }
    }
    codexTask = task
    return task
  }

  func canCompareCodex(_ drawing: Drawing) -> Bool {
    guard let ref = drawing.reference, sketches.selected?.reference == ref, redrawProducer != nil,
      !isClosed, !sketches.isClosing, !isAuthoringStroke, !isBusy, editor == nil else { return false }
    return StudioCodexProof.hasApprovalDigest(drawing)
  }

  func compareCodex(_ drawing: Drawing) {
    guard canCompareCodex(drawing) else { return }
    comparisonDrawing = drawing.reference
  }

  func dismissComparison() { comparisonDrawing = nil }

  private func strokeRequest(_ route: Binding<DrawingLibraryRoute>, draft: StrokeAuthoringDraft? = nil) -> @MainActor () -> Bool {
    let opening = route.wrappedValue
    let revision = requestRevision
    let epoch = sketches.selectionEpoch
    return { [weak self] in
      guard let self else { return false }
      return self.current(revision) && self.sketches.selectionEpoch == epoch
        && route.wrappedValue == opening && self.strokeDraft === draft && !Task.isCancelled
    }
  }

  @discardableResult package func openStrokeFile(_ draft: StrokeAuthoringDraft, route: Binding<DrawingLibraryRoute>,
    choose: @escaping @MainActor () async -> URL?) -> Task<Void, Never> {
    let current = strokeRequest(route, draft: draft)
    guard current(), !draft.isBusy, draft.submitted == nil else { return Task {} }
    draft.isBusy = true
    let task = Task {
      defer { draft.isBusy = false }
      guard current(), let url = await choose(), current() else { return }
      do {
        let file = try await StrokeAuthoring.read(url)
        if current() { draft.replace(with: file) }
      } catch {
        if current() { draft.diagnostic = nil; draft.error = error.localizedDescription }
      }
    }
    strokeTask = task
    return task
  }

  @discardableResult package func saveStroke(_ draft: StrokeAuthoringDraft, route: Binding<DrawingLibraryRoute>) -> Task<Void, Never> {
    let current = strokeRequest(route, draft: draft)
    guard current(), !draft.isBusy else { return Task {} }
    let admission = sketches.library.corpusAdmissionSnapshot()
    draft.isBusy = true
    draft.error = nil
    draft.diagnostic = nil
    let task = Task {
      defer { draft.isBusy = false }
      guard current() else { return }
      do {
        let compiled: StudioArtistDraft<Void>
        if let submitted = draft.submitted {
          compiled = submitted
        } else {
          let id = UUID()
          if let capture = await PortraitCorpusCapture.begin(sketches.library, id: id, status: corpusCaptureStatus, admission: admission) {
            var parents: [UUID] = []
            if let previous = draft.previousCorpusRefusal,
              case .attempt(let prior)? = try? await sketches.library.corpusRecord(previous), prior.outcome == .rejected {
              parents = [previous]
            }
            draft.corpus = (capture, id, parents)
          }
          try Task.checkCancellation()
          compiled = try await StrokeAuthoring.compile(text: draft.text, exactBytes: draft.exactBytes,
            id: draft.programID, attempt: id, capture: draft.corpus?.capture.sink)
        }
        guard current() else {
          await draft.corpus?.capture.finish(rejecting: CancellationError())
          return
        }
        draft.submitted = compiled
        let retained = try await sketches.retainAuthoredStroke(compiled.drawing, intent: .init(id: draft.intentID))
        draft.submitted = nil
        if let corpus = draft.corpus, let reference = retained.reference {
          await corpus.capture.finish(drawing: reference, previewRecipe: .init(retained),
            parents: corpus.parents, corrected: !corpus.parents.isEmpty)
        }
        draft.corpus = nil
        guard current(), let reference = retained.reference else { return }
        strokeTask = nil
        strokeDraft = nil
        var destination = route.wrappedValue
        destination.showDrawing(reference)
        route.wrappedValue = destination
        await restore(destination, isStillCurrent: { route.wrappedValue == destination })
      } catch let diagnostic as StrokeDiagnostic {
        if let corpus = draft.corpus, draft.submitted == nil {
          await corpus.capture.finish(rejecting: diagnostic, parents: corpus.parents)
          if case .attempt(let retained)? = try? await sketches.library.corpusRecord(corpus.id), retained.outcome == .rejected {
            draft.previousCorpusRefusal = corpus.id
          }
          draft.corpus = nil
        }
        if current() { draft.diagnostic = diagnostic }
      } catch {
        if let corpus = draft.corpus, draft.submitted == nil || error is CancellationError {
          await corpus.capture.finish(rejecting: error, parents: corpus.parents)
          draft.corpus = nil
        }
        if current() { draft.error = error.localizedDescription }
      }
    }
    strokeTask = task
    return task
  }

  package func exportStroke(_ reference: DrawingRef, route: Binding<DrawingLibraryRoute>,
    choose: @MainActor () async -> URL?) async {
    guard !isClosed, !isBusy, !sketches.isClosing, editor == nil, !isAuthoringStroke,
      let drawing = sketches.selected, drawing.reference == reference else { return }
    requestRevision &+= 1
    let revision = requestRevision
    let current = strokeRequest(route)
    guard current() else { return }
    isBusy = true
    defer { if self.current(revision) { isBusy = false } }
    do {
      let data = try await StrokeAuthoring.canonicalText(drawing)
      guard current(), let url = await choose(), current() else { return }
      try await StrokeAuthoring.write(data, to: url)
      if current() { error = nil }
    } catch {
      if current() { self.error = "Stroke export unavailable. " + StrokeAuthoring.message(for: error) }
    }
  }

  package func report(_ message: String) { if !isClosed { error = message } }
}

/// Shared by the embedded and standalone applications; the borrowed collection
/// supplies rows and full-ref selection for both the browser and its editor.
@MainActor
package struct DrawingLibraryBrowser: View {
  package let sketches: PortraitSketchCollection
  package let handoff: DrawingBrowserHandoff?
  @Environment(\.drawingPresentationPolicy) private var presentationPolicy
  @Binding private var route: DrawingLibraryRoute
  private let openStudio: (PhotoRef) async -> String?
  private let review: (Drawing) -> AnyView
  private var showsPhotos: Binding<Bool> {
    Binding(get: { route.activeCollection == .photos }, set: { photos in
      model.dismissEditor(); sketches.clearSelection(); route.drawing = nil
      route.collection = photos ? .photos : .drawings
      route.branchParent = nil; route.photo = nil; route.input = nil
    })
  }
  @State private var activePanel: NSSavePanel?
  @State private var strokeExportTask: Task<Void, Never>?
  @State private var drawingName = ""
  @State private var namingReference: DrawingRef?
  private let close: () -> Void
  private let embedded: Bool
  private let detailOnly: Bool
  private let authoringTarget: DrawingDestinationAuthoringTarget?
  private let browsedDrawing: DrawingLibraryEntry?
  private let retainedComparison: () -> Void
  private struct Request: Equatable { let scope: DrawingLibraryScopeKey; let drawing: DrawingRef? }
  private var request: Request { .init(scope: route.scopeKey, drawing: detailOnly ? route.drawing : nil) }
  @State private var model: DrawingLibraryBrowserModel
  package init(sketches: PortraitSketchCollection, close: @escaping () -> Void, handoff: DrawingBrowserHandoff? = nil,
    route: Binding<DrawingLibraryRoute> = .constant(.init()), openStudio: @escaping (PhotoRef) async -> String? = { _ in nil },
    review: @escaping (Drawing) -> AnyView = { _ in AnyView(EmptyView()) },
    model: DrawingLibraryBrowserModel? = nil, embedded: Bool = false, detailOnly: Bool = false, browsedDrawing: DrawingLibraryEntry? = nil,
    authoringTarget: DrawingDestinationAuthoringTarget? = nil, retainedComparison: @escaping () -> Void = {}) {
    self.retainedComparison = retainedComparison
    self.sketches = sketches; self.close = close; self.handoff = handoff
    _route = route; self.openStudio = openStudio; self.review = review
    self.embedded = embedded; self.detailOnly = detailOnly; self.browsedDrawing = browsedDrawing
    self.authoringTarget = authoringTarget
    _model = State(initialValue: model ?? DrawingLibraryBrowserModel(sketches: sketches))
  }
  package var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if !detailOnly {
      HStack {
        Text(embedded ? "Photos and retained drawings" : "Library").font(.title2)
        Picker("Collection", selection: showsPhotos) { Text("Photos").tag(true); Text("Drawings").tag(false) }
          .pickerStyle(.segmented).frame(width: 200).disabled(model.isAuthoringStroke)
        if route.activeCollection == .children {
          Button("All Drawings") { sketches.clearSelection(); route.collection = .drawings; route.branchParent = nil; route.photo = nil; route.input = nil; route.drawing = nil }
            .disabled(model.isAuthoringStroke)
        }
        Spacer()
        StudioDraftActions(model: model, route: $route, authoring: nil, target: authoringTarget, presented: {})
        Button("Import Drawing", systemImage: "square.and.arrow.down") { Task { await importPublication(result: false) } }
          .accessibilityIdentifier("drawing.library.import").disabled(model.isBusy || model.isAuthoringStroke)
        Button("Import Result", systemImage: "tray.and.arrow.down") { Task { await importPublication(result: true) } }
          .accessibilityIdentifier("drawing.library.importResult").disabled(model.isBusy || model.isAuthoringStroke)
        if !embedded { Button("Close") { model.close(); close() }
          .keyboardShortcut(.escape, modifiers: presentationPolicy.modalUnavailableReason == nil ? [] : [.command])
          .accessibilityIdentifier("drawing.library.close") }
      }
      }
      if let ref = model.comparisonDrawing {
        StudioComparisonView(library: sketches.library, source: .codex(ref), close: { model.dismissComparison() },
          retained: {
            retainedComparison()
            if !detailOnly { Task { await sketches.load() } }
          })
          .id(ref)
      } else if !detailOnly && model.isAuthoringStroke {
        StudioDraftEditor(model: model, route: $route)
      } else if let draft = model.editor {
        DrawingMembershipEditor(model: draft, completion: {
          if model.finishEdit(draft), let reference = sketches.selected?.reference {
            if detailOnly { route.drawing = reference }
            else {
              route.showDrawing(reference)
              let destination = route
              Task { await model.restore(destination, isStillCurrent: { route == destination }) }
            }
          }
        }, cancel: { model.dismissEditor() })
      } else { HSplitView {
        if !detailOnly, showsPhotos.wrappedValue {
          DrawingLibrarySourceView(sketches: sketches, route: $route, openStudio: openStudio).frame(minWidth: 420)
        }
        if !detailOnly {
        VStack {
          Text("\(sketches.entries.count) retained Drawings loaded").font(.caption).foregroundStyle(.secondary)
          List(sketches.error == nil ? sketches.entries : [], id: \.reference, selection: Binding(
            get: { sketches.selected?.reference }, set: { reference in _ = model.select(reference) })) { entry in
              HStack(spacing: 8) {
                DrawingLibraryThumbnail(library: sketches.library, source: .drawing(entry.reference)).frame(width: 48, height: 56)
                Text(entry.title ?? "Drawing").lineLimit(2)
              }.tag(entry.reference)
            }.disabled(model.isBusy)
          if sketches.hasMore { Button("Load More") { Task { await model.loadMore() } }.disabled(model.isBusy) }
        }.frame(minWidth: 230)
        }
        ScrollView { VStack(alignment: .leading, spacing: 12) {
          if let drawing = sketches.selected, let ref = drawing.reference, !detailOnly || route.drawing == ref {
            if model.canCompareCodex(drawing) {
              Button("Compare") { model.compareCodex(drawing) }
                .accessibilityIdentifier("drawing.codex.compare")
            }
            TextField("Drawing name (optional)", text: Binding(get: { drawingName }, set: { value in
              drawingName = value
              guard namingReference == ref else { return }
              model.rename(ref, to: value)
            }))
              .accessibilityIdentifier("drawing.library.name")
              .task(id: ref) {
                namingReference = nil
                let entry = browsedDrawing?.reference == ref ? browsedDrawing : sketches.entries.first { $0.reference == ref }
                drawingName = model.editedName(of: ref) ?? entry?.title ?? ""
                namingReference = ref
              }
            Text("\(drawing.program.strokes.count) strokes").foregroundStyle(.secondary)
            LibraryDrawingRevisionPreview(drawing: drawing, library: sketches.library).id(ref)
            VStack(alignment: .leading, spacing: 8) {
              HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                  if let handoff {
                    Button("Scale in Plotter") { Task { await model.sendSelected(using: handoff) } }
                      .accessibilityIdentifier("drawing.library.send").disabled(!model.canSendSelected)
                  } else {
                    Text("Scale in Plotter")
                  }
                  Text("Use Size in AdaptivePlotter to reprepare these exact strokes.")
                    .font(.caption).foregroundStyle(.secondary)
                }
                LibraryDrawingRedrawControls(drawing: drawing, model: model, route: $route).id(ref)
              }
              HStack {
                Button("Edit") { _ = model.beginEdit() }.accessibilityIdentifier("drawing.library.edit").disabled(!PortraitLineEditModel.supports(drawing))
                Button("Export Drawing", systemImage: "square.and.arrow.up") { Task { await exportDrawing(ref) } }
                  .fixedSize()
                  .accessibilityIdentifier("drawing.library.export")
                Button("Export Stroke") {
                  guard strokeExportTask == nil else { return }
                  strokeExportTask = Task {
                    defer { strokeExportTask = nil }
                    await model.exportStroke(ref, route: $route, choose: { await chooseStrokeExport() })
                  }
                }.accessibilityIdentifier("drawing.library.stroke.export")
              }
            }.disabled(model.isBusy)
            if case .present(let parent) = drawing.parent {
              Button("Parent Drawing") {
                if detailOnly {
                  let opening = route
                  Task {
                    do {
                      let target = try await opening.resolvingParent(parent, in: sketches.library)
                      if route == opening, !Task.isCancelled { route = target }
                    } catch {
                      if route == opening, !Task.isCancelled { model.report(error.localizedDescription) }
                    }
                  }
                } else {
                  route.showDrawing(parent)
                  _ = model.select(parent)
                }
              }
            }
            if detailOnly {
              LibraryDrawingChildren(library: sketches.library, parent: ref) { child in
                let opening = route
                Task {
                  do {
                    let target = try await opening.resolvingParent(child, in: sketches.library)
                    if route == opening, !Task.isCancelled { route = target }
                  } catch {
                    if route == opening, !Task.isCancelled { model.report(error.localizedDescription) }
                  }
                }
              }.id(ref)
            } else {
              Button("Child Drawings") {
                route.collection = .children; route.branchParent = ref; route.photo = nil; route.input = nil; route.drawing = nil
              }
            }
            if drawing.producer.id == "adaptiveplotter.historical-import", drawing.producer.version == "1" {
              HistoricalRunsView(receipt: drawing.producer.originalJSON)
            }
            DrawingResultReviewView(library: sketches.library, drawing: ref, export: exportResult).id(ref)
            review(drawing)
          } else { Text("Select a drawing.").foregroundStyle(.secondary) }
        }.padding() }
      } }
      if let phase = model.redrawPhase {
        HStack {
          ProgressView().controlSize(.small)
          Text(phase == .verifyingAndGenerating ? "Verifying recipe and redrawing…" : "Saving redraw…")
          Button("Cancel") { model.cancelRedraw() }.accessibilityIdentifier("drawing.library.redraw.cancel")
        }
      } else if model.isBusy { ProgressView().controlSize(.small) }
      if let error = model.error { Text(error).foregroundStyle(.red) }
      else if let error = sketches.error { Text("Library unavailable: " + error).foregroundStyle(.red) }
    }.padding().frame(minWidth: detailOnly ? 420 : 760, minHeight: 500).accessibilityIdentifier("drawing.library.browser")
      .task(id: request) {
        let opening = request
        await model.restore(route, loadBrowseEntries: !detailOnly || browsedDrawing?.reference != opening.drawing,
          isStillCurrent: { request == opening })
      }
      .onChange(of: sketches.selected?.reference) { _, ref in if !detailOnly, let ref { route.drawing = ref } }
      .onDisappear {
        model.dismissComparison()
        model.cancelRedraw()
        strokeExportTask?.cancel()
        activePanel?.cancel(nil)
        if !embedded { model.close() }
        else {
          model.dismissEditor()
          if !detailOnly { model.dismissStrokeAuthoring() }
        }
      }
      .onChange(of: presentationPolicy.modalUnavailableReason) { _, reason in if reason != nil { activePanel?.cancel(nil) } }
  }
  private func chooseStrokeExport() async -> URL? {
    if let reason = presentationPolicy.modalUnavailableReason { model.report(reason); return nil }
    guard !Task.isCancelled, activePanel == nil else { return nil }
    let panel = NSSavePanel()
    panel.title = "Export Canonical Stroke"
    panel.nameFieldStringValue = "Drawing.stroke"
    if let type = UTType(filenameExtension: "stroke", conformingTo: .plainText) {
      panel.allowedContentTypes = [type]
    }
    activePanel = panel
    defer { activePanel = nil }
    guard await panel.begin() == .OK, !Task.isCancelled else { return nil }
    return panel.url
  }

  private func importPublication(result: Bool) async {
    if let reason = presentationPolicy.modalUnavailableReason { model.report(reason); return }
    let opening = route
    let panel = NSOpenPanel(); panel.title = result ? "Import Returned Result" : "Import Drawing"
    activePanel = panel; defer { activePanel = nil }
    panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
    guard await panel.begin() == .OK, let url = panel.url else { return }
    guard route == opening, !Task.isCancelled, !model.isClosed else { return }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    if result { await model.importResult(from: url, route: $route) }
    else { await model.importDrawings(from: url, route: $route) }
  }
  private func exportResult(_ reference: DrawingLibraryResultRef) async {
    if let reason = presentationPolicy.modalUnavailableReason { model.report(reason); return }
    let panel = NSSavePanel(); panel.title = "Export Returned Result"; panel.nameFieldStringValue = "Drawing-Result.zip"
    activePanel = panel; defer { activePanel = nil }
    guard await panel.begin() == .OK, let url = panel.url, !model.isClosed, !Task.isCancelled else { return }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    await model.exportResult(reference, to: url)
  }
  private func exportDrawing(_ ref: DrawingRef) async {
    if let reason = presentationPolicy.modalUnavailableReason { model.report(reason); return }
    let panel = NSSavePanel(); panel.title = "Export Drawing"; panel.nameFieldStringValue = "Drawing.drawingexchange"
    activePanel = panel; defer { activePanel = nil }
    guard await panel.begin() == .OK, let url = panel.url else { return }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    await model.exportDrawing(ref, to: url)
  }
}

private struct LibraryDrawingRevisionPreview: View {
  let drawing: Drawing
  let library: DrawingLibrary
  @State private var showsSource = false

  var body: some View {
    if drawing.capabilities.supported.contains(.preview) {
      if drawing.usesComparisonPreview {
        StudioPopulationCanvas(saved: drawing).frame(minWidth: 250, minHeight: 220)
        Text("Reference pen · Plotter checks the selected size and device in Prepare.")
          .font(.caption).foregroundStyle(.secondary)
      } else {
        let preview = PortraitPlanePreview.reference(drawing.program,
          physicalHeightMM: drawing.units.intendedPhysicalFieldMM?.height, appearance: drawing.referenceAppearance)
        PortraitPlaneProgramPreview(preview: preview).frame(minWidth: 250, minHeight: 220)
        Text(preview.inkDescription).font(.caption).foregroundStyle(.secondary)
      }
      StudioSavedPlotEstimate(drawing: drawing).id(drawing.reference)
      if PortraitLineEditModel.canShowSource(drawing) {
        DisclosureGroup("Source Photo Alignment", isExpanded: $showsSource) {
          if showsSource { DrawingSourceOverlayView(drawing: drawing, library: library).frame(minHeight: 220) }
        }
      } else if drawing.input != .none {
        Text("Verified source alignment unavailable").font(.caption).foregroundStyle(.secondary)
      }
    } else {
      Text("Preview unavailable for this drawing’s required features.")
        .foregroundStyle(.secondary).frame(minWidth: 250, minHeight: 220)
    }
  }
}

private struct LibraryDrawingRedrawControls: View {
  let drawing: Drawing
  let model: DrawingLibraryBrowserModel
  @Binding var route: DrawingLibraryRoute
  @State private var sizing: DrawingRedrawSizing?
  @State private var unavailable: String?
  @State private var height: Double?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let sizing {
        let size = height.flatMap { sizing.size(atHeight: $0) }
        HStack {
          TextField("Height (mm)", value: $height, format: .number)
            .accessibilityIdentifier("drawing.library.redraw.height")
          if let size {
            Text("Width: \(size.width, format: .number.precision(.fractionLength(0...2))) mm")
              .fixedSize()
          }
        }
        Button("Redraw at Size") {
          if let reference = drawing.reference, let size { model.redrawSelected(reference, at: size, route: $route) }
        }.disabled(size == nil).accessibilityIdentifier("drawing.library.redraw")
        Text("Generate artwork for the intended size. Plotter checks the actual target separately.")
          .font(.caption).foregroundStyle(.secondary)
        if !sizing.hasWidthEvidence {
          Text("No pen width is available for this redraw. Flow may generate the same stroke geometry.")
            .font(.caption).foregroundStyle(.secondary)
        }
      } else {
        Button("Redraw at Size") {}.disabled(true).accessibilityIdentifier("drawing.library.redraw")
        Text(unavailable ?? "Checking the retained Flow recipe…").font(.caption).foregroundStyle(.secondary)
      }
    }
    .task(id: route.drawing) {
      let reference = drawing.reference
      @MainActor func isCurrent() -> Bool {
        !Task.isCancelled && route.drawing == reference && model.sketches.selected?.reference == reference
      }
      guard isCurrent() else { return }
      do {
        let value = try await model.redrawSizing(for: drawing)
        guard isCurrent() else { return }
        sizing = value
        height = value.initialHeight
      } catch {
        if isCurrent() { unavailable = DrawingLibraryBrowserModel.redrawMessage(for: error) }
      }
    }
  }
}

private struct LibraryDrawingChildren: View {
  let library: DrawingLibrary
  let parent: DrawingRef
  let open: (DrawingRef) -> Void
  @State private var expanded = false
  @State private var entries: [DrawingLibraryEntry] = []
  @State private var cursor: DrawingLibraryCursor?
  @State private var isLoading = false
  @State private var error: String?

  var body: some View {
    DisclosureGroup("Child Drawings", isExpanded: $expanded) {
      if expanded {
        if entries.isEmpty && !isLoading && error == nil {
          Text("No child drawings.").foregroundStyle(.secondary)
        }
        ForEach(entries) { entry in
          Button(entry.title ?? "Drawing · \(entry.strokeCount) strokes") { open(entry.reference) }
            .buttonStyle(.link)
        }
        if cursor != nil { Button("Load More") { Task { await load(after: cursor) } }.disabled(isLoading) }
        if isLoading { ProgressView().controlSize(.small) }
        if let error { Text(error).foregroundStyle(.secondary) }
      }
    }.task(id: expanded) {
      if expanded { await load(after: nil) }
    }
  }

  private func load(after cursor: DrawingLibraryCursor?) async {
    isLoading = true
    defer { isLoading = false }
    do {
      let page = try await library.drawings(in: .children(parent), after: cursor)
      guard !Task.isCancelled, expanded else { return }
      entries = cursor == nil ? page.entries : entries + page.entries
      self.cursor = page.next
      error = nil
    } catch {
      if !Task.isCancelled, expanded { self.error = error.localizedDescription }
    }
  }
}

/// A read-only attribution from the imported producer receipt. Exact raw files
/// are indexed in the conversion crosswalk, outside the current Run authority.
private struct HistoricalRunsView: View {
  struct Receipt: Decodable {
    let historicalRuns: [Run]
    struct Run: Decodable, Identifiable {
      let runID: UUID
      let status: String?
      let dispatchPossible: Bool?
      let frontiers: Frontiers?
      let noInkConfirmation: Confirmation?
      var id: UUID { runID }
    }
    struct Frontiers: Decodable {
      let controllerCompletedStrokeCount: Int
      let inkVerifiedStrokeCount: Int
    }
    struct Confirmation: Decodable { let recordedAt: Date }
  }

  let receipt: Data
  var body: some View {
    if let value = try? JSONDecoder().decode(Receipt.self, from: receipt), !value.historicalRuns.isEmpty {
      DisclosureGroup("Historical plot runs (\(value.historicalRuns.count))") {
        ForEach(value.historicalRuns) { run in
          VStack(alignment: .leading) {
            Text(run.status ?? (run.dispatchPossible == true ? "Possible ink" : "Terminal status unavailable"))
            Text(run.runID.uuidString).font(.caption)
            if let counts = run.frontiers {
              Text("\(counts.controllerCompletedStrokeCount) controller-completed strokes, \(counts.inkVerifiedStrokeCount) ink-verified")
            }
            if run.noInkConfirmation != nil { Text("Operator confirmed no ink") }
          }.textSelection(.enabled)
        }
      }
    }
  }
}
