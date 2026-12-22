import AppKit
import Foundation
import DrawingLibrary
import PlotterModel
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing
import ImageIO

@Suite("Drawing stable whole-line editing", .serialized)
@MainActor
struct PortraitLineEditTests {
  @Test("Picking chooses the closest visible polyline; lasso includes crossing segments, not just vertices")
  func geometry() throws {
    let program = try Self.program()
    let geometry = PortraitLineSelectionGeometry(artwork: try ArtistArtwork(program), size: .init(width: 420, height: 420))
    let a = geometry.lines[0], b = geometry.lines[2]
    let midpoint = CGPoint(x: (a.points[0].x+a.points[1].x)/2, y: a.points[0].y)
    #expect(geometry.hit(midpoint, excluding: [], tolerance: 0.1) == a.id)
    #expect(geometry.hit(midpoint, excluding: [a.id], tolerance: 0.1) == nil)
    let small = [CGPoint(x: midpoint.x-10,y: midpoint.y-2), CGPoint(x: midpoint.x+10,y: midpoint.y-2),
      CGPoint(x: midpoint.x+10,y: midpoint.y+2), CGPoint(x: midpoint.x-10,y: midpoint.y+2)]
    #expect(geometry.lasso(small, excluding: []) == [a.id])
    #expect(geometry.lasso(small, excluding: [a.id]).isEmpty)
    #expect(!geometry.lasso(small, excluding: []).contains(b.id))
    #expect(geometry.lasso(Array(small.prefix(2)), excluding: []).isEmpty)
    let enlarged = PortraitLineSelectionGeometry(artwork: try ArtistArtwork(program), size: .init(width: 840, height: 840))
    #expect(enlarged.hit(enlarged.lines[0].points[0], excluding: []) == a.id)
  }

  @Test("Export PNG orientation agrees with y-up authored paths and the editor")
  func previewOrientation() throws {
    let png = try PortraitDrawingPreview.referencePNG(Self.program())
    let imageSource = try #require(CGImageSourceCreateWithData(png as CFData,nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(imageSource,0,nil))
    let data = try #require(image.dataProvider?.data)
    let bytes = try #require(CFDataGetBytePtr(data))
    func luminance(x: Double,y: Double) -> UInt8 {
      let inset = PortraitDrawingPreview.comparisonInset
      let side = Double(PortraitDrawingPreview.comparisonSide) - inset * 2
      let offset = Int(inset + y * side) * image.bytesPerRow + Int(inset + x * side) * 4
      return min(bytes[offset],bytes[offset+1],bytes[offset+2])
    }
    // Only the upper-right diagonal passes (80,80). Its vertical mirror is empty.
    #expect(luminance(x: 0.8,y: 0.2) < 100)
    #expect(luminance(x: 0.8,y: 0.8) > 240)
  }

  @Test("Native canvas routes click, lasso, Delete and focused undo without taking text shortcuts")
  func nativeEvents() async throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitLineEditModel(base: try Self.drawing(),
      sketches: PortraitSketchCollection(library: DrawingLibrary(directoryURL: directory)))
    await model.load()
    let program = try #require(model.original?.program)
    let window = NSWindow(contentRect: .init(x: -10000,y: -10000,width: 440,height: 440),
      styleMask: [.borderless],backing: .buffered,defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let canvas = PortraitLineEditorNSView(frame: .init(x: 0,y: 0,width: 420,height: 420))
    window.contentView?.addSubview(canvas)
    canvas.model = model; canvas.editingEnabled = true
    let geometry = PortraitLineSelectionGeometry(artwork: try ArtistArtwork(program),size: canvas.bounds.size)
    let line = geometry.lines[0]
    let center = CGPoint(x: (line.points[0].x+line.points[1].x)/2,y: line.points[0].y)
    func mouse(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point,to: nil),modifierFlags: [],
        timestamp: 0,windowNumber: window.windowNumber,context: nil,eventNumber: 0,clickCount: 1,pressure: 1))
    }
    func key(_ code: UInt16, _ text: String, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
      try #require(NSEvent.keyEvent(with: .keyDown,location: .zero,modifierFlags: flags,timestamp: 0,
        windowNumber: window.windowNumber,context: nil,characters: text,charactersIgnoringModifiers: text,isARepeat: false,keyCode: code))
    }
    canvas.mouseDown(with: try mouse(.leftMouseDown,center)); canvas.mouseUp(with: try mouse(.leftMouseUp,center))
    #expect(model.removed == [line.id])
    #expect(window.firstResponder === canvas)
    #expect(canvas.performKeyEquivalent(with: try key(6,"z",.command)))
    #expect(model.removed.isEmpty)
    #expect(canvas.performKeyEquivalent(with: try key(6,"z",[.command,.shift])))
    #expect(model.removed == [line.id]); model.undo()
    canvas.tool = .lasso; model.tool = .lasso
    let polygon = [CGPoint(x:center.x-10,y:center.y-2),CGPoint(x:center.x+10,y:center.y-2),
      CGPoint(x:center.x+10,y:center.y+2),CGPoint(x:center.x-10,y:center.y+2)]
    canvas.mouseDown(with: try mouse(.leftMouseDown,polygon[0]))
    for point in polygon.dropFirst() { canvas.mouseDragged(with: try mouse(.leftMouseDragged,point)) }
    canvas.mouseUp(with: try mouse(.leftMouseUp,polygon[0]))
    #expect(model.selection == [line.id])
    canvas.keyDown(with: try key(51,"\u{7f}")); #expect(model.removed == [line.id])
    canvas.tool = .restore; model.tool = .restore
    canvas.mouseDown(with: try mouse(.leftMouseDown,center)); canvas.mouseUp(with: try mouse(.leftMouseUp,center))
    #expect(model.removed.isEmpty)
    model.undo(); #expect(model.removed == [line.id]); model.redo(); #expect(model.removed.isEmpty)
    canvas.tool = .lasso; model.tool = .lasso
    let field = NSTextView(frame: .init(x: 0,y: 420,width: 100,height: 20))
    window.contentView?.addSubview(field); #expect(window.makeFirstResponder(field))
    #expect(!canvas.performKeyEquivalent(with: try key(6,"z",.command)))
    canvas.selected = [line.id]
    let bitmap = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
    canvas.cacheDisplay(in: canvas.bounds,to: bitmap)
    let png = try #require(bitmap.representation(using: .png,properties: [:]))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try png.write(to: directory.appendingPathComponent("canvas.png"))
  }

  @Test("Native add and reshape use the current field transform and cancel on resize or letterbox entry")
  func artworkGestures() async throws {
    _ = NSApplication.shared
    let library = DrawingLibrary(directoryURL: DrawingEditFixture.root())
    let base = try DrawingEditFixture.value()
    let editor = PortraitLineEditModel(base: base, sketches: PortraitSketchCollection(library: library))
    await editor.load()
    let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: 640, height: 480),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let canvas = PortraitLineEditorNSView(frame: .init(x: 0, y: 0, width: 560, height: 360))
    window.contentView?.addSubview(canvas)
    canvas.model = editor
    canvas.editingEnabled = true
    canvas.tool = .add
    func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    let geometry = PortraitLineSelectionGeometry(artwork: try ArtistArtwork(drawing: base), size: canvas.bounds.size)
    let transform = try #require(geometry.transform)
    let start = CGPoint(x: transform.rect.midX - 10, y: transform.rect.midY - 10)
    let end = CGPoint(x: transform.rect.midX + 10, y: transform.rect.midY + 20)
    canvas.mouseDown(with: try event(.leftMouseDown, at: start))
    canvas.mouseDragged(with: try event(.leftMouseDragged, at: CGPoint(x: 1, y: 1)))
    canvas.mouseUp(with: try event(.leftMouseUp, at: end))
    #expect(editor.draftCompilationCount == 0)
    canvas.mouseDown(with: try event(.leftMouseDown, at: start))
    canvas.setFrameSize(.init(width: 600, height: 400))
    canvas.mouseUp(with: try event(.leftMouseUp, at: end))
    #expect(editor.draftCompilationCount == 0)
    #expect(canvas.geometryBuildCount == 2)

    let resized = try #require(PortraitLineSelectionGeometry(artwork: try ArtistArtwork(drawing: base), size: canvas.bounds.size).transform)
    canvas.mouseDown(with: try event(.leftMouseDown, at: start))
    canvas.mouseUp(with: try event(.leftMouseUp, at: end))
    #expect(editor.draftCompilationCount == 1)
    let added = try #require(editor.displayProgram?.strokes.last)
    #expect(added.path.points == [resized.inverse(start), resized.inverse(end)].compactMap { $0 })
    #expect(canvas.geometryBuildCount == 2)

    editor.selection = [added.id]; canvas.selected = editor.selection
    canvas.tool = .reshape; canvas.canReshape = true
    let replacement = CGPoint(x: end.x, y: start.y)
    canvas.mouseDown(with: try event(.leftMouseDown, at: start))
    canvas.mouseDragged(with: try event(.leftMouseDragged, at: end))
    canvas.mouseUp(with: try event(.leftMouseUp, at: replacement))
    #expect(editor.draftCompilationCount == 2 && canvas.geometryBuildCount == 3)
    let changed = try #require(editor.displayProgram?.strokes.last)
    #expect(changed.id == added.id && changed.style == added.style && changed.ordering == added.ordering)
    #expect(changed.path.points == [start, end, replacement].compactMap { resized.inverse($0) })
    editor.undo(); #expect(editor.displayProgram?.strokes.last == added)
    editor.redo(); #expect(editor.displayProgram?.strokes.last == changed)
    #expect(try await library.drawings().entries.isEmpty)
    await library.closeLibrary()
  }

  @Test("A refused pen path cannot replace the last checked artwork or enter the undo stack")
  func rejectedDraft() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let base = try Self.drawing()
    let model = PortraitLineEditModel(base: base, sketches: PortraitSketchCollection(library: library))
    await model.load()
    let canvas = PortraitLineEditorNSView(frame: .init(x: 0, y: 0, width: 300, height: 300))
    canvas.model = model
    #expect(canvas.program == base.program && model.canSave)
    model.addStroke(points: try [.init(x: 10, y: 10), .init(x: 10.1, y: 10)])
    #expect(model.error?.contains("Edit rejected") == true)
    #expect(!model.hasUnsavedChanges && !model.canUndo && !model.canRedo)
    #expect(canvas.program == base.program && model.sourceArtwork?.artwork.program == base.program)
    model.remove([base.program.strokes[0].id])
    model.undo()
    #expect(model.canRedo && model.error == nil)
    model.addStroke(points: try [.init(x: 10, y: 10), .init(x: 10.1, y: 10)])
    #expect(model.canRedo && canvas.program == base.program)
    model.redo()
    #expect(model.removed == [base.program.strokes[0].id])
    #expect(try await library.drawings().entries.isEmpty)
    await library.closeLibrary()
  }

  @Test("Restore cannot paint a hidden duplicate or publish it alongside an admitted replacement")
  func restoreProposal() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let base = try Self.drawing()
    let editor = PortraitLineEditModel(base: base, sketches: PortraitSketchCollection(library: library))
    await editor.load()
    let hidden = base.program.strokes[0]
    editor.remove([hidden.id])
    editor.addStroke(points: hidden.path.points)
    let visible = try #require(editor.displayProgram)
    #expect(!visible.strokes.contains { $0.id == hidden.id })
    editor.tool = .restore
    #expect(editor.reviewIssue != nil && editor.canvasArtwork?.program == visible)
    #expect(editor.sourceArtwork?.artwork.program == visible)
    editor.restore([hidden.id])
    #expect(editor.error?.contains("Edit rejected") == true)
    #expect(editor.canvasArtwork?.program == visible && editor.canSave)
    let corrected = try #require(editor.displayProgram)
    #expect(corrected.strokes == visible.strokes)
    #expect(await editor.save())
    #expect(editor.savedDrawing?.program == corrected)
    await library.closeLibrary()
  }

  @Test("Photo alignment and archive masks admit the exact visible subset at its retained scale")
  func overlayAdmission() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let data = FlowAuthoringFixture.image(4)
    let ref = try await StudioPhotoStore(library: library).addPhoto(data: data, title: "Overlay")
    let photo = try await library.photo(ref)
    let crop = try await PortraitAuthoringRenderer().preparedCrop(photo: photo, data: data,
      options: .init(cropToFace: false, removeBackground: false), displayedRaster: nil)
    let base = try Self.drawing()
    let style = base.program.strokes[0].style
    var builder = StrokeDocumentBuilder(id: ProgramID(), fieldExtent: crop.field, source: base.program.source)
    try builder.appendStroke([.init(x: 10, y: 20), .init(x: 40, y: 20)], style: style)
    let hidden = try builder.appendStroke([.init(x: 10, y: 21), .init(x: 40, y: 21)], style: style)
    let program = try StrokeCompiler.compile(builder.document())
    #expect(try ArtistArtwork(program).geometry.paths.count == 2)
    let units = try DrawingUnits(nominalPenWidthMM: 0.4,
      intendedPhysicalFieldMM: .init(width: 0.4 * crop.field.width, height: 0.4 * crop.field.height))
    let drawing = try Drawing(program: program, input: .present(crop.frozen.reference), parent: .none,
      producer: base.producer, units: units)
    let saved = try await library.retain(drawing, reason: "overlay", closure: .init(input: crop.frozen))
    let selected = try await library.drawing(saved.reference)
    let input = try await library.input(crop.frozen.reference)
    #expect(throws: ArtistArtwork.Refusal.clearance) { try DrawingSourceOverlay(drawing: selected, input: input) }
    let editor = PortraitLineEditModel(base: selected, sketches: PortraitSketchCollection(library: library))
    await editor.load()
    #expect(editor.canvasArtwork == nil && !editor.canSave)
    editor.remove([hidden])
    let checked = try #require(editor.sourceArtwork)
    let overlay = try DrawingSourceOverlay(drawing: selected, input: input, draft: checked)
    #expect(overlay.artwork.paths.map(\.id) == [program.strokes[0].id])
    #expect(checked.artwork.geometry.paths.first?.width == 1)
    #expect(try checked.artwork.referencePNG() == PortraitDrawingPreview.png(selected, removed: [1]))
    #expect(throws: DrawingExchangeError.mismatchedParent) {
      try DrawingSourceOverlay(drawing: drawing, input: input, draft: checked)
    }
    editor.undo()
    #expect(editor.sourceArtwork == nil && !editor.canSave)
    await library.closeLibrary()
  }

  @Test("Artwork revisions compose membership, stable replacements and additions through cold DX reopen")
  func artworkLineage() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("library"))
    let base = try DrawingEditFixture.value()
    let saved = try await library.retain(base, reason: "artwork revision fixture")
    let original = try await library.drawing(saved.reference)
    let sketches = PortraitSketchCollection(library: library)
    let ids = base.program.strokes.map(\.id)
    let pruning = PortraitLineEditModel(base: original, sketches: sketches)
    await pruning.load(); pruning.remove([ids[1]])
    #expect(await pruning.save())
    let savedPruned = try #require(pruning.savedDrawing?.reference)
    try await library.delete(saved.reference)
    do {
      _ = try await library.drawing(saved.reference)
      Issue.record("A tombstoned Drawing reopened as an independent Library selection")
    } catch DrawingLibraryError.deleted(let reference) {
      #expect(reference == saved.reference)
    }
    let pruned = try await library.drawing(savedPruned)
    let edit = PortraitLineEditModel(base: pruned, sketches: sketches)
    await edit.load()
    #expect(edit.removed.isEmpty && edit.restorable == [ids[1]])
    edit.restore([ids[1]])
    let points = try [Point2<FieldSpace>(x: 10, y: 10), .init(x: 25, y: 15), .init(x: 18, y: 30)]
    edit.selection = [ids[0]]; edit.reshapeSelected(points: points)
    edit.addStroke(points: try points.reversed().map { try .init(x: $0.x + 30, y: $0.y) })
    edit.remove([ids[2]])
    let compilationCount = edit.draftCompilationCount
    // Membership changes now compile their exact surviving paths during
    // review. Save must reuse the same checked artwork, including on retry.
    #expect(compilationCount == 4)
    let reviewed = try #require(edit.displayProgram)
    #expect(await edit.save())
    #expect(edit.draftCompilationCount == compilationCount)
    let child = try #require(edit.savedDrawing)
    #expect(child.program == reviewed)
    let reference = try #require(child.reference)
    #expect(await edit.save())
    #expect(edit.savedDrawing?.reference == reference)
    #expect(edit.draftCompilationCount == compilationCount)
    #expect(child.parent == .present(try #require(pruned.reference)))
    #expect(child.program.strokes[0].id == ids[0] && child.program.strokes[0].path.points == points)
    #expect(child.program.strokes[0].style == base.program.strokes[0].style)
    #expect(child.program.strokes[1] == base.program.strokes[1])
    #expect(!ids.contains(child.program.strokes[2].id))
    #expect(child.membershipUniverse == nil && child.units == base.units)
    #expect(child.capabilities.producerVerified)
    let proof = try ExchangeJSON.validate(child.producer.originalJSON)
    #expect(proof["profile"] as? String == "adaptiveplotter.stroke-artwork/1")
    #expect((proof["changedStrokeIDs"] as? [[String: String]])?.count == 2)
    #expect(proof["points"] == nil && proof["strokes"] == nil)
    let reopened = PortraitLineEditModel(base: child, sketches: sketches)
    await reopened.load()
    #expect(reopened.restorable.isEmpty)
    reopened.remove([ids[0]])
    #expect(await reopened.save())
    let grandchild = try #require(reopened.savedDrawing)
    let descendantRef = try #require(grandchild.reference)
    #expect(grandchild.membershipUniverse == reference)
    #expect(try await library.drawings(in: .children(reference)).entries.map(\.reference) == [descendantRef])
    let zip = root.appendingPathComponent("artwork.zip")
    try await library.exportDrawing(descendantRef, to: zip)
    if let output = ProcessInfo.processInfo.environment["DRAWING_ARTWORK_GATE_OUTPUT"] {
      try await library.exportDrawing(descendantRef, to: URL(fileURLWithPath: output, isDirectory: true)
        .appendingPathComponent("artwork-lineage.zip"))
    }
    await sketches.shutdown(); await library.closeLibrary()
    let offline = DrawingLibrary(directoryURL: root.appendingPathComponent("offline"))
    #expect(try await offline.importDrawings(from: zip) == [descendantRef])
    #expect(try await offline.drawing(descendantRef).program == grandchild.program)
    #expect(try await offline.drawing(reference).producer.originalJSON == child.producer.originalJSON)
    #expect(try await offline.drawing(saved.reference).program == base.program)
    await offline.closeLibrary()
  }

  @Test("Opening does not retain; remove restore undo redo save a child with exact surviving points")
  func immutableEdit() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory); try await library.open()
    let base = try Self.drawing(), sketches = PortraitSketchCollection(library: library)
    let editor = PortraitLineEditModel(base: base, sketches: sketches)
    await editor.load()
    #expect(try await library.drawings().entries.isEmpty)
    let ids = base.program.strokes.map(\.id)
    editor.remove([ids[0], ids[2]]); editor.restore([ids[0]])
    #expect(editor.removed == [ids[2]])
    editor.undo(); #expect(editor.removed == [ids[0], ids[2]])
    editor.redo(); #expect(editor.removed == [ids[2]])
    #expect(await editor.save())
    let child = try #require(editor.savedDrawing), ref = try #require(child.reference)
    #expect(child.program.strokes == base.program.strokes.filter { $0.id != ids[2] })
    guard case .present(let parent) = child.parent else { Issue.record("Exact retained parent missing"); return }
    #expect(try await library.drawing(parent).program == base.program)
    #expect(try await library.drawing(ref).program == child.program)
    let unchanged = PortraitLineEditModel(base: child, sketches: sketches); await unchanged.load()
    #expect(await unchanged.save()); #expect(unchanged.savedDrawing?.reference == ref)
    editor.remove(Set(ids)); #expect(!editor.canSave && editor.remainingCount == 0)
    #expect(await editor.save() == false)
    editor.showsOriginal = true; let mask = editor.removed; editor.restore([ids[0]]); #expect(editor.removed == mask)
    await sketches.shutdown(); await library.closeLibrary()
    let reopened = DrawingLibrary(directoryURL: directory)
    #expect(try await reopened.drawing(ref).program == child.program)
    #expect(try await reopened.drawing(parent).program == base.program)
    let reopenedSketches = PortraitSketchCollection(library: reopened)
    let reopenedEditor = PortraitLineEditModel(base: try await reopened.drawing(ref), sketches: reopenedSketches)
    await reopenedEditor.load()
    #expect(reopenedEditor.canEdit && reopenedEditor.removed.isEmpty)
    #expect(reopenedEditor.remainingCount == base.program.strokes.count - 1)
    await reopenedSketches.shutdown(); await reopened.closeLibrary()
  }

  @Test("Actual Flow output keeps renderer receipt and every surviving point under Drawing edits")
  func renderedPoints() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let production = try await StudioArtists.flow.make().draw(input: .init(data: FlowAuthoringFixture.image(4)),
      settings: .init(recipe: .standard, analysisOptions: .init(cropToFace: false, removeBackground: false), strokeStyle: style))
    let library = DrawingLibrary(directoryURL: root); try await library.open()
    let editor = PortraitLineEditModel(base: production.drawing, sketches: PortraitSketchCollection(library: library))
    await editor.load(); let first = try #require(production.drawing.program.strokes.first)
    editor.remove([first.id]); #expect(await editor.save())
    let child = try #require(editor.savedDrawing)
    #expect(child.program.strokes == production.drawing.program.strokes.filter { $0.id != first.id })
    guard case .present(let parent) = child.parent else { Issue.record("Missing parent"); return }
    #expect(try await library.drawing(parent).producer.originalJSON == production.drawing.producer.originalJSON)
    await library.closeLibrary()
  }

  @Test("Drawing-own requirements deny editor entry and save without changing retained bytes")
  func unsupportedOwnFeatures() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("library"))
    let imported = try await DrawingEditFixture.imported(in: library, directory: root, unsupportedOwn: true)
    let before = try await library.drawings().entries.map(\.reference)
    let sketches = PortraitSketchCollection(library: library)
    let editor = PortraitLineEditModel(base: imported.drawing, sketches: sketches)
    #expect(!PortraitLineEditModel.supports(imported.drawing))
    await editor.load()
    #expect(!editor.canEdit && !editor.canSave)
    editor.remove([try #require(imported.drawing.program.strokes.first).id])
    #expect(editor.removed.isEmpty)
    #expect(await editor.save() == false)
    #expect(try await library.drawings().entries.map(\.reference) == before)
    await sketches.shutdown(); await library.closeLibrary()
  }

  @Test("Fresh source-free catalog output edits with unknown physical width and no Photo")
  func sourceFreeParity() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let base = try await DrawingEditFixture.sourceFree()
    #expect(base.input == .none && base.units.nominalPenWidthMM == nil)
    let library = DrawingLibrary(directoryURL: root)
    let sketches = PortraitSketchCollection(library: library)
    let editor = PortraitLineEditModel(base: base, sketches: sketches)
    await editor.load()
    #expect(editor.canEdit)
    #expect(!FileManager.default.fileExists(atPath: root.path))
    let removed = try #require(base.program.strokes.first).id
    editor.remove([removed]); #expect(await editor.save())
    let child = try #require(editor.savedDrawing)
    #expect(child.input == .none && child.units.nominalPenWidthMM == nil)
    #expect(child.program.strokes == base.program.strokes.filter { $0.id != removed })
    guard case .present(let parent) = child.parent else { Issue.record("Missing catalog parent"); return }
    #expect(try await library.drawing(parent).producer.originalJSON == base.producer.originalJSON)
    #expect(try await library.photos().entries.isEmpty)
    await sketches.shutdown(); await library.closeLibrary()
  }

  @Test("Intrinsic source uncertainty permits exact membership edits and survives offline child closure")
  func uncertainSourceOfflineChild() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("library"))
    let imported = try await DrawingEditFixture.imported(in: library, directory: root, uncertainSource: true)
    let parentRef = try #require(imported.drawing.reference)
    #expect(!imported.drawing.capabilities.sourceSemanticsSupported)
    #expect(PortraitLineEditModel.supports(imported.drawing))
    let sketches = PortraitSketchCollection(library: library)
    let editor = PortraitLineEditModel(base: imported.drawing, sketches: sketches)
    await editor.load(); #expect(editor.canEdit)
    let removed = try #require(imported.drawing.program.strokes.first).id
    editor.remove([removed]); #expect(await editor.save())
    let child = try #require(editor.savedDrawing), childRef = try #require(child.reference)
    let inputRef = try #require(imported.input)
    #expect(child.parent == .present(parentRef) && child.input == .present(inputRef))
    #expect(child.program.strokes == imported.drawing.program.strokes.filter { $0.id != removed })
    #expect(!child.capabilities.sourceSemanticsSupported)
    #expect(throws: (any Error).self) { try child.capabilities.require(.regenerate) }
    #expect(throws: (any Error).self) { try child.capabilities.require(.train) }
    let exported = root.appendingPathComponent("child.zip")
    try await library.exportDrawing(childRef, to: exported)
    await sketches.shutdown(); await library.closeLibrary()
    try FileManager.default.removeItem(at: root.appendingPathComponent("library"))
    let offline = DrawingLibrary(directoryURL: root.appendingPathComponent("offline"))
    #expect(try await offline.importDrawings(from: exported) == [childRef])
    let reloaded = try await offline.drawing(childRef)
    #expect(reloaded.parent == .present(parentRef) && reloaded.program == child.program)
    #expect(try await offline.drawing(parentRef).producer.originalJSON == imported.drawing.producer.originalJSON)
    let stage = root.appendingPathComponent("stage")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    let admitted = try ExchangeAdmission.validate(DrawingExchangeCarrier.stageZIP(exported, stagingParent: stage))
    for (path, bytes) in imported.sourceFiles where path != "data/exchange.json" {
      #expect(try admitted.files.record(at: path) == bytes)
    }
    await offline.closeLibrary()
  }

  @Test("Stable membership refuses unknown, duplicate, exhaustive and mismatched stroke bases")
  func rejectedMembership() throws {
    let program = try Self.program(), ids = program.strokes.map(\.id)
    #expect(throws: DrawingExchangeError.unknownStroke) { try DrawingStrokeMembership.apply(.remove([StrokeID()]), to: program, universe: program) }
    #expect(throws: DrawingExchangeError.duplicateStroke) { try DrawingStrokeMembership.apply(.remove([ids[0], ids[0]]), to: program, universe: program) }
    #expect(throws: DrawingExchangeError.allStrokesRemoved) { try DrawingStrokeMembership.apply(.remove(ids), to: program, universe: program) }
    let other = try Self.program()
    #expect(throws: DrawingExchangeError.mismatchedParent) { try DrawingStrokeMembership.apply(.remove([ids[0]]), to: program, universe: other) }
  }
  private static func program() throws -> DrawingProgram {
    let coordinates: [[(Double,Double)]] = [[(10,50),(90,50)],[(20,20),(20,30),(25,30)],[(10,52),(90,52)],[(70,70),(90,90)]]
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    return try DrawingProgram(id: ProgramID(), fieldExtent: .init(width: 100,height: 100),
      strokes: coordinates.enumerated().map { index, points in
        LogicalStroke(id: StrokeID(), path: try Polyline(points: points.map { try Point2(x: $0.0,y: $0.1) }),
          style: style, ordering: UInt32(index))
      }, source: .init(kind: "portrait", sourceIdentifier: "portrait-v3|pose=Front|flow=flow-edge-v1|fixture"))
  }

  private static func drawing() throws -> Drawing {
    try StudioDrawingFixture.drawing(program: program())
  }
}
