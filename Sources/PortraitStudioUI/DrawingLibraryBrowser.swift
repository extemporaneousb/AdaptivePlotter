import AppKit
import Foundation
import Observation
import DrawingLibrary
import PlotterModel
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

/// Source selection and requested physical dimensions for a future artist host.
@MainActor
package struct DrawingRedrawAtSizeRequest {
  package let drawing: DrawingRef
  package let input: FrozenImageInputRecord
  package let intendedSize: Size2<MachineSpace>
  fileprivate let current: @MainActor () -> Bool
  package var isCurrent: Bool { current() }
}
package typealias DrawingBrowserRedraw = @MainActor (DrawingRedrawAtSizeRequest) async -> String?

@Observable @MainActor
package final class DrawingLibraryBrowserModel {
  package let sketches: PortraitSketchCollection
  package private(set) var editor: PortraitLineEditModel?
  package private(set) var strokeDraft: StrokeAuthoringDraft?
  package private(set) var isBusy = false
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
  package init(sketches: PortraitSketchCollection) { self.sketches = sketches }
  private func current(_ revision: UInt64) -> Bool { !isClosed && !sketches.isClosing && revision == requestRevision }
  package func load() async {
    guard !isClosed else { return }
    await sketches.load()
    if !isClosed { error = sketches.error }
  }
  package func restore(_ route: DrawingLibraryRoute, loadBrowseEntries: Bool = true, isStillCurrent: @escaping @MainActor () -> Bool = { true }) async {
    guard !isClosed, !sketches.isClosing, !Task.isCancelled, isStillCurrent() else { return }
    let selected = route.drawing
    requestRevision &+= 1; let revision = requestRevision
    selectionTask?.cancel(); dismissEditor(); dismissStrokeAuthoring(); sketches.clearSelection(); sketches.invalidateBrowse()
    isBusy = true
    defer { if current(revision) { isBusy = false } }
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
    let draft = PortraitLineEditModel(base: drawing, sketches: sketches)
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
    isClosed = true; requestRevision &+= 1
    selectionTask?.cancel(); dismissEditor(); dismissStrokeAuthoring(); isBusy = false
  }
  package var canSendSelected: Bool {
    !isClosed && !isBusy && !sketches.isClosing && editor == nil && strokeDraft == nil && !sketches.isLoading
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
  package func redrawSelected(at size: Size2<MachineSpace>, using handoff: DrawingBrowserRedraw) async {
    guard !isClosed, !isBusy, !sketches.isClosing, editor == nil, strokeDraft == nil,
      let drawing = sketches.selected, let ref = drawing.reference,
      PortraitLineEditModel.canShowSource(drawing), case .present(let inputRef) = drawing.input else { return }
    requestRevision &+= 1
    let revision = requestRevision
    let epoch = sketches.selectionEpoch
    let isCurrent: @MainActor () -> Bool = { [weak self] in
      guard let self else { return false }
      return self.current(revision) && self.sketches.selectionEpoch == epoch && !Task.isCancelled
    }
    isBusy = true
    defer { if current(revision) { isBusy = false } }
    do {
      let input = try await sketches.library.input(inputRef)
      guard isCurrent() else { return }
      _ = try DrawingSourceProjection(drawing: drawing, input: input)
      let failure = await handoff(.init(drawing: ref, input: input, intendedSize: size, current: isCurrent))
      if isCurrent() { error = failure }
    } catch {
      if isCurrent() { self.error = error.localizedDescription }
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
    do {
      let mounted = try await sketches.library.mountResult(from: url)
      let result = try await sketches.library.result(mounted.reference)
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
    guard !isClosed, !isBusy, !sketches.isClosing, editor == nil, strokeDraft == nil else { return nil }
    requestRevision &+= 1
    let draft = StrokeAuthoringDraft()
    strokeDraft = draft
    error = nil
    return draft
  }

  package func dismissStrokeAuthoring() {
    let task = strokeTask
    task?.cancel()
    if let draft = strokeDraft, draft.submitted != nil {
      sketches.discardRetentionPreparations([draft.intentID], after: task)
    }
    strokeTask = nil
    strokeDraft = nil
  }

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
    draft.isBusy = true
    draft.error = nil
    draft.diagnostic = nil
    let task = Task {
      defer { draft.isBusy = false }
      guard current() else { return }
      do {
        let drawing: Drawing
        if let submitted = draft.submitted {
          drawing = submitted
        } else {
          drawing = try await StrokeAuthoring.compile(text: draft.text, exactBytes: draft.exactBytes, id: draft.programID)
        }
        guard current() else { return }
        draft.submitted = drawing
        let retained = try await sketches.retainAuthoredStroke(drawing, intent: .init(id: draft.intentID))
        draft.submitted = nil
        guard current(), let reference = retained.reference else { return }
        strokeTask = nil
        strokeDraft = nil
        var destination = route.wrappedValue
        destination.showDrawing(reference)
        route.wrappedValue = destination
        await restore(destination, isStillCurrent: { route.wrappedValue == destination })
      } catch let diagnostic as StrokeDiagnostic {
        if current() { draft.diagnostic = diagnostic }
      } catch {
        if current() { draft.error = error.localizedDescription }
      }
    }
    strokeTask = task
    return task
  }

  package func exportStroke(_ reference: DrawingRef, route: Binding<DrawingLibraryRoute>,
    choose: @MainActor () async -> URL?) async {
    guard !isClosed, !isBusy, !sketches.isClosing, editor == nil, strokeDraft == nil,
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
  private let redraw: DrawingBrowserRedraw?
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
  private let browsedDrawing: DrawingLibraryEntry?
  private struct Request: Equatable { let scope: DrawingLibraryScopeKey; let drawing: DrawingRef? }
  private var request: Request { .init(scope: route.scopeKey, drawing: detailOnly ? route.drawing : nil) }
  @State private var model: DrawingLibraryBrowserModel
  package init(sketches: PortraitSketchCollection, close: @escaping () -> Void, handoff: DrawingBrowserHandoff? = nil,
    route: Binding<DrawingLibraryRoute> = .constant(.init()), openStudio: @escaping (PhotoRef) async -> String? = { _ in nil },
    review: @escaping (Drawing) -> AnyView = { _ in AnyView(EmptyView()) },
    model: DrawingLibraryBrowserModel? = nil, embedded: Bool = false, detailOnly: Bool = false, browsedDrawing: DrawingLibraryEntry? = nil,
    redraw: DrawingBrowserRedraw? = nil) {
    self.sketches = sketches; self.close = close; self.handoff = handoff; self.redraw = redraw
    _route = route; self.openStudio = openStudio; self.review = review
    self.embedded = embedded; self.detailOnly = detailOnly; self.browsedDrawing = browsedDrawing
    _model = State(initialValue: model ?? DrawingLibraryBrowserModel(sketches: sketches))
  }
  package var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if !detailOnly {
      HStack {
        Text(embedded ? "Photos and retained drawings" : "Library").font(.title2)
        Picker("Collection", selection: showsPhotos) { Text("Photos").tag(true); Text("Drawings").tag(false) }
          .pickerStyle(.segmented).frame(width: 200).disabled(model.strokeDraft != nil)
        if route.activeCollection == .children {
          Button("All Drawings") { sketches.clearSelection(); route.collection = .drawings; route.branchParent = nil; route.photo = nil; route.input = nil; route.drawing = nil }
            .disabled(model.strokeDraft != nil)
        }
        Spacer()
        Button("Author Stroke") { model.beginStrokeAuthoring() }
          .accessibilityIdentifier("drawing.library.stroke.author")
          .disabled(model.isBusy || model.editor != nil || model.strokeDraft != nil)
        Button("Import Drawing", systemImage: "square.and.arrow.down") { Task { await importPublication(result: false) } }
          .accessibilityIdentifier("drawing.library.import").disabled(model.isBusy || model.strokeDraft != nil)
        Button("Import Result", systemImage: "tray.and.arrow.down") { Task { await importPublication(result: true) } }
          .accessibilityIdentifier("drawing.library.importResult").disabled(model.isBusy || model.strokeDraft != nil)
        if !embedded { Button("Close") { model.close(); close() }
          .keyboardShortcut(.escape, modifiers: presentationPolicy.modalUnavailableReason == nil ? [] : [.command])
          .accessibilityIdentifier("drawing.library.close") }
      }
      }
      if let draft = model.strokeDraft, !detailOnly {
        StrokeAuthoringView(draft: draft, openFile: {
          model.openStrokeFile(draft, route: $route, choose: { await chooseStrokeURL(saving: false) })
        }, save: {
          model.saveStroke(draft, route: $route)
        }, cancel: { model.dismissStrokeAuthoring(); activePanel?.cancel(nil) })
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
                LibraryDrawingRedrawControls(eligible: PortraitLineEditModel.canShowSource(drawing),
                  nominalSize: drawing.units.intendedPhysicalFieldMM, redraw: redraw.map { handoff in
                    { size in await model.redrawSelected(at: size, using: handoff) }
                  }).id(ref)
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
                    await model.exportStroke(ref, route: $route, choose: { await chooseStrokeURL(saving: true) })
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
      if model.isBusy { ProgressView().controlSize(.small) }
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
  private func chooseStrokeURL(saving: Bool) async -> URL? {
    if let reason = presentationPolicy.modalUnavailableReason { model.report(reason); return nil }
    guard !Task.isCancelled, activePanel == nil else { return nil }
    let panel: NSSavePanel
    if saving {
      let save = NSSavePanel()
      save.title = "Export Canonical Stroke"
      save.nameFieldStringValue = "Drawing.stroke"
      panel = save
    } else {
      let open = NSOpenPanel()
      open.title = "Open Stroke Source"
      open.canChooseFiles = true
      open.canChooseDirectories = false
      open.allowsMultipleSelection = false
      panel = open
    }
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
      let preview = PortraitPlanePreview.reference(drawing.program,
        physicalHeightMM: drawing.units.intendedPhysicalFieldMM?.height,
        appearance: drawing.units.nominalPenWidthMM == nil ? .unknown : nil)
      PortraitPlaneProgramPreview(preview: preview).frame(minWidth: 250, minHeight: 220)
      Text(preview.inkDescription).font(.caption).foregroundStyle(.secondary)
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
  let eligible: Bool
  let redraw: (@MainActor (Size2<MachineSpace>) async -> Void)?
  @State private var width: Double
  @State private var height: Double

  init(eligible: Bool, nominalSize: Size2<FieldSpace>?, redraw: (@MainActor (Size2<MachineSpace>) async -> Void)?) {
    self.eligible = eligible
    self.redraw = redraw
    _width = State(initialValue: nominalSize?.width ?? 0)
    _height = State(initialValue: nominalSize?.height ?? 0)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let redraw, eligible {
        HStack {
          TextField("Width (mm)", value: $width, format: .number)
          TextField("Height (mm)", value: $height, format: .number)
        }
        let size = try? Size2<MachineSpace>(width: width, height: height)
        Button("Redraw at Size") { if let size { Task { await redraw(size) } } }.disabled(size == nil)
        Text("Use the retained crop to generate new artwork for these dimensions.")
          .font(.caption).foregroundStyle(.secondary)
      } else {
        Button("Redraw at Size") {}.disabled(true)
        Text(eligible ? "Requires an artist that accepts the requested size." : "Exact retained photo crop unavailable.")
          .font(.caption).foregroundStyle(.secondary)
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
