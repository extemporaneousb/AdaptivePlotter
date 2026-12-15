import AppKit
import CoreGraphics
import DrawingLibrary
import Foundation
import ImageIO
import PlotterEpisodeModel
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
import PortraitStudioUI
import SwiftUI
import Testing
@testable import PlotterApp

@Suite("Stroke through the native Drawing destination", .serialized)
@MainActor
struct StrokeDestinationWorkflowTests {
  @Test("The exact edited occurrence reaches the real destination and target checks run before any Draw")
  func editedStrokePreparation() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("stroke-destination-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let studioLibrary = DrawingLibrary(directoryURL: root.appendingPathComponent("studio"))
    let studio = PortraitSketchCollection(library: studioLibrary)
    let browser = DrawingLibraryBrowserModel(sketches: studio)
    var sourceRoute = DrawingLibraryRoute()
    let source = Binding(get: { sourceRoute }, set: { sourceRoute = $0 })
    await browser.restore(sourceRoute)
    let fixture = try await DrawingWorkbenchApplicationFixture.make()
    defer { fixture.stores.remove() }
    let app = fixture.application
    let spool = root.appendingPathComponent("transport")
    let client = DrawingDestinationClient(library: studioLibrary, root: spool)
    let delegate = AdaptivePlotterApplicationDelegate(composition: .init(application: app), destinationRoot: spool)
    delegate.restoreOperatorWindow = {}
    var layout = WorkbenchLayoutState(presented: [])
    var revealed: DrawingRef?
    let presentation = DrawingDestinationWindowPresentation(
      layout: Binding(get: { layout }, set: { layout = $0 }), didReveal: { revealed = $0 })
    delegate.completeDrawingDestinationRestoration(presentation.revealAction(application: app))

    func author(_ text: String) async throws -> Drawing {
      let draft = try #require(browser.beginStrokeAuthoring())
      draft.edit(text)
      await browser.saveStroke(draft, route: source).value
      try #require(browser.strokeDraft == nil, Comment(rawValue: draft.error ?? draft.diagnostic?.localizedDescription ?? "Source did not save"))
      return try #require(studio.selected)
    }

    func handoff(_ expected: Drawing) async throws -> DrawingPreparedTicket {
      let ref = try #require(expected.reference)
      var delivery: DrawingDestinationDelivery?
      await browser.sendSelected { selected, request in
        guard request.isCurrent, selected.reference == ref, selected.program == expected.program else {
          return "Unexpected handoff selection."
        }
        do {
          let pending = try await client.enqueue(.prepare(ref), drawing: ref)
          guard request.isCurrent else { return "Stale handoff." }
          delivery = pending
          delegate.application(NSApplication.shared, open: [
            DrawingDestinationFiles.requestURL(root: spool, client: pending.client, delivery: pending.id)
          ])
          await delegate.settleDrawingDocuments()
          return nil
        } catch { return error.localizedDescription }
      }
      #expect(browser.error == nil)
      #expect(revealed == ref && layout.isPresented(.drawing))
      let request = try #require(delivery)
      guard case .description(let destination) = try await app.drawingDestination.handle(.describe),
        case .prepared(let ticket) = try #require(try client.response(for: request, engine: destination.engine)) else {
        throw DrawingDestinationRefusal.preparationUnavailable
      }
      #expect(ticket.facts.drawing == ref && app.preparedDrawingIsCurrent(ticket))
      let received = try await app.receivedDrawings.library.drawing(ref)
      #expect(received.program == expected.program && received.parent == expected.parent && received.producer == expected.producer)
      #expect(received.units.nominalPenWidthMM == nil)
      return ticket
    }

    do {
      let beforePen = await fixture.machine.requestedPenCommands
      let beforeStrokes = await fixture.machine.requestedDrawingStrokes
      let beforeTravel = await fixture.machine.requestedFeeds
      let original = try await author("""
        FIELD 100 100
        STROKE 10 10 50 85 90 10
        STROKE 12 70 17 72
        STROKE 70 39 30 31
        """)
      let originalRef = try #require(original.reference)
      let editor = try #require(browser.beginEdit())
      await editor.load()
      editor.remove([original.program.strokes[1].id])
      #expect(await editor.save())
      #expect(browser.finishEdit(editor))
      let edited = try #require(studio.selected)
      sourceRoute.showDrawing(try #require(edited.reference))
      #expect(edited.parent == .present(originalRef))
      let ticket = try await handoff(edited)
      let importedOriginal = try await app.receivedDrawings.library.drawing(originalRef)
      #expect(importedOriginal.producer == original.producer && importedOriginal.program == original.program)

      let plan = try #require(app.drawingDraftSnapshot.artworkPlan)
      let execution = try #require(app.drawingDraftSnapshot.plan)
      #expect(ticket.facts.planHash == ExchangeDigest(execution.contentHash))
      #expect(ticket.facts.planID == execution.revisionID)
      #expect(app.drawingDraftSnapshot.authoredProgram == edited.program)
      #expect(plan.sourceProgramID == edited.program.id && plan.sourceProgramContentHash == edited.program.contentHash)
      #expect(plan.strokes.map(\.logicalStrokeID) == [original.program.strokes[0].id, original.program.strokes[2].id])
      let artworkIDs = Set(edited.program.strokes.map(\.id))
      let executionArtwork = execution.strokes.filter { artworkIDs.contains($0.logicalStrokeID) }
      #expect(executionArtwork.map(\.logicalStrokeID) == plan.strokes.map(\.logicalStrokeID))
      #expect(executionArtwork.map(\.path) == plan.strokes.map(\.path))
      for (logical, placed) in zip(edited.program.strokes, plan.strokes) {
        #expect(placed.path == (try plan.placement.applying(to: logical.path)))
        #expect(placed.style == logical.style && placed.semanticRole == logical.semanticRole)
      }
      try await fixture.submit(.assertPaperCoverage)
      try await waitUntil { app.drawingRunSnapshot?.readiness == .ready }

      // This nonzero path is valid text and valid artwork. Its placed X span
      // is below the controller's resolution, which only the target can decide.
      let tiny = try await author("FIELD 100 100\nSTROKE 40 40 40.004 40\n")
      _ = try await handoff(tiny)
      #expect(app.drawingDraftSnapshot.artworkPlan?.strokes.first?.logicalStrokeID == tiny.program.strokes.first?.id)
      try await fixture.submit(.assertPaperCoverage)
      let substep = "A complete stroke spans less than one configured controller step at this size."
      try await waitUntil {
        guard case .unavailable(let issue) = app.drawingRunSnapshot?.readiness else { return false }
        return issue.reason == .drawingDeviceAdmissionRefused && issue.detail.contains(substep)
      }
      #expect(await fixture.planGate.request == nil)
      #expect(try await app.receivedDrawings.library.records(kind: "adaptiveplotter.destination.job").isEmpty)
      #expect(await fixture.machine.requestedPenCommands == beforePen)
      #expect(await fixture.machine.requestedDrawingStrokes == beforeStrokes)
      #expect(await fixture.machine.requestedFeeds == beforeTravel)
      await app.shutdown()
    } catch {
      await app.shutdown()
      throw error
    }
    browser.close()
    await studio.shutdown()
    await studioLibrary.closeLibrary()
  }
  @Test("Studio redraw reaches real Plotter Prepare through simulated ports without pen or movement")
  func studioFlowRedrawPreparation() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("redraw-destination-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let studioLibrary = DrawingLibrary(directoryURL: root.appendingPathComponent("Studio"))
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("Plotter"))
    let studio = PortraitSketchCollection(library: studioLibrary)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: studio)
    let image = try #require(CGContext(data: nil, width: 70, height: 55, bitsPerComponent: 8, bytesPerRow: 280,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    image.setFillColor(CGColor(gray: 0.92, alpha: 1))
    image.fill(CGRect(x: 0, y: 0, width: 70, height: 55))
    image.setFillColor(CGColor(gray: 0.1, alpha: 1))
    image.fillEllipse(in: CGRect(x: 12, y: 9, width: 36, height: 37))
    let data = NSMutableData()
    let png = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(png, try #require(image.makeImage()), nil)
    try #require(CGImageDestinationFinalize(png))
    let bytes = data as Data
    let photo = try PortraitDrawingImages.photo(data: bytes, issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: .now)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID(UUID()))
    let production = try await PortraitFlowDrawingProducer().produce(input: .init(data: bytes, photo: photo),
      settings: .init(recipe: .standard, analysisOptions: .init(cropToFace: false, removeBackground: false), strokeStyle: style))
    let input = try #require(production.artifacts.drawingInput)
    let baseRef = try await studioLibrary.retain(production.drawing, reason: "synthetic", closure: .init(input: input)).reference
    var route = DrawingLibraryRoute()
    route.workspace = .drawingStudio
    route.showDrawing(baseRef, forPhoto: photo.reference)
    await browser.restore(route)
    let base = try #require(studio.selected)
    let sizing = try await browser.redrawSizing(for: base)
    let requested = try #require(sizing.size(atHeight: 38))
    let redraw = try #require(browser.redrawSelected(baseRef, at: requested, route: .init(get: { route }, set: { route = $0 })))
    await redraw.value
    try #require(browser.error == nil, Comment(rawValue: browser.error ?? "Redraw failed"))
    let child = try #require(studio.selected)
    let childRef = try #require(child.reference)
    #expect(childRef != baseRef && route.drawing == childRef && child.parent == .present(baseRef))
    let receipt = try JSONDecoder().decode(PortraitFlowProducerClaim.self, from: child.producer.originalJSON)
    #expect(receipt.redraw?.target == nil && receipt.redraw?.requestedSize == requested)
    let fixture = try await DrawingWorkbenchApplicationFixture.make(receivedDrawings: .init(library: library))
    defer { fixture.stores.remove() }
    let app = fixture.application
    let spool = root.appendingPathComponent("Transport")
    let client = DrawingDestinationClient(library: studioLibrary, root: spool)
    let delegate = AdaptivePlotterApplicationDelegate(composition: .init(application: app), destinationRoot: spool)
    delegate.restoreOperatorWindow = {}
    var layout = WorkbenchLayoutState(presented: [])
    var revealed: DrawingRef?
    let presentation = DrawingDestinationWindowPresentation(
      layout: .init(get: { layout }, set: { layout = $0 }), didReveal: { revealed = $0 })
    delegate.completeDrawingDestinationRestoration(presentation.revealAction(application: app))

    do {
      let beforePen = await fixture.machine.requestedPenCommands
      let beforeStrokes = await fixture.machine.requestedDrawingStrokes
      let beforeTravel = await fixture.machine.requestedFeeds
      let beforeBoundary = await fixture.machine.requestedBoundaryRequests
      var delivery: DrawingDestinationDelivery?
      await browser.sendSelected { selected, request in
        guard request.isCurrent, selected.reference == childRef else { return "Stale Studio redraw selection." }
        do {
          let pending = try await client.enqueue(.prepare(childRef), drawing: childRef)
          guard request.isCurrent else { return "Stale handoff." }
          delivery = pending
          delegate.application(NSApplication.shared, open: [
            DrawingDestinationFiles.requestURL(root: spool, client: pending.client, delivery: pending.id)
          ])
          await delegate.settleDrawingDocuments()
          return nil
        } catch { return error.localizedDescription }
      }
      #expect(browser.error == nil && revealed == childRef && layout.isPresented(.drawing))
      let request = try #require(delivery)
      guard case .description(let destination) = try await app.drawingDestination.handle(.describe),
        case .prepared(let ticket) = try #require(try client.response(for: request, engine: destination.engine)) else {
        throw DrawingDestinationRefusal.preparationUnavailable
      }
      #expect(ticket.facts.drawing == childRef && app.preparedDrawingIsCurrent(ticket))
      let exact = try await library.drawing(childRef)
      #expect(exact.program == child.program && exact.input == child.input && exact.parent == child.parent)
      #expect(exact.producer == child.producer)
      #expect(try await library.drawing(baseRef).program == base.program)
      #expect(try await library.input(input.reference).record.originalJSON == input.record.originalJSON)

      // Request a distinct placement size. The authored size and geometry stay
      // exact while the normal target preparation derives its own dimensions.
      let placedHeight = 45.0
      try await fixture.submit(.setUniformScale(placedHeight / child.program.fieldExtent.height))
      try await fixture.submit(.assertPaperCoverage)
      try await waitUntil { app.drawingRunSnapshot?.preparation.preparedPlot != nil }
      let plot = try #require(app.drawingRunSnapshot?.preparation.preparedPlot)
      let target = plot.preparation.capture.target
      #expect(plot.program == child.program && plot.plan == app.drawingDraftSnapshot.plan)
      #expect(target.resolutionEvidence.source == .simulation)
      #expect(abs(target.intendedSize.height - placedHeight) < 0.00001)
      #expect(target.intendedSize != requested)
      #expect(!app.preparedDrawingIsCurrent(ticket))
      #expect(await fixture.planGate.request == nil)
      #expect(try await library.records(kind: "adaptiveplotter.destination.job").isEmpty)
      #expect(await fixture.machine.requestedPenCommands == beforePen)
      #expect(await fixture.machine.requestedDrawingStrokes == beforeStrokes)
      #expect(await fixture.machine.requestedFeeds == beforeTravel)
      #expect(await fixture.machine.requestedBoundaryRequests == beforeBoundary)
      print("Studio destination: intended \(requested.height) mm, simulated \(target.intendedSize.height) mm, \(target.axisResolution.xStepsPerMM) × \(target.axisResolution.yStepsPerMM) steps/mm, zero pen/travel/stroke/boundary effects")
      await app.shutdown()
    } catch {
      await app.shutdown()
      throw error
    }
    browser.close()
    await studio.shutdown()
    await studioLibrary.closeLibrary()
  }

}
