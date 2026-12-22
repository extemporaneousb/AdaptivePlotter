@testable import DrawingLibrary
import Foundation
import PlotterModel
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import SwiftUI
import Testing

@Suite("Stroke authoring in the Drawing Library", .serialized)
@MainActor
struct StrokeAuthoringWorkflowTests {
  @Test("Correct a located error, render, edit, cold reopen and export exact Drawing and canonical Stroke")
  func authoredDrawingWorkflow() async throws {
    let root = DrawingEditFixture.root()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let libraryURL = root.appendingPathComponent("studio")
    let library = DrawingLibrary(directoryURL: libraryURL)
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel(sketches: sketches)
    var route = DrawingLibraryRoute()
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    let scratch = try #require(browser.beginStrokeAuthoring())
    let path = root.appendingPathComponent("Study.stroke")
    let invalid = "FIELD 100  100\r\nSTROKE 10 10  50 101  90 10\r\nSTROKE 70 39 30 31\r\n"
    try Data(invalid.utf8).write(to: path)
    await browser.openStrokeFile(scratch, route: navigation, choose: { path }).value
    #expect(scratch.text == invalid)
    let before = route
    await browser.saveStroke(scratch, route: navigation).value
    let diagnostic = try #require(scratch.diagnostic)
    #expect(diagnostic.code == .outsideField && diagnostic.location?.line == 2 && diagnostic.location?.column == 15)
    #expect(diagnostic.strokeID != nil && diagnostic.pointIndex == 1)
    #expect(diagnostic.localizedDescription.contains("Line 2, column 15"))
    #expect(browser.strokeDraft === scratch && scratch.text == invalid && !scratch.isBusy)
    #expect(route == before && sketches.selected == nil)
    #expect(try await library.drawings().entries.isEmpty)

    let corrected = invalid.replacingOccurrences(of: "50 101", with: "50 85")
    scratch.edit(corrected)
    #expect(scratch.diagnostic == nil)
    await browser.saveStroke(scratch, route: navigation).value
    let original = try #require(sketches.selected, Comment(rawValue: scratch.error ?? "Drawing selection is absent"))
    let originalRef = try #require(original.reference)
    #expect(route.drawing == originalRef && route.activeCollection == .drawings && browser.strokeDraft == nil)
    #expect(original.input == .none && original.parent == .none && original.units.nominalPenWidthMM == nil)
    #expect(!original.capabilities.producerVerified)
    #expect(try originalBytes(original) == Data(corrected.utf8))
    let style = try #require(original.program.strokes.first?.style)
    var typed = StrokeDocumentBuilder(id: original.program.id, fieldExtent: original.program.fieldExtent,
      source: original.program.source)
    let firstID = try typed.appendStroke([point(10, 10), point(50, 85), point(90, 10)], style: style)
    let secondID = try typed.appendStroke([point(70, 39), point(30, 31)], style: style)
    #expect(firstID == diagnostic.strokeID)
    #expect(try StrokeCompiler.compile(typed.document()) == original.program)

    let artwork = try ArtistArtwork(drawing: original)
    let extent = original.program.fieldExtent
    let field = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0, maxX: extent.width, maxY: extent.height)
    let transform = try #require(DrawingViewportTransform(source: field,
      in: CGRect(x: 10, y: 10, width: 180, height: 180), verticalAxis: .up))
    #expect(transform.project(artwork.geometry).lines.map(\.points) == [
      [CGPoint(x: 28, y: 172), CGPoint(x: 100, y: 37), CGPoint(x: 172, y: 172)],
      [CGPoint(x: 136, y: 119.8), CGPoint(x: 64, y: 134.2)]])
    #expect(try artwork.referencePNG() == PortraitDrawingPreview.png(original))

    let editor = try #require(browser.beginEdit())
    await editor.load()
    editor.remove([firstID])
    #expect(await editor.save())
    #expect(browser.finishEdit(editor))
    let saved = try #require(sketches.selected)
    let child = try #require(saved.reference)
    #expect(saved.parent == .present(originalRef))
    #expect(saved.program.strokes.map(\.id) == [secondID] && saved.program.strokes == Array(original.program.strokes.suffix(1)))
    #expect(saved.units.nominalPenWidthMM == nil)
    route.showDrawing(child)
    let bookmark = route.encoded
    browser.close()
    await sketches.shutdown()
    await library.closeLibrary()

    let coldLibrary = DrawingLibrary(directoryURL: libraryURL)
    let coldSketches = PortraitSketchCollection(library: coldLibrary)
    let coldBrowser = DrawingLibraryBrowserModel(sketches: coldSketches)
    route = .restored(bookmark)
    await coldBrowser.restore(route)
    let reopened = try #require(coldSketches.selected)
    #expect(reopened.reference == child && reopened.program == saved.program)
    #expect(reopened.capabilities.supported.isSuperset(of: [.edit, .plot, .preview]))
    let ancestor = try await coldLibrary.drawing(originalRef)
    #expect(ancestor.program == original.program && ancestor.producer == original.producer)
    #expect(try originalBytes(ancestor) == Data(corrected.utf8))

    let strokeURL = root.appendingPathComponent("Edited.stroke")
    await coldBrowser.exportStroke(child, route: navigation, choose: { strokeURL })
    #expect(coldBrowser.error == nil)
    let exported = try Data(contentsOf: strokeURL)
    #expect(exported == Data("VERSION 1\nFIELD 100 100\nSTROKE 70 39 30 31\n".utf8))
    let imported = try #require(coldBrowser.beginStrokeAuthoring())
    await coldBrowser.openStrokeFile(imported, route: navigation, choose: { strokeURL }).value
    await coldBrowser.saveStroke(imported, route: navigation).value
    let newOccurrence = try #require(coldSketches.selected)
    #expect(newOccurrence.reference != child && newOccurrence.program.contentHash != saved.program.contentHash)
    #expect(newOccurrence.program.strokes.map(\.path) == saved.program.strokes.map(\.path))
    #expect(newOccurrence.program.strokes.map(\.style) == saved.program.strokes.map(\.style))
    #expect(try originalBytes(newOccurrence) == exported)

    let dxURL = root.appendingPathComponent("Edited.zip")
    await coldBrowser.exportDrawing(child, to: dxURL)
    #expect(coldBrowser.error == nil)
    let receiver = DrawingLibrary(directoryURL: root.appendingPathComponent("imported"))
    #expect(try await receiver.importDrawings(from: dxURL) == [child])
    let received = try await receiver.drawing(child)
    #expect(received.program == saved.program && received.parent == .present(originalRef))
    let receivedAncestor = try await receiver.drawing(originalRef)
    #expect(receivedAncestor.program == original.program && receivedAncestor.producer == original.producer)
    #expect(try originalBytes(receivedAncestor) == Data(corrected.utf8))
    #expect(!receivedAncestor.capabilities.producerVerified)
    await receiver.closeLibrary()
    coldBrowser.close()
    await coldSketches.shutdown()
    await coldLibrary.closeLibrary()
  }

  @Test("Extreme Stroke fields keep finite transforms and native stroke picking", arguments: [false, true])
  func extremeFieldTransforms(portrait: Bool) async throws {
    let minimum = StrokeText.minimumFieldExtent
    let maximum = StrokeText.maximumFieldExtent
    let width = portrait ? minimum : maximum
    let height = portrait ? maximum : minimum
    let source = """
      FIELD \(width) \(height)
      STROKE 0 0 \(width / 2) \(height / 2) \(width) \(height)
      """
    let drawing = try await StrokeAuthoring.compile(text: source, exactBytes: nil, id: ProgramID()).drawing
    let stroke = try #require(drawing.program.strokes.first)
    let size = CGSize(width: 800, height: 520)
    let artwork = try ArtistArtwork(drawing: drawing)
    let field = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0, maxX: width, maxY: height)
    let transform = try #require(DrawingViewportTransform(source: field,
      in: CGRect(origin: .zero, size: size), verticalAxis: .up))
    let line = try #require(transform.project(artwork.geometry).lines.first)
    let displayed = line.points
    #expect(transform.rect.width > 0 && transform.rect.height > 0)
    #expect(line.paintWidth().isFinite && line.paintWidth() > 0)
    #expect(displayed.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    let editor = PortraitLineSelectionGeometry(artwork: artwork, size: size)
    let editable = try #require(editor.lines.first)
    #expect(editor.page.width.isFinite && editor.page.height.isFinite)
    #expect(editable.paintWidth().isFinite && editable.paintWidth() > 0 && editable.id == stroke.id)
    #expect(editable.points.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    for path in [displayed, editable.points] {
      #expect(path.count == 3)
      let (start, end) = (try #require(path.first), try #require(path.last))
      #expect(portrait ? start.y > end.y : start.x < end.x)
    }
    // The long axis remains visible when the short axis collapses below
    // viewport-coordinate precision. The centerline is still pickable.
    #expect(editor.hit(CGPoint(x: size.width / 2, y: size.height / 2), excluding: []) == stroke.id)
  }

  @Test("Bound the exact file and producer sizes while preserving an unedited original")
  func exactSourceLimit() async throws {
    let root = DrawingEditFixture.root()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("studio"))
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel(sketches: sketches)
    var route = DrawingLibraryRoute()
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    let scratch = try #require(browser.beginStrokeAuthoring())
    let original = scratch.text
    let sourceURL = root.appendingPathComponent("Large.stroke")
    var bytes = Data("FIELD 100 100 \r\nSTROKE 0 0 1 1\r\n".utf8)
    bytes.append(Data(repeating: 32, count: StrokeText.maximumBytes + 1 - bytes.count))
    try bytes.write(to: sourceURL)
    await browser.openStrokeFile(scratch, route: navigation, choose: { sourceURL }).value
    #expect(scratch.error?.contains("exceeds") == true && scratch.text == original)
    #expect(try await library.drawings().entries.isEmpty)
    bytes.removeLast()
    try bytes.write(to: sourceURL)
    await browser.openStrokeFile(scratch, route: navigation, choose: { sourceURL }).value
    #expect(scratch.error == nil)
    await browser.saveStroke(scratch, route: navigation).value
    let retained = try #require(sketches.selected, Comment(rawValue: scratch.error ?? "Drawing selection is absent"))
    #expect(retained.producer.originalJSON.count <= ExchangeJSON.maximumRecordBytes)
    #expect(try originalBytes(retained) == bytes)
    browser.close()
    await sketches.shutdown()
    await library.closeLibrary()
  }

  @Test("A stale selection across a file chooser cannot import or export Stroke")
  func staleFileChooser() async throws {
    let root = DrawingEditFixture.root()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("studio"))
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel(sketches: sketches)
    var route = DrawingLibraryRoute()
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    let scratch = try #require(browser.beginStrokeAuthoring())
    let initialText = scratch.text
    let input = root.appendingPathComponent("Input.stroke")
    try Data("FIELD 5 5\nSTROKE 3 1 0 0\n".utf8).write(to: input)
    await browser.openStrokeFile(scratch, route: navigation, choose: {
      sketches.clearSelection()   // Same bookmark, new selection epoch.
      return input
    }).value
    #expect(scratch.text == initialText && scratch.error == nil)
    #expect(try await library.drawings().entries.isEmpty)
    await browser.openStrokeFile(scratch, route: navigation, choose: { input }).value
    #expect(scratch.text != initialText)
    let cancelled = browser.saveStroke(scratch, route: navigation)
    cancelled.cancel()
    await cancelled.value
    #expect(browser.strokeDraft === scratch)
    #expect(try await library.drawings().entries.isEmpty)
    await browser.saveStroke(scratch, route: navigation).value
    let retained = try #require(sketches.selected)
    let ref = try #require(retained.reference)
    let exportURL = root.appendingPathComponent("Stale.stroke")
    await browser.exportStroke(ref, route: navigation, choose: {
      try? sketches.selectLoaded(retained)   // Same exact reference, new epoch.
      return exportURL
    })
    #expect(!FileManager.default.fileExists(atPath: exportURL.path))
    let closedChooser = Task {
      await browser.exportStroke(ref, route: navigation, choose: {
        withUnsafeCurrentTask { $0?.cancel() }
        return exportURL
      })
    }
    await closedChooser.value
    #expect(!FileManager.default.fileExists(atPath: exportURL.path))
    #expect(browser.error == nil && !browser.isBusy && sketches.selected?.reference == ref)
    browser.close()
    await sketches.shutdown()
    await library.closeLibrary()
  }

  @Test("Studio rejects a text export that would replace the retained pen style")
  func unsupportedExportStyle() async throws {
    let root = DrawingEditFixture.root()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("studio"))
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel(sketches: sketches)
    let ref = try await library.retain(DrawingEditFixture.value(), reason: "stroke-export-style-control").reference
    var route = DrawingLibraryRoute()
    route.showDrawing(ref)
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    var opened = false
    await browser.exportStroke(ref, route: navigation, choose: {
      opened = true
      return root.appendingPathComponent("Unexpected.stroke")
    })
    #expect(!opened)
    #expect(browser.error?.contains("different pen or width") == true)
    #expect(browser.error?.contains("Export Drawing") == true)
    #expect(sketches.selected?.reference == ref)
    let dx = root.appendingPathComponent("Drawing.zip")
    await browser.exportDrawing(ref, to: dx)
    #expect(browser.error == nil && FileManager.default.fileExists(atPath: dx.path))
    browser.close()
    await sketches.shutdown()
    await library.closeLibrary()
  }

  @Test("Malformed original bytes retain an exact diagnostic and can be corrected before retention")
  func malformedUTF8Recovery() async throws {
    let fixture = try StrokeSaveFixture()
    defer { fixture.removeRoot() }
    let (browser, library) = (fixture.browser, fixture.library)
    await browser.restore(fixture.route)
    let scratch = try #require(browser.beginStrokeAuthoring())
    let path = fixture.root.appendingPathComponent("Malformed.stroke")
    var source = Data("FIELD 100 100\r\nSTROKE 0 0 ".utf8)
    let byteOffset = source.count
    source.append(0xFF)
    source.append(contentsOf: " 1\r\n".utf8)
    try source.write(to: path)
    await browser.openStrokeFile(scratch, route: fixture.navigation, choose: { path }).value
    #expect(scratch.text.contains("\u{FFFD}") && scratch.error == nil)
    await browser.saveStroke(scratch, route: fixture.navigation).value
    let diagnostic = try #require(scratch.diagnostic)
    #expect(diagnostic.code == .invalidByte)
    #expect(diagnostic.location?.line == 2 && diagnostic.location?.column == 12)
    #expect(diagnostic.location?.byteOffset == byteOffset)
    #expect(diagnostic.strokeID != nil && fixture.route.drawing == nil)
    #expect(await library.pendingEditResources().count == 0)
    #expect(try await library.drawings().entries.isEmpty)
    #expect(try Data(contentsOf: path) == source)
    let correction = scratch.text.replacingOccurrences(of: "\u{FFFD}", with: "10")
    scratch.edit(correction)
    await browser.saveStroke(scratch, route: fixture.navigation).value
    let drawing = try #require(fixture.sketches.selected)
    #expect(drawing.program.strokes.first?.id == diagnostic.strokeID)
    #expect(try originalBytes(drawing) == Data(correction.utf8))
    await fixture.close()
  }

  @Test("Closing while a validated Stroke save waits for Library admission leaves no Stroke revision", arguments: [false, true])
  func closeWhileQueued(_ retain: Bool) async throws {
    let fixture = try StrokeSaveFixture()
    defer { fixture.removeRoot() }
    let (browser, library) = (fixture.browser, fixture.library)
    await browser.restore(fixture.route)
    if retain { _ = try await library.setCorpusRetentionEnabled(true) }
    let gate = DrawingEditCommitGate()
    try await library.editGate(gate)
    let unrelated = try DrawingEditFixture.value()
    let holding = Task { try await library.retain(unrelated, reason: "unrelated prior save") }
    defer { gate.release() }
    try #require(await gate.waitUntilHeld())

    let scratch = try #require(browser.beginStrokeAuthoring())
    let saving = browser.saveStroke(scratch, route: fixture.navigation)
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while scratch.submitted == nil && scratch.isBusy && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    // The validated draft suspended at the Library hop. The other save still
    // holds the actor, so the Stroke transaction cannot be admitted yet.
    try #require(scratch.submitted != nil && scratch.isBusy)
    browser.dismissStrokeAuthoring()
    gate.release()
    let control = try await holding.value
    await saving.value
    await fixture.sketches.shutdown()
    #expect(fixture.sketches.selected == nil && fixture.route.drawing == nil)
    #expect(try await library.drawings().entries.map(\.reference) == [control.reference])
    #expect(await library.pendingEditResources().count == 0)
    #expect(browser.corpusCaptureStatus.issue == nil)
    let history = try await library.corpusHistory()
    if retain {
      guard case .attempt(let cancelled) = try #require(history.first) else { Issue.record("Missing cancelled authored attempt"); return }
      #expect(cancelled.outcome == .cancelled && cancelled.drawing == nil && cancelled.compilerDiagnostics == [])
      let attribution = try #require(history.dropFirst().first)
      guard case .assessment(let compiler) = attribution else { Issue.record("Missing prior compiler evaluation"); return }
      #expect(compiler.target == .attempt(cancelled.id) && compiler.answer == .diagnostics([]))
      guard case .compiler = compiler.author else { Issue.record("Compiler evaluation had incorrect attribution"); return }
      #expect(history.count == 2)
    } else { #expect(history.isEmpty) }
    await fixture.close()
  }

  @Test("A blocked default-off Stroke operation does not acquire later consent")
  func consentDoesNotFollowQueuedSave() async throws {
    let fixture = try StrokeSaveFixture()
    defer { fixture.removeRoot() }
    let (browser, library) = (fixture.browser, fixture.library)
    await browser.restore(fixture.route)
    let gate = DrawingEditCommitGate()
    try await library.editGate(gate)
    let unrelated = try DrawingEditFixture.value()
    let holding = Task { try await library.retain(unrelated, reason: "unrelated prior save") }
    defer { gate.release() }
    try #require(await gate.waitUntilHeld())
    let scratch = try #require(browser.beginStrokeAuthoring())
    let saving = browser.saveStroke(scratch, route: fixture.navigation)
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while scratch.submitted == nil && scratch.isBusy && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(scratch.submitted != nil && scratch.isBusy)
    let enabling = Task { try await library.setCorpusRetentionEnabled(true) }
    gate.release()
    _ = try await holding.value
    _ = try #require(try await enabling.value)
    await saving.value
    #expect(try await library.drawings().entries.count == 2)
    #expect(try await library.corpusHistory().isEmpty)
    await fixture.close()
  }

  @Test("Exact empty Stroke refusal is retained and a replacement file starts a new basis")
  func emptyStrokeAndNewFile() async throws {
    let fixture = try StrokeSaveFixture()
    defer { fixture.removeRoot() }
    let (browser, library) = (fixture.browser, fixture.library)
    await browser.restore(fixture.route)
    _ = try await library.setCorpusRetentionEnabled(true)
    let scratch = try #require(browser.beginStrokeAuthoring())
    scratch.edit("")
    await browser.saveStroke(scratch, route: fixture.navigation).value
    #expect(scratch.diagnostic?.code == .expectedField)
    let refused = try await library.corpusHistory()
    guard case .attempt(let attempt) = try #require(refused.first) else { Issue.record("Missing empty Stroke refusal"); return }
    #expect(attempt.outcome == .rejected && attempt.rawOutput?.bytes == Data() && attempt.rawOutput?.digest == .hash(Data()))
    #expect(!attempt.missing.contains(where: { $0.fact == .rawOutput }))
    let frozen = try await library.freezeCorpus(includedAsOf: Date())
    let tampered = fixture.root.appendingPathComponent("wrong-diagnostic")
    try FileManager.default.copyItem(at: frozen.directory, to: tampered)
    let recordURL = tampered.appendingPathComponent("record-" + attempt.id.uuidString.lowercased() + ".json")
    var envelope = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: recordURL)) as? [String: Any])
    var variant = try #require(envelope["attempt"] as? [String: Any])
    var body = try #require(variant["_0"] as? [String: Any])
    let valid = Data("FIELD 100 100\nSTROKE 0 0 90 90\n".utf8)
    body["rawOutput"] = ["digest": ExchangeDigest.hash(valid).description, "bytes": valid.base64EncodedString()]
    variant["_0"] = body
    envelope["attempt"] = variant
    let record = try JSONDecoder().decode(CorpusRecord.self, from: JSONSerialization.data(withJSONObject: envelope))
    let newBytes = try DrawingArtifactCoding.encoder().encode(record)
    try newBytes.write(to: recordURL)
    let manifestURL = tampered.appendingPathComponent("manifest.json")
    var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
    var entries = try #require(manifest["entries"] as? [[String: Any]])
    let entry = try #require(entries.firstIndex { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == attempt.id })
    entries[entry]["digest"] = ExchangeDigest.hash(newBytes).description
    entries[entry]["byteCount"] = newBytes.count
    manifest["entries"] = entries
    let typedManifest = try JSONDecoder().decode(CorpusSnapshotManifest.self, from: JSONSerialization.data(withJSONObject: manifest))
    let pin = try DrawingArtifactCoding.encoder().encode(typedManifest)
    try pin.write(to: manifestURL)
    do {
      _ = try CorpusSnapshot.verify(directory: tampered, expected: .hash(pin))
      Issue.record("A syntactically valid replacement carried a false parser refusal.")
    } catch CorpusError.invalid(let reason) {
      #expect(reason == "Raw Stroke text does not replay the exact parser refusal.")
    }

    let path = fixture.root.appendingPathComponent("Other.stroke")
    try Data("FIELD 100 100\nSTROKE 0 0 90 90\n".utf8).write(to: path)
    await browser.openStrokeFile(scratch, route: fixture.navigation, choose: { path }).value
    await browser.saveStroke(scratch, route: fixture.navigation).value
    let accepted = try #require(fixture.sketches.selected?.reference)
    let records = try await library.corpusHistory()
    let retained = try #require(records.compactMap { record -> CorpusAttempt? in
      if case .attempt(let value) = record, value.drawing == accepted { return value }
      return nil
    }.first)
    #expect(retained.outcome == .accepted && retained.parents.isEmpty)
    await fixture.close()
  }

  @Test("Closing an admitted Stroke save joins settlement and avoids stale selection", arguments: [false, true])
  func closeAfterAdmission(failing: Bool) async throws {
    let fixture = try StrokeSaveFixture()
    defer { fixture.removeRoot() }
    let (browser, library) = (fixture.browser, fixture.library)
    await browser.restore(fixture.route)
    let scratch = try #require(browser.beginStrokeAuthoring())
    let gate = DrawingEditCommitGate()
    try await library.strokeSaveGate(gate, failing: failing)
    let saving = browser.saveStroke(scratch, route: fixture.navigation)
    defer { gate.release() }
    try #require(await gate.waitUntilHeld())
    let submitted = try #require(scratch.submitted).drawing
    browser.dismissStrokeAuthoring()
    gate.release()
    await saving.value
    await fixture.sketches.shutdown()
    #expect(browser.strokeDraft == nil && fixture.sketches.selected == nil && fixture.route.drawing == nil)
    #expect(await library.pendingEditResources().count == 0)
    let refs = try await library.drawings().entries.map(\.reference)
    if failing {
      #expect(refs.isEmpty)
      // Only the in-memory preparation was discarded. Normal Library recovery
      // still owns the admitted durable journal.
      try await library.editFault(nil)
      try await library.recover()
    } else {
      #expect(refs.count == 1)
    }
    let settled = try await library.drawings().entries.map(\.reference)
    #expect(settled.count == 1)
    let result = try await library.drawing(try #require(settled.first))
    #expect(result.program == submitted.program && result.producer == submitted.producer)
    await fixture.close()
  }

  @Test("Stroke save retries the same occurrence before and after the SQL commit",
    arguments: [LibraryExchangeCatalogBoundary.beforeSQLCommit, .afterSQLCommit])
  func retrySaveIntent(boundary: LibraryExchangeCatalogBoundary) async throws {
    let fixture = try StrokeSaveFixture()
    defer { fixture.removeRoot() }
    let (browser, library) = (fixture.browser, fixture.library)
    await browser.restore(fixture.route)
    let scratch = try #require(browser.beginStrokeAuthoring())
    try await library.editFault(boundary)
    await browser.saveStroke(scratch, route: fixture.navigation).value
    let submitted = try #require(scratch.submitted).drawing
    let occurrence = try #require(await library.strokePendingReference(scratch.intentID))
    let resources = await library.pendingEditResources()
    #expect(resources.count == 1 && !resources.roots.isEmpty)
    #expect(scratch.error != nil && browser.strokeDraft === scratch && fixture.route.drawing == nil)
    let prior = try await library.drawings().entries.map(\.reference)
    #expect(prior == (boundary == .beforeSQLCommit ? [] : [occurrence]))

    try await library.editFault(nil)
    await browser.saveStroke(scratch, route: fixture.navigation).value
    let retained = try #require(fixture.sketches.selected, Comment(rawValue: scratch.error ?? "Drawing selection is absent"))
    #expect(retained.reference == occurrence && fixture.route.drawing == occurrence)
    #expect(retained.producer == submitted.producer && retained.program == submitted.program)
    #expect(try await library.drawings().entries.map(\.reference) == [occurrence])
    #expect(await library.pendingEditResources().count == 0)
    for root in resources.roots { #expect(!FileManager.default.fileExists(atPath: root.path)) }
    await fixture.close()
  }

  @Test("Large compact-exponent Stroke saves, exports and reparses exact paths")
  func compactExponentEditorialRoundTrip() async throws {
    let fixture = try StrokeSaveFixture()
    defer { fixture.removeRoot() }
    let browser = fixture.browser
    await browser.restore(fixture.route)
    let scratch = try #require(browser.beginStrokeAuthoring())
    // Exercise the same exponent grammar and point count without
    // retracing one segment thousands of times.
    var source = "FIELD 1e8 1e8\n"
    for row in 1...100 {
      source += "STROKE"
      for x in 1...200 { source += " \(x * 4)e5 \(row)e6" }
      source += "\n"
    }
    scratch.edit(source)
    await browser.saveStroke(scratch, route: fixture.navigation).value
    let retained = try #require(fixture.sketches.selected, Comment(rawValue: scratch.error ?? scratch.diagnostic?.localizedDescription ?? "Drawing selection is absent"))
    #expect(retained.cachedSummary.pointCount == 20_000)
    let url = fixture.root.appendingPathComponent("Compact.stroke")
    await browser.exportStroke(try #require(retained.reference), route: fixture.navigation, choose: { url })
    let bytes = try Data(contentsOf: url)
    #expect(bytes.starts(with: Data("VERSION 1\nFIELD 1e8 1e8\n".utf8)))
    #expect(try originalBytes(retained) == Data(source.utf8))
    let style = try #require(retained.program.strokes.first?.style)
    let reparsed = try StrokeText.parse(bytes, id: retained.program.id, source: retained.program.source, style: style)
    #expect(try StrokeCompiler.compile(reparsed) == retained.program)
    await fixture.close()
  }

  private func point(_ x: Double, _ y: Double) throws -> Point2<FieldSpace> {
    try .init(x: x, y: y)
  }

  private func originalBytes(_ drawing: Drawing) throws -> Data {
    let receipt = try ExchangeJSON.validate(drawing.producer.originalJSON)
    #expect(drawing.producer.id == StrokeAuthoring.producerID && drawing.producer.version == "1")
    #expect(receipt["profile"] as? String == StrokeAuthoring.producerID + "/1")
    let encoded = try #require(receipt["originalUTF8"] as? String)
    return try #require(Data(base64Encoded: encoded))
  }
}


@MainActor
private final class StrokeSaveFixture {
  let root: URL
  let library: DrawingLibrary
  let sketches: PortraitSketchCollection
  let browser: DrawingLibraryBrowserModel
  var route = DrawingLibraryRoute()

  init() throws {
    root = DrawingEditFixture.root()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    library = DrawingLibrary(directoryURL: root.appendingPathComponent("studio"))
    sketches = PortraitSketchCollection(library: library)
    browser = DrawingLibraryBrowserModel(sketches: sketches)
  }

  var navigation: Binding<DrawingLibraryRoute> {
    Binding(get: { self.route }, set: { self.route = $0 })
  }

  func close() async {
    browser.close()
    await sketches.shutdown()
    await library.closeLibrary()
  }

  func removeRoot() { try? FileManager.default.removeItem(at: root) }
}

extension DrawingLibrary {
  func strokePendingReference(_ id: UUID) -> DrawingRef? { pendingRetentions[id]?.reference }

  fileprivate func strokeSaveGate(_ gate: DrawingEditCommitGate, failing: Bool) throws {
    let catalog = try commonCatalog()
    catalog.injectFault = { boundary in
      guard boundary == .beforeSQLCommit else { return }
      try gate.hold()
      if failing { throw DrawingEditInjectedFailure.boundary }
    }
  }
}
