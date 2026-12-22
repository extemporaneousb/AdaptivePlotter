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
@testable import PortraitStudioUI
import SwiftUI
import Testing
import Vision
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

      // A syntactically valid but sub-pen mark fails in Studio. It must
      // neither replace the selected occurrence nor reach the destination.
      let tiny = try #require(browser.beginStrokeAuthoring())
      tiny.edit("FIELD 100 100\nSTROKE 40 40 40.004 40\n")
      await browser.saveStroke(tiny, route: source).value
      #expect(browser.strokeDraft === tiny)
      #expect(tiny.error == ArtistArtwork.Refusal.detail(1).localizedDescription)
      #expect(studio.selected?.reference == edited.reference)
      #expect(sourceRoute.drawing == edited.reference)
      #expect(app.drawingDraftSnapshot.plan == execution)
      browser.dismissStrokeAuthoring()

      // Change only the simulated controller readback. The same accepted
      // program and placement now span less than one configured step.
      let readyPreview = try #require(app.drawingStudioPresentation.drawingPreview)
      #expect(try readyPreview.schedule() != nil)
      await fixture.machine.setDrawingStepsPerMM(0.001)
      await submitControllerSession(app, .requestPassiveProbe)
      try await waitUntil {
        guard case .refused(.unrepresentableStroke) = app.drawingRunSnapshot?.preparation else { return false }
        return true
      }
      #expect(app.drawingDraftSnapshot.plan == execution)
      #expect(app.drawingRunSnapshot?.readiness != .ready)
      let refused = app.drawingStudioPresentation
      #expect(refused.drawingPreview?.scheduledRenderKey == nil)
      #expect(refused.canvas.targetPreview?.renderGeometry == nil)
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
  @Test("A retained agent Drawing prepares through the public spool and yields attributable target context",
    arguments: [false, true])
  func codexArtworkPreparationAndTarget(photoBacked: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("codex-destination-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let studioLibrary = DrawingLibrary(directoryURL: root.appendingPathComponent("Studio"))
    let studio = PortraitSketchCollection(library: studioLibrary)
    let transport = PreparedTargetStudioFixture()
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: studio, codexTransport: transport)
    let fixture = try await DrawingWorkbenchApplicationFixture.make()
    defer { fixture.stores.remove() }
    let app = fixture.application
    let spool = root.appendingPathComponent("Transport")
    let client = DrawingDestinationClient(library: studioLibrary, root: spool)
    let delegate = AdaptivePlotterApplicationDelegate(composition: .init(application: app), destinationRoot: spool)
    delegate.restoreOperatorWindow = {}
    delegate.completeDrawingDestinationRestoration { _ in true }
    var route = DrawingLibraryRoute()
    let prepared: FrozenImageInputRecord?
    if photoBacked {
      let image = try #require(CGContext(data: nil, width: 70, height: 55, bitsPerComponent: 8, bytesPerRow: 280,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      image.setFillColor(CGColor(gray: 0.94, alpha: 1))
      image.fill(CGRect(x: 0, y: 0, width: 70, height: 55))
      image.setFillColor(CGColor(gray: 0.07, alpha: 1))
      image.fillEllipse(in: CGRect(x: 12, y: 9, width: 36, height: 37))
      let data = NSMutableData()
      let png = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
      CGImageDestinationAddImage(png, try #require(image.makeImage()), nil)
      try #require(CGImageDestinationFinalize(png))
      let bytes = data as Data
      let photo = try PortraitDrawingImages.photo(data: bytes, issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: .now)
      let native = try await StudioArtists.flow.make().draw(input: .init(data: bytes, photo: photo),
        settings: .init(recipe: .standard, analysisOptions: .init(cropToFace: false, removeBackground: false),
          strokeStyle: PortraitAuthoringModel.defaultStrokeStyle))
      let input = try #require(native.pendingInput)
      _ = try await studioLibrary.retain(native.drawing, reason: "synthetic contrast variant", closure: .init(input: input))
      route.focusPhoto(photo.reference)
      route.input = input.reference
      #expect(try await studioLibrary.input(input.reference).record.supportsSourceProjection)
      #expect(!(try await studioLibrary.input(input.reference).record.supportedSemantics))
      prepared = input
    } else { prepared = nil }
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)

    do {
      let beforePen = await fixture.machine.requestedPenCommands
      let beforeStrokes = await fixture.machine.requestedDrawingStrokes
      let beforeTravel = await fixture.machine.requestedFeeds
      if photoBacked { _ = try await studioLibrary.setCorpusRetentionEnabled(true) }
      let draft = try #require(browser.beginCodexAuthoring(route: route))
      draft.instruction = "Draw two synthetic sailboat marks."
      draft.usePhoto = photoBacked
      draft.approval = true
      await browser.generateCodex(draft, correcting: false, route: navigation).value
      let basisID = try #require(draft.candidate?.value.attempt)
      await browser.saveCodex(draft, route: navigation).value
      let drawing = try #require(studio.selected)
      let reference = try #require(drawing.reference)
      #expect(drawing.producer.id == CodexStrokeProfile.producer)
      if photoBacked { try await studioLibrary.reserveCorpusSplit(for: basisID, split: .heldOut) }

      func send(_ reference: DrawingRef) async throws -> DrawingDestinationDelivery {
        var result: DrawingDestinationDelivery?
        await browser.sendSelected { drawing, request in
          guard drawing.reference == reference, request.isCurrent else { return "Selection changed" }
          do {
            let delivery = try await client.enqueue(.prepare(reference), drawing: reference)
            result = delivery
            delegate.application(NSApplication.shared, open: [
              DrawingDestinationFiles.requestURL(root: spool, client: delivery.client, delivery: delivery.id)
            ])
            await delegate.settleDrawingDocuments()
            return nil
          } catch { return error.localizedDescription }
        }
        #expect(browser.error == nil)
        return try #require(result)
      }

      guard case .description(let destination) = try await app.drawingDestination.handle(.describe) else {
        throw DrawingDestinationRefusal.invalidDelivery
      }
      let first = try await send(reference)
      guard case .prepared(let firstTicket) = try #require(try client.response(for: first, engine: destination.engine)) else {
        throw DrawingDestinationRefusal.preparationUnavailable
      }
      #expect(firstTicket.facts.drawing == reference)
      #expect(try await client.recoverPendingResponses().first?.reply == .prepared(firstTicket))
      if app.drawingDraftSnapshot.drawBorder != photoBacked { try await fixture.submit(.setDrawBorder(photoBacked)) }
      try await fixture.submit(.assertPaperCoverage)
      try await waitUntil { app.drawingRunSnapshot?.readiness == .ready }
      let plot = try #require(app.drawingRunSnapshot?.preparation.preparedPlot)
      if photoBacked {
        let preview = try #require(app.drawingStudioPresentation.drawingPreview)
        #expect(preview.plan == plot.plan && preview.capturedDevice == plot.preparation.capture)
        try await mountPreparedPlot(preview)
      }
      let second = try await send(reference)
      let responseURL = DrawingDestinationFiles.responseURL(root: spool, engine: destination.engine,
        client: second.client, delivery: second.id)
      let genuineBytes = try Data(contentsOf: responseURL)
      let genuine = try DrawingDestinationFiles.read(DrawingDestinationResponse.self, from: responseURL)
      guard case .prepared(let correlatedTicket) = genuine.reply else { throw DrawingDestinationRefusal.preparationUnavailable }
      let receivingLibrary = app.receivedDrawings.library
      let options = try await receivingLibrary.asset(correlatedTicket.facts.options.object)
      let decodedOptions = try JSONDecoder().decode(DrawingDestinationOptions.self, from: options)
      let planData = try await receivingLibrary.asset(correlatedTicket.facts.plan.object)
      let exactPlan = try JSONDecoder().decode(ExecutionPlanRevision.self, from: planData)
      #expect(decodedOptions.drawBorder == photoBacked)
      #expect(exactPlan == plot.plan && (app.observedAuthoringTarget(correlatedTicket) != nil))
      #expect(decodedOptions.drawBorder == (exactPlan.sourceProgramContentHash != drawing.program.contentHash))
      let observation = try #require(genuine.authoringTarget)
      #expect(observation.drawing == reference && observation.delivery == second.id)
      #expect(observation.planID == plot.plan.revisionID && observation.planHash == ExchangeDigest(plot.plan.contentHash))
      // This fixture runs all I/O through disposable ports while exercising the
      // ordinary live workbench environment. Preserve the raw declaration.
      #expect(observation.target == plot.preparation.capture.target && observation.environment == .live)
      #expect(correlatedTicket.authoringTargetDigest == (try DrawingDestinationAuthoringTarget.targetDigest(observation.target)))

      var json = try #require(JSONSerialization.jsonObject(with: genuineBytes) as? [String: Any])
      var altered = try #require(json["authoringTarget"] as? [String: Any])
      altered["delivery"] = first.id.uuidString
      json["authoringTarget"] = altered
      try JSONSerialization.data(withJSONObject: json).write(to: responseURL)
      #expect(throws: DrawingDestinationRefusal.invalidDelivery) { try client.response(for: second, engine: destination.engine) }
      // Keep the exact outer reply and ticket. Substitute a target fact while
      // leaving its published digest untouched.
      altered["delivery"] = second.id.uuidString
      var forgedTarget = try #require(altered["target"] as? [String: Any])
      forgedTarget["wireIncrementMM"] = 0.002
      altered["target"] = forgedTarget
      json["authoringTarget"] = altered
      try JSONSerialization.data(withJSONObject: json).write(to: responseURL)
      #expect(throws: DrawingDestinationRefusal.invalidDelivery) { try client.response(for: second, engine: destination.engine) }
      var rebound = try #require(json["authoringTarget"] as? [String: Any])
      rebound["target"] = try #require((JSONSerialization.jsonObject(with: genuineBytes) as? [String: Any])?["authoringTarget"] as? [String: Any])["target"]
      rebound["environment"] = "simulation"
      let reboundProof = try JSONDecoder().decode(DrawingDestinationAuthoringTarget.self,
        from: JSONSerialization.data(withJSONObject: rebound))
      json["authoringTarget"] = rebound
      json["authoringTargetDigest"] = try reboundProof.evidenceDigest().description
      try JSONSerialization.data(withJSONObject: json).write(to: responseURL)
      #expect(throws: DrawingDestinationRefusal.invalidDelivery) { try client.response(for: second, engine: destination.engine) }
      try genuineBytes.write(to: responseURL)
      let acknowledged = try #require(try await client.recoverPendingResponses().first)
      #expect(acknowledged.authoringTarget == observation && acknowledged.reply == genuine.reply)
      if let prepared {
        let targeted = try #require(browser.beginCodexAuthoring(route: route, observation: observation))
        #expect(targeted.observation == observation && !targeted.useTarget && targeted.usePhoto)
        #expect(targeted.photoReference == prepared.reference && !targeted.approval && !targeted.canGenerate)
        targeted.instruction = "Draw the synthetic photo using the captured target constraints."
        targeted.useTarget = true
        targeted.approval = true
        await browser.generateCodex(targeted, correcting: false, route: navigation).value
        let candidate = try #require(targeted.candidate, Comment(rawValue: targeted.message ?? "No targeted agent candidate"))
        #expect(candidate.value.target == observation.target && candidate.value.requestedSize == observation.target.intendedSize)
        #expect(candidate.value.drawing.input == .present(prepared.reference))
        let request = try #require(await transport.requests.last)
        let constraints = try #require(try PreparedTargetStudioFixture.packet(request)["target"] as? [String: Any])
        #expect(request.images.count == 1 && constraints["widthMM"] as? Double == observation.target.intendedSize.width)
        #expect(constraints["heightMM"] as? Double == observation.target.intendedSize.height)
        #expect(constraints["xStepsPerMM"] as? Double == observation.target.axisResolution.xStepsPerMM)
        #expect(constraints["yStepsPerMM"] as? Double == observation.target.axisResolution.yStepsPerMM)
        #expect(constraints["wireIncrementMM"] as? Double == observation.target.wireIncrementMM)
        #expect(!request.prompt.contains(observation.target.resolutionEvidence.probeID.uuidString))
        #expect(!request.prompt.contains(reference.revision.uuidString))
        await browser.saveCodex(targeted, route: navigation).value
        let saved = try #require(studio.selected)
        let savedRef = try #require(saved.reference)
        let isolatedAttempt = try await studioLibrary.freezeCorpus(includedAsOf: Date())
        let exactWitness = try #require(JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(observation)) as? [String: Any])
        var substituted = exactWitness
        var target = try #require(substituted["target"] as? [String: Any])
        target["wireIncrementMM"] = observation.target.wireIncrementMM * 2
        substituted["target"] = target
        let changedTarget = try JSONDecoder().decode(DrawingTarget.self, from: JSONSerialization.data(withJSONObject: target))
        let correlation = PrepareCorrelator(observation, target: changedTarget)
        substituted["correlationDigest"] = ExchangeDigest.hash(try DrawingArtifactCoding.encoder().encode(correlation)).description
        let alternate = try JSONDecoder().decode(DrawingDestinationAuthoringTarget.self,
          from: JSONSerialization.data(withJSONObject: substituted))
        #expect(alternate.ticket == observation.ticket && alternate.ticketDigest == observation.ticketDigest)
        #expect(throws: DrawingDestinationRefusal.invalidDelivery) { try alternate.verify() }
        try rejectRepinnedPrepareWitness(in: isolatedAttempt.directory, root: root, attempt: candidate.value.attempt,
          name: "substituted-device-fact", replacement: substituted, provenanceTarget: target)

        #expect(savedRef != reference)
        #expect(!browser.canCompareDrawing(saved))
        await #expect(throws: (any Error).self) {
          _ = try await StudioComparison.prepare(in: studioLibrary, drawing: savedRef, epoch: UUID(), flowFirst: true)
        }
        // The current crop question explicitly has no device target. Exercise
        // target-aware native authoring and destination delivery separately.
        let source = try #require(candidate.value.photo)
        let nativeID = UUID()
        let capture = try #require(await PortraitCorpusCapture.begin(studioLibrary, id: nativeID,
          source: prepared.photo.reference))
        await capture.sink.record(.artifact(.preparedInput, source.png))
        let produced = try await StudioArtists.flow.make().matchedFlow(retainedInput: prepared, raster: source.raster,
          style: candidate.value.style, size: observation.target.intendedSize, target: observation.target,
          budget: candidate.value.budget, attempt: .sample(nativeID), capture: capture.sink)
        let nativeRef = try await studioLibrary.retain(produced.drawing, reason: "synthetic target control").reference
        await capture.finish(drawing: nativeRef, boundInput: produced.drawing.input,
          previewRecipe: .init(physicalHeightMM: observation.target.intendedSize.height, appearance: candidate.value.appearance))
        route.showDrawing(nativeRef, forPhoto: prepared.photo.reference)
        await browser.restore(route)
        #expect(studio.selected?.reference == nativeRef)
        let nativeEditor = try #require(browser.beginEdit())
        await nativeEditor.load()
        #expect(nativeEditor.canSave && nativeEditor.base.reference == nativeRef)
        browser.dismissEditor()
        let baselineDelivery = try await send(nativeRef)
        guard case .prepared(let baselineTicket) = try #require(try client.response(for: baselineDelivery, engine: destination.engine)) else {
          throw DrawingDestinationRefusal.preparationUnavailable
        }
        #expect(baselineTicket.facts.drawing == nativeRef && baselineTicket.id != firstTicket.id)
        route.showDrawing(savedRef, forPhoto: prepared.photo.reference)
        await browser.restore(route)
        let result = try await send(savedRef)
        guard case .prepared(let newTicket) = try #require(try client.response(for: result, engine: destination.engine)) else {
          throw DrawingDestinationRefusal.preparationUnavailable
        }
        #expect(newTicket.facts.drawing == savedRef && newTicket.id != firstTicket.id)
        let records = try await studioLibrary.corpusHistory()
        let targetedAttempts = records.compactMap { record -> CorpusAttempt? in
          if case .attempt(let attempt) = record, attempt.provenance?.target == observation.target { return attempt }
          return nil
        }
        #expect(targetedAttempts.count == 2 && browser.corpusCaptureStatus.issue == nil)
        let agentAttempt = try #require(targetedAttempts.first { $0.provenance?.identity.artist == CodexStrokeProfile.producer })
        #expect(agentAttempt.targetBasisAttempt == basisID)
        #expect(agentAttempt.evidence.first { $0.role == .targetObservation }?.blob.digest == (try observation.evidenceDigest()))
        #expect(targetedAttempts.allSatisfy { $0.provenance?.budget == candidate.value.budget && $0.provenance?.requestedSize == observation.target.intendedSize })
        let frozen = try await studioLibrary.freezeCorpus(includedAsOf: Date().addingTimeInterval(1))
        let isolated = root.appendingPathComponent("TargetComparisonFreeze")
        try FileManager.default.copyItem(at: frozen.directory, to: isolated)
        let independentlyVerified = try CorpusSnapshot.verify(directory: isolated, expected: frozen.digest)
        #expect(independentlyVerified.recordCount == records.count)
        let heldGroup = try #require(independentlyVerified.manifest.entries.first { $0.id == basisID }).group
        #expect(independentlyVerified.manifest.entries.allSatisfy { $0.group == heldGroup && $0.disposition == .included(.heldOut) })
        let witness = try #require(agentAttempt.evidence.first { $0.role == .targetObservation })
        let witnessJSON = try #require(JSONSerialization.jsonObject(with: witness.blob.bytes) as? [String: Any])
        let onlyTarget = ["target": try #require(witnessJSON["target"])]
        try rejectRepinnedPrepareWitness(in: isolated, root: root, attempt: agentAttempt.id, name: "missing-basis", replacement: onlyTarget)
        var changedWitness = witnessJSON
        changedWitness["environment"] = "simulation"
        try rejectRepinnedPrepareWitness(in: isolated, root: root, attempt: agentAttempt.id, name: "rebound-environment", replacement: changedWitness)
        changedWitness = witnessJSON
        changedWitness["delivery"] = first.id.uuidString
        try rejectRepinnedPrepareWitness(in: isolated, root: root, attempt: agentAttempt.id, name: "rebound-delivery", replacement: changedWitness)
        changedWitness = witnessJSON
        changedWitness["engine"] = UUID().uuidString
        try rejectRepinnedPrepareWitness(in: isolated, root: root, attempt: agentAttempt.id, name: "rebound-engine", replacement: changedWitness)
        changedWitness = witnessJSON
        changedWitness["ticketDigest"] = ExchangeDigest.hash(Data("wrong ticket".utf8)).description
        try rejectRepinnedPrepareWitness(in: isolated, root: root, attempt: agentAttempt.id, name: "rebound-ticket", replacement: changedWitness)
        changedWitness = witnessJSON
        var wrongPlacement = try #require(changedWitness["placement"] as? [String: Any])
        wrongPlacement["machineAnchor"] = ["x": 5, "y": 10]
        changedWitness["placement"] = wrongPlacement
        try rejectRepinnedPrepareWitness(in: isolated, root: root, attempt: agentAttempt.id, name: "rebound-placement", replacement: changedWitness)
        if let output = ProcessInfo.processInfo.environment["STUDIO_CODEX_FIXTURE_OUTPUT"] {
          let directory = URL(fileURLWithPath: output, isDirectory: true)
          try FileManager.default.copyItem(at: isolated, to: directory.appendingPathComponent("target-snapshot"))
          try (frozen.digest.description + "\n").write(to: directory.appendingPathComponent("target-pin.txt"),
            atomically: true, encoding: .utf8)
          try Data(contentsOf: responseURL).write(to: directory.appendingPathComponent("target-prepare.json"))
          try planData.write(to: directory.appendingPathComponent("target-plan.json"))
        }
        // A new blank sample cannot reclassify the earlier held-out photo artwork
        // merely because it supplies no photo of its own.
        route.showDrawing(reference, forPhoto: prepared.photo.reference)
        await browser.restore(route)
        let blank = try #require(browser.beginCodexAuthoring(route: route, observation: observation))
        blank.usePhoto = false
        blank.instruction = "Draw a blank study with the selected physical constraints."
        blank.useTarget = true
        blank.approval = true
        await browser.generateCodex(blank, correcting: false, route: navigation).value
        let blankStudy = try #require(blank.candidate?.value)
        #expect(blankStudy.drawing.input == .none)
        let blankID = blankStudy.attempt
        await browser.saveCodex(blank, route: navigation).value
        try await studioLibrary.reserveCorpusSplit(for: blankID, split: .training)
        let bridged = try await studioLibrary.freezeCorpus(includedAsOf: Date().addingTimeInterval(1))
        let checkedBridge = try CorpusSnapshot.verify(directory: bridged.directory, expected: bridged.digest)
        let blankEntry = try #require(checkedBridge.manifest.entries.first { $0.id == blankID })
        #expect(blankEntry.group == heldGroup && blankEntry.declaredDependencies == [basisID])
        #expect(checkedBridge.manifest.groups.first { $0.id == heldGroup }?.reservations == [.heldOut, .training])
        #expect(checkedBridge.manifest.entries.allSatisfy { if case .inspection = $0.disposition { return true }; return false })
        #expect(throws: CorpusError.self) { try CorpusSnapshot.verifyCombined([independentlyVerified, checkedBridge]) }

        // Cancellation reaches the active model task. A previously frozen
        // Prepare basis must still be resolved during evidence settlement.
        let priorAttempts = Set(try await studioLibrary.corpusHistory().map(\.id))
        route.showDrawing(reference, forPhoto: prepared.photo.reference)
        await browser.restore(route)
        let cancelled = try #require(browser.beginCodexAuthoring(route: route, observation: observation))
        cancelled.usePhoto = false
        cancelled.instruction = "Draw a synthetic cancellation control."
        cancelled.useTarget = true
        cancelled.approval = true
        await transport.holdNextAuthoring()
        let work = browser.generateCodex(cancelled, correcting: false, route: navigation)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !(await transport.isHoldingAuthoring), cancelled.busy, ContinuousClock.now < deadline {
          try await Task.sleep(for: .milliseconds(5))
        }
        let atProvider = await transport.isHoldingAuthoring
        browser.dismissCodexAuthoring()
        await transport.releaseAuthoring()
        await work.value
        await browser.stopCodexWork()
        #expect(atProvider)
        let updates = try await studioLibrary.corpusHistory().filter { !priorAttempts.contains($0.id) }
        let record = try #require(updates.first, Comment(rawValue: browser.corpusCaptureStatus.issue?.message ?? "Missing cancelled target attempt"))
        guard case .attempt(let witness) = record else { throw CorpusError.invalid("Missing cancelled target attempt.") }
        #expect(updates.count == 1 && witness.outcome == .cancelled && witness.program == nil && witness.drawing == nil)
        #expect(witness.provenance?.target == observation.target && witness.targetBasisAttempt == basisID)
        #expect(browser.corpusCaptureStatus.issue == nil)


      }

      let received = try await app.receivedDrawings.library.drawing(reference)
      #expect(received.program == drawing.program && received.producer == drawing.producer)
      if let prepared {
        let copied = try await app.receivedDrawings.library.input(prepared.reference)
        #expect(received.input == .present(prepared.reference))
        #expect(copied.record.originalJSON == prepared.record.originalJSON && copied.photo.reference == prepared.photo.reference)
      } else {
        #expect(received.input == .none)
      }
      #expect(await fixture.machine.requestedPenCommands == beforePen)
      #expect(await fixture.machine.requestedDrawingStrokes == beforeStrokes)
      #expect(await fixture.machine.requestedFeeds == beforeTravel)
      #expect(try await app.receivedDrawings.library.records(kind: "adaptiveplotter.destination.job").isEmpty)
      await app.shutdown()
    } catch {
      await app.shutdown()
      throw error
    }
    browser.close()
    await studio.shutdown()
    await studioLibrary.closeLibrary()
  }

  private struct PrepareCorrelator: Encodable {
    let drawing: DrawingRef
    let delivery: UUID
    let client: UUID
    let engine: UUID
    let request: ExchangeDigest
    let ticket: ExchangeDigest
    let target: DrawingTarget
    let field: Size2<FieldSpace>

    init(_ witness: DrawingDestinationAuthoringTarget, target: DrawingTarget) {
      drawing = witness.drawing; delivery = witness.delivery; client = witness.client; engine = witness.engine
      request = witness.requestDigest; ticket = witness.ticketDigest; self.target = target; field = witness.sourceField
    }
  }

  private func rejectRepinnedPrepareWitness(in snapshot: URL, root: URL, attempt: UUID,
    name: String, replacement: [String: Any], provenanceTarget: [String: Any]? = nil) throws {
    let forged = root.appendingPathComponent(name)
    try FileManager.default.copyItem(at: snapshot, to: forged)
    let payload = forged.appendingPathComponent("record-" + attempt.uuidString.lowercased() + ".json")
    var record = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: payload)) as? [String: Any])
    var caseValue = try #require(record["attempt"] as? [String: Any])
    var fields = try #require(caseValue["_0"] as? [String: Any])
    var evidence = try #require(fields["evidence"] as? [[String: Any]])
    let index = try #require(evidence.firstIndex { $0["role"] as? String == "targetObservation" })
    let supplied = try JSONSerialization.data(withJSONObject: replacement, options: [.sortedKeys, .withoutEscapingSlashes])
    let proof = try? JSONDecoder().decode(DrawingDestinationAuthoringTarget.self, from: supplied)
    let newBytes = try proof.map { try DrawingArtifactCoding.encoder().encode($0) } ?? supplied
    let digest = ExchangeDigest.hash(newBytes).description
    evidence[index]["blob"] = ["bytes": newBytes.base64EncodedString(), "digest": digest]
    fields["evidence"] = evidence
    var provenance = try #require(fields["provenance"] as? [String: Any])
    let oldSettings64 = try #require(provenance["settingsJSON"] as? String)
    let oldSettings = try #require(Data(base64Encoded: oldSettings64))
    var settings = try #require(JSONSerialization.jsonObject(with: oldSettings) as? [String: Any])
    settings["targetObservation"] = digest
    provenance["settingsJSON"] = try JSONSerialization.data(withJSONObject: settings,
      options: [.sortedKeys, .withoutEscapingSlashes]).base64EncodedString()
    if let provenanceTarget { provenance["target"] = provenanceTarget }
    fields["provenance"] = provenance
    caseValue["_0"] = fields
    record["attempt"] = caseValue
    let typed = try JSONDecoder().decode(CorpusRecord.self, from: JSONSerialization.data(withJSONObject: record))
    let encoded = try DrawingArtifactCoding.encoder().encode(typed)
    try encoded.write(to: payload)
    let manifestPath = forged.appendingPathComponent("manifest.json")
    var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestPath)) as? [String: Any])
    var entries = try #require(manifest["entries"] as? [[String: Any]])
    let entry = try #require(entries.firstIndex { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == attempt })
    entries[entry]["digest"] = ExchangeDigest.hash(encoded).description
    entries[entry]["byteCount"] = encoded.count
    manifest["entries"] = entries
    let typedManifest = try JSONDecoder().decode(CorpusSnapshotManifest.self, from: JSONSerialization.data(withJSONObject: manifest))
    let pinned = try DrawingArtifactCoding.encoder().encode(typedManifest)
    try pinned.write(to: manifestPath)
    let error = #expect(throws: (any Error).self) { try CorpusSnapshot.verify(directory: forged, expected: .hash(pinned)) }
    #expect(error != nil)
  }

  private func mountPreparedPlot(_ preview: DrawingStudioPreview) async throws {
    let view = DrawingStudioPlanPreviewView(preview: preview, imageHeight: 320)
      .padding(12).frame(width: 560, height: 420).background(.white).environment(\.colorScheme, .light)
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: .init(x: -10_000, y: -10_000, width: 560, height: 420),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    // Schedule validation runs off the main actor. Wait for the actual
    // caption so the loading indicator cannot satisfy this assertion.
    let deadline = ContinuousClock.now.advanced(by: .seconds(8))
    var recognized = ""
    var mounted: NSBitmapImageRep?
    repeat {
      try await Task.sleep(for: .milliseconds(40))
      host.layoutSubtreeIfNeeded()
      window.display()
      host.display()
      let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      let image = try #require(bitmap.cgImage)
      let text = VNRecognizeTextRequest()
      text.recognitionLevel = .accurate
      try VNImageRequestHandler(cgImage: image).perform([text])
      recognized = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
      if recognized.localizedCaseInsensitiveContains("Scheduled paths start") {
        mounted = bitmap
        break
      }
    } while ContinuousClock.now < deadline
    let bitmap = try #require(mounted, Comment(rawValue: "Schedule did not mount. Recognized \(recognized)"))
    #expect(recognized.localizedCaseInsensitiveContains("Prepared plot"), Comment(rawValue: recognized))
    #expect(!recognized.localizedCaseInsensitiveContains("Loading scheduled paths"))
    let schedule = try #require(try preview.schedule())
    let plane = try #require(schedule.plane.geometry(in: CGSize(width: 536, height: 320)))
    #expect(plane.paths.count == schedule.geometry.paths.count && plane.paths.count >= 2)
    if let output = ProcessInfo.processInfo.environment["STUDIO_CODEX_FIXTURE_OUTPUT"] {
      let url = URL(fileURLWithPath: output).appendingPathComponent("AdaptivePlotterCodexPrepared.png")
      try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }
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
    let production = try await StudioArtists.flow.make().draw(input: .init(data: bytes, photo: photo),
      settings: .init(recipe: .standard, analysisOptions: .init(cropToFace: false, removeBackground: false), strokeStyle: style))
    let input = try #require(production.pendingInput)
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

      // The current Flow redraw already checks clearance at the requested
      // 38 mm. Shrinking to 10 mm makes the same marks too close for this pen.
      try await fixture.submit(.setUniformScale(10 / child.program.fieldExtent.height))
      try await fixture.submit(.assertPaperCoverage)
      let small = try #require(app.drawingDraftSnapshot.plan)
      try await waitUntil { app.drawingRunSnapshot?.preparationPlanID == small.revisionID }
      #expect(app.drawingRunSnapshot?.preparation == .refused(.insufficientMaterialDetail))
      #expect(app.drawingStudioPresentation.drawingPreview?.scheduledRenderKey == nil)
      #expect(app.drawingStudioPresentation.canvas.targetPreview?.renderGeometry == nil)
      #expect(app.drawingDraftSnapshot.authoredProgram == child.program)
      #expect(!app.preparedDrawingIsCurrent(ticket))
      #expect(await fixture.planGate.request == nil)

      let placedHeight = 60.0
      try await fixture.submit(.setUniformScale(placedHeight / child.program.fieldExtent.height))
      try await fixture.submit(.assertPaperCoverage)
      let large = try #require(app.drawingDraftSnapshot.plan)
      try await waitUntil { app.drawingRunSnapshot?.preparationPlanID == large.revisionID }
      let plot = try #require(app.drawingRunSnapshot?.preparation.preparedPlot)
      let restored = try #require(app.drawingStudioPresentation.drawingPreview)
      #expect(try restored.schedule()?.key.capture == plot.preparation.capture)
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


private actor PreparedTargetStudioFixture: CodexModelTransport {
  nonisolated let identity = CodexModelIdentity(model: "Prepare fixture", revision: "1")
  private(set) var requests: [CodexModelRequest] = []
  private var shouldHoldAuthoring = false
  private var heldAuthoring: CheckedContinuation<Void, Never>?

  var isHoldingAuthoring: Bool { heldAuthoring != nil }
  func holdNextAuthoring() { shouldHoldAuthoring = true }
  func releaseAuthoring() {
    heldAuthoring?.resume()
    heldAuthoring = nil
    shouldHoldAuthoring = false
  }

  static func packet(_ request: CodexModelRequest) throws -> [String: Any] {
    let json = try #require(request.prompt.split(separator: "\n").last)
    return try ExchangeJSON.validate(Data(json.utf8))
  }

  func invoke(_ request: CodexModelRequest) async throws -> CodexModelResponse {
    requests.append(request)
    if shouldHoldAuthoring {
      shouldHoldAuthoring = false
      await withCheckedContinuation { heldAuthoring = $0 }
    }
    let packet = try Self.packet(request)
    let width = try #require(packet["fieldWidth"] as? Double)
    let height = try #require(packet["fieldHeight"] as? Double)
    let a = "\(width * 0.2) \(height * 0.2)"
    let b = "\(width * 0.5) \(height * 0.8)"
    let c = "\(width * 0.8) \(height * 0.2)"
    return .init(bytes: Data("FIELD \(width) \(height)\nSTROKE \(a) \(b) \(c)\nSTROKE \(a) \(c)\n".utf8), identity: identity)
  }
}
