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
  @Test("sealed plans render stored machine paths without borrowing the current authored program",
    arguments: [0.0, 90.0, 37.0])
  func exactPlanOnlyGeometry(rotation: Double) throws {
    let fixture = try PlanePreviewFixture(rotation: rotation)
    let first = try #require(fixture.plan.strokes.first)
    let start = first.path.points[0], end = first.path.points[1]
    // A shortened admitted segment must remain shortened in the preview. The
    // authored rectangle still contains its full original stroke.
    let midpoint = try Point2<MachineSpace>(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
    let shortened = PlannedMachineStroke(logicalStrokeID: first.logicalStrokeID,
      path: try Polyline(points: [start, midpoint]), style: first.style,
      semanticRole: first.semanticRole, ordering: first.ordering,
      endingCheckpointID: first.endingCheckpointID)
    let plan = try ExecutionPlanRevision(sourceProgramID: fixture.plan.sourceProgramID,
      sourceProgramContentHash: fixture.plan.sourceProgramContentHash,
      placement: fixture.plan.placement, drawableRegion: fixture.region,
      provenance: fixture.plan.provenance,
      strokes: [shortened] + Array(fixture.plan.strokes.dropFirst()), checkpoints: fixture.plan.checkpoints)
    let preview = PortraitPlanePreview.planned(plan)
    #expect(preview.program == nil)
    #expect(preview.plannedStrokes == plan.strokes)
    #expect(preview.evidence?.planContentHash == plan.contentHash.description)
    let geometry = try #require(preview.geometry(in: CGSize(width: 600, height: 600)))
    let bounds = fixture.region.effectiveBounds
    for (path, stroke) in zip(geometry.paths, plan.strokes) {
      #expect(path.count == stroke.path.points.count)
      for (screen, machine) in zip(path, stroke.path.points) {
        #expect(abs(screen.x - (machine.x - bounds.minX) * 3) < 1e-10)
        #expect(abs(screen.y - (480 - (machine.y - bounds.minY) * 3)) < 1e-10)
      }
    }
    #expect(geometry.paths.first?.count == 2)
    #expect(geometry.regionRect == CGRect(x: 0, y: 120, width: 600, height: 360))
  }

  @Test("Drawing preview prefers retained run geometry over later draft and authoring changes")
  func retainedRunPreviewOwnership() throws {
    let run = try PlanePreviewFixture(rotation: 37)
    let newerDraft = try PlanePreviewFixture(rotation: 90)
    let retained = try #require(DrawingStudioPreview.resolve(draftProgram: newerDraft.program,
      draftPlan: newerDraft.plan, retainedPlan: run.plan, runOwnsPlan: true))
    #expect(retained.title == "Run drawing")
    #expect(retained.plan == run.plan)
    #expect(retained.plane.plannedStrokes == run.plan.strokes)
    #expect(retained.plane.evidence?.placement == run.plan.placement)
    #expect(DrawingStudioPreview.resolve(draftProgram: newerDraft.program,
      draftPlan: newerDraft.plan, retainedPlan: nil, runOwnsPlan: true) == nil)
    let idle = try #require(DrawingStudioPreview.resolve(draftProgram: newerDraft.program,
      draftPlan: newerDraft.plan, retainedPlan: run.plan, runOwnsPlan: false))
    #expect(idle.title == "Planned drawing")
    #expect(idle.plan == newerDraft.plan)
    let reference = try #require(DrawingStudioPreview.resolve(draftProgram: newerDraft.program,
      draftPlan: nil, retainedPlan: nil, runOwnsPlan: false))
    #expect(reference.title == "Reference drawing")
    #expect(reference.plan == nil)
    #expect(reference.plane.evidence?.mode == .reference)
    #expect(reference.plane.actualDrawingHeightMM == nil)
    #expect(reference.plane.geometry(in: CGSize(width: 270, height: 160)) != nil)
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

  @Test("Camera preview preserves proportions, shows the projected region, and replays its saved mapping",
    arguments: [0.0, 90.0, 37.0])
  func cameraGeometryAndHistoricalReplay(rotation: Double) throws {
    let camera = try DrawingCameraGeometry(cameraFromMachine: .init(
      m11: -1.7, m12: 0.2, m21: 0.04, m22: -1.34, tx: 1600, ty: 280))
    let fixture = try PlanePreviewFixture(rotation: rotation, cameraGeometry: camera)
    let preview = PortraitPlanePreview.planned(fixture.plan)
    let size = CGSize(width: 600, height: 600)
    let rendered = try #require(preview.geometry(in: size))
    #expect(rendered.regionOutline?.count == 4)
    let scale = fixture.plan.placement.uniformScale * camera.referencePixelsPerUnit * rendered.screenScale
    for (source, screen) in zip(fixture.program.strokes, rendered.paths) {
      for index in screen.indices.dropFirst() {
        let expected = source.path.points[index - 1].distance(to: source.path.points[index]) * scale
        #expect(abs(hypot(screen[index].x - screen[index - 1].x,
          screen[index].y - screen[index - 1].y) - expected) < 1e-9)
      }
    }
    let context = try fixture.plannedContext()
    #expect(context.rendererRevision == PortraitPresentationContext.sharedPlaneRendererRevision)
    try context.validateDisplayEvidence(program: fixture.program)
    let saved = try JSONDecoder().decode(PortraitPresentationContext.self, from: JSONEncoder().encode(context))
    let replay = try #require(PortraitPlanePreview.historical(program: fixture.program, presentation: saved).geometry(in: size))
    #expect(replay.paths == rendered.paths)
    #expect(replay.regionOutline == rendered.regionOutline)
    #expect(replay.lineWidth == rendered.lineWidth)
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

  @Test("Translated non-square region maps exact planned points with one scale at every authored rotation",
    arguments: [0.0, 90.0, 37.0])
  func plannedGeometry(rotation: Double) throws {
    let fixture = try PlanePreviewFixture(rotation: rotation)
    let preview = PortraitPlanePreview.planned(fixture.plan)
    let geometry = try #require(preview.geometry(in: CGSize(width: 600, height: 600)))
    #expect(geometry.regionRect == CGRect(x: 0, y: 120, width: 600, height: 360))
    #expect(geometry.screenScale == 3)
    #expect(abs(geometry.lineWidth - 0.4 * geometry.screenScale) < 1e-12)
    #expect(preview.evidence?.mode == .planned)
    #expect(preview.evidence?.planContentHash == fixture.plan.contentHash.description)
    let bounds = fixture.region.effectiveBounds
    for (rendered, stroke) in zip(geometry.paths, fixture.plan.strokes) {
      #expect(rendered.count == stroke.path.points.count)
      for (screen, machine) in zip(rendered, stroke.path.points) {
        #expect(abs(screen.x - (machine.x - bounds.minX) * 3) < 1e-10)
        #expect(abs(screen.y - (480 - (machine.y - bounds.minY) * 3)) < 1e-10)
      }
      for index in 1..<rendered.count {
        let a = stroke.path.points[index - 1], b = stroke.path.points[index]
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

  @Test("Reference previews use the authored field and reject invalid viewport dimensions")
  func referenceViewport() throws {
    let fixture = try PlanePreviewFixture()
    let valid = PortraitPlanePreview.reference(fixture.program)
    #expect(valid.evidence?.mode == .reference)
    #expect(valid.plannedStrokes == nil && valid.actualDrawingHeightMM == nil)
    #expect(valid.geometry(in: CGSize(width: 500, height: 350)) != nil)
    let context = try #require(valid.presentationContext)
    #expect(context.displayEvidence?.placement == nil)
    #expect(context.displayEvidence?.planContentHash == nil)
    #expect(context.drawingHeightMM == 100)
    try context.validateDisplayEvidence(program: fixture.program)
    for size in [CGSize.zero, CGSize(width: -1, height: 10), CGSize(width: CGFloat.infinity, height: 10)] {
      #expect(valid.geometry(in: size) == nil)
    }
  }

  @Test("Reference preview retains the display context without inventing a placed drawing height")
  func referenceContext() throws {
    let candidate = try portraitPersistenceCandidate()
    let preview = PortraitPlanePreview.reference(candidate.program)
    let presentation = try #require(preview.presentationContext)
    try presentation.validateDisplayEvidence(program: candidate.program)
    #expect(preview.actualDrawingHeightMM == nil)
    #expect(presentation.displayEvidence?.mode == .reference)
    #expect(presentation.rendererRevision == PortraitPresentationContext.sharedPlaneRendererRevision)
    #expect(try JSONDecoder().decode(PortraitPresentationContext.self,
      from: PortraitCandidateCoding.encoder().encode(presentation)) == presentation)
  }

  @Test("Saved geometry and material width remain immutable when live placement and active material change")
  func historicalPresentation() throws {
    let first = try PlanePreviewFixture(rotation: 37)
    let appearance = DrawingStrokeAppearance(source: .nominal, widthMM: 1.25, materialRevision: "saved-marker")
    let original = PortraitPlanePreview.planned(first.plan, appearance: appearance)
    let presentation = try first.plannedContext(appearance: appearance)
    let encoded = try PortraitCandidateCoding.encoder().encode(presentation)
    let restored = try JSONDecoder().decode(PortraitPresentationContext.self, from: encoded)
    let saved = PortraitPlanePreview.historical(program: first.program, presentation: restored)
    let size = CGSize(width: 600, height: 600)
    let before = try #require(original.geometry(in: size))
    let historical = try #require(saved.geometry(in: size))
    #expect(historical.paths == before.paths)
    #expect(historical.regionRect == before.regionRect)
    #expect(historical.lineWidth == before.lineWidth)
    #expect(historical.viewport.lines.allSatisfy { $0.appearance == appearance })
    #expect(saved.presentationContext == presentation)
    let second = try PlanePreviewFixture(rotation: 90, program: first.program)
    let newAppearance = DrawingStrokeAppearance(source: .nominal, widthMM: 3, materialRevision: "new-marker")
    let changed = PortraitPlanePreview.planned(second.plan, appearance: newAppearance)
    let changedGeometry = try #require(changed.geometry(in: size))
    #expect(changed.evidence?.planContentHash != saved.evidence?.planContentHash)
    #expect(changedGeometry.viewport.lines.allSatisfy { $0.appearance == newAppearance })
    #expect(changedGeometry.lineWidth != historical.lineWidth)
    #expect(saved.geometry(in: size)?.paths == historical.paths)
    #expect(saved.presentationContext == presentation)
    #expect(try PortraitCandidateCoding.encoder().encode(restored) == encoded)
    let unrelated = try DrawingProgramCatalog.program(for: .triangle, style: first.program.strokes[0].style)
    let mismatched = PortraitPlanePreview.historical(program: unrelated, presentation: presentation)
    #expect(mismatched.geometry(in: size) == nil)
    #expect(mismatched.presentationContext == nil)
  }

  @Test("Production Draft retains the source artwork plan through border composition, rotation and scale; stale material and missing geometry cannot masquerade as current")
  func productionDraftAndMaterial() async throws {
    let materials = DrawingMaterialLibrary()
    #expect(materials.createNominal(name: "Preview fixture marker", widthMM: 0.8) == nil)
    let fixture = try await DrawingWorkbenchApplicationFixture.make(drawingMaterials: materials, verifyPhysicalPose: false)
    defer { fixture.stores.remove() }
    let app = fixture.application
    do {
      let program = try DrawingProgramCatalog.program(for: .rectangle, style: app.drawingStrokeStyle)
      let projection = app.plotterUIProjection(selectedItemID: app.testCurrentLearningPathItemID,
        manualDraft: ManualMotionDraft(), includesLearningPath: true, pendingDrawingProgram: program)
      let request = try #require(projection.semantic.request(matching: .drawingDraft(.selectProgram(program))))
      #expect(await app.submitPlotterUIRequest(request) == .accepted(requestID: request.id))
      try await fixture.submit(.fitInDrawableRegion)
      try await fixture.submit(.setUniformScale(0.2))
      try await fixture.submit(.setRotationDegrees(37))
      try await fixture.submit(.centerInDrawableRegion)
      if app.drawingDraftSnapshot.drawBorder { try await fixture.submit(.setDrawBorder(false)) }
      let plain = try #require(app.drawingDraftSnapshot.artworkPlan)
      #expect(plain.sourceProgramContentHash == program.contentHash)
      #expect(plain.placement.uniformScale == 0.2)
      #expect(abs(plain.placement.rotationRadians - 37 * .pi / 180) < 1e-12)
      #expect(app.drawingDraftSnapshot.plan == plain)
      try await fixture.submit(.setDrawBorder(true))
      let artwork = try #require(app.drawingDraftSnapshot.artworkPlan)
      let execution = try #require(app.drawingDraftSnapshot.plan)
      #expect(artwork == plain)
      #expect(execution.sourceProgramContentHash != program.contentHash)
      #expect(execution.strokes.count == artwork.strokes.count + 1)
      let viewport = CGSize(width: 600, height: 480)
      let preview = try #require(app.drawingStudioPresentation.drawingPreview)
      let projected = try #require(preview.plane.geometry(in: viewport))
      #expect(preview.plane.evidence?.planContentHash == execution.contentHash.description)
      #expect(preview.plane.plannedStrokes == execution.strokes)
      #expect(projected.viewport.lines.filter(\.isFrame).count == 1)
      #expect(projected.viewport.lines.allSatisfy { $0.appearance.materialRevision == materials.activeRecord?.profile.key })
      app.materialPaperStock = "Preview fixture paper"
      app.drawingMaterialSelectionDidChange()
      let measured = try await makeStudioCampaignMeasuredMaterial(fixture)
      let eligible = try #require(app.drawingStudioPresentation.drawingPreview?.plane.geometry(in: viewport))
      let ink = eligible.viewport.lines.first?.appearance
      #expect(ink?.materialRevision == measured.profile.key)
      #expect(ink?.widthMM == measured.profile.conservativeWidthMM)
      #expect(ink?.measurementEvidenceID == measured.profile.measurementEvidenceID)
      app.materialPaperStock = "Different preview fixture paper"
      app.drawingMaterialSelectionDidChange()
      let stale = try #require(app.drawingStudioPresentation.drawingPreview)
      let fallback = try #require(stale.plane.geometry(in: viewport)?.viewport.lines.first?.appearance)
      #expect(fallback.measurementEvidenceID == nil)
      #expect(fallback.widthMM == measured.profile.nominalWidthMM)
      #expect(stale.materialStatus?.contains("inapplicable") == true)
      await submitObservationConfigurationForTest(app, .selectSource(.simulated, nil))
      await app.drawingDraftSynchronizationTask?.value
      #expect(app.drawingDraftSnapshot.plan == nil)
      #expect(app.drawingDraftSnapshot.artworkPlan == nil)
      #expect(app.drawingStudioPresentation.drawingPreview?.plane.actualDrawingHeightMM == nil)
      await app.shutdown()
    } catch { await app.shutdown(); throw error }
  }
}

private struct PlanePreviewFixture {
  let program: DrawingProgram
  let region: DrawableMachineRegion
  let plan: ExecutionPlanRevision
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
