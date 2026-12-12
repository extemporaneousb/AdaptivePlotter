import Foundation
import PlotterModel
@testable import PlotterRuntime
import Testing

@Suite("Population controller resolution veto")
struct PopulationResolutionTests {
  @Test("Actual anisotropic steps apply to final scheduled machine geometry")
  func anisotropy() throws {
    let x = try drawing([[(0, 0), (0.01, 0)]])
    let y = try drawing([[(0, 0), (0, 0.01)]])
    let configuration = [readback(["$100=200", "$101=20"])]
    try PopulationResolution.validate(plan: x.1, exchanges: configuration)
    #expect(throws: PopulationResolution.Refusal.self) {
      try PopulationResolution.validate(plan: y.1, exchanges: configuration)
    }
  }

  @Test("Half-step and sub-step spans refuse independently of fractional motor phase")
  func fractionalSpans() throws {
    let configuration = [readback(["$100=100", "$101=100"])]
    for endpoint in [0.005, 0.006, 0.009] {
      let value = try drawing([[(0, 0), (endpoint, 0)]])
      #expect(throws: PopulationResolution.Refusal.self) {
        try PopulationResolution.validate(plan: value.1, exchanges: configuration)
      }
    }
    let wholeStep = try drawing([[(0, 0), (0.01, 0)]])
    try PopulationResolution.validate(plan: wholeStep.1, exchanges: configuration)
  }

  @Test("Sign-changing cumulative spans include the origin and both extrema")
  func signChangingSpan() throws {
    let configuration = [readback(["$100=100", "$101=100"])]
    let complete = try drawing([[(1, 1), (0.995, 1), (1.005, 1), (1, 1)]])
    try PopulationResolution.validate(plan: complete.1, exchanges: configuration)
    let incomplete = try drawing([[(1, 1), (0.996, 1), (1.004, 1), (1, 1)]])
    #expect(throws: PopulationResolution.Refusal.self) {
      try PopulationResolution.validate(plan: incomplete.1, exchanges: configuration)
    }
  }

  @Test("Small segments accumulate and a closed stroke is not mistaken for zero movement")
  func cumulative() throws {
    let points = (0...40).map { (Double($0) * 0.001, 0.0) } + [(0.0, 0.0)]
    let value = try drawing([points])
    let original = value.1.contentHash
    try PopulationResolution.validate(plan: value.1, exchanges: [readback(["$100=80", "$101=80"])])
    #expect(value.1.contentHash == original)
  }

  @Test("Every whole stroke must be representable, not merely the first")
  func wholePlan() throws {
    let value = try drawing([[(0, 0), (1, 0)], [(1, 1), (1.003, 1.002)]])
    do {
      try PopulationResolution.validate(plan: value.1, exchanges: [readback(["$100=80", "$101=80"])])
      Issue.record("The sub-step second stroke must veto the complete plan")
    } catch let error as PopulationResolution.Refusal {
      #expect(error == .unrepresentableStroke(value.1.strokes[1].logicalStrokeID))
    }
  }

  @Test("A current readback change re-evaluates the exact immutable approved plan")
  func recheck() throws {
    let value = try drawing([[(0, 0), (0.01, 0)]])
    let original = value.1.contentHash
    func probe(_ x: Int) -> PassiveProbeResult {
      PassiveProbeResult(link: MachineLinkDescriptor(identifier: "resolution-fixture", displayName: "Synthetic", bsdPath: nil,
        transport: .simulated), startedAt: RuntimeTimestamp(monotonicNanoseconds: 0),
        completedAt: RuntimeTimestamp(monotonicNanoseconds: 1),
        exchanges: [readback(["$100=\(x)", "$101=80"])], blockers: [])
    }
    try PopulationResolution.validate(program: value.0, plan: value.1, probe: probe(200))
    #expect(throws: PopulationResolution.Refusal.self) {
      try PopulationResolution.validate(program: value.0, plan: value.1, probe: probe(20))
    }
    #expect(value.1.contentHash == original)
  }

  @Test("Missing, invalid, duplicate or incomplete latest configuration fails closed")
  func configuration() throws {
    let value = try drawing([[(0, 0), (1, 0)]])
    for lines in [["$100=80"], ["$100=0", "$101=80"], ["$100=80", "$101=-2"],
      ["$100=80", "$100=81", "$101=80"], ["$100=nan", "$101=80"]] {
      #expect(throws: PopulationResolution.Refusal.self) {
        try PopulationResolution.validate(plan: value.1, exchanges: [readback(lines)])
      }
    }
    #expect(throws: PopulationResolution.Refusal.self) {
      try PopulationResolution.validate(plan: value.1,
        exchanges: [readback(["$100=80", "$101=80"]), readback(["$100=80"], completed: false)])
    }
  }

  @Test("The veto is scoped by exact population provenance; edits retain that source")
  func scope() throws {
    let population = try drawing([[(0, 0), (1, 0)]])
    #expect(PopulationResolution.applies(to: population.0.source))
    #expect(throws: PopulationResolution.Refusal.self) {
      try PopulationResolution.validate(program: population.0, plan: population.1, probe: nil)
    }
    let legacy = try drawing([[(0, 0), (0.001, 0)]], source: "old-portrait")
    try PopulationResolution.validate(program: legacy.0, plan: legacy.1, probe: nil)
    let otherKind = try DrawingSourceProvenance(kind: "fixture", sourceIdentifier: "population-v1|candidate=x")
    #expect(!PopulationResolution.applies(to: otherKind))
  }

  private func readback(_ values: [String], completed: Bool = true) -> PassiveProbeExchange {
    PassiveProbeExchange(query: .configuration, commandID: UUID(), rawIO: [],
      lines: values.map { GRBLParser.parseLine(Data($0.utf8)) }, completed: completed, blocker: nil)
  }

  private func drawing(_ paths: [[(Double, Double)]], source: String = "population-v1|candidate=fixture")
    throws -> (DrawingProgram, ExecutionPlanRevision) {
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let logical = try paths.enumerated().map { offset, points in
      try LogicalStroke(id: StrokeID(), path: Polyline<FieldSpace>(points: points.map { try Point2(x: $0.0, y: $0.1) }),
        style: style, ordering: UInt32(offset))
    }
    let program = try DrawingProgram(id: ProgramID(), fieldExtent: Size2(width: 10, height: 10), strokes: logical,
      source: DrawingSourceProvenance(kind: "portrait", sourceIdentifier: source))
    var strokes = [PlannedMachineStroke](), checkpoints = [ExecutionCheckpoint]()
    for (offset, stroke) in logical.enumerated() {
      let checkpoint = PlanCheckpointID()
      strokes.append(PlannedMachineStroke(logicalStrokeID: stroke.id,
        path: try Polyline<MachineSpace>(points: paths[offset].map { try Point2(x: $0.0, y: $0.1) }),
        style: style, semanticRole: .drawing, ordering: UInt32(offset), endingCheckpointID: checkpoint))
      checkpoints.append(ExecutionCheckpoint(id: checkpoint, afterStrokeID: stroke.id, ordering: UInt32(offset)))
    }
    let digest = try Digest(bytes: Array(repeating: 1, count: Digest.byteCount))
    let plan = try ExecutionPlanRevision(sourceProgramID: program.id, sourceProgramContentHash: program.contentHash,
      placement: DrawingPlacement(fieldAnchor: Point2(x: 0, y: 0), machineAnchor: Point2(x: 0, y: 0), uniformScale: 1),
      drawableRegion: DrawableMachineRegion(bounds: AxisAlignedBounds(minX: -10, minY: -10, maxX: 10, maxY: 10)),
      provenance: DrawingPlanningProvenance(modelRevisionID: DrawingModelRevisionID(), modelContentHash: digest,
        registrationRevisionID: DrawingRegistrationRevisionID(), registrationContentHash: digest),
      strokes: strokes, checkpoints: checkpoints)
    return (program, plan)
  }
}
