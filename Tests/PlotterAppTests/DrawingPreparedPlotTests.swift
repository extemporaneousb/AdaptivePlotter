import Foundation
import PlotterEpisodeModel
@testable import PlotterEpisodeRuntime
import PlotterModel
import PortraitStudioUI
import SwiftUI
import os
@testable import PlotterRuntime
import Testing
@testable import PlotterApp

@Suite("Prepared plot projection and retention", .serialized)
@MainActor
struct DrawingPreparedPlotTests {
  @Test("Draw projection, ordinary execution request and recorded attempt share one preparation")
  func preparedProjectionReachesRun() async throws {
    let fixture = try await DrawingRunEpisodeFixtureCache.load()
    let profile = try DrawingMaterialProfileRevision(name: "Synthetic substitute", nominalWidthMM: 0.8)
    let plan = try fixture.withMaterial(profile)
    let declaredWidth = try #require(plan.program.strokes.first?.style.nominalLineWidth)
    let harness = await drawingRunHarness(fixture: fixture, facts: fixture.facts(plan: plan))
    harness.destination.nominalAuthoredWidth = declaredWidth
    let ready = await harness.runtime.synchronize(environment: .live)
    let plot = try #require(ready.preparation.preparedPlot)
    #expect(ready.readiness == .ready)
    #expect(plot.placementID == plan.placementID)
    #expect(plot.program == plan.program)
    let preview = try #require(DrawingStudioPreview.resolve(draftProgram: plan.program, draftPlan: plan.plan,
      retainedPlan: nil, runOwnsPlan: false, preparation: ready.preparation))
    #expect(preview.title == "Prepared plot")
    #expect(preview.materialStatus?.contains("Substituted material") == true)
    let schedule = try #require(try preview.schedule())
    let scheduled = schedule.geometry
    #expect(scheduled.paths.map(\.points) == plot.preparation.scheduledStrokes.map(\.points))
    #expect(scheduled.paths.allSatisfy { $0.appearance.source == .substituted && $0.width == 0.8 })
    for size in [CGSize(width: 300, height: 140), CGSize(width: 180, height: 480)] {
      let plane = schedule.plane
      #expect(plane.geometry(in: size) != nil)
      let renderer = ImageRenderer(content: PortraitPlaneProgramPreview(schedule: schedule)
        .frame(width: size.width, height: size.height))
      renderer.scale = 2
      let pixels = try #require(renderer.cgImage)
      #expect(pixels.width == Int(size.width * 2))
      #expect(pixels.height == Int(size.height * 2))
      let refreshed = fixture.facts(plan: plan)
      await harness.facts.replace(refreshed)
      let repaint = await harness.runtime.synchronize(environment: .live)
      #expect(repaint.preparation.preparedPlot === plot)
    }
    #expect(await harness.runtime.devicePreparationBuildCount == 1)
    let result = await harness.submit(.init(projection: ready.projection, intent: .start))
    let request = try #require(await harness.interpreter.planRequests.first)
    #expect(request.devicePreparation == plot.preparation)
    #expect(request.plan == plot.plan)
    let record = try #require(result.snapshot.terminal?.record)
    let intent = try #require(record.attemptEvidence?.intent)
    #expect(try DrawingDevicePreparation(retained: intent) == plot.preparation)
    #expect(intent.context.deviceCapture == plot.preparation.capture)
    #expect(intent.context.authoredWidth?.nominalWidthMM == declaredWidth)
    #expect(intent.context.deviceCapture?.target.resolutionEvidence.source == .simulation)
    let history = try #require(DrawingReviewGeometry.resolve(record)?.plotPreview)
    #expect(history.capturedRecipe == plot.preparation.motionRecipe)
    #expect(try history.schedule()?.geometry == scheduled)
    // Same recipe and plan, different material must invalidate the scheduled
    // paint and cannot override any retained Run's appearance.
    let newWidth = DrawingTarget.Material(profileKey: "synthetic-new", paperStock: nil, nominalWidthMM: 1.4,
      widthSource: .nominal, applicableQualification: .nominal, applicableDepositedWidth: nil,
      measurementEvidenceID: nil, minimumUsefulLengthMM: nil, minimumClearGapMM: nil, minimumCenterlineSpacingMM: nil)
    let unrelated = try DrawingDevicePreparation(program: plan.program, plan: plan.plan,
      machine: (await harness.interpreter.snapshot())?.machine,
      acceptedMovementBounds: plot.preparation.capture.target.acceptedMovementBounds, material: newWidth,
      travelFeedMMPerMinute: plot.preparation.motionRecipe.policy.travelFeedMMPerMinute,
      drawingFeedMMPerMinute: plot.preparation.motionRecipe.policy.drawingFeedMMPerMinute,
      penActuationProfile: intent.context.penActuationProfile)
    let changed = PlotterDrawingPreparationProjection.prepared(.init(program: plan.program, plan: plan.plan,
      placementID: plan.placementID, registration: fixture.registration, frameStrokeIDs: [], preparation: unrelated))
    let stillHistorical = try #require(DrawingStudioPreview.resolve(draftProgram: plan.program, draftPlan: plan.plan,
      retainedPlan: plan.plan, runOwnsPlan: true, preparation: changed, retainedIntent: intent))
    let modified = try #require(DrawingStudioPreview.resolve(draftProgram: plan.program, draftPlan: plan.plan,
      retainedPlan: nil, runOwnsPlan: false, preparation: changed))
    #expect(modified.scheduleIdentity == preview.scheduleIdentity)
    #expect(modified.scheduledRenderKey != preview.scheduledRenderKey)
    let staleMaterial = try #require(DrawingStudioPreview.resolve(draftProgram: plan.program, draftPlan: plan.plan,
      retainedPlan: nil, runOwnsPlan: false, preparation: ready.preparation, draftMaterial: newWidth))
    #expect(try staleMaterial.schedule() == nil)
    let refused = try #require(DrawingStudioPreview.resolve(draftProgram: plan.program, draftPlan: plan.plan,
      retainedPlan: plan.plan, runOwnsPlan: true, preparation: .refused(.programPlanMismatch), retainedIntent: intent))
    #expect(refused.scheduledRenderKey == nil)
    #expect(try refused.schedule() == nil)
    #expect(try stillHistorical.schedule()?.geometry == scheduled)
    let modifiedSchedule = try modified.schedule()?.geometry
    let modifiedPaths = try #require(modifiedSchedule)
    #expect(modifiedPaths.paths.allSatisfy { $0.width == 1.4 })

    let legacy = try DrawingRunEvidenceRecord(runID: record.runID, requestID: record.requestID,
      role: record.role, evidenceDisposition: record.evidenceDisposition, requestFrontier: record.requestFrontier,
      executionFrontiers: record.executionFrontiers, executionDisposition: record.executionDisposition,
      program: record.program, placement: record.placement, plan: record.plan,
      planningProvenance: record.planningProvenance, tipCalibration: record.tipCalibration,
      paper: record.paper, observation: record.observation, recordedAt: record.recordedAt)
    #expect(legacy.attemptEvidence == nil)
    let fromPlanOnly = try #require(DrawingReviewGeometry.resolve(legacy)?.plotPreview)
    #expect(fromPlanOnly.plan == plan.plan)
    #expect(fromPlanOnly.scheduleIdentity == nil)
    #expect(fromPlanOnly.capturedRecipe == nil)
    #expect(try fromPlanOnly.schedule() == nil)
    #expect(fromPlanOnly.materialStatus == "Stored nominal stroke styles")
    #expect(fromPlanOnly.preparationStatus?.contains("verified schedule") == true)
    #expect(await harness.runtime.devicePreparationBuildCount == 1)
    await harness.destination.close()
  }

  @Test("Held preflight keeps the projected plan available to Preview and Stop")
  func pendingPreparationIsVisibleAndStoppable() async throws {
    let fixture = try await DrawingRunEpisodeFixtureCache.load()
    let harness = await drawingRunHarness(fixture: fixture)
    let ready = await harness.runtime.synchronize(environment: .live)
    let projected = try #require(ready.preparation.preparedPlot)
    let lower = DrawingRunHoldGate()
    await harness.interpreter.holdNextSnapshot(at: lower)
    let run = Task { await harness.submit(.init(projection: ready.projection, intent: .start)) }
    await lower.waitUntilHeld()
    let held = await harness.runtime.currentSnapshot(environment: .live)
    #expect(held.phase == .validating)
    #expect(held.retainedExecutionPlan == projected.plan)
    #expect(held.preparation.preparedPlot === projected)
    let preview = DrawingStudioPreview.resolve(draftProgram: fixture.plan.program, draftPlan: fixture.plan.plan,
      retainedPlan: held.retainedExecutionPlan, runOwnsPlan: true, preparation: held.preparation)
    #expect(preview?.plan == projected.plan)
    if let stop = held.stopCapabilityID {
      let stopped = await harness.runtime.submit(.init(projection: held.projection, intent: .stop(stop)))
      #expect(stopped.disposition == .applied)
      #expect(stopped.snapshot.phase == .stopping)
    } else { Issue.record("No exact Stop capability while preflight was held") }
    await lower.release()
    _ = await run.value
    let settled = try await issuanceSettled(harness.runtime)
    #expect(!settled.ownsWorkflow)
    #expect(settled.activeRunID == nil && settled.terminal == nil)
    #expect(await harness.events.values.isEmpty)
    #expect(await harness.interpreter.planRequests.isEmpty)
    #expect(harness.destination.lastTicket == nil)
    await harness.destination.close()
  }

  @Test("A superseded scheduled projection winds down before the latest projection starts")
  func scheduleProjectionSupersession() async throws {
    let loader = DrawingScheduledGeometryLoader<DrawingRenderGeometry<MachineSpace>>()
    let first = DrawingRunHoldGate(), cancelled = DrawingRunHoldGate()
    let retired = OSAllocatedUnfairLock(initialState: false)
    let old = Task {
      try await loader.load {
        await withTaskCancellationHandler { await first.hold() } onCancel: {
          Task { await cancelled.hold() }
        }
        retired.withLock { $0 = true }
        return DrawingRenderGeometry(paths: [])
      }
    }
    await first.waitUntilHeld()
    let point = try Point2<MachineSpace>(x: 2, y: 3)
    let geometry = DrawingRenderGeometry(paths: [
      DrawingRenderPath(id: StrokeID(), points: [point], appearance: .unknown, width: nil)
    ])
    let fresh = Task {
      try await loader.load {
        #expect(retired.withLock { $0 })
        return geometry
      }
    }
    await cancelled.waitUntilHeld()
    // Both requests are still alive while the superseded computation drains.
    await first.release()
    await cancelled.release()
    do { _ = try await old.value; Issue.record("A superseded geometry result became current") }
    catch is CancellationError {}
    #expect(try await fresh.value == geometry)
  }

  @Test("New accepted readback refuses older or absent preparation before issuing effects", arguments: [false, true])
  func staleResolutionRefuses(missingReadback: Bool) async throws {
    let fixture = try await DrawingRunEpisodeFixtureCache.load()
    let original = PlotterDrawingRunExternalFacts(environment: .live, interactiveLearningIsComplete: true,
      plan: fixture.plan, paperCoverageIsCurrent: true, displayedFrame: fixture.previewFrame,
      interpreter: drawingRunReadySnapshot(position: fixture.finalPosition, xSteps: missingReadback ? nil : 80),
      penActuationProfile: .initialDefaults, acceptedMovementBounds: fixture.drawableRegion.bounds)
    let harness = await drawingRunHarness(fixture: fixture, facts: original)
    let old = await harness.runtime.synchronize(environment: .live)
    let oldPlot = old.preparation.preparedPlot
    #expect((oldPlot == nil) == missingReadback)
    let currentController = drawingRunReadySnapshot(position: fixture.finalPosition, xSteps: 160, ySteps: 240)
    await harness.interpreter.replaceControllerSnapshot(currentController)
    let attempt = await harness.submit(.init(projection: old.projection, intent: .start))
    guard case .refused(let refusal) = attempt.disposition else {
      Issue.record("A stale preparation admitted Start")
      return
    }
    #expect(refusal.reason == .staleProjection)
    #expect(await harness.events.values.isEmpty)
    #expect(await harness.interpreter.planRequests.isEmpty)
    #expect(harness.destination.lastTicket == nil)
    let refreshed = PlotterDrawingRunExternalFacts(environment: .live, interactiveLearningIsComplete: true,
      plan: fixture.plan, paperCoverageIsCurrent: true, displayedFrame: fixture.previewFrame,
      interpreter: currentController, penActuationProfile: .initialDefaults,
      acceptedMovementBounds: fixture.drawableRegion.bounds)
    await harness.facts.replace(refreshed)
    let current = await harness.runtime.synchronize(environment: .live)
    let newPlot = try #require(current.preparation.preparedPlot)
    #expect(newPlot.preparation.capture.target.axisResolution.xStepsPerMM == 160)
    #expect(newPlot.preparation.capture.target.axisResolution.yStepsPerMM == 240)
    #expect(oldPlot != newPlot)
    if let oldPlot { #expect(oldPlot.preparation.motionRecipe == newPlot.preparation.motionRecipe) }
    #expect(await harness.runtime.devicePreparationBuildCount == (missingReadback ? 1 : 2))
    await harness.destination.close()
  }

  @Test("Same calibration ID with changed evidence cannot borrow an existing preparation")
  func staleRegistrationEvidenceRefuses() async throws {
    let fixture = try await DrawingRunEpisodeFixtureCache.load()
    let harness = await drawingRunHarness(fixture: fixture)
    let ready = await harness.runtime.synchronize(environment: .live)
    #expect(ready.preparation.preparedPlot != nil)
    let previous = fixture.plan
    var raw = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(fixture.registration)) as? [String: Any])
    raw["estimatorRevision"] = fixture.registration.estimatorRevision + "-changed-evidence"
    let changed = try JSONDecoder().decode(TipCameraRegistration.self, from: JSONSerialization.data(withJSONObject: raw))
    #expect(changed.acceptedRevisionID == fixture.registration.acceptedRevisionID)
    let target = PlotterDrawingRunPlan(draftRevision: previous.identity.draftRevision, program: previous.program,
      placementID: previous.placementID, plan: previous.plan, evidenceRole: previous.evidenceRole,
      paperCoverage: previous.paperCoverage, registration: changed)
    await harness.facts.replace(fixture.facts(plan: target))
    let stale = await harness.runtime.synchronize(environment: .live)
    #expect(stale.planIdentity == ready.planIdentity)
    #expect(stale.preparation == .refused(.programPlanMismatch))
    let refused = await harness.submit(.init(projection: stale.projection, intent: .start))
    guard case .refused(let refusal) = refused.disposition else {
      Issue.record("Mismatched calibration evidence admitted Start")
      return
    }
    #expect(refusal.reason == .drawingDeviceAdmissionRefused)
    #expect(await harness.events.values.isEmpty)
    #expect(await harness.runtime.devicePreparationBuildCount == 1)
    await harness.destination.close()
  }

  @Test("Physical scale reprepares unchanged artwork and preparing without current paper has no effects")
  func scaleAndPaper() async throws {
    let fixture = try await DrawingRunEpisodeFixtureCache.load()
    let initial = fixture.facts()
    let harness = await drawingRunHarness(fixture: fixture)
    let ready = await harness.runtime.synchronize(environment: .live)
    let first = try #require(ready.preparation.preparedPlot)
    let program = fixture.plan.program
    let prior = first.plan.placement
    let scaled = try DrawingPlacement(fieldAnchor: prior.fieldAnchor, machineAnchor: prior.machineAnchor,
      uniformScale: prior.uniformScale * 0.75, rotationRadians: prior.rotationRadians,
      cameraGeometry: prior.cameraGeometry)
    let plan = try DrawingPlanner.plan(program: program, placement: scaled,
      drawableRegion: first.plan.drawableRegion, provenance: first.plan.provenance)
    let target = PlotterDrawingPreparationTarget(program: program, plan: plan,
      placementID: fixture.plan.placementID, registration: fixture.registration)
    let noPaper = PlotterDrawingRunExternalFacts(environment: .live, interactiveLearningIsComplete: true,
      plan: nil, paperCoverageIsCurrent: false, displayedFrame: fixture.previewFrame,
      interpreter: initial.interpreter, penActuationProfile: .initialDefaults,
      acceptedMovementBounds: fixture.drawableRegion.bounds, preparationTarget: target)
    await harness.facts.replace(noPaper)
    let modified = await harness.runtime.synchronize(environment: .live)
    let new = try #require(modified.preparation.preparedPlot)
    #expect(new.plan.sourceProgramContentHash == first.plan.sourceProgramContentHash)
    #expect(new.plan.sourceProgramID == first.plan.sourceProgramID)
    #expect(new.plan.contentHash != first.plan.contentHash)
    #expect(abs(new.preparation.capture.target.intendedSize.width
      - first.preparation.capture.target.intendedSize.width * 0.75) < 1e-10)
    guard case .unavailable(let issue) = modified.readiness else {
      Issue.record("Missing sheet coverage admitted Draw")
      return
    }
    #expect(issue.reason == .paperCoverageNotCurrent)
    #expect(await harness.runtime.devicePreparationBuildCount == 2)
    #expect(await harness.events.values.isEmpty)
    await harness.destination.close()
  }

  @Test("The camera overlay displays the exact retained plan and declines newer Draft geometry")
  func cameraOverlayPlanBinding() async throws {
    let fixture = try await DrawingRunEpisodeFixtureCache.load()
    let plan = fixture.plan.plan
    let transform = fixture.registration.cameraFromMachine
    func projection(_ optics: DrawingCameraGeometry) throws -> PlotterDrawingDraftPreview {
      let projected = try plan.strokes.map { stroke in
        try Polyline(points: stroke.path.points.map(optics.cameraFromMachine.applying(to:)))
      }
      return PlotterDrawingDraftPreview(displayedFrame: fixture.previewFrame, strokes: projected,
        bounds: nil, programContentHash: plan.sourceProgramContentHash, planRevisionID: plan.revisionID,
        status: .ready, projectionOptics: optics)
    }
    let optics = try DrawingCameraGeometry(cameraFromMachine: transform)
    let native = try projection(optics)
    let app = makeCausalSimulatorAppFixture().workspace
    let harness = await drawingRunHarness(fixture: fixture)
    let run = await harness.runtime.synchronize(environment: .live)
    let preview = try #require(DrawingStudioPreview.resolve(draftProgram: fixture.plan.program, draftPlan: plan,
      retainedPlan: nil, runOwnsPlan: false, preparation: run.preparation))
    let schedule = try #require(try preview.schedule())
    let expected = try schedule.geometry.paths.map { try $0.points.map(transform.applying(to:)) }
    let matching = try #require(app.drawingStudioTargetPreview(from: native, matching: preview))
    #expect(matching.renderGeometry?.paths.map(\.points) == expected)
    #expect(matching.camera?.key == schedule.key)

    // A Draft projection is a registration and placement witness, never a source of ink.
    let substituted = PlotterDrawingDraftPreview(displayedFrame: fixture.previewFrame,
      strokes: [try Polyline(points: [.init(x: 1, y: 1), .init(x: 2, y: 2)])],
      bounds: nil, programContentHash: plan.sourceProgramContentHash, planRevisionID: plan.revisionID,
      status: .ready, projectionOptics: optics)
    let other = makeCausalSimulatorAppFixture().workspace
    #expect(other.drawingStudioTargetPreview(from: substituted, matching: preview)?.renderGeometry == matching.renderGeometry)

    let magnified = try DrawingCameraGeometry(cameraFromMachine: .init(
      m11: 2 * transform.m11, m12: 2 * transform.m12, m21: 2 * transform.m21, m22: 2 * transform.m22,
      tx: transform.tx, ty: transform.ty))
    let newerOptics = try projection(magnified)
    #expect(app.drawingStudioTargetPreview(from: newerOptics, matching: preview)?.renderGeometry == nil)
    var missingOptics = native
    missingOptics.projectionOptics = nil
    #expect(app.drawingStudioTargetPreview(from: missingOptics, matching: preview)?.renderGeometry == nil)
    let newer = try fixture.makePlan(catalogItemID: .rectangle)
    let changed = DrawingStudioPreview.resolve(draftProgram: newer.program, draftPlan: newer.plan,
      retainedPlan: nil, runOwnsPlan: false, preparation: run.preparation)
    #expect(changed?.scheduledRenderKey == nil)
    #expect(app.drawingStudioTargetPreview(from: native, matching: changed) == nil)
    #expect(app.drawingStudioTargetPreview(from: native, matching: nil) == nil)
    for preparation: PlotterDrawingPreparationProjection in [.unavailable, .refused(.insufficientMaterialDetail)] {
      let declined = try #require(DrawingStudioPreview.resolve(draftProgram: fixture.plan.program,
        draftPlan: plan, retainedPlan: nil, runOwnsPlan: false, preparation: preparation))
      #expect(try declined.schedule() == nil)
      #expect(declined.scheduledRenderKey == nil)
      let placementOnly = try #require(app.drawingStudioTargetPreview(from: native, matching: declined))
      #expect(placementOnly.renderGeometry == nil)
      #expect(placementOnly.executionPlanContentHash == nil)
    }
    let mismatched = try #require(DrawingStudioPreview.resolve(draftProgram: newer.program, draftPlan: plan,
      retainedPlan: nil, runOwnsPlan: false, preparation: run.preparation))
    #expect(try mismatched.schedule() == nil)
    await harness.destination.close()
  }

  @Test("Motion-only preparations cannot supply artwork even when their nominal travel is valid")
  func requiresMaterialPolicy() async throws {
    let fixture = try await DrawingRunEpisodeFixtureCache.load()
    let plan = fixture.plan.plan
    let program = fixture.plan.program
    let machine = try drawingRunReadySnapshot(position: MachinePosition(x: 10, y: 10)).machine
    let motion = try DrawingDevicePreparation(program: program, plan: plan, machine: machine,
      acceptedMovementBounds: plan.drawableRegion.bounds, material: .unknown,
      travelFeedMMPerMinute: 500, drawingFeedMMPerMinute: 500, penActuationProfile: .initialDefaults)
    try motion.validateNominalTravel()
    #expect(!motion.capture.hasCurrentMaterialPolicy)
    #expect(throws: DrawingDevicePreparation.Refusal.materialAnalysisIncomplete) {
      try motion.scheduledRenderGeometry(plan: plan, unknownAuthoredWidth: true, frameIDs: [])
    }
    let plot = PlotterDrawingPreparedPlot(program: program, plan: plan, placementID: UUID(),
      registration: fixture.registration, frameStrokeIDs: [], preparation: motion)
    let inspection = try #require(DrawingStudioPreview.resolve(draftProgram: program, draftPlan: plan,
      retainedPlan: nil, runOwnsPlan: false, preparation: .prepared(plot)))
    #expect(inspection.scheduledRenderKey == nil)
    #expect(try inspection.schedule() == nil)
    // A missing declaration can still use a checked reference pen policy.
    let eligible = try preparedPlotPreviewFixture(program, plan: plan, registration: fixture.registration, unknownWidth: true)
    let verified = try #require(try eligible.schedule())
    #expect(verified.key.capture.hasCurrentMaterialPolicy)
    #expect(verified.geometry.paths.allSatisfy { $0.appearance.source == .unknown })
  }

  @Test("Staged placement keeps the editable frame but hides the previous wire paths")
  func stagedCameraOverlay() async throws {
    let fixture = try await DrawingRunEpisodeFixtureCache.load()
    let plan = fixture.plan.plan
    let affine = fixture.registration.cameraFromMachine
    let original = PlotterDrawingDraftFrame(geometry: .init(extent: fixture.plan.program.fieldExtent,
      placement: plan.placement), boundary: fixture.drawableRegion, cameraFromMachine: affine)
    let center = original.geometry.placement.machineAnchor
    let next = original.replacing(geometry: try original.geometry.replacing(
      center: .init(x: center.x + 0.5, y: center.y + 1), scale: plan.placement.uniformScale * 0.5))
    let harness = await drawingRunHarness(fixture: fixture)
    let run = await harness.runtime.synchronize(environment: .live)
    let preview = try #require(DrawingStudioPreview.resolve(draftProgram: fixture.plan.program, draftPlan: plan,
      retainedPlan: nil, runOwnsPlan: false, preparation: run.preparation))
    let schedule = try #require(try preview.schedule())
    let source = DrawingStudioTargetPreview(provenance: ExactFrameOverlayProvenance(fixture.previewFrame),
      programContentHash: plan.sourceProgramContentHash.description, status: .ready,
      camera: try DrawingStudioPreview.Camera(schedule, optics: DrawingCameraGeometry(cameraFromMachine: affine)))
    let draft = makeCausalSimulatorAppFixture().workspace.drawingDraftSnapshot
    let canvas = DrawingStudioCanvasPresentation(draftProjection: draft.projection,
      placement: .init(centerCameraPixel: nil, uniformScale: plan.placement.uniformScale,
        allowedScale: 0.001...100, rotationDegrees: 0, placementIsEnabled: true),
      targetPreview: source, frame: original)
    let surface = ActionSurfacePresentation(displayedFrame: fixture.previewFrame, overlays: [], drawingStudioCanvas: canvas)
    let projected = try #require(ActionSurfaceOverlayContent(presentation: surface, stagedFrame: next).targetPreview)
    #expect(projected.renderGeometry == nil)
    #expect(projected.executionPlanContentHash == nil)
    let restored = try #require(ActionSurfaceOverlayContent(presentation: surface).targetPreview)
    #expect(restored.camera?.key == schedule.key)
    #expect(restored.renderGeometry?.paths.isEmpty == false)
    await harness.destination.close()
  }

  @Test("Frame membership survives composition ordering and never follows marker text", arguments: [false, true])
  func frameMembership(last: Bool) async throws {
    let fixture = try await DrawingRunEpisodeFixtureCache.load()
    let artwork = fixture.plan.program
    let build = PlotterDrawingPlanningAdapter.buildDraft(program: artwork, machineCenter: nil,
      uniformScale: 0.02, rotationDegrees: 0, drawableRegion: fixture.drawableRegion,
      registration: fixture.registration, drawBorder: true)
    let first = try #require(build.program)
    let frame = try #require(build.frameStrokeID)
    let ordered = last ? first.strokes.filter { $0.id != frame } + first.strokes.filter { $0.id == frame } : first.strokes
    let composed = try DrawingProgram(id: first.id, fieldExtent: first.fieldExtent,
      strokes: ordered.enumerated().map { index, stroke in
        LogicalStroke(id: stroke.id, path: stroke.path, style: stroke.style, semanticRole: stroke.semanticRole,
          ordering: UInt32(index))
      }, source: first.source)
    let contents = try #require(build.plan)
    let plan = try DrawingPlanner.plan(program: composed, placement: contents.placement,
      drawableRegion: contents.drawableRegion, provenance: contents.provenance)
    let candidate = DrawingRunCandidateReference(candidateID: "drawing-" + artwork.contentHash.description,
      contentHash: artwork.contentHash, sourceProgram: artwork)
    let context = try DrawingRunAttemptContext(program: composed, registration: fixture.registration,
      drawingFeedMMPerMinute: 500, penActuationProfile: .initialDefaults, paper: fixture.paper, candidate: candidate)
    let intent = try DrawingRunIntent(runID: RunID(), requestID: UUID(), plan: plan, placementID: UUID(),
      role: .ordinaryDrawing, context: context, recordedAt: RuntimeTimestamp(monotonicNanoseconds: 10))
    #expect((last ? plan.strokes.last : plan.strokes.first)?.logicalStrokeID == frame)
    #expect(DrawingStudioPreview.retainedFrameIDs(intent) == [frame])
    let firstCompletion = Array(plan.strokes.prefix(1).map(\.logicalStrokeID))
    #expect(DrawingStudioExecutionPresentation.frameSettlement([frame], completedStrokeIDs: firstCompletion)
      == (last ? "Drawing frame completion unconfirmed" : "Drawing frame completed by controller"))
    #expect(DrawingStudioExecutionPresentation.frameSettlement([frame], completedStrokeIDs: plan.strokes.map(\.logicalStrokeID))
      == "Drawing frame completed by controller")
    #expect(DrawingStudioExecutionPresentation.frameSettlement([frame], completedStrokeIDs: nil)
      == "Drawing frame controller settlement unavailable")

    let forged = try DrawingProgram(id: ProgramID(artwork.strokes[0].id.rawValue), fieldExtent: artwork.fieldExtent,
      strokes: artwork.strokes, source: first.source)
    let forgedPlan = try DrawingPlanner.plan(program: forged, placement: contents.placement,
      drawableRegion: contents.drawableRegion, provenance: contents.provenance)
    let reference = try #require(DrawingStudioPreview.resolve(draftProgram: forged, draftPlan: forgedPlan,
      retainedPlan: nil, runOwnsPlan: false))
    #expect(reference.frameIDs.isEmpty)
    #expect(reference.materialStatus == "Nominal stroke widths")
  }
}
