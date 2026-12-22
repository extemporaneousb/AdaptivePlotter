import Drawing
@testable import DrawingLibrary
import Foundation
import PlotterModel
@testable import PlotterRuntime
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
import PortraitStudioUI
import Testing

@Suite("Studio to Plotter cutover", .serialized)
@MainActor
struct StudioCutoverTests {
  @Test("One corrected exposure survives erasure, edit, independent DX import and a simulated Prepare refusal result")
  func handoff() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("Studio")
    let studio = DrawingLibrary(directoryURL: source, payloadValidators: DrawingDestinationResult.payloadValidators)
    let fixture = StudioDecisionTests()
    let (crop, drafts) = try await StudioSavedComparisonTests().sample(studio)
    let photo = crop.frozen.photo.reference
    let selected = try await StudioArtistProof.retain(drafts[0], in: studio, title: "Anchor", intent: .init())
    let pair = try await StudioComparison.prepare(in: studio, drawing: selected, epoch: UUID(), flowFirst: false)
    let ledger = StudioDecisionStore(library: studio)
    let consent = try #require(try await studio.setCorpusRetentionEnabled(true))
    let proof = pair.presentation
    let privateCandidates = try pair.programs.indices.map { index in
      try CorpusPresentedCandidate(id: proof.candidates[index].id, previewPNG: pair.images[index],
        displayGeometry: StudioPresentation.geometry(pair.programs[index], context: proof.context))
    }
    try await studio.retainCorpusComparison(.init(id: proof.id, candidates: privateCandidates,
      prompt: proof.question, conditions: ["fixture": "synthetic"], source: photo), consent: consent)
    let original = try await ledger.record(pair: pair, exposure: fixture.shown(pair), vote: .preferFirst,
      predecessor: nil, id: UUID())
    let correction = try pair.renewed(epoch: UUID())
    let chosen = try await ledger.record(pair: correction, exposure: fixture.shown(correction), vote: .preferSecond,
      predecessor: original.id, id: UUID())
    #expect(chosen.winner == proof.candidates[1].id)
    #expect(try await studio.corpusHistory().count == 1)
    try await studio.eraseCorpus()
    #expect(try await studio.corpusHistory().isEmpty)
    #expect(try await studio.drawings().entries.map(\.reference) == [selected])
    let verified = try await ledger.history(for: photo, verifying: true)
    #expect(verified.reasons[original.id] == .superseded && verified.eligible == [chosen])

    let intent = DrawingLibraryRetentionIntent()
    let baseRef = try await correction.saveFlow(in: studio, intent: intent, title: "Selected Flow")
    #expect(try await correction.saveFlow(in: studio, intent: intent, title: "Selected Flow") == baseRef)
    #expect(Set(try await studio.drawings().entries.map(\.reference)) == [selected, baseRef])
    let base = try await studio.drawing(baseRef)
    try #require(base.program == pair.programs[1] && base.program.strokes.count > 1)
    #expect(base.units.nominalPenWidthMM == nil)
    guard case .present(let inputRef) = base.input else { throw DrawingExchangeError.mismatchedParent }
    let frozen = try await studio.input(inputRef)
    let sketches = PortraitSketchCollection(library: studio)
    try sketches.selectLoaded(base)
    let editor = PortraitLineEditModel(base: base, sketches: sketches)
    await editor.load()
    editor.remove([try #require(base.program.strokes.last?.id)])
    try #require(await editor.save())
    let child = try #require(editor.savedDrawing)
    let ref = try #require(child.reference)
    #expect(child.parent == .present(baseRef) && child.input == base.input && ref != baseRef)
    #expect(child.program.strokes == Array(base.program.strokes.dropLast()))
    let zip = root.appendingPathComponent("edited.drawing.zip")
    try await studio.exportDrawing(ref, to: zip)
    editor.close()
    await sketches.shutdown()
    await studio.closeLibrary()

    let plotter = DrawingLibrary(directoryURL: root.appendingPathComponent("Plotter"),
      payloadValidators: DrawingDestinationResult.payloadValidators)
    #expect(try await plotter.importDrawings(from: zip).contains(ref))
    let imported = try await plotter.drawing(ref)
    let parent = try await plotter.drawing(baseRef)
    #expect(parent.program == base.program && imported.program == child.program)
    #expect(imported.parent == .present(baseRef) && imported.input == base.input)
    #expect(try await StudioDecisionStore(library: plotter).history(for: photo).events.isEmpty)
    let received = try await plotter.input(inputRef)
    #expect(received.photo.reference == photo && received.record.originalJSON == frozen.record.originalJSON)
    let overlay = try DrawingSourceOverlay(drawing: imported, input: received)
    let point = try #require(imported.program.strokes.first?.path.points.first)
    let roundTrip = try overlay.fieldPoint(overlay.sourcePoint(point))
    #expect(roundTrip.distance(to: point) < 1e-7)
    let field = parent.program.fieldExtent
    let size = try Size2<MachineSpace>(width: 60 * field.width / field.height, height: 60)
    let redraw = try await StudioArtists.flow.make().redraw(parent: imported, recipeLineage: [parent],
      retainedInput: received, size: size, loadDrawing: { try await plotter.drawing($0) })
    #expect(redraw.drawing.parent == .present(ref) && redraw.drawing.input == base.input)
    #expect(redraw.drawing.units.nominalPenWidthMM == nil)

    let carrier = try await prepare(imported.program, reference: ref, library: plotter, root: root)
    await plotter.closeLibrary()
    let cold = DrawingLibrary(directoryURL: source, payloadValidators: DrawingDestinationResult.payloadValidators)
    let result = try await cold.mountResult(from: carrier)
    let inspector = DrawingResultReviewModel(library: cold, drawing: ref)
    await inspector.load()
    try #require(inspector.entries.map(\.reference) == [result.reference])
    await inspector.inspect(result.reference)
    let review = try #require(inspector.inspection)
    #expect(review.drawing == ref && review.jobs.count == 1 && review.jobs.first?.disposition == "refused")
    #expect(review.media.isEmpty && review.snapshots.isEmpty)
    #expect(try await cold.attempts(for: ref).entries.isEmpty)
    #expect(try await cold.drawing(baseRef).program == base.program)
    #expect(try await cold.drawing(ref).program == child.program)
    let restored = try await StudioDecisionStore(library: cold).history(for: photo, verifying: true)
    #expect(restored.digest == verified.digest && restored.eligible == [chosen])
    inspector.close()
    await cold.closeLibrary()
  }

  private func prepare(_ program: DrawingProgram, reference: DrawingRef,
    library: DrawingLibrary, root: URL) async throws -> URL {
    let bounds = try AxisAlignedBounds<MachineSpace>(minX: 0, minY: 0, maxX: 250, maxY: 250)
    let digest = try Digest(bytes: Array(repeating: 7, count: Digest.byteCount))
    let calibration = DrawingPlanningProvenance(modelRevisionID: DrawingModelRevisionID(),
      modelContentHash: digest, registrationRevisionID: DrawingRegistrationRevisionID(), registrationContentHash: digest)
    let placement = try DrawingPlacement(fieldAnchor: Point2(x: 0, y: 0), machineAnchor: Point2(x: 5, y: 5),
      uniformScale: 60 / program.fieldExtent.height)
    let plan = try DrawingPlanner.plan(program: program, placement: placement,
      drawableRegion: DrawableMachineRegion(bounds: bounds), provenance: calibration)
    let device = try DrawingDevicePreparation(program: program, plan: plan,
      machine: DrawingDeviceProducerGateTests.machine(), acceptedMovementBounds: bounds, material: .unknown,
      travelFeedMMPerMinute: 500, drawingFeedMMPerMinute: 500, penActuationProfile: .initialDefaults)
    try device.validateNominalTravel(.init(executionPlan: plan,
      acceptedMovementBounds: bounds, currentPosition: MachinePosition(x: 0, y: 0)))
    #expect(device.capture.target.resolutionEvidence.source == .simulation)
    let options = DrawingDestinationOptions(drawBorder: false, sheetPlacementIsCurrent: false,
      paperCoverageIsCurrent: false, readiness: "simulation", applicability: .hash(Data("simulation".utf8)))
    let destination = DrawingDestinationService(library: library, returnDirectory: root.appendingPathComponent("results"),
      prepare: { ref, engine, _ in
        .planned(try .init(drawing: ref, destination: engine, draftRevision: 1, plan: plan, options: options))
      }, current: { $0 })
    guard case .prepared(let ticket) = try await destination.handle(.prepare(reference)),
      ticket.facts.planID == plan.revisionID, ticket.facts.drawing == reference,
      case .decision(let decision) = try await destination.handle(.submit(.init(namespace: UUID()), ticket)),
      decision.phase == .refused, decision.reason == .issuanceSeamUnavailable,
      case .result(let url) = try await destination.handle(.exportResult(decision.job.handle)) else {
      throw DrawingDestinationRefusal.preparationUnavailable
    }
    await destination.close()
    return url
  }
}
