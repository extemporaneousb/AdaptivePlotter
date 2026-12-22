import Foundation
import DrawingLibrary
import PlotterModel
import PortraitCore
import PortraitLibrary
import PortraitStudioUI
import Testing

@Suite("DX08 editor transaction and lifetime", .serialized)
@MainActor
struct DrawingEditLifetimeTests {
  @Test("A source-free retained 77-stroke drawing edits independently and reopens an immutable child")
  func seventySevenStrokes() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let template = try DrawingEditFixture.value(), style = try #require(template.program.strokes.first?.style)
    var strokes: [LogicalStroke] = []
    for index in 0..<77 {
      let y = Double(index + 1)
      let start = try Point2<FieldSpace>(x: 10, y: y)
      let end = try Point2<FieldSpace>(x: 90, y: y)
      let path = try Polyline<FieldSpace>(points: [start, end])
      strokes.append(LogicalStroke(id: StrokeID(), path: path, style: style, ordering: UInt32(index)))
    }
    let program = try DrawingProgram(id: ProgramID(), fieldExtent: .init(width: 100, height: 100),
      strokes: strokes, source: template.program.source)
    let sourceFree = try Drawing(program: program, input: .none, parent: .none, producer: template.producer)
    let retained = try await library.retain(sourceFree, reason: "77-stroke test fixture")
    let base = try await library.drawing(retained.reference), originalJSON = base.producer.originalJSON
    let sketches = PortraitSketchCollection(library: library); try sketches.selectLoaded(base)
    let editor = PortraitLineEditModel(base: base, sketches: sketches); await editor.load()
    #expect(editor.canEdit && editor.remainingCount == 77)
    editor.showsOriginal = true; #expect(!editor.canEdit && editor.editingUnavailableReason != nil)
    editor.returnToEditing(); editor.remove([strokes[12].id]); #expect(editor.remainingCount == 76)
    editor.undo(); #expect(editor.remainingCount == 77)
    editor.redo(); #expect(editor.remainingCount == 76)
    editor.restore([strokes[12].id]); #expect(editor.remainingCount == 77)
    editor.undo(); #expect(editor.remainingCount == 76)
    #expect(await editor.save())
    let child = try #require(editor.savedDrawing), ref = try #require(child.reference)
    #expect(child.parent == SourceLink<DrawingRef>.present(retained.reference))
    #expect(child.input == SourceLink<ImageInputRef>.none)
    #expect(child.program.strokes == strokes.filter { $0.id != strokes[12].id })
    #expect(child.producer.id == "adaptiveplotter.stroke-membership")
    #expect(try await library.drawing(retained.reference).producer.originalJSON == originalJSON)
    #expect(try await library.drawing(retained.reference).program == program)
    await sketches.shutdown(); await library.closeLibrary()
    let reopened = DrawingLibrary(directoryURL: root)
    #expect(try await reopened.drawing(ref).program.strokes == child.program.strokes)
    #expect(try await reopened.drawing(retained.reference).program.strokes.count == 77)
    await reopened.closeLibrary()
  }

  @Test("Opening, modifying and cancelling a temporary draft writes nothing")
  func cancelIsWriteFree() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let sketches = PortraitSketchCollection(library: library)
    let base = try DrawingEditFixture.value()
    sketches.selectTemporary(base)
    let editor = PortraitLineEditModel(base: base, sketches: sketches)
    await editor.load()
    editor.remove([try #require(base.program.strokes.first).id])
    #expect(editor.hasUnsavedChanges)
    editor.close()
    #expect(editor.isClosed && editor.savedDrawing == nil)
    #expect(!FileManager.default.fileExists(atPath: root.path))
    #expect(await editor.save() == false)
    #expect(!FileManager.default.fileExists(atPath: root.path))
    await sketches.shutdown(); await library.closeLibrary()
  }

  @Test("Explicit unchanged completion retains the base once and never invents a membership child")
  func unchangedCompletion() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let sketches = PortraitSketchCollection(library: library)
    let base = try DrawingEditFixture.value()
    sketches.selectTemporary(base)
    let first = PortraitLineEditModel(base: base, sketches: sketches)
    await first.load(); #expect(first.canSave)
    #expect(await first.save())
    let saved = try #require(first.savedDrawing), ref = try #require(saved.reference)
    #expect(saved.parent == .none && saved.program == base.program)
    try sketches.selectLoaded(saved)
    let second = PortraitLineEditModel(base: saved, sketches: sketches)
    await second.load(); #expect(await second.save())
    #expect(second.savedDrawing?.reference == ref)
    #expect(try await library.drawings().entries.map(\.reference) == [ref])
    await sketches.shutdown(); await library.closeLibrary()
  }

  @Test("Editor retries the same failed atomic parent-child intent without duplicate revisions",
    arguments: [LibraryExchangeCatalogBoundary.beforeSQLCommit, .afterSQLCommit], [false, true])
  func stableIntentRetry(boundary: LibraryExchangeCatalogBoundary, artwork: Bool) async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root); try await library.open()
    let sketches = PortraitSketchCollection(library: library)
    let base = try DrawingEditFixture.value()
    sketches.selectTemporary(base)
    let editor = PortraitLineEditModel(base: base, sketches: sketches)
    await editor.load()
    editor.remove([try #require(base.program.strokes.first).id])
    if artwork { editor.addStroke(points: try [.init(x: 7, y: 20), .init(x: 18, y: 27)]) }
    let reviewed = try #require(editor.displayProgram)
    let compilationCount = editor.draftCompilationCount
    try await library.editFault(boundary)
    #expect(await editor.save() == false)
    #expect(editor.savedDrawing == nil)
    #expect(try await library.drawings().entries.count == (boundary == .beforeSQLCommit ? 0 : 2))
    try await library.editFault(nil)
    try await library.recover()
    let recovered = try await library.drawings().entries.map(\.reference)
    #expect(recovered.count == 2)
    #expect(await editor.save())
    let child = try #require(editor.savedDrawing)
    #expect(recovered.contains(try #require(child.reference)))
    #expect(Set(try await library.drawings().entries.map(\.reference)) == Set(recovered))
    #expect(Array(child.program.strokes.prefix(2)) == Array(base.program.strokes.dropFirst()))
    #expect(child.program.strokes.count == (artwork ? 3 : 2))
    #expect(child.program == reviewed)
    #expect(editor.draftCompilationCount == compilationCount)
    #expect(await editor.save())
    #expect(Set(try await library.drawings().entries.map(\.reference)) == Set(recovered))
    await sketches.shutdown(); await library.closeLibrary()
  }

  @Test("Cancelled or superseded failed edit intents release temporary ownership before another save", arguments: ["cancel", "change"])
  func failedDraftCleanup(mode: String) async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root); try await library.open()
    let sketches = PortraitSketchCollection(library: library)
    let base = try DrawingEditFixture.value(); sketches.selectTemporary(base)
    let ids = base.program.strokes.map(\.id)
    let editor = PortraitLineEditModel(base: base, sketches: sketches)
    await editor.load(); editor.remove([ids[0]])
    try await library.editFault(.beforeSQLCommit)
    #expect(await editor.save() == false)
    let pending = await library.pendingEditResources()
    #expect(pending.count == 2 && !pending.roots.isEmpty)
    try await library.editFault(nil)
    if mode == "cancel" {
      editor.close()
      await sketches.shutdown()
      #expect(await library.pendingEditResources().count == 0)
      for url in pending.roots { #expect(!FileManager.default.fileExists(atPath: url.path)) }
      // Durable publication recovery remains the Common owner's responsibility.
      try await library.recover()
      let reopened = PortraitSketchCollection(library: library)
      reopened.selectTemporary(base)
      let next = PortraitLineEditModel(base: base, sketches: reopened)
      await next.load(); next.remove([ids[1]])
      #expect(await next.save())
      #expect(next.savedDrawing?.program.strokes == base.program.strokes.filter { $0.id != ids[1] })
      next.close(); await reopened.shutdown()
    } else {
      editor.selection = [ids[1]]
      editor.moveSelected(by: try .init(dx: -1000, dy: 0))
      await editor.drainSupersededPreparations()
      let unchanged = await library.pendingEditResources()
      #expect(editor.error != nil && unchanged.count == 2 && Set(unchanged.roots) == Set(pending.roots))

      editor.remove([ids[1]])
      await editor.drainSupersededPreparations()
      let remaining = await library.pendingEditResources()
      let retiredRoots = Set(pending.roots).subtracting(remaining.roots)
      #expect(remaining.count == 1 && remaining.roots.count == 1 && retiredRoots.count == 1)
      for url in retiredRoots { #expect(!FileManager.default.fileExists(atPath: url.path)) }
      #expect(remaining.roots.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
      #expect(editor.savedDrawing == nil)
      #expect(await editor.save())
      #expect(editor.savedDrawing?.program.strokes == [base.program.strokes[2]])
      editor.close(); await sketches.shutdown()
    }
    #expect(await library.pendingEditResources().count == 0)
    for url in pending.roots { #expect(!FileManager.default.fileExists(atPath: url.path)) }
    await library.closeLibrary()
  }

  @Test("Collection save uses stable intent and never changes the current selection")
  func collectionSaveAuthority() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let sketches = PortraitSketchCollection(library: library)
    let base = try DrawingEditFixture.value(), other = try DrawingEditFixture.value()
    sketches.selectTemporary(other)
    let selection = sketches.selectionID, epoch = sketches.selectionEpoch
    let parentIntent = UUID(), editIntent = UUID()
    let kept = Array(base.program.strokes.dropFirst().map(\.id))
    let saved = try await sketches.saveStrokeEdit(base: base, keptStrokeIDs: kept, parentIntentID: parentIntent, editIntentID: editIntent)
    let retried = try await sketches.saveStrokeEdit(base: base, keptStrokeIDs: kept, parentIntentID: parentIntent, editIntentID: editIntent)
    #expect(saved.reference == retried.reference)
    #expect(saved.program.strokes == Array(base.program.strokes.dropFirst()))
    #expect(sketches.selectionID == selection && sketches.selectionEpoch == epoch && sketches.selected?.program == other.program)
    #expect(try await library.drawings().entries.count == 2)
    await #expect(throws: (any Error).self) {
      try await sketches.saveStrokeEdit(base: base, keptStrokeIDs: [base.program.strokes[0].id], parentIntentID: parentIntent, editIntentID: editIntent)
    }
    #expect(try await library.drawings().entries.count == 2)
    await sketches.shutdown(); await library.closeLibrary()
  }

  @Test("A held save cannot replace a dismissed or same-geometry switched selection",
    arguments: ["dismiss", "switch"], [false, true])
  func staleSaveCompletion(mode: String, artwork: Bool) async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let value = try DrawingEditFixture.value()
    let a = try await library.retain(value, reason: "first"), b = try await library.retain(value, reason: "second")
    let first = try await library.drawing(a.reference), second = try await library.drawing(b.reference)
    #expect(first.program == second.program && first.reference != second.reference)
    let sketches = PortraitSketchCollection(library: library)
    try sketches.selectLoaded(first)
    let editor = PortraitLineEditModel(base: first, sketches: sketches)
    await editor.load()
    editor.remove([try #require(first.program.strokes.first).id])
    if artwork { editor.addStroke(points: try [.init(x: 7, y: 20), .init(x: 18, y: 27)]) }
    let gate = DrawingEditCommitGate(); try await library.editGate(gate)
    let saving = Task { await editor.save() }
    defer { gate.release() }
    #expect(await gate.waitUntilHeld())
    if mode == "dismiss" { editor.close() } else { try sketches.selectLoaded(second) }
    let expected = mode == "dismiss" ? a.reference : b.reference
    gate.release(); _ = await saving.value
    #expect(editor.savedDrawing == nil)
    #expect(sketches.selected?.reference == expected)
    let refs = try await library.drawings().entries.map(\.reference)
    #expect(refs.count == 3)
    var children: [Drawing] = []
    for ref in refs {
      let drawing = try await library.drawing(ref)
      if case .present = drawing.parent { children.append(drawing) }
    }
    #expect(children.count == 1 && children.first?.parent == .present(a.reference))
    let child = try #require(children.first)
    #expect(Array(child.program.strokes.prefix(2)) == Array(first.program.strokes.dropFirst()))
    #expect(child.program.strokes.count == (artwork ? 3 : 2))
    await sketches.shutdown(); await library.closeLibrary()
  }

  @Test("Collection shutdown drains admitted save and exact reload before closing its borrowed Library")
  func shutdownDrainsSave() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root); try await library.open()
    let sketches = PortraitSketchCollection(library: library)
    let base = try DrawingEditFixture.value(); sketches.selectTemporary(base)
    let editor = PortraitLineEditModel(base: base, sketches: sketches)
    await editor.load(); editor.remove([try #require(base.program.strokes.first).id])
    let gate = DrawingEditCommitGate(); try await library.editGate(gate)
    let saving = Task { await editor.save() }
    defer { gate.release() }
    #expect(await gate.waitUntilHeld())
    var didClose = false
    let closing = Task { await sketches.shutdown(); await library.closeLibrary(); didClose = true }
    while !sketches.isClosing { await Task.yield() }
    #expect(!didClose && !editor.canEdit)
    gate.release(); _ = await saving.value; await closing.value
    #expect(didClose && editor.savedDrawing == nil)
    let readonly = DrawingLibrary(directoryURL: root)
    #expect(try await readonly.drawings().entries.count == 2)
    await readonly.closeLibrary()
  }
}
