import CoreGraphics
import Drawing
@testable import DrawingLibrary
import Foundation
import ImageIO
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
import PortraitStudioUI
import SwiftUI
import Testing

@Suite("Portrait Studio Redraw at Size", .serialized)
@MainActor
struct StudioRedrawWorkflowTests {
  @Test("Studio redraw opts in to exact private capture and distinguishes revocation from default off")
  func privateCorpusRedraw() async throws {
    let fixture = RedrawFixture()
    defer { fixture.removeRoot() }
    let base = try await fixture.retainBase()
    let baseRef = try #require(base.reference)
    try await fixture.select(baseRef)
    let sizing = try await fixture.browser.redrawSizing(for: base)
    let status = fixture.browser.corpusCaptureStatus

    #expect(try await fixture.library.corpusConsent() == nil)
    try await fixture.redraw(try #require(sizing.size(atHeight: 55)))
    #expect(try await fixture.library.corpusHistory().isEmpty)
    #expect(status.issue == nil)
    #expect(!FileManager.default.fileExists(atPath: fixture.directory.appendingPathComponent("private-corpus").path))

    _ = try await fixture.library.setCorpusRetentionEnabled(true)
    try await fixture.select(baseRef)
    try await fixture.redraw(try #require(sizing.size(atHeight: 45)))
    let drawing = try #require(fixture.sketches.selected)
    let reference = try #require(drawing.reference)
    let captured = try await fixture.library.corpusHistory()
    let attempts: [CorpusAttempt] = captured.compactMap { if case .attempt(let entry) = $0 { return entry }; return nil }
    let attempt = try #require(attempts.first)
    #expect(attempts.count == 1)
    #expect(attempt.drawing == reference && attempt.program == drawing.program)
    #expect(attempt.document?.document == StrokeCompiler.decompile(drawing.program))
    #expect(attempt.preview?.bytes == (try PortraitDrawingPreview.png(drawing)))
    #expect(attempt.provenance?.requestedSize?.height == 45)
    #expect(attempt.provenance?.identity.artist == PortraitFlowProducerClaim.producerID)
    #expect(attempt.provenance?.target == nil && attempt.missing.contains { $0.fact == .target })
    #expect(attempt.evidence.contains { $0.role == .analysis })
    #expect(attempt.rawOutput == nil && attempt.missing.contains { $0.fact == .rawOutput })
    #expect(captured.contains {
      if case .assessment(let value) = $0, case .compiler = value.author { return value.target == .attempt(attempt.id) }
      return false
    })
    #expect(status.issue == nil)

    let stale = try #require(await PortraitCorpusCapture.begin(fixture.library, status: status))
    try await fixture.library.eraseCorpus()
    _ = try await fixture.library.setCorpusRetentionEnabled(true)
    await stale.finish(rejecting: CancellationError())
    #expect(status.issue == .consentChanged)
    #expect(try await fixture.library.corpusHistory().isEmpty)
    #expect(try await fixture.library.drawing(reference).program == drawing.program)
    await fixture.close()

    let deniedRoot = fixture.root.appendingPathComponent("Denied", isDirectory: true)
    let denied = DrawingLibrary(directoryURL: deniedRoot)
    try await denied.open()
    try FileManager.default.createDirectory(at: deniedRoot.appendingPathComponent("private-corpus", isDirectory: true),
      withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
    status.clear()
    #expect(await PortraitCorpusCapture.begin(denied, status: status) == nil)
    #expect(status.issue == .consentUnavailable)
    await denied.closeLibrary()
  }

  @Test("A redraw admitted while off does not capture after consent changes during retained input retrieval")
  func redrawConsentBeforeInput() async throws {
    let fixture = RedrawFixture()
    defer { fixture.removeRoot() }
    let base = try await fixture.retainBase()
    let reference = try #require(base.reference)
    try await fixture.select(reference)
    let size = try #require(try await fixture.browser.redrawSizing(for: base).size(atHeight: 58))
    let loading = DrawingEditCommitGate()
    defer { loading.release() }
    fixture.browser.redrawInputWillLoad = {
      await Task.detached { try? loading.hold(); return () }.value
    }
    #expect(try await fixture.library.corpusConsent() == nil)
    let request = try #require(fixture.browser.redrawSelected(reference, at: size, route: fixture.navigation))
    try #require(await loading.waitUntilHeld())
    _ = try await fixture.library.setCorpusRetentionEnabled(true)
    loading.release()
    await request.value
    #expect(fixture.browser.error == nil && fixture.browser.corpusCaptureStatus.issue == nil)
    #expect(fixture.route.drawing != reference && fixture.route.drawing != nil)
    #expect(try await fixture.library.corpusHistory().isEmpty)
    await fixture.close()
  }

  @Test("The Studio action redraws the exact EXIF crop behind an edit and preserves its comparison")
  func editedRedrawRoundTrip() async throws {
    let fixture = RedrawFixture()
    defer { fixture.removeRoot() }
    let pair = try await fixture.retainComparedDrawings()
    let base = pair.base
    let baseRef = try #require(base.reference)
    guard case .present(let inputReference) = base.input else { throw DrawingExchangeError.mismatchedParent }
    let frozen = try await fixture.library.input(inputReference)
    let photo = frozen.photo
    #expect(photo.reference == pair.photo.reference && photo.record.originalJSON == pair.photo.record.originalJSON)
    #expect(!frozen.record.supportedSemantics)
    #expect(frozen.record.sourceToInput.values[1] < 0 && frozen.record.sourceToInput.values[3] > 0)
    try await fixture.select(baseRef, photo: photo.reference, input: frozen.reference)
    let editor = try #require(fixture.browser.beginEdit())
    await editor.load()
    editor.remove([try #require(base.program.strokes.last?.id)])
    try #require(await editor.save())
    try #require(fixture.browser.finishEdit(editor))
    let edited = try #require(fixture.sketches.selected)
    let editedRef = try #require(edited.reference)
    fixture.route.drawing = editedRef

    let sizing = try await fixture.browser.redrawSizing(for: edited)
    let proposed = try #require(sizing.size(atHeight: sizing.initialHeight))
    #expect(proposed.height == 100 && proposed.width != proposed.height && sizing.hasWidthEvidence)
    let small = try #require(sizing.size(atHeight: 38))
    let baseline = await fixture.host.statistics()
    let began = ContinuousClock.now
    try await fixture.redraw(small)
    let elapsed = began.duration(to: .now)
    let child = try #require(fixture.sketches.selected)
    let childRef = try #require(child.reference)
    #expect(childRef != editedRef && child.parent == .present(editedRef) && child.input == .present(frozen.reference))
    #expect(fixture.route.photo == photo.reference && fixture.route.input == frozen.reference)
    #expect(fixture.route.drawing == childRef && fixture.route.workspace == .drawingStudio)
    #expect(child.units.intendedPhysicalFieldMM?.width == small.width && child.units.intendedPhysicalFieldMM?.height == 38)
    let receipt = try JSONDecoder().decode(PortraitFlowProducerClaim.self, from: child.producer.originalJSON)
    let invocation = try #require(receipt.redraw)
    #expect(receipt.redrawRecipe == baseRef && invocation.target == nil && invocation.requestedSize == small)
    guard case let .image(original, crop, inputRef) = invocation.input else {
      throw DrawingExchangeError.unsupportedFeature("Missing exact photo input")
    }
    #expect(original == photo.record.original.object && inputRef == .present(frozen.reference))
    #expect(crop.encodedSourceToInput == frozen.record.sourceToInput && crop.inputToField == frozen.record.inputToField)

    let afterFirst = await fixture.host.statistics()
    let artwork = try ArtistArtwork(drawing: child)
    let extent = child.program.fieldExtent
    let field = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0, maxX: extent.width, maxY: extent.height)
    for viewport in [CGSize(width: 370, height: 240), CGSize(width: 230, height: 390)] {
      let transform = try #require(DrawingViewportTransform(source: field, in: CGRect(origin: .zero, size: viewport), verticalAxis: .up))
      #expect(transform.project(artwork.geometry).lines.map(\.id) == child.program.strokes.map(\.id))
      #expect(try artwork.referenceImage().width == 640)
    }
    let afterRepaints = await fixture.host.statistics()
    #expect(afterFirst.compilations == baseline.compilations + 1)
    #expect(afterRepaints.compilations == afterFirst.compilations)
    #expect(afterRepaints.cacheHits == afterFirst.cacheHits)

    let nextSizing = try await fixture.browser.redrawSizing(for: child)
    #expect(nextSizing.initialHeight == small.height)
    let large = try #require(nextSizing.size(atHeight: 110))
    try await fixture.redraw(large)
    let successor = try #require(fixture.sketches.selected)
    #expect(successor.parent == .present(childRef) && successor.input == child.input)
    #expect(successor.program.strokes.map(\.path) != child.program.strokes.map(\.path))
    #expect(successor.units.nominalPenWidthMM == 0.8 && child.units.nominalPenWidthMM == 0.8)
    let nextReceipt = try JSONDecoder().decode(PortraitFlowProducerClaim.self, from: successor.producer.originalJSON)
    #expect(nextReceipt.redrawRecipe == childRef && nextReceipt.redraw?.requestedSize == large)
    #expect(nextReceipt.redraw?.target == nil)
    let afterSuccessor = await fixture.host.statistics()
    #expect(afterSuccessor.compilations == afterRepaints.compilations + 1)
    #expect(try await fixture.library.drawing(editedRef).program == edited.program)
    #expect(try await fixture.library.drawing(baseRef).producer == base.producer)

    let archive = fixture.root.appendingPathComponent("studio-redraw.drawing.zip")
    try await fixture.library.exportDrawing(childRef, to: archive)
    await fixture.close()
    let reopened = DrawingLibrary(directoryURL: fixture.directory)
    let cold = try await reopened.drawing(childRef)
    #expect(cold.program == child.program && cold.parent == child.parent && cold.producer == child.producer)
    let coldBase = try await reopened.drawing(baseRef)
    let coldEdit = try await reopened.drawing(editedRef)
    let coldAlternative = try await reopened.drawing(try #require(pair.alternative.reference))
    #expect(coldBase.program == base.program && coldBase.producer == base.producer)
    #expect(coldEdit.parent == .present(baseRef) && coldEdit.program == edited.program && coldEdit.input == base.input)
    #expect(coldAlternative.program == pair.alternative.program && coldAlternative.producer == pair.alternative.producer)
    #expect(try await reopened.corpusRecord(pair.presentation.id) == .comparison(pair.presentation))
    #expect(try await reopened.corpusRecord(pair.ranking.id) == .assessment(pair.ranking))
    let imported = DrawingLibrary(directoryURL: fixture.root.appendingPathComponent("Imported"))
    #expect(try await imported.importDrawings(from: archive).contains(childRef))
    let transferred = try await imported.drawing(childRef)
    #expect(transferred.parent == child.parent && transferred.input == child.input && transferred.program == child.program)
    let transferredInput = try await imported.input(frozen.reference)
    #expect(transferredInput.record.originalJSON == frozen.record.originalJSON)
    #expect(transferredInput.photo.record.originalJSON == frozen.photo.record.originalJSON)
    if let receiptOutput = ProcessInfo.processInfo.environment["STROKE_PHASE4_FLOW_RECEIPT"] {
      let url = URL(fileURLWithPath: receiptOutput, isDirectory: true)
      try FileManager.default.copyItem(at: archive, to: url.appendingPathComponent("studio-redraw.zip"))
      try PortraitDrawingPreview.png(child).write(to: url.appendingPathComponent("studio-redraw.png"))
    }
    print("Studio redraw: EXIF source, retained crop and edit lineage; first action \(elapsed), \(afterSuccessor.compilations - baseline.compilations) compiles across two distinct heights, \(child.cachedSummary.pointCount) and \(successor.cachedSummary.pointCount) points; no compile for two native viewport renders")
    await imported.closeLibrary()
    await reopened.closeLibrary()
  }

  @Test("Redraw keeps the original material evidence and exact immutable parent")
  func retainedMaterial() async throws {
    let fixture = RedrawFixture()
    defer { fixture.removeRoot() }
    let data = try fixture.sourceBytes()
    let photo = try PortraitDrawingImages.photo(data: data, issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: .now)
    let profile = try DrawingMaterialProfileRevision(name: "Declared fixture width", nominalWidthMM: 1.2)
    let material = try PortraitMaterialContext(profile: profile, drawingHeightMM: 20)
    let style = try StrokeStyle(nominalLineWidth: profile.nominalWidthMM, penProfileID: PenProfileID(profile.id))
    let produced = try await fixture.producer.draw(input: .init(data: data, photo: photo),
      settings: .init(recipe: .standard, analysisOptions: fixture.options, strokeStyle: style, materialContext: material))
    let input = try #require(produced.pendingInput)
    let parent = try await fixture.library.retain(produced.drawing, reason: "material", closure: .init(input: input)).reference
    let original = try await fixture.library.drawing(parent)
    try await fixture.select(parent)
    let sizing = try await fixture.browser.redrawSizing(for: original)
    try await fixture.redraw(try #require(sizing.size(atHeight: 40)))
    let child = try #require(fixture.sketches.selected)
    #expect(child.reference != parent && child.parent == .present(parent) && child.input == original.input)
    #expect(child.units.intendedPhysicalFieldMM?.height == 40)
    #expect(child.units.nominalPenWidthMM == profile.nominalWidthMM)
    let immutable = try await fixture.library.drawing(parent)
    #expect(immutable.program == original.program && immutable.producer.originalJSON == original.producer.originalJSON)
    #expect(immutable.input == original.input)
    let claim = try JSONDecoder().decode(PortraitFlowProducerClaim.self, from: immutable.producer.originalJSON)
    #expect(claim.settings.materialContext == material)
    await fixture.close()
  }

  @Test("Unknown width preserves its absence while two Studio redraw requests invoke Flow at distinct heights")
  func redrawWithoutWidthEvidence() async throws {
    let fixture = RedrawFixture()
    defer { fixture.removeRoot() }
    let base = try await fixture.retainBase()
    let baseRef = try #require(base.reference)
    try await fixture.select(baseRef)
    let sizing = try await fixture.browser.redrawSizing(for: base)
    #expect(!sizing.hasWidthEvidence && base.units.nominalPenWidthMM == nil)
    let small = try #require(sizing.size(atHeight: 38))
    let large = try #require(sizing.size(atHeight: 110))
    let before = await fixture.host.statistics()
    try await fixture.redraw(small)
    let first = try #require(fixture.sketches.selected)
    let firstRef = try #require(first.reference)
    #expect(fixture.route.drawing == firstRef && first.parent == .present(baseRef))
    let successorSizing = try await fixture.browser.redrawSizing(for: first)
    #expect(!successorSizing.hasWidthEvidence && successorSizing.initialHeight == small.height)
    try await fixture.redraw(large)
    let second = try #require(fixture.sketches.selected)
    let secondRef = try #require(second.reference)
    #expect(secondRef != firstRef && fixture.route.drawing == secondRef && second.parent == .present(firstRef))
    #expect(first.input == base.input && second.input == base.input)
    for (drawing, recipe, requested) in [(first, baseRef, small), (second, firstRef, large)] {
      let artwork = try ArtistArtwork(drawing: drawing)
      #expect(artwork.estimate.policy.heightMM == requested.height)
      #expect(artwork.estimate.policy.penWidthMM == drawing.program.strokes.first?.style.nominalLineWidth)
      let claim = try JSONDecoder().decode(PortraitFlowProducerClaim.self, from: drawing.producer.originalJSON)
      #expect(claim.redrawRecipe == recipe && claim.redraw?.target == nil)
      #expect(claim.redraw?.requestedSize == requested)
      #expect(drawing.units.intendedPhysicalFieldMM?.height == requested.height)
      #expect(drawing.units.nominalPenWidthMM == nil && claim.settings.nominalPenWidthMM == nil)
    }
    let after = await fixture.host.statistics()
    #expect(after.compilations == before.compilations + 2)
    #expect(after.cacheHits == before.cacheHits + 2)
    let proof = await fixture.producer.redrawVerificationStatistics()
    #expect(proof.replays == 2 && proof.cacheHits == 1)
    await fixture.close()
  }

  @Test("Cancellation before artist admission and supersession after Library admission preserve the visible selection")
  func cancellationAndSelection() async throws {
    let fixture = RedrawFixture()
    defer { fixture.removeRoot() }
    let base = try await fixture.retainBase()
    let reference = try #require(base.reference)
    try await fixture.select(reference)
    let size = try #require(try await fixture.browser.redrawSizing(for: base).size(atHeight: 60))
    let before = await fixture.host.statistics()
    let cancelled = try #require(fixture.browser.redrawSelected(reference, at: size, route: fixture.navigation))
    fixture.browser.cancelRedraw()
    await cancelled.value
    #expect(fixture.route.drawing == reference && fixture.sketches.selected?.reference == reference)
    #expect(await fixture.host.statistics().compilations == before.compilations)
    #expect(try await fixture.library.drawings().entries.count == 1)

    let gate = DrawingEditCommitGate()
    defer { gate.release() }
    try await fixture.library.editGate(gate)
    let settling = try #require(fixture.browser.redrawSelected(reference, at: size, route: fixture.navigation))
    try #require(await gate.waitUntilHeld())
    #expect(fixture.browser.redrawPhase == .retaining && fixture.route.drawing == reference)
    // Return to the identical full reference. The collection epoch still
    // supersedes the admitted request and discards its visible completion.
    fixture.sketches.clearSelection()
    try fixture.sketches.selectLoaded(base)
    gate.release()
    await settling.value
    #expect(fixture.route.drawing == reference && fixture.sketches.selected?.reference == reference)
    #expect(fixture.browser.redrawPhase == nil && !fixture.browser.isBusy)
    let settled = try await fixture.library.drawings(in: .children(reference)).entries
    #expect(settled.count == 1)
    let retained = try await fixture.library.drawing(try #require(settled.first?.reference))
    #expect(retained.input == base.input && retained.parent == .present(reference))
    await fixture.close()
    #expect(await fixture.library.pendingEditResources().count == 0)
  }

  @Test("A failed save reuses that occurrence and compilation before and after SQL commit",
    arguments: [LibraryExchangeCatalogBoundary.beforeSQLCommit, .afterSQLCommit])
  func retrySameOccurrence(boundary: LibraryExchangeCatalogBoundary) async throws {
    let fixture = RedrawFixture()
    defer { fixture.removeRoot() }
    let base = try await fixture.retainBase()
    let reference = try #require(base.reference)
    try await fixture.select(reference)
    let size = try #require(try await fixture.browser.redrawSizing(for: base).size(atHeight: 60))
    try await fixture.library.editFault(boundary)
    try await fixture.redraw(size, expectsFailure: true)
    #expect(fixture.route.drawing == reference && fixture.sketches.selected?.reference == reference)
    let pending = try #require(await fixture.library.redrawPendingReference())
    let before = await fixture.host.statistics()
    try await fixture.library.editFault(nil)
    try await fixture.redraw(size)
    #expect(fixture.route.drawing == pending && fixture.sketches.selected?.reference == pending)
    #expect(await fixture.host.statistics().compilations == before.compilations)
    #expect(await fixture.host.statistics().cacheHits == before.cacheHits)
    #expect(try await fixture.library.drawings(in: .children(reference)).entries.map(\.reference) == [pending])
    #expect(await fixture.library.pendingEditResources().count == 0)
    await fixture.close()
  }

  enum RedrawRetryBoundary: CaseIterable {
    case beforeDurableStaging, beforeSQLCommit, afterSQLCommit
  }

  @Test("Abandoning an opted-in Redraw settles a failed save according to durable admission",
    arguments: RedrawRetryBoundary.allCases)
  func abandonedRedraw(boundary: RedrawRetryBoundary) async throws {
    let fixture = RedrawFixture()
    defer { fixture.removeRoot() }
    let base = try await fixture.retainBase()
    let ref = try #require(base.reference)
    try await fixture.select(ref)
    _ = try await fixture.library.setCorpusRetentionEnabled(true)
    let sizing = try await fixture.browser.redrawSizing(for: base)
    switch boundary {
    case .beforeDurableStaging: try await fixture.library.redrawStorageFault(true)
    case .beforeSQLCommit: try await fixture.library.editFault(.beforeSQLCommit)
    case .afterSQLCommit: try await fixture.library.editFault(.afterSQLCommit)
    }
    try await fixture.redraw(try #require(sizing.size(atHeight: 45)), expectsFailure: true)
    let pending = try #require(await fixture.library.redrawPendingReference())
    if boundary == .beforeDurableStaging { try await fixture.library.redrawStorageFault(false) }
    else { try await fixture.library.editFault(nil) }
    fixture.browser.cancelRedraw()
    await fixture.sketches.shutdown()
    let history = try await fixture.library.corpusHistory()
    let attempts: [CorpusAttempt] = history.compactMap { if case .attempt(let entry) = $0 { return entry }; return nil }
    let attempt = try #require(attempts.first)
    let admitted = boundary != .beforeDurableStaging
    #expect(attempts.count == 1)
    #expect(attempt.outcome == (admitted ? .accepted : .cancelled))
    #expect(attempt.drawing == (admitted ? pending : nil))
    #expect(fixture.route.drawing == ref)
    #expect(fixture.browser.corpusCaptureStatus.issue == nil)
    await fixture.library.closeLibrary()
  }

  @Test("Redraw retry after a recipe deletion requires durable ordering or live dependencies",
    arguments: RedrawRetryBoundary.allCases)
  func retryAfterRecipeDeletion(boundary: RedrawRetryBoundary) async throws {
    let fixture = RedrawFixture()
    defer { fixture.removeRoot() }
    let base = try await fixture.retainBase()
    let baseRef = try #require(base.reference)
    try await fixture.select(baseRef)
    let sizing = try await fixture.browser.redrawSizing(for: base)
    let small = try #require(sizing.size(atHeight: 38))
    let large = try #require(sizing.size(atHeight: 110))
    try await fixture.redraw(small)
    let activeRef = try #require(fixture.sketches.selected?.reference)
    switch boundary {
    case .beforeDurableStaging: try await fixture.library.redrawStorageFault(true)
    case .beforeSQLCommit: try await fixture.library.editFault(.beforeSQLCommit)
    case .afterSQLCommit: try await fixture.library.editFault(.afterSQLCommit)
    }
    try await fixture.redraw(large, expectsFailure: true)
    let pending = try #require(await fixture.library.redrawPendingReference())
    let compiler = await fixture.host.statistics()
    let proof = await fixture.producer.redrawVerificationStatistics()
    let durable = boundary != .beforeDurableStaging
    #expect(try await fixture.library.drawings(in: .children(activeRef)).entries.map(\.reference)
      == (boundary == .afterSQLCommit ? [pending] : []))

    if boundary == .beforeDurableStaging { try await fixture.library.redrawStorageFault(false) }
    else { try await fixture.library.editFault(nil) }
    try await fixture.library.delete(baseRef)
    #expect(try await fixture.library.drawings(in: .children(activeRef)).entries.map(\.reference)
      == (durable ? [pending] : []))
    try await fixture.redraw(large, expectsFailure: !durable)
    #expect(fixture.route.drawing == (durable ? pending : activeRef))
    #expect(try await fixture.library.drawings(in: .children(activeRef)).entries.map(\.reference)
      == (durable ? [pending] : []))
    if !durable { #expect(fixture.browser.error?.contains("exact retained Flow lineage or input") == true) }
    let afterCompiler = await fixture.host.statistics()
    #expect(afterCompiler.compilations == compiler.compilations && afterCompiler.cacheHits == compiler.cacheHits)
    let after = await fixture.producer.redrawVerificationStatistics()
    #expect(after.replays == proof.replays && after.cacheHits == proof.cacheHits)
    #expect(await fixture.library.pendingEditResources().count == 0)
    await fixture.close()
  }

  @Test("Unsupported source-free drawings and unavailable exact edit lineage cannot redraw")
  func unavailableRedraw() async throws {
    let fixture = RedrawFixture()
    defer { fixture.removeRoot() }
    let sourceFree = try await fixture.sketches.retain(DrawingEditFixture.value(), reason: "source-free")
    let sourceFreeRef = try #require(sourceFree.reference)
    try await fixture.select(sourceFreeRef)
    await #expect(throws: (any Error).self) { try await fixture.browser.redrawSizing(for: sourceFree) }
    try await fixture.redraw(.init(width: 60, height: 60), expectsFailure: true)
    #expect(fixture.browser.error?.contains("exact crop") == true)
    #expect(fixture.route.drawing == sourceFreeRef)

    let base = try await fixture.retainBase()
    let ref = try #require(base.reference)
    let edited = try await fixture.sketches.saveStrokeEdit(base: base,
      keptStrokeIDs: Array(base.program.strokes.dropLast().map(\.id)), parentIntentID: UUID(), editIntentID: UUID())
    let editRef = try #require(edited.reference)
    try await fixture.library.delete(ref)
    try await fixture.select(editRef)
    // An action retained from the previous control must reject its old full ref
    // even when the replacement is already loaded and matches the current route.
    let stale = fixture.browser.redrawSelected(sourceFreeRef, at: try .init(width: 60, height: 60), route: fixture.navigation)
    #expect(stale == nil && !fixture.browser.isBusy && fixture.route.drawing == editRef)
    await #expect(throws: (any Error).self) { try await fixture.browser.redrawSizing(for: edited) }
    try await fixture.redraw(.init(width: 60, height: 60), expectsFailure: true)
    #expect(fixture.browser.error?.contains("exact retained Flow lineage") == true)
    #expect(fixture.route.drawing == editRef && fixture.sketches.selected?.reference == editRef)
    #expect(try await fixture.library.drawings(in: .children(editRef)).entries.isEmpty)
    await fixture.close()
  }

  @Test("A warm redo cannot reuse a proof after an exact recipe ancestor is deleted")
  func deletedRecipeBehindWarmProof() async throws {
    let fixture = RedrawFixture()
    defer { fixture.removeRoot() }
    let base = try await fixture.retainBase()
    let baseRef = try #require(base.reference)
    try await fixture.select(baseRef)
    let sizing = try await fixture.browser.redrawSizing(for: base)
    let small = try #require(sizing.size(atHeight: 38))
    let large = try #require(sizing.size(atHeight: 110))
    try await fixture.redraw(small)
    let previous = try #require(fixture.sketches.selected?.reference)
    try await fixture.redraw(large)
    let descendant = try #require(fixture.sketches.selected?.reference)
    try await fixture.redraw(small)
    try await fixture.select(descendant)
    let before = await fixture.producer.redrawVerificationStatistics()
    #expect(before.replays == 3)
    let retained = try await fixture.library.drawings(in: .children(descendant)).entries.map(\.reference)
    try await fixture.library.delete(previous)

    try await fixture.redraw(large, expectsFailure: true)
    #expect(fixture.route.drawing == descendant)
    #expect(try await fixture.library.drawings(in: .children(descendant)).entries.map(\.reference) == retained)
    let after = await fixture.producer.redrawVerificationStatistics()
    #expect(after.replays == before.replays && after.cacheHits > before.cacheHits)

    let cold = DrawingLibraryBrowserModel.portraitStudio(sketches: fixture.sketches)
    let attempted = try #require(cold.redrawSelected(descendant, at: large, route: fixture.navigation))
    await attempted.value
    #expect(cold.error != nil && fixture.route.drawing == descendant)
    #expect(try await fixture.library.drawings(in: .children(descendant)).entries.map(\.reference) == retained)
    cold.close()
    await fixture.close()
  }

  @Test("Production redraw reproduces a cold opaque import and refuses self-consistent tampering")
  func opaqueImportsNeedRecipeProof() async throws {
    let source = RedrawFixture()
    let consumer = RedrawFixture()
    defer { source.removeRoot(); consumer.removeRoot() }
    let base = try await source.retainBase()
    let baseRef = try #require(base.reference)
    try await source.select(baseRef)
    let sizing = try await source.browser.redrawSizing(for: base)
    let small = try #require(sizing.size(atHeight: 38))
    let large = try #require(sizing.size(atHeight: 110))
    try await source.redraw(small)
    let legitimate = try #require(source.sketches.selected)
    let legitimateRef = try #require(legitimate.reference)
    let goodArchive = source.root.appendingPathComponent("exact.drawing.zip")
    try await source.library.exportDrawing(legitimateRef, to: goodArchive)
    #expect(try await consumer.library.importDrawings(from: goodArchive).contains(legitimateRef))
    let opaque = try await consumer.library.drawing(legitimateRef)
    #expect(!opaque.capabilities.producerVerified)
    try await consumer.select(legitimateRef)
    try await consumer.redraw(large)
    #expect(consumer.sketches.selected?.parent == .present(legitimateRef))
    let verified = await consumer.producer.redrawVerificationStatistics()
    #expect(verified.replays == 2)

    var differentRecipe = FlowArtistRecipe.standard.values
    differentRecipe[0] = 0.35
    let replacementRecipe = try JSONSerialization.jsonObject(
      with: DrawingArtifactCoding.encoder().encode(FlowArtistRecipe(values: differentRecipe)))
    try #require(base.program.strokes.count > 1)
    let unrelatedGeometry = try DrawingProgram(id: base.program.id, fieldExtent: base.program.fieldExtent,
      strokes: Array(base.program.strokes.dropLast()), source: base.program.source)

    for field in ["recipe", "crop", "program", "instructions", "redrawRecipe"] {
      let template = ["recipe", "crop", "program"].contains(field) ? base : legitimate
      var json = try ExchangeJSON.validate(template.producer.originalJSON)
      var program = template.program
      switch field {
      case "recipe":
        var settings = try #require(json["settings"] as? [String: Any])
        settings["recipe"] = replacementRecipe
        json["settings"] = settings
      case "crop":
        var settings = try #require(json["settings"] as? [String: Any])
        var options = try #require(settings["analysisOptions"] as? [String: Any])
        options["manualRegion"] = ["x": 0, "y": 0, "width": 1, "height": 1]
        settings["analysisOptions"] = options
        json["settings"] = settings
      case "program":
        program = unrelatedGeometry
        json["programHash"] = program.contentHash.description
      case "instructions":
        var authoring = try #require(json["redraw"] as? [String: Any])
        authoring["instructions"] = "Unrecorded author instruction"
        json["redraw"] = authoring
      default:
        json["redrawRecipe"] = try JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(legitimateRef))
      }
      let receipt = try DrawingProducerReceipt(id: template.producer.id, version: template.producer.version,
        recordJSON: JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes]))
      let altered = try Drawing(program: program, input: template.input, parent: template.parent,
        producer: receipt, units: template.units)
      let retained = try await source.library.retain(altered, reason: "synthetic-tamper").reference
      let archive = source.root.appendingPathComponent("altered-" + field + ".drawing.zip")
      try await source.library.exportDrawing(retained, to: archive)
      #expect(try await consumer.library.importDrawings(from: archive).contains(retained))
      let imported = try await consumer.library.drawing(retained)
      #expect(!imported.capabilities.producerVerified)
      try await consumer.select(retained)
      try await consumer.redraw(large, expectsFailure: true)
      #expect(consumer.sketches.selected?.reference == retained && consumer.route.drawing == retained)
      #expect(try await consumer.library.drawings(in: .children(retained)).entries.isEmpty)
    }
    await source.close()
    await consumer.close()
  }

}

@MainActor
private final class RedrawFixture {
  let root = DrawingEditFixture.root()
  let host = ArtistHost()
  let library: DrawingLibrary
  let sketches: PortraitSketchCollection
  let producer: PortraitFlowDrawingProducer
  let browser: DrawingLibraryBrowserModel
  var route = DrawingLibraryRoute()
  var directory: URL { root.appendingPathComponent("Studio") }
  var navigation: Binding<DrawingLibraryRoute> { .init(get: { self.route }, set: { self.route = $0 }) }
  let options = PortraitAnalysisOptions(cropToFace: false, removeBackground: false,
    manualRegion: .init(x: 0.125, y: 0.125, width: 0.75, height: 0.5))

  init() {
    library = DrawingLibrary(directoryURL: root.appendingPathComponent("Studio"))
    sketches = PortraitSketchCollection(library: library)
    producer = StudioArtists.flow.make(host: host)
    browser = .portraitStudio(sketches: sketches, redrawProducer: producer)
  }

  func sourceBytes() throws -> Data {
    let image = try PortraitImageAnalyzer.image(from: FlowAuthoringFixture.image(4))
    let data = NSMutableData()
    let encoded = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(encoded, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
    try #require(CGImageDestinationFinalize(encoded))
    return data as Data
  }

  func produce(photo: FrozenPhotoRecord, bytes: Data, recipe: FlowArtistRecipe = .standard,
    nominalWidthMM: Double? = nil, cache: PortraitFlowPreparationCache? = nil) async throws -> StudioArtistDraft<PortraitRenderResult> {
    let style = try StrokeStyle(nominalLineWidth: nominalWidthMM ?? 0.4,
      penProfileID: PenProfileID(UUID(uuidString: "D457EDB2-E655-4F6B-93E6-B7DFB596ED96")!))
    return try await producer.draw(input: .init(data: bytes, photo: photo),
      settings: .init(recipe: recipe, analysisOptions: options, strokeStyle: style, nominalPenWidthMM: nominalWidthMM),
      preparationCache: cache)
  }

  func retainComparedDrawings() async throws -> (photo: FrozenPhotoRecord, base: Drawing,
    alternative: Drawing, presentation: CorpusComparison, ranking: CorpusAssessment) {
    let bytes = try sourceBytes()
    let photo = try PortraitDrawingImages.photo(data: bytes, issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: .now)
    let cache = PortraitFlowPreparationCache()
    func retain(_ recipe: FlowArtistRecipe) async throws -> Drawing {
      let production = try await produce(photo: photo, bytes: bytes, recipe: recipe, nominalWidthMM: 0.8, cache: cache)
      let input = try #require(production.pendingInput)
      // The root is also authored under the current pen constraints. An
      // unfiltered legacy root at this width cannot supply comparison pixels.
      _ = try ArtistArtwork(drawing: production.drawing)
      let saved = try await library.retain(production.drawing, reason: "Synthetic pair", closure: .init(input: input))
      return try await library.drawing(saved.reference)
    }
    var different = FlowArtistRecipe.standard.values
    different[0] = 0.35
    let base = try await retain(.standard)
    let alternative = try await retain(.init(values: different))
    try #require(base.reference != alternative.reference && base.input == alternative.input)
    let candidates = try [base, alternative].map { drawing in
      let preview = CorpusPreviewRecipe(drawing)
      let ref = try #require(drawing.reference)
      return try CorpusPresentedCandidate(id: UUID(), drawing: ref, program: drawing.program,
        previewPNG: preview.render(drawing.program), previewRecipe: preview, source: photo.reference,
        attemptUnavailable: "Synthetic fixture uses retained Drawings directly.")
    }
    let presentation = CorpusComparison(id: UUID(), candidates: candidates,
      prompt: "Synthetic ordering", conditions: ["fixture": "retained-redraw"], source: photo.reference)
    let ranking = CorpusAssessment(id: UUID(), target: .comparison(presentation.id),
      author: .agent(model: "synthetic-fixture", revision: "1", rubric: "Array order"),
      answer: .ranking(groups: candidates.map { [$0.id] }, unranked: []))
    let consent = try #require(try await library.setCorpusRetentionEnabled(true))
    try await library.retainCorpusComparison(presentation, consent: consent)
    try await library.retainCorpusAssessment(ranking, consent: consent)
    _ = try await library.setCorpusRetentionEnabled(false)
    return (photo, base, alternative, presentation, ranking)
  }

  func retainBase() async throws -> Drawing {
    let bytes = try sourceBytes()
    let photo = try PortraitDrawingImages.photo(data: bytes, issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: .now)
    let production = try await produce(photo: photo, bytes: bytes)
    let input = try #require(production.pendingInput)
    let receipt = try await library.retain(production.drawing, reason: "synthetic", closure: .init(input: input))
    return try await library.drawing(receipt.reference)
  }

  func select(_ reference: DrawingRef, photo: PhotoRef? = nil, input: ImageInputRef? = nil) async throws {
    route.workspace = .drawingStudio
    route.showDrawing(reference, forPhoto: photo)
    route.input = input
    await browser.restore(route)
    try #require(sketches.selected?.reference == reference, Comment(rawValue: browser.error ?? "Missing selected drawing"))
  }

  func redraw(_ size: Size2<MachineSpace>, expectsFailure: Bool = false) async throws {
    let reference = try #require(route.drawing)
    let task = try #require(browser.redrawSelected(reference, at: size, route: navigation))
    await task.value
    #expect((browser.error != nil) == expectsFailure, Comment(rawValue: browser.error ?? "Redraw succeeded"))
    #expect(browser.redrawPhase == nil && !browser.isBusy)
  }

  func close() async {
    browser.close()
    await sketches.shutdown()
    await library.closeLibrary()
  }

  func removeRoot() { try? FileManager.default.removeItem(at: root) }
}

private extension DrawingLibrary {
  func redrawPendingReference() -> DrawingRef? { pendingRetentions.values.first?.reference }
  func redrawStorageFault(_ enabled: Bool) throws {
    try open()
    cachedExchangeCatalog = try LibraryExchangeCatalog(database: libraryDatabase()) { fault in
      if enabled && fault.boundary == .beforeStagingPublication { throw DrawingEditInjectedFailure.boundary }
    }
  }
}
