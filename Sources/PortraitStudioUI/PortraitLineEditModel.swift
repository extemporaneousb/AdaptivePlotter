import Foundation
import Observation
import PlotterModel
import PortraitCore
import PortraitLibrary
import DrawingLibrary

/// An in-memory artwork draft. Only Done retains a revision.
@Observable @MainActor
package final class PortraitLineEditModel: Identifiable {
  package let id = UUID()
  package let openingSelectionEpoch: UInt64
  package private(set) var isClosed = false
  package enum Tool: String, CaseIterable {
    case erase = "Click to Delete", lasso = "Select / Lasso", restore = "Restore"
    case add = "Add Stroke", move = "Move Selected", reshape = "Reshape Selected"

  }

  private struct PathChange {
    let id: StrokeID
    let before: Polyline<FieldSpace>?
    let after: Polyline<FieldSpace>?
  }

  private enum Operation {
    case membership(Set<StrokeID>, hide: Bool)
    case addition(LogicalStroke)
    case paths([PathChange])
    case stretch(Size2<FieldSpace>)

    var cost: Int {
      switch self {
      case .membership(let ids, _): ids.count
      case .addition(let stroke): stroke.path.points.count
      case .paths(let changes):
        changes.reduce(0) { $0 + 1 + ($1.before?.points.count ?? 0) + ($1.after?.points.count ?? 0) }
      case .stretch: 1
      }
    }
  }

  package let base: Drawing
  package private(set) var original: Drawing?
  // The full editing universe includes hidden strokes. Only individually
  // admitted snapshots may cross into the editor, overlay and save paths.
  private var workingProgram: DrawingProgram?
  private var draft: ArtistArtwork?
  private var originalArtwork: ArtistArtwork?
  private var restoreArtwork: ArtistArtwork?
  private var refusal: String?
  package var displayProgram: DrawingProgram? { draft?.program }
  package var canvasArtwork: ArtistArtwork? {
    guard !isClosed else { return nil }
    if showsOriginal { return originalArtwork }
    if refusal != nil { return nil }
    if tool == .restore, !showsPhoto, !restorable.isEmpty { return restoreArtwork ?? draft }
    return draft
  }
  var reviewIssue: String? {
    if showsOriginal { return originalArtwork == nil ? "The original cannot be drawn at this size." : nil }
    if let refusal { return canUndo ? "\(refusal) Undo this edit to continue." : refusal }
    if tool == .restore, !showsPhoto, !restorable.isEmpty, restoreArtwork == nil {
      return "The removed strokes cannot be drawn together with this edit. Undo the change to restore them."
    }
    return nil
  }
  package private(set) var isBusy = false
  package private(set) var savedDrawing: Drawing?
  package private(set) var draftCompilationCount = 0
  package var error: String?
  package var selection: Set<StrokeID> = []
  package var tool: Tool = .erase
  package var showsOriginal = false
  package var showsPhoto = false
  package var zoom = 1.0
  private let sketches: PortraitSketchCollection
  private let baseIDs: Set<StrokeID>
  private var universe: DrawingProgram?
  private var universeByID: [StrokeID: LogicalStroke] = [:]
  private var hidden: Set<StrokeID> = []
  private var additions: [LogicalStroke] = []
  private var paths: [StrokeID: Polyline<FieldSpace>] = [:]
  private var stretchTo: Size2<FieldSpace>?
  private var operations: [Operation] = []
  private var redoOperations: [Operation] = []
  private var historyCost = 0
  private var editID = UUID()
  private let parentIntentID = UUID()
  private let corpusCaptureStatus: PortraitCorpusCaptureStatus?
  @ObservationIgnored private var corpusAdmission: (edit: UUID, writer: StudioCorpusWriter?)?
  @ObservationIgnored private var outstandingIntentIDs = Set<UUID>()
  @ObservationIgnored private var supersededChildRelease: Task<Void, Never>?
  @ObservationIgnored private var saveSettlementWaiters: [CheckedContinuation<Void, Never>] = []

  package var library: DrawingLibrary { sketches.library }
  package init(base: Drawing, sketches: PortraitSketchCollection, corpusCaptureStatus: PortraitCorpusCaptureStatus? = nil) {
    self.base = base
    self.sketches = sketches
    self.corpusCaptureStatus = corpusCaptureStatus
    baseIDs = Set(base.program.strokes.map(\.id))
    openingSelectionEpoch = sketches.selectionEpoch
  }
  package func close() {
    guard !isClosed else { return }
    isClosed = true
    let intents = takeOutstandingIntents()
    guard !intents.isEmpty else { return }
    let settlement: Task<Void, Never>? = isBusy ? Task { await self.awaitSaveSettlement() } : nil
    sketches.discardRetentionPreparations(intents, after: settlement)
  }
  private func takeOutstandingIntents() -> Set<UUID> {
    let intents = outstandingIntentIDs; outstandingIntentIDs.removeAll(); return intents
  }
  private func awaitSaveSettlement() async {
    if isBusy { await withCheckedContinuation { saveSettlementWaiters.append($0) } }
  }
  private func didSettleSave() {
    isBusy = false
    let waiters = saveSettlementWaiters; saveSettlementWaiters = []
    for waiter in waiters { waiter.resume() }
  }
  package static func supports(_ drawing: Drawing) -> Bool {
    drawing.capabilities.supportsArtworkReview && drawing.capabilities.supported.contains(.edit)
  }
  package static func canShowSource(_ drawing: Drawing) -> Bool {
    guard drawing.reference != nil, drawing.capabilities.supportsArtworkReview,
      case .present = drawing.input else { return false }
    return true
  }

  // Source comparison always uses the actual visible subset, even while the
  // Restore tool has a separate, admitted proposal with ghost strokes.
  package var sourceArtwork: DrawingSourceArtwork? {
    guard !isClosed, let draft else { return nil }
    return .init(artwork: draft, basis: base.reference, basisDigest: base.programDigest, draftRevision: editID)
  }

  package var removed: Set<StrokeID> { hidden.intersection(baseIDs) }
  package var restorable: Set<StrokeID> { stretchTo == nil ? hidden : [] }
  package var remainingCount: Int {
    if stretchTo != nil { return base.program.strokes.count }
    return (universe?.strokes.count ?? base.program.strokes.count) + additions.count - hidden.count
  }
  package var canUndo: Bool { !operations.isEmpty && !isBusy && !isClosed && !sketches.isClosing }
  package var canRedo: Bool { !redoOperations.isEmpty && !isBusy && !isClosed && !sketches.isClosing }
  package var hasUnsavedChanges: Bool {
    guard original != nil else { return false }
    if let savedDrawing, let workingProgram {
      return savedDrawing.program.fieldExtent != workingProgram.fieldExtent || savedDrawing.program.strokes != visibleStrokes
    }
    return stretchTo != nil || hidden.intersection(baseIDs).count > 0
      || hidden.count != universeByID.count - baseIDs.count
      || additions.contains { !hidden.contains($0.id) } || paths.keys.contains { !hidden.contains($0) }
  }
  package var canSave: Bool { draft != nil && Self.supports(base) && remainingCount > 0 && !isBusy && !isClosed && !sketches.isClosing }
  package var editingUnavailableReason: String? {
    if isClosed || sketches.isClosing { return "The drawing editor is closing." }
    if isBusy { return "Saving this drawing…" }
    if !Self.supports(base) { return "Editing unavailable for this drawing’s required features." }
    if original == nil { return error == nil ? "Loading the exact retained drawing…" : nil }
    if showsOriginal || showsPhoto { return "The comparison is read-only." }
    if stretchTo != nil { return "Stretch is a separate revision. Save or undo it to continue editing paths." }
    return nil
  }
  package var canEdit: Bool { original != nil && editingUnavailableReason == nil }
  package var canStretch: Bool {
    canEdit && paths.isEmpty && additions.isEmpty && hidden.count == universeByID.count - baseIDs.count
      && hidden.isDisjoint(with: baseIDs)
  }
  package func returnToEditing() { showsOriginal = false; showsPhoto = false; selection = [] }

  package func load() async {
    guard !isClosed, original == nil else { return }
    guard Self.supports(base) else { error = "Editing unavailable for this drawing’s required features."; return }
    guard !Task.isCancelled, sketches.selectionEpoch == openingSelectionEpoch else { return }
    let program = base.membershipBasis?.program ?? base.program
    universe = program
    universeByID = Dictionary(uniqueKeysWithValues: program.strokes.map { ($0.id, $0) })
    hidden = Set(universeByID.keys).subtracting(baseIDs)
    workingProgram = program
    original = base
    do {
      draft = try ArtistArtwork(drawing: base)
      originalArtwork = draft
    } catch { refusal = error.localizedDescription }
    restoreArtwork = hidden.isEmpty ? draft : try? ArtistArtwork(program, units: base.units)
  }

  package func remove(_ ids: Set<StrokeID>) {
    guard canEdit, let workingProgram else { return }
    let changes = Set(workingProgram.strokes.lazy.map(\.id).filter { ids.contains($0) }).subtracting(hidden)
    if !changes.isEmpty { commit(.membership(changes, hide: true)) }
  }

  package func restore(_ ids: Set<StrokeID>) {
    guard canEdit else { return }
    let changes = hidden.intersection(ids)
    if !changes.isEmpty { commit(.membership(changes, hide: false)) }
  }

  package func addStroke(points: [Point2<FieldSpace>]) {
    guard canEdit, let workingProgram, let style = workingProgram.strokes.first?.style else { return }
    do {
      let path = try Polyline(points: points)
      let ordering: UInt32
      if let last = workingProgram.strokes.last, last.ordering < UInt32.max {
        ordering = last.ordering + 1
      } else {
        // Existing IDs keep their exact ordering. A historical program may
        // already use UInt32.max, so fill its first unused value.
        ordering = UInt32(workingProgram.strokes.enumerated().first {
          $0.element.ordering != UInt32($0.offset)
        }?.offset ?? workingProgram.strokes.count)
      }
      commit(.addition(.init(id: StrokeID(), path: path, style: style, ordering: ordering)))
    } catch {
      self.error = "Draw a stroke with two distinct points inside the page."
    }
  }

  package func reshapeSelected(points: [Point2<FieldSpace>]) {
    guard canEdit, selection.count == 1, let id = selection.first, !hidden.contains(id),
      let stroke = workingProgram?.strokes.first(where: { $0.id == id }) else { return }
    do {
      let path = try Polyline(points: points)
      if let change = pathChange(for: stroke, replacing: path) { commit(.paths([change])) }
    } catch {
      self.error = "Draw a replacement with two distinct points inside the page."
    }
  }

  package func moveSelected(by displacement: Vector2<FieldSpace>) {
    guard canEdit, !selection.isEmpty, let workingProgram, displacement.dx != 0 || displacement.dy != 0 else { return }
    do {
      let changes = try workingProgram.strokes.compactMap { stroke -> PathChange? in
        guard selection.contains(stroke.id), !hidden.contains(stroke.id) else { return nil }
        let path = try Polyline<FieldSpace>(points: stroke.path.points.map {
          try Point2<FieldSpace>(x: $0.x + displacement.dx, y: $0.y + displacement.dy)
        })
        return pathChange(for: stroke, replacing: path)
      }
      if !changes.isEmpty { commit(.paths(changes)) }
    } catch {
      self.error = "The selected strokes could not be moved inside the page."
    }
  }

  package func stretch(widthFactor: Double, heightFactor: Double) {
    guard canStretch else { return }
    do {
      let extent = try Size2<FieldSpace>(width: base.program.fieldExtent.width * widthFactor,
        height: base.program.fieldExtent.height * heightFactor)
      if extent != base.program.fieldExtent { commit(.stretch(extent)) }
    } catch {
      self.error = "Enter positive stretch dimensions within the supported range."
    }
  }

  private func pathChange(for stroke: LogicalStroke, replacing path: Polyline<FieldSpace>) -> PathChange? {
    guard path != stroke.path else { return nil }
    let original = universeByID[stroke.id] ?? additions.first(where: { $0.id == stroke.id })
    return PathChange(id: stroke.id, before: paths[stroke.id], after: path == original?.path ? nil : path)
  }

  private func apply(_ operation: Operation, forward: Bool) {
    switch operation {
    case .membership(let ids, let hide):
      if hide == forward { hidden.formUnion(ids) } else { hidden.subtract(ids) }
      selection.subtract(ids)
    case .addition(let stroke):
      if forward { additions.append(stroke) }
      else { additions.removeLast(); selection.remove(stroke.id) }
    case .paths(let changes):
      for change in changes { paths[change.id] = forward ? change.after : change.before }
    case .stretch(let extent):
      stretchTo = forward ? extent : nil
    }
  }

  private func refreshGeometry(after operation: Operation, id: UUID) throws {
    guard let universe else { return }
    if case .membership = operation { return }
    if let stretchTo {
      workingProgram = try DrawingArtworkRevision.stretch(base.program, to: stretchTo, id: ProgramID(id))
    } else if paths.isEmpty && additions.isEmpty {
      workingProgram = universe
      return
    } else {
      let strokes = (universe.strokes + additions).map { stroke in
        guard let path = paths[stroke.id] else { return stroke }
        return LogicalStroke(id: stroke.id, path: path, style: stroke.style, semanticRole: stroke.semanticRole, ordering: stroke.ordering)
      }
      guard strokes.count <= DrawingExchangeLimits.maximumStrokes,
        strokes.reduce(0, { $0 + $1.path.points.count }) <= DrawingExchangeLimits.maximumPoints
      else { throw DrawingExchangeError.limit("Artwork draft") }
      workingProgram = try ArtistHost.compileForReview(.init(id: ProgramID(id), fieldExtent: universe.fieldExtent,
        strokes: strokes, source: universe.source))
    }
    draftCompilationCount += 1
  }

  /// Recheck once per edit, including mask-only changes. A refused edit
  /// remains undoable, but its old preview and save permission expire now.
  private func review(id: UUID, geometryChanged: Bool) {
    draft = nil
    refusal = nil
    guard let workingProgram else { return }
    do {
      try base.capabilities.requireArtworkReview()
      if remainingCount > 0 {
        if stretchTo == nil, paths.isEmpty, additions.isEmpty,
          hidden.count == universeByID.count - baseIDs.count, hidden.isDisjoint(with: baseIDs) {
          draft = try originalArtwork ?? ArtistArtwork(drawing: base)
        } else {
          let visible: DrawingProgram
          if stretchTo != nil || (hidden.isEmpty && workingProgram.id == ProgramID(id)) {
            visible = workingProgram
          } else {
            visible = try ArtistHost.compileForReview(.init(id: ProgramID(id), fieldExtent: workingProgram.fieldExtent,
              strokes: visibleStrokes, source: workingProgram.source))
            draftCompilationCount += 1
          }
          draft = try ArtistArtwork(visible, units: base.units)
        }
      }
    } catch { refusal = error.localizedDescription }

    if restorable.isEmpty { restoreArtwork = draft }
    else if geometryChanged {
      restoreArtwork = try? ArtistArtwork(workingProgram, units: base.units)
    }
  }

  private func transition(_ operation: Operation, forward: Bool) -> Bool {
    let id = UUID()
    let priorSelection = selection
    let previousHash = workingProgram?.contentHash
    apply(operation, forward: forward)
    do {
      try refreshGeometry(after: operation, id: id)
      review(id: id, geometryChanged: workingProgram?.contentHash != previousHash)
      if outstandingIntentIDs.remove(editID) != nil {
        supersededChildRelease = sketches.discardRetentionPreparations([editID], after: supersededChildRelease)
      }
      editID = id
      error = nil
      return true
    } catch {
      apply(operation, forward: !forward)
      selection = priorSelection
      self.error = "The edit could not be compiled. Keep strokes inside the page and within the drawing limits."
      return false
    }
  }

  private func commit(_ operation: Operation) {
    guard transition(operation, forward: true) else { return }
    historyCost -= redoOperations.reduce(0) { $0 + $1.cost }
    redoOperations.removeAll()
    operations.append(operation)
    historyCost += operation.cost
    while operations.count > 1 && (operations.count > 128 || historyCost > 2 * DrawingExchangeLimits.maximumPoints) {
      historyCost -= operations.removeFirst().cost
    }
  }

  package func undo() {
    guard canUndo, let operation = operations.last, transition(operation, forward: false) else { return }
    operations.removeLast(); redoOperations.append(operation); selection = []
  }

  package func redo() {
    guard canRedo, let operation = redoOperations.last, transition(operation, forward: true) else { return }
    redoOperations.removeLast(); operations.append(operation); selection = []
  }

  private var visibleStrokes: [LogicalStroke] {
    workingProgram?.strokes.filter { stretchTo != nil || !hidden.contains($0.id) } ?? []
  }

  private func editForSave() throws -> PortraitSketchCollection.StrokeEdit {
    guard let program = draft?.program else { throw DrawingExchangeError.noChange }
    if stretchTo != nil { return .artwork(.stretch, program) }
    if program.strokes.contains(where: { paths[$0.id] != nil || universeByID[$0.id] == nil }) {
      return .artwork(.paths, program)
    }
    return .membership(program.strokes.map(\.id))
  }

  package func drainSupersededPreparations() async {
    await supersededChildRelease?.value
  }

  @discardableResult package func save() async -> Bool {
    guard canSave else { return false }
    guard sketches.selectionEpoch == openingSelectionEpoch else {
      error = "The selection changed. Reopen the drawing to edit it."
      return false
    }
    if let corpusCaptureStatus, corpusAdmission?.edit != editID {
      let writer = StudioCorpusWriter.begin(library, status: corpusCaptureStatus)
      corpusAdmission = (editID, writer)
    }
    isBusy = true; defer { didSettleSave() }
    await drainSupersededPreparations()
    guard !isClosed, !sketches.isClosing, !Task.isCancelled,
      sketches.selectionEpoch == openingSelectionEpoch else { return false }
    outstandingIntentIDs.formUnion([parentIntentID, editID])
    do {
      let edit = try editForSave()
      let saved = try await sketches.saveStrokeEdit(base: base, edit: edit,
        parentIntentID: parentIntentID, editIntentID: editID)
      let obsolete = takeOutstandingIntents()
      if !obsolete.isEmpty { await sketches.discardRetentionPreparations(obsolete).value }
      if let corpus = corpusAdmission?.writer, saved.program != base.program,
        case .present(let parent) = saved.parent, base.reference == nil || base.reference == parent,
        let basis = try? await library.drawing(parent), basis.program == base.program {
        await corpus.recordCorrection(id: editID, basis: basis, child: saved)
      }
      guard !isClosed, !sketches.isClosing, !Task.isCancelled,
        sketches.selectionEpoch == openingSelectionEpoch else { return false }
      savedDrawing = saved; error = nil
      return true
    } catch {
      if !isClosed, !Task.isCancelled { self.error = error.localizedDescription }
      return false
    }
  }
}
