@testable import PortraitArtists
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Foundation
import PlotterEpisodeModel
import PlotterEpisodeRuntime
import PlotterModel
import PlotterRuntime
import PlotterUI
import Testing
@testable import PlotterApp

@Suite("Portrait drawing plane preview", .serialized)
@MainActor
struct PortraitPlanePreviewTests {
  @Test("Only the coalesced wire path reaches the plane")
  func scheduledGeometry() async throws {
    var builder = try StrokeDocumentBuilder(id: .init(), fieldExtent: .init(width: 100, height: 70),
      source: .init(kind: "test", sourceIdentifier: "sub-wire"))
    try builder.appendStroke([.init(x: 20, y: 20), .init(x: 20.0002, y: 20), .init(x: 80, y: 20)],
      style: .init(nominalLineWidth: 0.4, penProfileID: .init()))
    let fixture = try PlanePreviewFixture(program: StrokeCompiler.compile(builder.document()))
    let schedule = try await fixture.schedule()
    #expect(fixture.plan.strokes[0].path.points.count == 3)
    #expect(schedule.geometry.paths[0].points.count == 2)
    let geometry = try #require(schedule.plane.geometry(in: CGSize(width: 600, height: 600)))
    #expect(geometry.paths.first?.count == 2)
    for size in [CGSize.zero, CGSize(width: -1, height: 10), CGSize(width: CGFloat.infinity, height: 10)] {
      #expect(schedule.plane.geometry(in: size) == nil)
    }
  }

  @Test("Drawing preview prefers retained run geometry over later draft and authoring changes")
  func retainedRunPreviewOwnership() throws {
    let run = try PlanePreviewFixture(rotation: 37)
    let newerDraft = try PlanePreviewFixture(rotation: 90)
    let retained = try #require(DrawingStudioPreview.resolve(draftProgram: newerDraft.program,
      draftPlan: newerDraft.plan, retainedPlan: run.plan, runOwnsPlan: true))
    #expect(retained.title == "Run drawing")
    #expect(retained.plan == run.plan)
    #expect(try retained.schedule() == nil)
    #expect(DrawingStudioPreview.resolve(draftProgram: newerDraft.program,
      draftPlan: newerDraft.plan, retainedPlan: nil, runOwnsPlan: true) == nil)
    let idle = try #require(DrawingStudioPreview.resolve(draftProgram: newerDraft.program,
      draftPlan: newerDraft.plan, retainedPlan: run.plan, runOwnsPlan: false))
    #expect(idle.title == "Plot unavailable")
    #expect(try idle.schedule() == nil)
    #expect(idle.plan == newerDraft.plan)
    let reference = try #require(DrawingStudioPreview.resolve(draftProgram: newerDraft.program,
      draftPlan: nil, retainedPlan: nil, runOwnsPlan: false))
    #expect(reference.title == "Awaiting placement")
    #expect(reference.plan == nil)
    #expect(try reference.schedule() == nil)
  }

  @Test("Camera Fit contains corrected field corners in a translated narrow region",
    arguments: [0.0, 90.0, 37.0])
  func cameraFit(rotation: Double) throws {
    let camera = try DrawingCameraGeometry(cameraFromMachine: .init(
      m11: -1.7, m12: 0.2, m21: 0.04, m22: -1.34, tx: 1600, ty: 280))
    let region = try DrawableMachineRegion(bounds: AxisAlignedBounds(minX: 100, minY: -90, maxX: 310, maxY: -10))
    let extent = try Size2<FieldSpace>(width: 100, height: 160)
    let scale = PlotterDrawingPlanningAdapter.scaleRange(extent: extent, rotationDegrees: rotation,
      region: region, cameraGeometry: camera).upperBound
    let placement = try DrawingPlacement(fieldAnchor: Point2(x: 50, y: 80), machineAnchor: Point2(x: 205, y: -50),
      uniformScale: scale, rotationRadians: rotation * .pi / 180, cameraGeometry: camera)
    let field = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0, maxX: 100, maxY: 160)
    let points = try field.corners.map { try placement.applying(to: $0) }
    #expect(points.allSatisfy { region.contains($0) })
    let width = try #require(points.map(\.x).max()) - #require(points.map(\.x).min())
    let height = try #require(points.map(\.y).max()) - #require(points.map(\.y).min())
    #expect(abs(max(width / 210, height / 80) - 1.0) < 1e-12)
  }

  @Test("Camera preview projects wire coordinates and preserves the recorded placement",
    arguments: [0.0, 90.0, 37.0])
  func cameraGeometryAndHistoricalReplay(rotation: Double) async throws {
    let camera = try DrawingCameraGeometry(cameraFromMachine: .init(
      m11: -1.7, m12: 0.2, m21: 0.04, m22: -1.34, tx: 1600, ty: 280))
    let fixture = try PlanePreviewFixture(rotation: rotation, cameraGeometry: camera)
    let schedule = try await fixture.schedule()
    let size = CGSize(width: 600, height: 600)
    let rendered = try #require(schedule.plane.geometry(in: size))
    let corners = try fixture.region.effectiveBounds.corners.map { try camera.cameraFromMachine.applying(to: $0) }
    let minX = try #require(corners.map(\.x).min())
    let minY = try #require(corners.map(\.y).min())
    func screen(_ point: Point2<CameraPixelSpace>) -> CGPoint {
      CGPoint(x: rendered.regionRect.minX + (point.x - minX) * rendered.screenScale,
        y: rendered.regionRect.minY + (point.y - minY) * rendered.screenScale)
    }
    #expect(rendered.regionOutline == corners.map(screen))
    #expect(rendered.paths.count == schedule.geometry.paths.count)
    for (wire, projected) in zip(schedule.geometry.paths, rendered.paths) {
      let expected = try wire.points.map { screen(try camera.cameraFromMachine.applying(to: $0)) }
      #expect(projected == expected)
    }
    let width = 0.4 * camera.maximumPixelsPerControllerUnit * rendered.screenScale
    #expect(abs(rendered.lineWidth - width) < 1e-10)
    let context = try fixture.plannedContext()
    #expect(context.rendererRevision == PortraitPresentationContext.sharedPlaneRendererRevision)
    try context.validateDisplayEvidence(program: fixture.program)
    let saved = try JSONDecoder().decode(PortraitPresentationContext.self, from: JSONEncoder().encode(context))
    try saved.validateDisplayEvidence(program: fixture.program)
    #expect(saved.displayEvidence?.placement == fixture.plan.placement)
    let sourcePoints: [Point2<FieldSpace>] = try [Point2(x: 0, y: 0), Point2(x: 40, y: 0),
      Point2(x: 0, y: 40), Point2(x: 30, y: 20)]
    let origin = try fixture.plan.placement.applying(to: sourcePoints[0])
    let expectedHeight = context.drawingHeightMM
    for point in sourcePoints.dropFirst() {
      let target = try fixture.plan.placement.applying(to: point)
      let recoveredHeight = try cameraArtworkControllerHeight(sourceDelta: sourcePoints[0].vector(to: point),
        machineDelta: origin.vector(to: target), fieldHeight: fixture.program.fieldExtent.height, camera: camera)
      #expect(abs(recoveredHeight - expectedHeight) < 1e-9)
    }
  }

  @Test("Translated non-square region maps exact scheduled points with one scale at every authored rotation",
    arguments: [0.0, 90.0, 37.0])
  func plannedGeometry(rotation: Double) async throws {
    let fixture = try PlanePreviewFixture(rotation: rotation)
    let schedule = try await fixture.schedule()
    let geometry = try #require(schedule.plane.geometry(in: CGSize(width: 600, height: 600)))
    #expect(geometry.regionRect == CGRect(x: 0, y: 120, width: 600, height: 360))
    #expect(geometry.screenScale == 3)
    #expect(abs(geometry.lineWidth - 0.4 * geometry.screenScale) < 1e-12)
    #expect(schedule.key.capture.planHash == fixture.plan.contentHash)
    #expect(geometry.paths.count == schedule.geometry.paths.count)
    let bounds = fixture.region.effectiveBounds
    for (rendered, stroke) in zip(geometry.paths, schedule.geometry.paths) {
      #expect(rendered.count == stroke.points.count)
      for (screen, machine) in zip(rendered, stroke.points) {
        #expect(abs(screen.x - (machine.x - bounds.minX) * 3) < 1e-10)
        #expect(abs(screen.y - (480 - (machine.y - bounds.minY) * 3)) < 1e-10)
      }
      for index in 1..<rendered.count {
        let a = stroke.points[index - 1], b = stroke.points[index]
        let s = rendered[index - 1], t = rendered[index]
        #expect(abs(hypot(t.x - s.x, t.y - s.y) - hypot(b.x - a.x, b.y - a.y) * 3) < 1e-10)
      }
    }
    // The off-centre anchor must remain offset; fitting artwork to its own box
    // would erase this deliberate placement inside the larger drawing plane.
    let anchor = fixture.plan.placement.machineAnchor
    #expect(anchor.x != (bounds.minX + bounds.maxX) / 2)
    #expect(anchor.y != (bounds.minY + bounds.maxY) / 2)
  }

  @Test("Saved placement and material evidence remain tied to their program")
  func historicalPresentation() throws {
    let first = try PlanePreviewFixture(rotation: 37)
    let appearance = DrawingStrokeAppearance(source: .nominal, widthMM: 1.25, materialRevision: "saved-marker")
    let presentation = try first.plannedContext(appearance: appearance)
    let encoded = try PortraitCandidateCoding.encoder().encode(presentation)
    let restored = try JSONDecoder().decode(PortraitPresentationContext.self, from: encoded)
    try restored.validateDisplayEvidence(program: first.program)
    #expect(restored == presentation)
    #expect(restored.strokeAppearance == appearance)
    #expect(restored.displayEvidence?.placement == first.plan.placement)
    #expect(restored.displayEvidence?.planContentHash == first.plan.contentHash.description)
    #expect(try PortraitCandidateCoding.encoder().encode(restored) == encoded)
    let unrelated = try DrawingProgramCatalog.program(for: .triangle, style: first.program.strokes[0].style)
    #expect(throws: PortraitCandidateError.self) { try restored.validateDisplayEvidence(program: unrelated) }
  }

  @Test("Production Draft retains the source artwork plan through border composition, rotation and scale; stale material and missing geometry cannot masquerade as current")
  func productionDraftAndMaterial() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("plane-preview-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let materials = DrawingMaterialLibrary(store: .init(directoryURL: directory))
    let fixture = try await DrawingWorkbenchApplicationFixture.make(drawingMaterials: materials)
    defer { fixture.stores.remove() }
    let app = fixture.application
    do {
      // Join the same Draft → Run publication that installs the new material.
      // A refusal is a terminal result for this placement, not a pending image.
      func preparedPreview(_ stage: String) async throws -> DrawingStudioPreview {
        await app.drawingDraftSynchronizationTask?.value
        let preview = app.drawingStudioPresentation.drawingPreview
        let detail = app.drawingDeviceDetailStatus ?? "No device status"
        let status = preview?.preparationStatus ?? "No drawing preview"
        let currentPlan = app.drawingRunSnapshot?.preparationPlanID == app.drawingDraftSnapshot.plan?.revisionID
        let message = "\(stage) · \(detail) · \(status) · current plan \(currentPlan)"
        let result = try #require(preview, "\(message)")
        let key = try #require(result.scheduledRenderKey, "\(message)")
        #expect(key.capture.planHash == app.drawingDraftSnapshot.plan?.contentHash)
        #expect(key.capture.target.material.profileKey == materials.activeRecord?.profile.key)
        return result
      }

      app.materialPaperStock = "Preview fixture paper"
      try #require(materials.createNominal(name: "Preview fixture marker", widthMM: 0.8) == nil)
      app.drawingMaterialSelectionDidChange()
      await app.drawingDraftSynchronizationTask?.value

      // Leave room between the border and the drawing for both material widths.
      var builder = try StrokeDocumentBuilder(id: .init(), fieldExtent: .init(width: 100, height: 70),
        source: .init(kind: "test", sourceIdentifier: "inset-rectangle"))
      try builder.appendStroke([.init(x: 20, y: 20), .init(x: 80, y: 20), .init(x: 80, y: 50),
        .init(x: 20, y: 50), .init(x: 20, y: 20)], style: app.drawingStrokeStyle)
      let program = try StrokeCompiler.compile(builder.document())
      let projection = app.plotterUIProjection(selectedItemID: app.testCurrentLearningPathItemID,
        manualDraft: ManualMotionDraft(), includesLearningPath: true, pendingDrawingProgram: program)
      let request = try #require(projection.semantic.request(matching: .drawingDraft(.selectProgram(program))))
      #expect(await app.submitPlotterUIRequest(request) == .accepted(requestID: request.id))
      try await fixture.submit(.setRotationDegrees(37))
      try await fixture.submit(.fitInDrawableRegion)
      // Use a scale actually offered by the native slider (steps of 0.01).
      let scale = floor(app.drawingDraftSnapshot.allowedScale.upperBound * 80) / 100
      try await fixture.submit(.setUniformScale(scale))
      try await fixture.submit(.centerInDrawableRegion)
      if app.drawingDraftSnapshot.drawBorder { try await fixture.submit(.setDrawBorder(false)) }
      let plain = try #require(app.drawingDraftSnapshot.artworkPlan)
      #expect(plain.sourceProgramContentHash == program.contentHash)
      #expect(plain.placement.uniformScale == scale)
      #expect(abs(plain.placement.rotationRadians - 37 * .pi / 180) < 1e-12)
      #expect(app.drawingDraftSnapshot.plan == plain)
      try await fixture.submit(.setDrawBorder(true))
      let artwork = try #require(app.drawingDraftSnapshot.artworkPlan)
      let execution = try #require(app.drawingDraftSnapshot.plan)
      #expect(artwork == plain)
      #expect(execution.sourceProgramContentHash != program.contentHash)
      #expect(execution.strokes.count == artwork.strokes.count + 1)
      let viewport = CGSize(width: 600, height: 480)
      let preview = try await preparedPreview("Nominal marker and frame")
      let schedule = try #require(try preview.schedule())
      let projected = try #require(schedule.plane.geometry(in: viewport))
      #expect(schedule.key.capture.planHash == execution.contentHash)
      #expect(projected.viewport.lines.map(\.id) == execution.strokes.map(\.logicalStrokeID))
      #expect(projected.viewport.lines.filter(\.isFrame).count == 1)
      #expect(projected.viewport.lines.allSatisfy { $0.appearance.materialRevision == materials.activeRecord?.profile.key })
      let measured = try await makeStudioCampaignMeasuredMaterial(fixture)
      let applicable = try await preparedPreview("Measured marker on original paper")
      let eligible = try #require(applicable.schedule()?.plane.geometry(in: viewport))
      let ink = eligible.viewport.lines.first?.appearance
      #expect(ink?.materialRevision == measured.profile.key)
      #expect(ink?.widthMM == measured.profile.conservativeWidthMM)
      #expect(ink?.measurementEvidenceID == measured.profile.measurementEvidenceID)
      app.materialPaperStock = "Different preview fixture paper"
      app.drawingMaterialSelectionDidChange()
      let stale = try await preparedPreview("Nominal fallback after paper change")
      let fallback = try #require(stale.schedule()?.plane.geometry(in: viewport)?.viewport.lines.first?.appearance)
      #expect(fallback.measurementEvidenceID == nil)
      #expect(fallback.widthMM == measured.profile.nominalWidthMM)
      #expect(stale.materialStatus?.contains("inapplicable") == true)
      await submitObservationConfigurationForTest(app, .selectSource(.simulated, nil))
      await app.drawingDraftSynchronizationTask?.value
      #expect(app.drawingDraftSnapshot.plan == nil)
      #expect(app.drawingDraftSnapshot.artworkPlan == nil)
      #expect(app.drawingStudioPresentation.drawingPreview?.scheduledRenderKey == nil)
      await app.shutdown()
    } catch { await app.shutdown(); throw error }
  }
}

private struct PlanePreviewFixture {
  let program: DrawingProgram
  let region: DrawableMachineRegion
  let plan: ExecutionPlanRevision
  @MainActor
  func schedule() async throws -> DrawingStudioPreview.Schedule {
    let device = try await DrawingRunEpisodeFixtureCache.load()
    let prepared = try preparedPlotPreviewFixture(program, plan: plan, registration: device.registration)
    return try #require(try prepared.schedule())
  }

  func plannedContext(appearance: DrawingStrokeAppearance? = nil) throws -> PortraitPresentationContext {
    let evidence = try PortraitDisplayEvidence(mode: .planned, programContentHash: program.contentHash.description,
      region: region, placement: plan.placement, planContentHash: plan.contentHash.description,
      widthSource: appearance == nil ? .nominalProgram : .applicableMaterial)
    let height = try plan.placement.controllerEdgeLengths(for: program.fieldExtent).height
    return try PortraitPresentationContext(drawingHeightMM: height,
      inkWidthMM: appearance?.widthMM ?? program.strokes.first?.style.nominalLineWidth,
      inkWidthIsMeasured: appearance?.source == .applicableMeasured, materialRevision: appearance?.materialRevision,
      displayEvidence: evidence, usesSharedPlane: true, strokeAppearance: appearance)
  }

  init(rotation: Double = 0, program: DrawingProgram? = nil, cameraGeometry: DrawingCameraGeometry? = nil) throws {
    self.program = try program ?? DrawingProgramCatalog.program(for: .rectangle,
      style: StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID()))
    region = try DrawableMachineRegion(bounds: AxisAlignedBounds(minX: -310, minY: -210, maxX: -90, maxY: -70), edgeClearance: 10)
    let placement = try DrawingPlacement(fieldAnchor: Point2(x: self.program.fieldExtent.width / 2, y: self.program.fieldExtent.height / 2),
      machineAnchor: Point2(x: -185, y: -135), uniformScale: 0.5, rotationRadians: rotation * .pi / 180,
      cameraGeometry: cameraGeometry)
    let hash = self.program.contentHash
    plan = try DrawingPlanner.plan(program: self.program, placement: placement, drawableRegion: region,
      provenance: DrawingPlanningProvenance(modelRevisionID: DrawingModelRevisionID(), modelContentHash: hash,
        registrationRevisionID: DrawingRegistrationRevisionID(), registrationContentHash: hash))
  }
}
