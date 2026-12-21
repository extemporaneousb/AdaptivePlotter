import PlotterModel
import PlotterRuntime
import PortraitCore
import Testing

/// Exercise the reopened revision through physical preparation and a synthetic
/// camera. No artist identity, runtime registration, or motion command is needed.
func verifyArtistPlotBoundary(_ drawing: Drawing) async throws {
  try drawing.capabilities.require(.plot)
  let program = drawing.program
  let region = try DrawableMachineRegion(bounds: .init(minX: 0, minY: 0, maxX: 120, maxY: 120))
  let machineToCamera = try AffineTransform2<MachineSpace, CameraPixelSpace>(
    m11: 2, m12: 0, m21: 0, m22: -2, tx: 0, ty: 240)
  let provenance = try DrawingPlanningProvenance(modelRevisionID: .init(), modelContentHash: canonicalDigest(of: region),
    registrationRevisionID: .init(), registrationContentHash: canonicalDigest(of: machineToCamera))
  let machine = try drawingRunReadySnapshot(position: MachinePosition(x: 10, y: 10)).machine
  let material = DrawingTarget.Material(profileKey: "fixture", paperStock: nil, nominalWidthMM: 0.4,
    widthSource: .nominal, applicableQualification: .nominal, applicableDepositedWidth: nil,
    measurementEvidenceID: nil, minimumUsefulLengthMM: nil, minimumClearGapMM: nil, minimumCenterlineSpacingMM: nil)

  func plan(scale: Double) throws -> ExecutionPlanRevision {
    let placement = try DrawingPlacement(fieldAnchor: .init(x: 0, y: 0), machineAnchor: .init(x: 10, y: 10),
      uniformScale: scale)
    return try DrawingPlanner.plan(program: program, placement: placement, drawableRegion: region, provenance: provenance)
  }
  func prepare(_ plan: ExecutionPlanRevision) throws -> DrawingDevicePreparation {
    try DrawingDevicePreparation(program: program, plan: plan, machine: machine,
      acceptedMovementBounds: region.bounds, material: material, travelFeedMMPerMinute: 500,
      drawingFeedMMPerMinute: 500, penActuationProfile: .initialDefaults)
  }

  let full = try plan(scale: 1)
  let ids = program.strokes.map(\.id)
  #expect(full.sourceProgramID == program.id)
  #expect(full.sourceProgramContentHash == drawing.programDigest)
  #expect(full.strokes.map(\.logicalStrokeID) == ids)
  #expect(full.checkpoints.map(\.afterStrokeID) == ids)
  let device = try prepare(full)
  try device.validateNominalTravel()
  #expect(device.capture.target.resolutionEvidence.source == .simulation)
  #expect(device.capture.planHash == full.contentHash)
  let scheduled = device.scheduledStrokes
  #expect(scheduled.map(\.id) == ids)
  let preview = try device.scheduledRenderGeometry(plan: full,
    unknownAuthoredWidth: drawing.units.nominalPenWidthMM == nil, frameIDs: [])
  #expect(preview.paths.map(\.id) == ids)
  #expect(preview.paths.map(\.points) == scheduled.map(\.points))

  // At unit scale with a 10 mm inset, project the original and the wire
  // coordinates independently. A pen lift must never bridge two paths.
  var camera = try SimulatedFrameSource(width: 241, height: 241,
    fieldToCamera: .init(m11: 2, m12: 0, m21: 0, m22: -2, tx: 20, ty: 220))
  func segments(_ points: [Point2<CameraPixelSpace>]) -> [SimulatedCameraStroke] {
    zip(points, points.dropFirst()).map { SimulatedCameraStroke(start: $0, end: $1) }
  }
  let authored = try program.strokes.flatMap { segments(try camera.cameraPolyline(from: $0.path).points) }
  let wire = try scheduled.flatMap { stroke in
    segments(try stroke.points.map { try machineToCamera.applying(to: $0) })
  }
  let blank = try camera.render(strokes: [])
  let expected = try camera.render(strokes: authored)
  let observed = try camera.render(strokes: wire)
  #expect(observed.source == .simulated)
  #expect(observed.frame.bytes.data != blank.frame.bytes.data)
  #expect(observed.frame.bytes.data == expected.frame.bytes.data)

  // At 0.2 mm the shortest line still spans 16 simulated steps, but it
  // falls below the pen width. Only the placement changes.
  let shortest = try #require(program.strokes.map(\.path.length).min())
  let small = try plan(scale: 0.2 / shortest)
  #expect(small.sourceProgramContentHash == drawing.programDigest)
  #expect(throws: DrawingDevicePreparation.Refusal.insufficientMaterialDetail) {
    try prepare(small)
  }
}
