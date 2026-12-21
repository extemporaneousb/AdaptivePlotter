import Drawing
import Foundation
import PlotterModel
import PlotterRuntime
import Testing

@Suite("Portrait plot estimates and stroke detail")
struct PortraitPlotEstimateTests {
  private typealias Policy = PortraitPlotEstimate.Policy

  @Test("Scale and authored direction determine XY time, plus one lower and lift per stroke")
  func authoredOrder() throws {
    let program = try artwork([[(1, 1), (4, 5)], [(7, 9), (7, 19)], [(7, 19), (7, 20)]])
    let policy = try #require(Policy(requestedHeightMM: 200, feedMMPerMinute: 60, settleSeconds: 0.25))
    let estimate = try #require(PortraitPlotEstimate(program: program, policy: policy))
    #expect(estimate.inkMM == 32)
    #expect(estimate.travelMM == 10)
    #expect(estimate.penLifts == 3)
    #expect(estimate.penSeconds == 1.5)
    #expect(estimate.seconds == 43.5)
    #expect(!estimate.policy.usesReferenceHeight)
    #expect(estimate.meetsMinimums)
    let faster = try #require(Policy(requestedHeightMM: 200, feedMMPerMinute: 120, settleSeconds: 0))
    #expect(PortraitPlotEstimate(program: program, policy: faster)?.seconds == 21)
  }

  @Test("Unspecified units use labeled Studio references. Retained physical units override those references")
  func retainedUnits() throws {
    let program = try artwork([[(0, 0), (3, 0), (3, 4)]])
    let original = try StudioDrawingFixture.drawing(program: program)
    let reference = try #require(PortraitPlotEstimate(drawing: original))
    #expect(reference.policy.usesReferenceHeight)
    #expect(reference.policy.heightMM == 100)
    #expect(reference.policy.feedMMPerMinute == PlotterMotionThroughput.applicationXYFeedMMPerMinute)
    #expect(reference.policy.settleSeconds == PenActuationProfile.initialDefaults.settleSeconds)
    #expect(reference.inkMM == 7)
    #expect(reference.travelMM == 0)
    #expect(reference.summary.contains("reference"))
    #expect(reference.details.contains("reference pen width"))
    #expect(reference.policy.prompt.contains("0.6 mm"))
    let saved = try Drawing(program: program, input: original.input, parent: original.parent,
      producer: original.producer, units: .init(nominalPenWidthMM: 1,
        intendedPhysicalFieldMM: .init(width: 200, height: 50)))
    let scaled = try #require(PortraitPlotEstimate(drawing: saved))
    #expect(!scaled.policy.usesReferenceHeight)
    #expect(scaled.policy.minimumLengthMM == 1)
    #expect(scaled.details.contains("nominal pen width"))
    #expect(scaled.policy.minimumSpanMM == 0.5)
    #expect(scaled.policy.minimumSpacingMM == 1.5)
    #expect(scaled.inkMM == 8)
  }

  @Test("Check the envelope and path length separately across dense segments, loops and reversals")
  func strokeDetail() throws {
    let policy = try #require(Policy())
    let dense = (0...100).map { (Double($0) / 100, 0.0) }
    let loop: [(Double, Double)] = [(5.0, 5.0), (5.2, 5), (5, 5)]
    let boundary: [(Double, Double)] = [(94.9, 1.0), (95.3, 1)]
    let full = try artwork([dense, loop, boundary])
    let reversal = try #require(PortraitPlotEstimate(program: full, policy: policy))
    #expect(reversal.firstViolation == nil)
    #expect(reversal.clearanceFailure != nil && !reversal.meetsMinimums)
    #expect(try PortraitPlotEstimate(program: artwork([dense, boundary]), policy: policy)?.meetsMinimums == true)
    let tiny: [(Double, Double)] = [(2.0, 2.0), (2.1, 2), (2, 2), (2.1, 2), (2, 2), (2.1, 2)]
    let program = try artwork([dense, tiny, [(8, 8), (8.3, 8)], [(0, 0), (0.1, 0)]])
    let estimate = try #require(PortraitPlotEstimate(program: program, policy: policy))
    #expect(!estimate.meetsMinimums)
    #expect(estimate.firstViolation == 2)
    #expect(estimate.shortStrokeCount == 2)
    #expect(estimate.unresolvedStrokeCount == 2)
    #expect(estimate.penLifts == 4)
  }

  @Test("The target contributes axis-specific resolution, material restrictions and settle time")
  func targetPolicy() throws {
    let target = try simulatedTarget()
    let policy = try #require(Policy(target: target, penWidthMM: 0.1, minimumLengthMM: 0.1))
    #expect(policy.heightMM == 50)
    #expect(policy.penWidthMM == 0.3)
    #expect(policy.minimumLengthMM == 0.6)
    #expect(policy.minimumSpanMM == 0.25)
    #expect(policy.minimumXSpanMM == 1)
    #expect(policy.minimumYSpanMM == 0.5)
    #expect(abs(policy.minimumSpacingMM - 1.2) < 1e-9)
    #expect(policy.prompt.contains("1 mm on X or 0.5 mm on Y"))
    #expect(policy.prompt.contains("1.2 mm"))
    let program = try artwork([[(0, 0), (0, 1.5)], [(0, 2), (1.5, 2)]])
    let estimate = try #require(PortraitPlotEstimate(program: program, policy: policy))
    #expect(estimate.inkMM == 1.5)
    #expect(estimate.penSeconds == 2)
    #expect(estimate.shortStrokeCount == 0)
    #expect(estimate.unresolvedStrokeCount == 1)
    #expect(estimate.firstViolation == 2)
    #expect(estimate.details.contains("simulation"))
    let incompatible = try simulatedTarget(fieldHeight: 99)
    let other = try #require(Policy(target: incompatible))
    #expect(PortraitPlotEstimate(program: program, policy: other) == nil)
  }

  @Test("The authored style controls reference detail without claiming a retained or measured pen")
  func authoredReferenceWidth() throws {
    let program = try artwork([[(1, 1), (1.6, 1)]], width: 0.8)
    let drawing = try StudioDrawingFixture.drawing(program: program)
    let estimate = try #require(PortraitPlotEstimate(drawing: drawing))
    #expect(estimate.policy.penWidthMM == 0.8)
    #expect(estimate.details.contains("0.8 mm reference pen width"))
    #expect(estimate.firstViolation == 1)
    let target = try simulatedTarget()
    let placed = try #require(PortraitPlotEstimate(drawing: drawing, target: target))
    #expect(placed.policy.penWidthMM == 0.3)
  }

  @Test("Invalid assumptions and impossible arithmetic yield no estimate")
  func invalid() throws {
    #expect(Policy(requestedHeightMM: .nan) == nil)
    #expect(Policy(requestedHeightMM: 0) == nil)
    #expect(Policy(penWidthMM: .infinity) == nil)
    #expect(Policy(referencePenWidthMM: 0) == nil)
    #expect(Policy(minimumLengthMM: -1) == nil)
    #expect(Policy(minimumSpanMM: 0) == nil)
    #expect(Policy(feedMMPerMinute: 0) == nil)
    #expect(Policy(settleSeconds: -1) == nil)
    let program = try StudioDrawingFixture.program()
    let policy = try #require(Policy(feedMMPerMinute: .leastNonzeroMagnitude))
    #expect(PortraitPlotEstimate(program: program, policy: policy) == nil)
  }

  private func artwork(_ coordinates: [[(Double, Double)]], width: Double = 0.4) throws -> DrawingProgram {
    let style = try StrokeStyle(nominalLineWidth: width, penProfileID: PenProfileID())
    let strokes = try coordinates.enumerated().map { index, points in
      LogicalStroke(id: StrokeID(), path: try Polyline(points: points.map { try Point2(x: $0.0, y: $0.1) }),
        style: style, ordering: UInt32(index))
    }
    return try DrawingProgram(id: ProgramID(), fieldExtent: .init(width: 100, height: 100),
      strokes: strokes, source: .init(kind: "portrait", sourceIdentifier: "synthetic-time-fixture"))
  }

  private func simulatedTarget(fieldHeight: Double = 100) throws -> DrawingTarget {
    let bounds = try AxisAlignedBounds<MachineSpace>(minX: 0, minY: 0, maxX: 250, maxY: 250)
    let digest = try Digest(bytes: Array(repeating: 7, count: Digest.byteCount))
    let material = DrawingTarget.Material(profileKey: "fixture", paperStock: nil,
      nominalWidthMM: 0.3, widthSource: .nominal, applicableQualification: .nominal,
      applicableDepositedWidth: nil, measurementEvidenceID: nil, minimumUsefulLengthMM: 0.6,
      minimumClearGapMM: 0.9, minimumCenterlineSpacingMM: 0.8)
    return try DrawingTarget(field: .init(width: 100, height: fieldHeight),
      intendedSize: .init(width: 50, height: 50), drawableRegion: .init(bounds: bounds),
      acceptedMovementBounds: bounds, calibration: .init(modelRevisionID: DrawingModelRevisionID(),
        modelContentHash: digest, registrationRevisionID: DrawingRegistrationRevisionID(), registrationContentHash: digest),
      axisResolution: .init(xStepsPerMM: 1, yStepsPerMM: 2),
      resolutionEvidence: .init(source: .simulation, probeID: UUID(), observedAtMonotonicNanoseconds: 1),
      wireIncrementMM: 0.25, pen: .init(raisedSpindleValue: 100, loweredSpindleValue: 0, settleSeconds: 0.5),
      material: material, budget: .init(maximumStrokes: 500, maximumPoints: 5_000))
  }
}
