import AppKit
import Foundation
import DrawingLibrary
import PlotterModel
import PlotterTestSupport
import PortraitArtists
import PortraitCore
import PortraitLibrary
import PortraitStudioUI
import SwiftUI
import Testing
@testable import PortraitStudio

@Suite("DX08 shared Drawing browser authority", .serialized)
@MainActor
struct DrawingBrowserTests {
  @Test("Equal geometry remains two exact rows and an edit parents the selected occurrence")
  func exactOccurrenceSelection() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let value = try DrawingEditFixture.value()
    let first = try await library.retain(value, title: "A", reason: "save")
    let second = try await library.retain(value, title: "B", reason: "save")
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel(sketches: sketches)
    await sketches.load()
    #expect(Set(sketches.entries.map(\.reference)) == Set([first.reference, second.reference]))
    await browser.select(second.reference).value
    #expect(sketches.selectionID == .retained(second.reference))
    let editor = try #require(browser.beginEdit())
    #expect(editor.base.reference == second.reference)
    await editor.load(); editor.remove([try #require(value.program.strokes.first).id])
    #expect(await editor.save())
    let child = try #require(editor.savedDrawing)
    #expect(child.parent == .present(second.reference))
    #expect(browser.finishEdit(editor))
    #expect(sketches.selected?.reference == child.reference)
    #expect(browser.editor == nil)
    #expect(!browser.finishEdit(editor))
    #expect(try await library.drawings().entries.count == 3)
    browser.close(); await sketches.shutdown(); await library.closeLibrary()
  }

  @Test("The photo-scoped Drawing detail restores exact saved revisions without browsing or changing the photo selection")
  func exactPhotoDetailRoute() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let authoring = PortraitAuthoringModel(directory: root, library: library)
    await authoring.open()
    let bytes = FlowAuthoringFixture.image(4)
    await authoring.addPhoto(data: bytes, title: "Photo A")
    let photo = try #require(authoring.currentPhotoRef)
    authoring.population.options = .init(cropToFace: false, removeBackground: false)
    await authoring.generatePopulation(seed: 47)
    let member = try #require(authoring.population.members.max(by: { $0.lines.count < $1.lines.count }))
    let original = try #require(await authoring.savePopulationMember(member.id))
    let saved = try await library.drawing(original)
    try #require(saved.program.strokes.count > 1)
    let child = try saved.applying(.remove([saved.program.strokes[0].id]), to: original, programID: ProgramID())
    let pruned = try await library.retain(child, reason: "committed-edit").reference
    try #require(original != pruned)
    let prunedValue = try await library.drawing(pruned)
    #expect(prunedValue.parent == .present(original))
    let baseline = try await library.recordRevision()
    let matching = try await library.drawings(in: .photo(photo)).entries.map(\.reference)
    #expect(matching.contains(original) && matching.contains(pruned))
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel(sketches: sketches)
    var route = DrawingLibraryRoute()
    for reference in [original, pruned, original] {
      route.showDrawing(reference, forPhoto: photo)
      await browser.restore(DrawingLibraryRoute.restored(route.encoded), loadBrowseEntries: false)
      #expect(sketches.selected?.reference == reference)
      #expect(sketches.entries.isEmpty)
      #expect(try await library.recordRevision() == baseline)
      #expect(authoring.currentPhotoRef == photo)
    }
    route.showDrawing(pruned, forPhoto: photo)
    let parentRoute = try await route.resolvingParent(original, in: library)
    #expect(parentRoute.photo == photo && parentRoute.drawing == original)
    let unrelated = try await library.retain(DrawingEditFixture.value(), reason: "Unrelated parent route fixture")
    let unscoped = try await route.resolvingParent(unrelated.reference, in: library)
    #expect(unscoped.photo == nil && unscoped.drawing == unrelated.reference)
    browser.close()
    #expect(await authoring.shutdown()); await sketches.shutdown(); await library.closeLibrary()
  }

  @Test("Dismissal and a later equal-geometry selection refuse stale editor completion")
  func staleEditorAdoption() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let value = try DrawingEditFixture.value()
    let first = try await library.retain(value, reason: "A"), second = try await library.retain(value, reason: "B")
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel(sketches: sketches)
    await browser.select(first.reference).value
    let editor = try #require(browser.beginEdit())
    await editor.load(); editor.remove([try #require(value.program.strokes.first).id])
    #expect(await editor.save())
    await browser.select(second.reference).value
    #expect(!browser.finishEdit(editor))
    #expect(sketches.selected?.reference == second.reference)
    let next = try #require(browser.beginEdit()); await next.load()
    let count = try await library.drawings().entries.count
    browser.dismissEditor()
    #expect(next.isClosed && browser.editor == nil)
    #expect(!browser.finishEdit(next))
    #expect(try await library.drawings().entries.count == count)
    browser.close(); await sketches.shutdown(); await library.closeLibrary()
  }

  @Test("Unsupported Drawing-own features refuse edit and handoff while intrinsic source uncertainty remains editable")
  func capabilityBoundary() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("library"))
    let own = try await DrawingEditFixture.imported(in: library, directory: root, unsupportedOwn: true)
    let source = try await DrawingEditFixture.imported(in: library, directory: root, uncertainSource: true)
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel(sketches: sketches)
    await browser.select(own.drawing.reference).value
    #expect(browser.beginEdit() == nil && browser.makeHandoffRequest() == nil)
    await browser.select(source.drawing.reference).value
    #expect(!source.drawing.capabilities.sourceSemanticsSupported)
    #expect(browser.beginEdit() != nil)
    browser.dismissEditor()
    #expect(browser.makeHandoffRequest() != nil)
    browser.close(); await sketches.shutdown(); await library.closeLibrary()
  }

  @Test("Handoff token allows its own exact selection publication and rejects a different occurrence")
  func handoffToken() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let value = try DrawingEditFixture.value()
    let first = try await library.retain(value, reason: "A"), second = try await library.retain(value, reason: "B")
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel(sketches: sketches)
    await browser.select(first.reference).value
    let request = try #require(browser.makeHandoffRequest())
    #expect(request.isCurrent && request.drawing.reference == first.reference)
    var sent = false
    await browser.sendSelected { drawing, token in
      #expect(token.isCurrent && drawing.reference == first.reference)
      let epoch = sketches.selectionEpoch
      do { try sketches.selectLoaded(drawing) } catch { return error.localizedDescription }
      #expect(sketches.selectionEpoch > epoch)
      #expect(token.isCurrent)
      sent = true
      return nil
    }
    #expect(sent && browser.error == nil)
    let afterSend = try #require(browser.makeHandoffRequest())
    #expect(afterSend.isCurrent)
    await browser.select(second.reference).value
    #expect(!afterSend.isCurrent && !request.isCurrent)
    let next = try #require(browser.makeHandoffRequest())
    browser.close()
    #expect(!next.isCurrent)
    await sketches.shutdown(); await library.closeLibrary()
  }

  @Test("Browser metadata refresh never retains viewed geometry and leaves exact selection authority shared")
  func metadataBrowse() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let value = try DrawingEditFixture.value()
    let first = try await library.retain(value, title: "Before", reason: "save")
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel(sketches: sketches)
    await sketches.load(); await browser.select(first.reference).value
    let selected = sketches.selectionID
    try await sketches.rename(first.reference, title: "After")
    #expect(sketches.selectionID == selected && sketches.entries.first?.title == "After")
    #expect(try await library.drawings().entries.count == 1)
    let artwork = root.appendingPathComponent("objects"), held = root.appendingPathComponent("held")
    try FileManager.default.moveItem(at: artwork, to: held)
    await sketches.load()
    #expect(sketches.entries.first?.title == "After" && sketches.error == nil)
    try FileManager.default.moveItem(at: held, to: artwork)
    browser.close(); await sketches.shutdown(); await library.closeLibrary()
  }
  private func descendants(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap { descendants($0) }
  }
  private func action(_ identifier: String, label: String, in window: NSWindow) -> HostedAccessibility? {
    let buttons = HostedAccessibility.tree(window).filter { $0.accessibilityRole() == .button }
    return buttons.first { $0.accessibilityIdentifier() == identifier }
      ?? buttons.first { $0.accessibilityLabel() == label || ($0.object as? NSButton)?.title == label }
  }
  private func enabled(_ element: HostedAccessibility) -> Bool {
    if let control = element.object as? NSControl { return control.isEnabled }
    return element.isAccessibilityEnabled()
  }
  private func actionDiagnostics(_ window: NSWindow) -> String {
    HostedAccessibility.tree(window).filter { $0.accessibilityRole() == .button }.prefix(40).map {
      "id=\($0.accessibilityIdentifier() ?? "nil") label=\($0.accessibilityLabel() ?? ($0.object as? NSButton)?.title ?? "nil") enabled=\(enabled($0))"
    }.joined(separator: "; ")
  }
  private func press(_ identifier: String, label: String, in window: NSWindow) throws {
    let target = try #require(action(identifier, label: label, in: window), "Missing \(identifier). Actions: \(actionDiagnostics(window))")
    try #require(enabled(target), "Disabled \(identifier). Actions: \(actionDiagnostics(window))")
    try #require(target.accessibilityPerformPress(), "Press refused: \(identifier)")
  }
  private func pumpNativeUI() {
    _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.005))
  }
  private func waitForUI(_ predicate: () -> Bool) async -> Bool {
    for _ in 0..<400 {
      if predicate() { return true }
      await Task.yield(); pumpNativeUI()
    }
    return predicate()
  }
  private func settleHostedView(_ view: NSView) async {
    for _ in 0..<8 {
      view.window?.layoutIfNeeded(); view.layoutSubtreeIfNeeded()
      view.window?.displayIfNeeded(); view.displayIfNeeded()
      try? await Task.sleep(for: .milliseconds(50))
    }
    view.layoutSubtreeIfNeeded(); view.window?.displayIfNeeded(); view.displayIfNeeded()
  }
  private func eraseFirstLine(_ canvas: PortraitLineEditorNSView) throws {
    let artwork = try #require(canvas.model?.canvasArtwork)
    let geometry = PortraitLineSelectionGeometry(artwork: artwork, size: canvas.bounds.size)
    let line = try #require(geometry.lines.first)
    let start = try #require(line.points.first), end = try #require(line.points.last)
    let point = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
    func event(_ type: NSEvent.EventType) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
        timestamp: 0, windowNumber: canvas.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    canvas.mouseDown(with: try event(.leftMouseDown)); canvas.mouseUp(with: try event(.leftMouseUp))
  }

  @Test("AX-capable host: actual standalone inline Edit, native canvas, Done and Cancel workflow",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_NATIVE_AX_CHECK"] == "1"))
  func standaloneNativeEditorRoute() async throws {
    _ = NSApplication.shared
    HostedAccessibility.enable()
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let acquisition = PortraitStudioModel(library: library)
    let authoring = PortraitAuthoringModel(directory: root, library: library)
    let delegate = PortraitStudioApplicationDelegate()
    let base = try await acquisition.sketches.retain(DrawingEditFixture.value(), reason: "save")
    let baseRef = try #require(base.reference)
    var navigation = DrawingLibraryRoute()
    navigation.collection = .drawings; navigation.drawing = baseRef
    // Inspect/host the real browser property, not the main window body: this
    // performs no camera discovery, application launch or default-store access.
    let standalone = PortraitStudioAuthoringWindow(authoring: authoring, acquisition: acquisition, library: library, delegate: delegate,
      route: Binding(get: { navigation }, set: { navigation = $0 }))
    let shared = standalone.drawingBrowser
    #expect(shared.sketches === acquisition.sketches && shared.handoff != nil)
    #expect(acquisition.sketches.selected == nil)
    let host = NSHostingController(rootView: shared.frame(width: 960, height: 700))
    host.sizingOptions = []
    let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: 960, height: 700),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua)
    window.backgroundColor = .windowBackgroundColor; window.contentViewController = host
    window.setContentSize(.init(width: 960, height: 700))
    defer {
      if let sheet = window.attachedSheet { window.endSheet(sheet); sheet.close() }
      window.orderOut(nil); window.contentViewController = nil; window.close()
    }
    window.orderFront(nil)
    await settleHostedView(host.view)
    do {
      try #require(await waitForUI {
        acquisition.sketches.scope == .all && !acquisition.sketches.isLoading && acquisition.sketches.selected?.reference == baseRef
      })
      try #require(await waitForUI { self.action("drawing.library.edit", label: "Edit", in: window).map(self.enabled) == true },
        "Edit unavailable. Actions: \(actionDiagnostics(window))")
      try press("drawing.library.edit", label: "Edit", in: window)
      #expect(window.attachedSheet == nil)
      let sheet = window
      if let content = sheet.contentView { await settleHostedView(content) }
      try #require(await waitForUI {
        guard let view = sheet.contentView else { return false }
        return self.descendants(view).compactMap { $0 as? PortraitLineEditorNSView }.contains { $0.model?.canEdit == true }
      })
      let sheetContent = try #require(sheet.contentView)
      let canvas = try #require(descendants(sheetContent).compactMap { $0 as? PortraitLineEditorNSView }.first)
      try eraseFirstLine(canvas)
      #expect(canvas.model?.removed.count == 1)
      try #require(await waitForUI { self.action("drawing.membershipEditor.done", label: "Done", in: sheet).map(self.enabled) == true },
        "Done unavailable. Actions: \(actionDiagnostics(sheet))")
      try press("drawing.membershipEditor.done", label: "Done", in: sheet)
      try #require(await waitForUI {
        guard let current = acquisition.sketches.selected?.reference else { return false }
        return window.attachedSheet == nil && current != baseRef &&
          self.action("drawing.library.edit", label: "Edit", in: window).map(self.enabled) == true
      }, "The retained child did not become editable after Done.")
      let child = try #require(acquisition.sketches.selected)
      #expect(child.parent == .present(baseRef))
      #expect(child.program.strokes == Array(base.program.strokes.dropFirst()))
      let count = try await library.drawings().entries.count
      #expect(count == 2)
      // The Library read above can yield to a refresh of the selection.
      // Wait until the exact child is editable, and press that same control.
      var editChild: HostedAccessibility?
      try #require(await waitForUI {
        guard !acquisition.sketches.isLoading, acquisition.sketches.selected?.reference == child.reference,
          let control = self.action("drawing.library.edit", label: "Edit", in: window),
          self.enabled(control) else { return false }
        editChild = control
        return true
      }, "Child unavailable after refresh. Actions: \(actionDiagnostics(window))")
      try #require(editChild?.accessibilityPerformPress() == true)
      #expect(window.attachedSheet == nil)
      let cancelledSheet = window
      if let content = cancelledSheet.contentView { await settleHostedView(content) }
      try #require(await waitForUI { self.action("drawing.membershipEditor.cancel", label: "Cancel", in: cancelledSheet).map(self.enabled) == true },
        "Cancel unavailable. Actions: \(actionDiagnostics(cancelledSheet))")
      try press("drawing.membershipEditor.cancel", label: "Cancel", in: cancelledSheet)
      try #require(await waitForUI {
        window.attachedSheet == nil && self.action("drawing.library.edit", label: "Edit", in: window).map(self.enabled) == true
      })
      #expect(acquisition.sketches.selected?.reference == child.reference)
      #expect(try await library.drawings().entries.count == count)
      window.orderOut(nil); window.contentViewController = nil
      _ = await authoring.shutdown(); await acquisition.shutdown(); await library.closeLibrary()
    } catch {
      window.orderOut(nil); window.contentViewController = nil
      _ = await authoring.shutdown(); await acquisition.shutdown(); await library.closeLibrary()
      throw error
    }
  }

  @Test("Standalone production constructors and native canvas integrate with model save/adoption without AX button or sheet claims")
  func standaloneNativeCanvasModelIntegration() async throws {
    _ = NSApplication.shared
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let acquisition = PortraitStudioModel(library: library)
    let authoring = PortraitAuthoringModel(directory: root, library: library)
    let base = try await acquisition.sketches.retain(DrawingEditFixture.value(), reason: "save")
    let baseRef = try #require(base.reference)
    var navigation = DrawingLibraryRoute()
    navigation.collection = .drawings; navigation.drawing = baseRef
    let standalone = PortraitStudioAuthoringWindow(authoring: authoring, acquisition: acquisition, library: library,
      delegate: PortraitStudioApplicationDelegate(), route: Binding(get: { navigation }, set: { navigation = $0 }))
    let shared = standalone.drawingBrowser
    #expect(shared.sketches === acquisition.sketches && shared.handoff != nil)
    #expect(shared.sketches.selected == nil)
    let browserHost = NSHostingController(rootView: shared.frame(width: 960, height: 700))
    browserHost.sizingOptions = []
    let browserWindow = NSWindow(contentRect: .init(x: -10000, y: -10000, width: 960, height: 700),
      styleMask: [.borderless], backing: .buffered, defer: false)
    browserWindow.isReleasedWhenClosed = false; browserWindow.contentViewController = browserHost
    browserWindow.setContentSize(.init(width: 960, height: 700)); browserWindow.orderFront(nil)
    defer { browserWindow.orderOut(nil); browserWindow.contentViewController = nil; browserWindow.close() }
    let browser = DrawingLibraryBrowserModel(sketches: shared.sketches)
    var editorWindow: NSWindow?
    defer {
      editorWindow?.orderOut(nil); editorWindow?.contentViewController = nil; editorWindow?.close()
    }
    do {
      await settleHostedView(browserHost.view)
      #expect(browserHost.view.bounds.width > 0 && browserHost.view.bounds.height > 0)
      try #require(await waitForUI {
        shared.sketches.scope == .all && !shared.sketches.isLoading && shared.sketches.selected?.reference == baseRef
      }, "The actual hosted browser must restore this fixture's exact global Drawing before editing.")
      let editor = try #require(browser.beginEdit())
      #expect(editor.base.reference == baseRef)
      await editor.load()
      // This is the same production constructor used by the inline browser editor.
      // Save/adoption below deliberately use the real models, not AX controls.
      let editorView = DrawingMembershipEditor(model: editor, completion: { _ = browser.finishEdit(editor) },
        cancel: { browser.dismissEditor() })
      let editorHost = NSHostingController(rootView: editorView.frame(width: 900, height: 650))
      editorHost.sizingOptions = []
      let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: 900, height: 650),
        styleMask: [.borderless], backing: .buffered, defer: false)
      editorWindow = window; window.isReleasedWhenClosed = false; window.contentViewController = editorHost
      window.setContentSize(.init(width: 900, height: 650)); window.orderFront(nil)
      await settleHostedView(editorHost.view)
      try #require(await waitForUI {
        self.descendants(editorHost.view).compactMap { $0 as? PortraitLineEditorNSView }.contains { $0.model?.canEdit == true }
      })
      let canvas = try #require(descendants(editorHost.view).compactMap { $0 as? PortraitLineEditorNSView }.first)
      #expect(canvas.model === editor && canvas.program == base.program)
      #expect(canvas.bounds.width > 0 && canvas.bounds.height > 0)
      let frame = canvas.convert(canvas.bounds, to: editorHost.view)
      #expect(editorHost.view.bounds.insetBy(dx: -1, dy: -1).contains(frame))
      try eraseFirstLine(canvas)
      let firstStroke = try #require(base.program.strokes.first)
      #expect(editor.removed == [firstStroke.id])
      #expect(await editor.save())
      let saved = try #require(editor.savedDrawing)
      #expect(browser.finishEdit(editor))
      #expect(shared.sketches.selected?.reference == saved.reference)
      #expect(saved.parent == .present(baseRef) && saved.program.strokes == Array(base.program.strokes.dropFirst()))
      let count = try await library.drawings().entries.count
      #expect(count == 2)
      let cancelled = try #require(browser.beginEdit()); await cancelled.load()
      cancelled.remove([try #require(saved.program.strokes.first).id])
      #expect(cancelled.hasUnsavedChanges)
      browser.dismissEditor()
      #expect(cancelled.isClosed && browser.editor == nil)
      #expect(shared.sketches.selected?.reference == saved.reference)
      #expect(try await library.drawings().entries.count == count)
      try #require(await waitForUI { navigation.drawing == saved.reference })
      let reopened = DrawingLibraryBrowserModel(sketches: shared.sketches)
      await reopened.restore(DrawingLibraryRoute.restored(navigation.encoded))
      #expect(reopened.error == nil && shared.sketches.selected?.reference == saved.reference)
      #expect(navigation.activeCollection == .drawings && navigation.drawing == saved.reference)
      reopened.close()
      browser.close()
      window.orderOut(nil); window.contentViewController = nil
      browserWindow.orderOut(nil); browserWindow.contentViewController = nil
      _ = await authoring.shutdown(); await acquisition.shutdown(); await library.closeLibrary()
      let reopenedLibrary = DrawingLibrary(directoryURL: root)
      let restoredChild = try await reopenedLibrary.drawing(try #require(saved.reference))
      #expect(restoredChild.reference == saved.reference && restoredChild.parent == .present(baseRef))
      #expect(restoredChild.program == saved.program)
      await reopenedLibrary.closeLibrary()
    } catch {
      browser.close()
      editorWindow?.orderOut(nil); editorWindow?.contentViewController = nil
      browserWindow.orderOut(nil); browserWindow.contentViewController = nil
      _ = await authoring.shutdown(); await acquisition.shutdown(); await library.closeLibrary()
      throw error
    }
  }

}
