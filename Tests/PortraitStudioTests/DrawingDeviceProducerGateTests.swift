import CoreGraphics
import Foundation
import PlotterModel
@testable import PlotterRuntime
import PortraitArtists
import PortraitCore
import Testing

@Suite("Ordinary device admission across producer paths")
struct DrawingDeviceProducerGateTests {
  @Test("Real producer geometry uses the same preflight at 20, 50 and 100 mm field heights")
  func prepareAcrossProducers() async throws {
    let style = try StrokeStyle(nominalLineWidth: 0.4,
      penProfileID: PenProfileID(UUID(uuidString: "D457EDB2-E655-4F6B-93E6-B7DFB596ED96")!))
    let input = PortraitFlowDrawingProducer.Input(data: FlowAuthoringFixture.image(4))
    let settings = PortraitFlowDrawingProducer.Settings(recipe: .standard,
      analysisOptions: .init(cropToFace: false, removeBackground: false), strokeStyle: style)
    let flow = try await PortraitFlowDrawingProducer().produce(input: input, settings: settings)
    let validator = try PortraitFlowDrawingProducer.validator(result: flow.artifacts,
      input: input, settings: settings, expectedOrigin: .rendered)
    let producerKey = DrawingProducerKey(id: flow.drawing.producer.id, version: flow.drawing.producer.version)
    let frozen = try DrawingExchangeCodec.freeze(flow.drawing, identity: .init(issuer: UUID()), createdAt: Date())
    let objects = [ExchangeDigest.hash(frozen.originalProgramJSON): frozen.originalProgramJSON,
      flow.drawing.producer.record: flow.drawing.producer.originalJSON]
    guard case .materialized(let imported) = try DrawingExchangeCodec.decode(frozen.originalJSON,
      objects: objects, expected: frozen.reference, validators: DrawingProducerValidators([producerKey: validator])) else {
      Issue.record("Flow exchange produced no materialized drawing")
      return
    }
    #expect(imported.drawing.program == flow.drawing.program)

    let population = try PopulationNativeProducer.program(raster: flow.artifacts.raster,
      paths: [[CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.8, y: 0.3)],
        [CGPoint(x: 0.1, y: 0.4), CGPoint(x: 0.7, y: 0.46)]],
      style: style, candidateID: UUID(uuidString: "0F51038A-D3C3-4E96-9C91-7A11946D4377")!,
      provenance: Data("{}".utf8))
    let procedural = try DrawingProgramCatalog.program(for: .circle, style: style)
    let sketch = try SwiftSketchConverter.program(raw: Self.syntheticCubicTensor(),
      fieldWidthMM: 100, fieldHeightMM: 100, nominalPenWidthMM: 0.4, sourceIdentifier: "synthetic-cubic-fixture",
      penProfileID: style.penProfileID)
    let inputs = [("Flow Edge", flow.drawing.program), ("Flow codec round trip", imported.drawing.program),
      ("Population", population), ("Procedural circle", procedural), ("SwiftSketch converter", sketch)]
    let machine = Self.machine()
    let start = try MachinePosition(x: 0, y: 0)
    let bounds = try AxisAlignedBounds<MachineSpace>(minX: 0, minY: 0, maxX: 250, maxY: 250)
    let region = try DrawableMachineRegion(bounds: bounds)
    let digest = try Digest(bytes: Array(repeating: 7, count: Digest.byteCount))
    let calibration = DrawingPlanningProvenance(modelRevisionID: DrawingModelRevisionID(),
      modelContentHash: digest, registrationRevisionID: DrawingRegistrationRevisionID(), registrationContentHash: digest)
    let material = try DrawingMaterialProfileRevision(name: "Synthetic nominal 0.4 mm", nominalWidthMM: 0.4)

    var flowDetail: [Double: DrawingMaterialFeasibilityReport] = [:]
    for (name, program) in inputs {
      let revisedSource = try DrawingProgram(id: program.id, fieldExtent: program.fieldExtent,
        strokes: program.strokes, source: .init(kind: "edit", sourceIdentifier: "same-paths-fixture"))
      for height in [20.0, 50.0, 100.0] {
        let placement = try DrawingPlacement(fieldAnchor: Point2(x: 0, y: 0), machineAnchor: Point2(x: 5, y: 5),
          uniformScale: height / program.fieldExtent.height)
        func assessDevice(_ artwork: DrawingProgram) throws -> DeviceDecision {
          let plan = try DrawingPlanner.plan(program: artwork, placement: placement,
            drawableRegion: region, provenance: calibration)
          do {
            let prepared = try DrawingDevicePreparation(program: artwork, plan: plan, machine: machine,
              acceptedMovementBounds: bounds, material: .unknown, travelFeedMMPerMinute: 500,
              drawingFeedMMPerMinute: 500, penActuationProfile: .initialDefaults)
            let observation = try DrawingRunObservationPlan(executionPlan: plan,
              acceptedMovementBounds: bounds, currentPosition: start)
            try prepared.validateNominalTravel(observation)
            return .admitted(belowStepSegments: prepared.capture.belowStepSegmentCount)
          } catch let issue as DrawingDevicePreparation.Refusal {
            return .refused(issue)
          }
        }
        let started = ContinuousClock.now
        let decision = try assessDevice(program)
        let preflightDuration = started.duration(to: .now)
        #expect(try assessDevice(revisedSource) == decision)
        guard case .admitted = decision else {
          Issue.record("Unanticipated refusal of \(name) at \(height) mm: \(decision)")
          continue
        }
        let materialStarted = ContinuousClock.now
        let detail = try DrawingMaterialFeasibility.assess(program: program, placement: placement, profile: material)
        #expect(detail.analysisIsComplete)
        if name == "Flow Edge" {
          flowDetail[height] = detail
        } else if name == "Flow codec round trip" {
          let rendered = try #require(flowDetail[height])
          #expect(detail.shortStrokeCount == rendered.shortStrokeCount)
          #expect(detail.closeSegmentPairCount == rendered.closeSegmentPairCount)
          #expect(detail.examinedSegmentCount == rendered.examinedSegmentCount)
          #expect(detail.analysisIsComplete == rendered.analysisIsComplete)
        }
        print("Stroke Gate 1: \(name), \(Int(height)) mm, \(program.strokes.count) strokes, \(decision), \(preflightDuration); material \(detail.examinedSegmentCount) segments, \(detail.closeSegmentPairCount) close pairs, complete=\(detail.analysisIsComplete), \(materialStarted.duration(to: .now))")
      }
    }
  }

  private enum DeviceDecision: Equatable {
    case admitted(belowStepSegments: Int)
    case refused(DrawingDevicePreparation.Refusal)
  }

  private static func machine() -> MachineSnapshot {
    let link = MachineLinkDescriptor(identifier: "producer-gate-controller", displayName: "Synthetic controller",
      bsdPath: nil, transport: .simulated)
    let readback = PassiveProbeExchange(query: .configuration, commandID: UUID(), rawIO: [],
      lines: ["$100=80", "$101=96", "$110=900", "$111=900"].map { GRBLParser.parseLine(Data($0.utf8)) },
      completed: true, blocker: nil)
    let probe = PassiveProbeResult(link: link, startedAt: RuntimeTimestamp(monotonicNanoseconds: 0),
      completedAt: RuntimeTimestamp(monotonicNanoseconds: 1), exchanges: [readback], blockers: [])
    return MachineSnapshot(connection: .connected, link: link, lastProbe: probe, blockers: [],
      controllerState: .idle,
      drawingDeviceCapabilities: DrawingDeviceCapabilities(link: link, sessionID: UUID(), probe: probe))
  }

  private static func syntheticCubicTensor() throws -> Data {
    let lines = (0..<32).map { index in
      let y = 25.0 + Double(index) * 5
      return [[25.0, y], [75.0, y], [125.0, y], [175.0, y]]
    }
    return try JSONSerialization.data(withJSONObject: ["schema_version": 1, "canvas_width": 224,
      "canvas_height": 224, "coordinate_space": "image-pixels-y-down", "curve_kind": "ordered-open-cubic",
      "refined": lines, "refined_normalized": lines, "diffusion_normalized": lines], options: .sortedKeys)
  }
}
