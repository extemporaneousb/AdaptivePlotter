import Foundation
import PlotterModel
@testable import PlotterRuntime
import PlotterTestSupport
import Testing

@Suite("Ordinary drawing device preparation")
struct DrawingDevicePreparationTests {
  @Test("A selected pen constrains placed and serialized geometry independently of motor resolution")
  func materialGate() async throws {
    let material = DrawingTarget.Material(profileKey: "test", paperStock: nil, nominalWidthMM: 0.4,
      widthSource: .nominal, applicableQualification: nil, applicableDepositedWidth: nil,
      measurementEvidenceID: nil, minimumUsefulLengthMM: 0.4, minimumClearGapMM: 0.2,
      minimumCenterlineSpacingMM: 0.6)
    let retrace = try drawing([[(1, 1), (4, 1)], [(4, 1), (1, 1)]])
    let crowded = try drawing([[(1, 1), (4, 1)], [(1, 1.5), (4, 1.5)]])
    let caps = try drawing([[(1, 1), (4, 1)], [(4.3, 1), (6, 1)]])
    // Length 0.400112 becomes 0.399546 after serializing both deltas.
    let rounded = try drawing([[(1, 1), (1.2864, 1.2794)]])
    // Rounding up to 0.400 must not hide a violation in the plan.
    let placed = try drawing([[(1, 1), (1.3999, 1)]])
    let offset = try drawing([[(1, 1), (4, 1)], [(4.1, 1.1), (6, 1.1)]])
    // Identical nominal moves, different authored intent. Independent origins
    // separate the first exact join by 0.0004 mm on the wire.
    let joint = try drawing([[(1, 1), (4.0004, 1)], [(4.0004, 1), (4.0004, 3)]])
    let gap = try drawing([[(1, 1), (4, 1)], [(4.0004, 1), (4.0004, 3)]])
    let joined = try prepare(joint, machine: machine(), material: material).scheduledStrokes
    let separated = try prepare(gap, machine: machine()).scheduledStrokes
    #expect(joined[0].points.last != joined[1].points.first)
    #expect(joined.map(\.points) == separated.map(\.points))
    for fixture in [retrace, crowded, caps, offset, gap, rounded, placed] {
      _ = try prepare(fixture, machine: machine())
      #expect(throws: DrawingDevicePreparation.Refusal.insufficientMaterialDetail) {
        try prepare(fixture, machine: machine(), material: material)
      }
    }
    let crossing = try drawing([[(1, 1), (4, 1)], [(2, 0.5), (2, 2)]])
    let prepared = try prepare(crossing, machine: machine(), material: material)
    #expect(prepared.scheduledStrokes.count == 2)
    #expect(prepared.capture.revision == 3)
    // A superseded app refresh must not poison the shared projection cache.
    let repeated = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try prepare(crossing, machine: machine(), material: material)
    }
    #expect(try await repeated.value.scheduledStrokes == prepared.scheduledStrokes)
    for revision in [1, 2] {
      let old = DrawingDeviceCapture(revision: revision, planHash: prepared.capture.planHash,
        capability: prepared.capture.capability, target: prepared.capture.target,
        belowStepSegmentCount: prepared.capture.belowStepSegmentCount)
      let historical = try DrawingDevicePreparation(plan: crossing.plan, recipe: prepared.motionRecipe,
        capture: old, requiresCurrentPolicy: false)
      #expect(historical.scheduledStrokes == prepared.scheduledStrokes)
      #expect(!historical.isCurrent(machine()))
      #expect(!historical.capture.hasCurrentMaterialPolicy)
      #expect(throws: DrawingDevicePreparation.Refusal.materialAnalysisIncomplete) {
        try historical.scheduledRenderGeometry(plan: crossing.plan, unknownAuthoredWidth: false, frameIDs: [])
      }
      #expect(throws: DrawingDevicePreparation.Refusal.programPlanMismatch) {
        try DrawingDevicePreparation(plan: crossing.plan, recipe: prepared.motionRecipe, capture: old)
      }
    }
  }

  @Test("0.005 mm at 80 steps/mm and a wire-collapsed stroke fail for every current producer category")
  func provenanceAndFrameIndependence() throws {
    let sources = [
      try DrawingSourceProvenance(kind: "portrait", sourceIdentifier: "population-v1|candidate=fixture"),
      try DrawingSourceProvenance(kind: "portrait", sourceIdentifier: "flow-edge"),
      try DrawingSourceProvenance(kind: "import", sourceIdentifier: "drawing-exchange"),
      try DrawingSourceProvenance(kind: "procedural", sourceIdentifier: "catalog"),
      try DrawingSourceProvenance(kind: "edit", sourceIdentifier: "revised-drawing"),
      try DrawingSourceProvenance(kind: "portrait", sourceIdentifier: "swiftsketch"),
    ]
    let common = try drawing([[(2, 2), (2.005, 2)]], source: sources[0])
    for source in sources {
      let program = try DrawingProgram(id: common.program.id, fieldExtent: common.program.fieldExtent,
        strokes: common.program.strokes, source: source)
      let plan = try makePlan(program: program)
      for withFrame in [false, true] {
        let final = try withFrame ? makePlan(program: program, appendFrame: true) : plan
        #expect(throws: DrawingDevicePreparation.Refusal.unrepresentableStroke(program.strokes[0].id)) {
          try prepare((program, final), machine: machine())
        }
      }
    }
    let collapsed = try drawing([[(2, 2), (2.0004, 2)]])
    #expect(throws: DrawingDevicePreparation.Refusal.unrepresentableStroke(collapsed.program.strokes[0].id)) {
      try prepare(collapsed, machine: machine())
    }
  }

  @Test("The same placed geometry respects independent X and Y step readback")
  func anisotropy() throws {
    let x = try drawing([[(2, 2), (2.01, 2)]])
    let y = try drawing([[(2, 2), (2, 2.01)]])
    let current = machine(["$100=200", "$101=20", "$110=900", "$111=900"])
    let prepared = try prepare(x, machine: current)
    #expect(prepared.capture.target.axisResolution.xStepsPerMM == 200)
    #expect(prepared.capture.target.axisResolution.yStepsPerMM == 20)
    #expect(throws: DrawingDevicePreparation.Refusal.unrepresentableStroke(y.program.strokes[0].id)) {
      try prepare(y, machine: current)
    }
  }

  @Test("Cumulative extent counts signed reversals and retains substep fidelity diagnostics")
  func cumulative() throws {
    let forward = (0...40).map { (2 + Double($0) * 0.001, 2.0) }
    let loop = try drawing([forward + [(2, 2)]])
    let valid = try prepare(loop, machine: machine())
    #expect(valid.capture.belowStepSegmentCount == 40)
    #expect(valid.schedule.strokes[0].remainingEnvelopes.count == 1)
    #expect(valid.capture.planHash == loop.plan.contentHash)
    #expect(valid.capture.target.material.nominalWidthMM == nil)
    let balanced = try drawing([[(2, 2), (1.995, 2), (2.005, 2), (2, 2)]])
    let x100 = machine(["$100=100", "$101=100", "$110=900", "$111=900"])
    #expect(try prepare(balanced, machine: x100).capture.belowStepSegmentCount == 2)
    let below = try drawing([[(2, 2), (1.996, 2), (2.004, 2), (2, 2)]])
    #expect(throws: DrawingDevicePreparation.Refusal.unrepresentableStroke(below.program.strokes[0].id)) {
      try prepare(below, machine: x100)
    }
  }

  @Test("Scheduled paths accumulate exact signed wire deltas and retain coalesced tails")
  func scheduledGeometry() throws {
    let fixture = try drawing([[(2, 2), (2.0004, 2.0004), (2.020, 2.0104),
      (2.020, 2.01049), (2.001, 2.001), (2.0011, 2.0011)]])
    let anisotropic = machine(["$100=40", "$101=160", "$110=900", "$111=900"])
    let accepted = try prepare(fixture, machine: anisotropic)
    let stroke = try #require(accepted.scheduledStrokes.first)
    #expect(stroke.id == fixture.program.strokes[0].id)
    #expect(stroke.sourceSegmentRanges == [0...2, 3...4])
    let expected = try [Point2<MachineSpace>(x: 2, y: 2), Point2(x: 2.020, y: 2.010), Point2(x: 2.001, y: 2.001)]
    #expect(stroke.points == expected)
    #expect(accepted.scheduledMotionCount == 2)
    #expect(accepted.coalescedSourceSegmentCount == 3)
    #expect(stroke.points.last != fixture.plan.strokes[0].path.end)
    let commands = accepted.schedule.strokes[0].segments
    #expect(commands.map(\.delta.dx) == [0.020, -0.019])
    #expect(commands.map(\.delta.dy) == [0.010, -0.009])
    #expect(commands.last?.intendedEndpoint == fixture.plan.strokes[0].path.end)
    let insufficientY = machine(["$100=40", "$101=40", "$110=900", "$111=900"])
    #expect(throws: DrawingDevicePreparation.Refusal.unrepresentableStroke(stroke.id)) {
      try prepare(fixture, machine: insufficientY)
    }
  }

  @Test("Long schedules accumulate serialized offsets without floating-point drift")
  func integerAccumulation() throws {
    let origin = 2.00007
    let outbound = (0...1_024).map { (origin + Double($0) * 0.001, 2.0) }
    let fixture = try drawing([outbound + outbound.dropLast().reversed()])
    let device = try prepare(fixture, machine: machine())
    let stroke = try #require(device.scheduledStrokes.first)
    let offsets = Array(0...1_024) + (0..<1_024).reversed()
    #expect(stroke.points.map(\.x) == offsets.map { origin + Double($0) / 1_000 })
    #expect(stroke.points.first == stroke.points.last)
  }

  @Test("Missing, invalid, duplicate, stale or unrelated configuration cannot authorize drawing")
  func readback() throws {
    let fixture = try drawing([[(2, 2), (3, 2)]])
    for settings in [[], ["$100=80"], ["$100=0", "$101=80"], ["$100=80", "$101=-2"],
      ["$100=80", "$100=81", "$101=80"], ["$100=nan", "$101=80"]] {
      #expect(throws: DrawingDevicePreparation.Refusal.configurationUnavailable) {
        try prepare(fixture, machine: machine(settings + ["$110=900", "$111=900"]))
      }
    }
    #expect(throws: DrawingDevicePreparation.Refusal.configurationUnavailable) {
      try prepare(fixture, machine: machine(latestCompleted: false))
    }
    #expect(throws: DrawingDevicePreparation.Refusal.configurationUnavailable) {
      try prepare(fixture, machine: machine(probeLinkMatches: false))
    }
    #expect(throws: DrawingDevicePreparation.Refusal.configurationUnavailable) {
      try prepare(fixture, machine: machine(sessionAvailable: false))
    }
    let prepared = try prepare(fixture, machine: machine(observedAt: 20))
    #expect(prepared.isCurrent(machine(observedAt: 21)))
    #expect(!prepared.isCurrent(machine(observedAt: 19)))
    #expect(!prepared.isCurrent(machine(observedAt: 21, newSession: true)))
    #expect(!prepared.isCurrent(machine(["$100=81", "$101=80", "$110=900", "$111=900"], observedAt: 21)))
    #expect(!prepared.isCurrent(machine(latestCompleted: false, observedAt: 21)))
  }

  @Test("Ordinary preparation checks movement bounds and directional feed of the composed schedule")
  func motionFeasibility() throws {
    let xSlow = machine(["$100=80", "$101=80", "$110=100", "$111=900"])
    let xStroke = try drawing([[(2, 2), (3, 2)]])
    #expect(throws: DrawingDevicePreparation.Refusal.drawingFeedExceedsAxisLimit) {
      try prepare(xStroke, machine: xSlow, drawingFeed: 400)
    }
    let separatedYStrokes = try drawing([[(1, 1), (1, 2)], [(2, 2), (2, 3)]])
    #expect(throws: DrawingDevicePreparation.Refusal.travelFeedExceedsAxisLimit) {
      try prepare(separatedYStrokes, machine: xSlow, travelFeed: 400).validateNominalTravel()
    }
    let verticallyConnected = try drawing([[(1, 1), (1, 2)], [(1, 3), (1, 4)]])
    _ = try prepare(verticallyConnected, machine: xSlow, travelFeed: 400, drawingFeed: 400)

    // Both ideal stroke paths lie within the movement bounds. The independently
    // rounded travel overshoots X 2.0248 by 0.0002 mm from the known endpoint.
    let approachesBoundary = try drawing([[(1, 1), (1, 2)], [(2.0248, 2), (2.0248, 3)]])
    let movement = try AxisAlignedBounds<MachineSpace>(minX: 0, minY: 0, maxX: 2.0248, maxY: 4)
    #expect(throws: DrawingDevicePreparation.Refusal.outsideAcceptedMovementBounds) {
      try prepare(approachesBoundary, machine: machine(), movement: movement).validateNominalTravel()
    }
    let wider = try AxisAlignedBounds<MachineSpace>(minX: 0, minY: 0, maxX: 2.025, maxY: 4)
    try prepare(approachesBoundary, machine: machine(), movement: wider).validateNominalTravel()
    #expect(throws: DrawingDevicePreparation.Refusal.outsideAcceptedMovementBounds) {
      try prepare(xStroke, machine: machine(), movement: wider)
    }
  }

  @Test("Dispatch refuses a changed independent axis readback before transmitting any drawings or pen commands")
  func staleDispatchHasNoEffects() async throws {
    let fixture = try drawing([[(2, 2), (3, 2)]])
    let clock = DeterministicRuntimeClock()
    func probe(xSteps: Int) -> [SimulatedCommandExchange] {
      var transcript = ControllerTranscriptFixtures.successfulPassiveProbe()
      transcript[3] = ControllerTranscriptFixtures.exchange(.configuration,
        chunks: ["$100=\(xSteps)\r\n$101=80\r\n$110=900\r\n$111=900\r\nok\r\n"])
      return transcript
    }
    let transcript = probe(xSteps: 80) + probe(xSteps: 200)
    let link = SimulatedGRBLLink(exchanges: transcript, clock: clock)
    let interpreter = RunInterpreter(machineController: MachineController(link: link, clock: clock))
    _ = try await interpreter.requestPassiveProbe()
    let prepared = try prepare(fixture, machine: await interpreter.snapshot().machine)
    let request = try DrawingPlanRequest(plan: fixture.plan, travelFeedMMPerMinute: 60, drawingFeedMMPerMinute: 60,
      penActuationProfile: .initialDefaults, motionRecipe: prepared.motionRecipe,
      acceptedMovementBounds: prepared.capture.target.acceptedMovementBounds, devicePreparation: prepared)
    let serialized = try JSONEncoder().encode(request)
    #expect(try JSONDecoder().decode(DrawingPlanRequest.self, from: serialized) == request)
    _ = try await interpreter.requestPassiveProbe()
    guard case .refused(let progress, .deviceConfigurationChanged) = await interpreter.requestDrawingPlan(request) else {
      Issue.record("Expected dispatch refusal from changed axis readback")
      return
    }
    #expect(progress.submittedSegmentCount == 0)
    #expect(progress.operationSpans?.isEmpty != false)
    #expect(link.completedWriteCount == transcript.count)
  }

  @Test("Passive evidence from before the query cannot establish drawing readiness",
    arguments: [PassiveQuery.status, .configuration])
  func predatingPassiveReply(query: PassiveQuery) async throws {
    let planned = Self.passiveProbe()
    let cutoff = query == .status ? 3 : 4
    let clock = DeterministicRuntimeClock()
    let base = SimulatedGRBLLink(exchanges: Array(planned.prefix(cutoff)) + planned, clock: clock)
    let link = PredatedDrawingProbeLink(base: base, staleAt: cutoff)
    let controller = MachineController(link: link, clock: clock)
    let stale = await controller.runPassiveProbe()
    #expect(stale.blockers.contains(.invalidReply(query, reason: "controller receipt predates the query")))
    #expect(await controller.snapshot().drawingDeviceCapabilities == nil)

    let recovered = await controller.runPassiveProbe()
    #expect(recovered.blockers.isEmpty)
    #expect(await controller.snapshot().drawingDeviceCapabilities?.probeID == recovered.probeID)
  }

  @Test("Every complete passive status receipt retains its lines and refuses a conflicting result on either side",
    arguments: ["ALARM:2", "<Alarm|MPos:0,0,0>", "error:2", "<Hold:0|MPos:0,0,0>",
      "<Idle|MPos:9,0,0>", "<Idle|MPos:0,0,0|Pn:X>"], [false, true])
  func passiveStatusReceiptConflict(fault: String, faultFirst: Bool) async throws {
    let idle = "<Idle|MPos:0,0,0>"
    let lines = faultFirst ? [fault, idle] : [idle, fault]
    try await verifyConflictingPassiveReceipt(query: .status, fault: fault, lines: lines)
  }

  @Test("The settings terminal cannot conceal a fault or late settings in the same receipt",
    arguments: ["ALARM:2", "error:2", "<Hold:0|MPos:0,0,0>", "<Idle|MPos:0,0,0|Pn:X>", "$110=700"])
  func passiveSettingsReceiptConflict(fault: String) async throws {
    try await verifyConflictingPassiveReceipt(query: .configuration, fault: fault,
      lines: ["$100=80", "$101=80", "$110=900", "$111=900", "ok", fault])
  }

  @Test("Benign same-receipt messages remain available after a terminal reply")
  func passiveReceiptPreservesBenignMessages() async throws {
    let status = "<Idle|MPos:0,0,0>"
    let message = "[MSG:Controller ready]"
    var exchanges = Self.passiveProbe()
    exchanges[2] = ControllerTranscriptFixtures.exchange(.status,
      chunks: [[status, message].joined(separator: "\r\n") + "\r\n"])
    let clock = DeterministicRuntimeClock()
    let link = SimulatedGRBLLink(exchanges: exchanges, clock: clock)
    let controller = MachineController(link: link, clock: clock)
    let probe = await controller.runPassiveProbe()
    #expect(probe.blockers.isEmpty)
    #expect(probe.exchanges[2].lines.map(\.text) == [status, message])
    #expect(await controller.snapshot().drawingDeviceCapabilities?.probeID == probe.probeID)
  }

  private func verifyConflictingPassiveReceipt(query: PassiveQuery, fault: String, lines: [String]) async throws {
    let fresh = Self.passiveProbe()
    let index = try #require(PassiveQuery.allCases.firstIndex(of: query))
    var exchanges = Array(fresh.prefix(index + 1))
    exchanges[index] = ControllerTranscriptFixtures.exchange(query, chunks: [lines.joined(separator: "\r\n") + "\r\n"])
    if query != .status && fault.hasPrefix("ALARM:") {
      // Preserve the existing Alarm workflow's independent limit/status probe.
      exchanges.append(ControllerTranscriptFixtures.exchange(.status,
        chunks: ["<Alarm|MPos:0,0,0|Pn:X>\r\n"]))
    }
    let profile = PenActuationProfile.initialDefaults
    exchanges += fresh + Self.penRaise(profile)
    let clock = DeterministicRuntimeClock()
    let link = SimulatedGRBLLink(exchanges: exchanges, clock: clock)
    let controller = MachineController(link: link, clock: clock)

    let refused = await controller.runPassiveProbe()
    let failed = try #require(refused.exchanges.first(where: { $0.query == query }))
    #expect(!failed.completed)
    #expect(failed.lines.map(\.text) == lines)
    if fault.hasPrefix("ALARM:") || fault.hasPrefix("<Alarm") {
      #expect(failed.blocker == .controllerAlarm(fault))
    } else if fault.hasPrefix("error:") {
      #expect(failed.blocker == .controllerError(fault))
    } else if case .invalidReply(let invalidQuery, _) = failed.blocker {
      #expect(invalidQuery == query)
    } else {
      Issue.record("Expected a passive reply refusal for \(fault), got \(String(describing: failed.blocker))")
    }
    #expect(await controller.snapshot().drawingDeviceCapabilities == nil)
    #expect(await controller.snapshot().motionGuardState == .inactive)

    let recovered = await controller.runPassiveProbe()
    #expect(recovered.blockers.isEmpty)
    let snapshot = await controller.snapshot()
    #expect(snapshot.drawingDeviceCapabilities?.probeID == recovered.probeID)
    let fixture = try drawing([[(2, 2), (3, 2)]])
    let device = try prepare(fixture, machine: snapshot)
    #expect(await controller.activateMotionGuard() == .activated)
    #expect(await controller.requestPenActuation(.raise, profile: profile, requiring: nil,
      movementBounds: nil, expectedDevice: device.capture)
      == .commandedAndSettled(command: .raise, commandedState: .up))
    #expect(link.completedWriteCount == exchanges.count)
  }

  @Test("A greeting after settings prevents stale configuration from authorizing drawing",
    arguments: [false, true])
  func lateResetRequiresNewProbe(trailing: Bool) async throws {
    let fresh = Self.passiveProbe()
    var resetting = fresh
    let greeting = "Grbl 1.1h ['$' for help]\r\n"
    let offsets = "[G54:0.000,0.000,0.000]\r\nok\r\n"
    resetting[4] = ControllerTranscriptFixtures.exchange(.coordinateOffsets,
      chunks: [trailing ? offsets + greeting : greeting + offsets])
    let clock = DeterministicRuntimeClock()
    let link = SimulatedGRBLLink(exchanges: resetting + fresh, clock: clock)
    let controller = MachineController(link: link, clock: clock)

    let reset = await controller.runPassiveProbe()
    #expect(reset.exchanges.contains { $0.lines.contains { if case .greeting = $0.kind { return true }; return false } })
    let snapshot = await controller.snapshot()
    #expect(snapshot.drawingDeviceCapabilities == nil)
    #expect(snapshot.position == nil)
    let recovered = await controller.runPassiveProbe()
    #expect(recovered.blockers.isEmpty)
    #expect(await controller.snapshot().drawingDeviceCapabilities?.probeID == recovered.probeID)
  }

  @Test("Ambiguous readback preserves conservative limits for legacy pen-up travel")
  func duplicateFeedCannotRelaxManualLimit() async throws {
    let clock = DeterministicRuntimeClock()
    let profile = PenActuationProfile.initialDefaults
    let exchanges = Self.passiveProbe(settings: "$100=80\r\n$101=80\r\n$110=100\r\n$110=600\r\n$111=900")
      + Self.penRaise(profile)
    let link = SimulatedGRBLLink(exchanges: exchanges, clock: clock)
    let controller = MachineController(link: link, clock: clock)
    _ = await controller.runPassiveProbe()
    #expect(await controller.activateMotionGuard() == .activated)
    #expect(await controller.requestPenActuation(.raise, profile: profile)
      == .commandedAndSettled(command: .raise, commandedState: .up))
    #expect(await controller.snapshot().drawingDeviceCapabilities == nil)
    #expect(await controller.snapshot().controllerAxisFeedLimits?.maximumXFeedMMPerMinute == 100)
    let request = RelativeJogRequest(delta: try Vector2(dx: 1, dy: 0), feedMMPerMinute: 500)
    #expect(await controller.requestRelativeJog(request) == .refused(.feedExceedsMaximum(requested: 500, maximum: 100)))
    #expect(link.completedWriteCount == exchanges.count)
  }

  @Test("Protected normalization and observation travel refuse a trailing reset before physical bytes",
    arguments: [false, true])
  func trailingResetVetoesNormalOperation(travel: Bool) async throws {
    let fixture = try drawing([[(2, 2), (3, 2)]])
    let clock = DeterministicRuntimeClock()
    let profile = PenActuationProfile.initialDefaults
    var exchanges = Self.passiveProbe()
    if travel { exchanges += Self.penRaise(profile) }
    exchanges.append(ControllerTranscriptFixtures.exchange(.status,
      chunks: ["<Idle|MPos:0,0,0>\r\nGrbl 1.1h ['$' for help]\r\n"]))
    let link = SimulatedGRBLLink(exchanges: exchanges, clock: clock)
    let controller = MachineController(link: link, clock: clock)
    _ = await controller.runPassiveProbe()
    #expect(await controller.activateMotionGuard() == .activated)
    let device = try prepare(fixture, machine: await controller.snapshot())
    if travel {
      #expect(await controller.requestPenActuation(.raise, profile: profile)
        == .commandedAndSettled(command: .raise, commandedState: .up))
      let proposed = try device.observationTravel(from: MachinePosition(x: 0, y: 0), to: MachinePosition(x: 2, y: 0))
      let request = try #require(proposed)
      guard case .refused(.freshStatusUnavailable) = await controller.requestRelativeJog(request) else {
        Issue.record("Observation travel should refuse the trailing reset")
        return
      }
    } else {
      guard case .refused(.freshStatusUnavailable) = await controller.requestPenActuation(.raise,
        profile: profile, requiring: nil, movementBounds: nil, expectedDevice: device.capture) else {
        Issue.record("Ordinary Pen Up should refuse the trailing reset")
        return
      }
    }
    #expect(link.completedWriteCount == exchanges.count)
    #expect(await controller.snapshot().drawingDeviceCapabilities == nil)
  }

  @Test("Ordinary observation rejects a trailing reset or out-of-bounds MPos at jog settlement",
    arguments: ["<Idle|MPos:2,0,0>\r\n", "<Idle|MPos:2,0,0>\r\nGrbl 1.1h ['$' for help]\r\n",
      "<Idle|MPos:2,-0.0002,0>\r\n"])
  func protectedTravelSettlement(report: String) async throws {
    let fixture = try drawing([[(2, 2), (3, 2)]])
    let clock = DeterministicRuntimeClock()
    let profile = PenActuationProfile.initialDefaults
    let arrival = try MachinePosition(x: 2, y: 0)
    let jog = RelativeJogRequest(delta: try Vector2(dx: 2, dy: 0), feedMMPerMinute: 60)
    let exchanges = Self.passiveProbe() + Self.penRaise(profile) + [
      ControllerTranscriptFixtures.exchange(.status, chunks: ["<Idle|MPos:0,0,0>\r\n"]),
      SimulatedCommandExchange(expectedWrite: MachineController.encodeRelativeJog(jog),
        reads: [ScheduledMachineRead(outcome: .bytes(Data("ok\r\n".utf8)))]),
      ControllerTranscriptFixtures.exchange(.status, chunks: [report]),
    ]
    let link = SimulatedGRBLLink(exchanges: exchanges, clock: clock)
    let controller = MachineController(link: link, clock: clock)
    _ = await controller.runPassiveProbe()
    #expect(await controller.activateMotionGuard() == .activated)
    #expect(await controller.requestPenActuation(.raise, profile: profile)
      == .commandedAndSettled(command: .raise, commandedState: .up))
    let prepared = try prepare(fixture, machine: await controller.snapshot())
    let proposed = try prepared.observationTravel(from: MachinePosition(x: 0, y: 0), to: arrival)
    let protectedJog = try #require(proposed)
    let result = await controller.requestRelativeJog(protectedJog)
    if report == "<Idle|MPos:2,0,0>\r\n" {
      #expect(result == .acceptedThenCompleted(finalPosition: arrival))
    } else if case .ambiguous(.malformedReply) = result {
      #expect(await controller.snapshot().motionGuardState != .active)
    } else {
      Issue.record("Expected protected jog settlement to fail, got \(result)")
    }
    #expect(link.completedWriteCount == exchanges.count)
  }

  @Test("Observation uses a complete split Idle reply and rejects a trailing partial reply",
    arguments: [false, true])
  func splitObservationReply(backlogged: Bool) async throws {
    let fixture = try drawing([[(2, 2), (3, 2)]])
    let clock = DeterministicRuntimeClock()
    let profile = PenActuationProfile.initialDefaults
    let suffix = backlogged ? "0,0>\r\n<Idle|MPos:9" : "0,0>\r\n"
    let status = ControllerTranscriptFixtures.exchange(.status, chunks: ["<Idle|MPos:0,", suffix])
    let exchanges = Self.passiveProbe() + Self.penRaise(profile) + [status]
    let link = SimulatedGRBLLink(exchanges: exchanges, clock: clock)
    let controller = MachineController(link: link, clock: clock)
    _ = await controller.runPassiveProbe()
    #expect(await controller.activateMotionGuard() == .activated)
    #expect(await controller.requestPenActuation(.raise, profile: profile)
      == .commandedAndSettled(command: .raise, commandedState: .up))
    let device = try prepare(fixture, machine: await controller.snapshot())
    // This queued reply belongs to an earlier exchange and must be drained.
    link.preloadPendingInput(Data("<Idle|MPos:9,9,0>\r\n".utf8))
    let position = await controller.freshDrawingObservationPosition(capability: device.capture.capability)
    let origin = try MachinePosition(x: 0, y: 0)
    #expect(position == (backlogged ? nil : origin))
    #expect(link.completedWriteCount == exchanges.count)
  }

  @Test("Nominal observation travel checks directional feed and permits inward wire rounding")
  func observationTravelAdmission() throws {
    let device = try prepare(drawing([[(8, 2), (8, 3)]]),
      machine: machine(["$100=80", "$101=80", "$110=400", "$111=900"]),
      movement: AxisAlignedBounds(minX: 0, minY: 0, maxX: 10.0248, maxY: 20), travelFeed: 500)
    let start = try MachinePosition(x: 8, y: 2)
    #expect(throws: DrawingDevicePreparation.Refusal.travelFeedExceedsAxisLimit) {
      try device.observationTravel(from: start, to: MachinePosition(x: 10.0248, y: 2))
    }
    let proposed = try device.observationTravel(from: start, to: MachinePosition(x: 10.0248, y: 6))
    let diagonal = try #require(proposed)
    #expect(diagonal.delta.dx == 2.024)
    #expect(diagonal.delta.dy == 4)
    let outside = try MachinePosition(x: 10.025, y: 6)
    #expect(throws: DrawingDevicePreparation.Refusal.outsideAcceptedMovementBounds) {
      try device.observationTravel(from: outside, to: MachinePosition(x: 10.0248, y: 6))
    }
  }

  @Test("Synthetic outline, hatch and detail decisions reproduce at three placement scales")
  func representativeMultiScale() throws {
    let paths: [[(Double, Double)]] = [
      [(2, 2), (2, 8), (8, 7), (6, 2), (2, 2)],
      [(3, 3), (5, 3.4), (6, 4)],
      [(3, 3.6), (5, 4), (6, 4.6)],
      [(4, 6), (4.02, 6)],
    ]
    let fixture = try drawing(paths)
    for scale in [0.125, 0.5, 2.0] {
      let program = fixture.program
      let plan = try makePlan(program: program, scale: scale)
      let started = ContinuousClock.now
      do {
        let prepared = try prepare((program, plan), machine: machine())
        #expect(scale == 2)
        #expect(prepared.capture.target.intendedSize.height == 10 * scale)
        #expect(prepared.schedule.strokes.count == paths.count)
        print("Stroke Gate 1: scale \(scale), admitted \(prepared.schedule.segmentCount) segments, \(prepared.capture.belowStepSegmentCount) substep, \(started.duration(to: .now))")
      } catch let refusal as DrawingDevicePreparation.Refusal {
        #expect(scale < 2)
        #expect(refusal == .unrepresentableStroke(program.strokes[3].id))
        print("Stroke Gate 1: scale \(scale), refused substep detail, \(started.duration(to: .now))")
      }
    }
  }

  private static func passiveProbe(settings: String = "$100=80\r\n$101=80\r\n$110=900\r\n$111=900")
    -> [SimulatedCommandExchange] {
    var exchanges = ControllerTranscriptFixtures.successfulPassiveProbe()
    exchanges[2] = ControllerTranscriptFixtures.exchange(.status, chunks: ["<Idle|MPos:0,0,0>\r\n"])
    exchanges[3] = ControllerTranscriptFixtures.exchange(.configuration, chunks: [settings + "\r\nok\r\n"])
    return exchanges
  }

  private static func penRaise(_ profile: PenActuationProfile) -> [SimulatedCommandExchange] {
    [ControllerTranscriptFixtures.exchange(.status, chunks: ["<Idle|MPos:0,0,0>\r\n"]),
      SimulatedCommandExchange(expectedWrite: MachineController.encodePenActuation(.raise, profile: profile),
        reads: [ScheduledMachineRead(outcome: .bytes(Data("ok\r\n".utf8)))]),
      SimulatedCommandExchange(expectedWrite: MachineController.encodePenSettle(profile: profile),
        reads: [ScheduledMachineRead(outcome: .bytes(Data("ok\r\n".utf8)))])]
  }

  private let session = UUID()
  private let descriptor = MachineLinkDescriptor(identifier: "resolution-fixture", displayName: "Synthetic",
    bsdPath: nil, transport: .simulated)

  private func machine(_ settings: [String] = ["$100=80", "$101=80", "$110=900", "$111=900"],
    latestCompleted: Bool = true, observedAt: UInt64 = 10, sessionAvailable: Bool = true,
    newSession: Bool = false, probeLinkMatches: Bool = true) -> MachineSnapshot {
    let configuration = PassiveProbeExchange(query: .configuration, commandID: UUID(), rawIO: [],
      lines: settings.map { GRBLParser.parseLine(Data($0.utf8)) }, completed: true, blocker: nil)
    let exchanges = latestCompleted ? [configuration] : [configuration,
      PassiveProbeExchange(query: .configuration, commandID: UUID(), rawIO: [],
        lines: [], completed: false, blocker: nil)]
    let probe = PassiveProbeResult(link: probeLinkMatches ? descriptor : MachineLinkDescriptor(identifier: "other",
      displayName: "Other fixture", bsdPath: nil, transport: .simulated),
      startedAt: RuntimeTimestamp(monotonicNanoseconds: 0), completedAt: RuntimeTimestamp(monotonicNanoseconds: observedAt),
      exchanges: exchanges, blockers: [])
    return MachineSnapshot(connection: .connected, link: descriptor, lastProbe: probe,
      blockers: [], controllerState: .idle,
      drawingDeviceCapabilities: sessionAvailable
        ? DrawingDeviceCapabilities(link: descriptor, sessionID: newSession ? UUID() : session, probe: probe) : nil)
  }

  private func prepare(_ fixture: (program: DrawingProgram, plan: ExecutionPlanRevision), machine: MachineSnapshot,
    movement: AxisAlignedBounds<MachineSpace>? = nil, travelFeed: Double = 60,
    drawingFeed: Double = 60, material: DrawingTarget.Material = .unknown) throws -> DrawingDevicePreparation {
    try DrawingDevicePreparation(program: fixture.program, plan: fixture.plan, machine: machine,
      acceptedMovementBounds: movement ?? fixture.plan.drawableRegion.bounds, material: material,
      travelFeedMMPerMinute: travelFeed, drawingFeedMMPerMinute: drawingFeed, penActuationProfile: .initialDefaults)
  }

  private func drawing(_ paths: [[(Double, Double)]], source: DrawingSourceProvenance? = nil)
    throws -> (program: DrawingProgram, plan: ExecutionPlanRevision) {
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let logical = try paths.enumerated().map { offset, points in
      try LogicalStroke(id: StrokeID(), path: Polyline<FieldSpace>(points: points.map { try Point2(x: $0.0, y: $0.1) }),
        style: style, ordering: UInt32(offset))
    }
    let program = try DrawingProgram(id: ProgramID(), fieldExtent: Size2(width: 10, height: 10), strokes: logical,
      source: source ?? DrawingSourceProvenance(kind: "fixture", sourceIdentifier: "synthetic"))
    return try (program, makePlan(program: program))
  }

  private func makePlan(program: DrawingProgram, scale: Double = 1, appendFrame: Bool = false) throws -> ExecutionPlanRevision {
    let placement = try DrawingPlacement(fieldAnchor: Point2(x: 0, y: 0), machineAnchor: Point2(x: 0, y: 0),
      uniformScale: scale)
    var planned = try program.strokes.map { stroke in
      try PlannedMachineStroke(logicalStrokeID: stroke.id, path: placement.applying(to: stroke.path),
        style: stroke.style, semanticRole: stroke.semanticRole, ordering: stroke.ordering, endingCheckpointID: PlanCheckpointID())
    }
    if appendFrame {
      let vertices = try [(0.1, 0.1), (9.9, 0.1), (9.9, 9.9), (0.1, 9.9), (0.1, 0.1)]
        .map { try Point2<MachineSpace>(x: $0.0, y: $0.1) }
      planned.append(PlannedMachineStroke(logicalStrokeID: StrokeID(), path: try Polyline(points: vertices),
        style: planned[0].style, semanticRole: .drawing, ordering: UInt32(planned.count), endingCheckpointID: PlanCheckpointID()))
    }
    let checkpoints = planned.map { ExecutionCheckpoint(id: $0.endingCheckpointID, afterStrokeID: $0.logicalStrokeID,
      ordering: $0.ordering) }
    let digest = try Digest(bytes: Array(repeating: 1, count: Digest.byteCount))
    let provenance = DrawingPlanningProvenance(modelRevisionID: DrawingModelRevisionID(),
      modelContentHash: digest, registrationRevisionID: DrawingRegistrationRevisionID(), registrationContentHash: digest)
    return try ExecutionPlanRevision(sourceProgramID: program.id, sourceProgramContentHash: program.contentHash,
      placement: placement, drawableRegion: DrawableMachineRegion(bounds: .init(minX: 0, minY: 0, maxX: 30, maxY: 30)),
      provenance: provenance, strokes: planned, checkpoints: checkpoints)
  }
}

private struct PredatedDrawingProbeLink: MachineLink {
  let base: SimulatedGRBLLink
  let staleAt: Int
  var descriptor: MachineLinkDescriptor { base.descriptor }
  func open() async throws -> MachineLinkOpenReceipt { try await base.open() }
  func close() async throws { try await base.close() }
  func discardPendingInput() async throws -> MachineLinkDiscardReceipt { try await base.discardPendingInput() }
  func write(_ bytes: Data) async throws -> MachineLinkWriteReceipt { try await base.write(bytes) }
  func read(maximumBytes: Int, timeoutNanoseconds: UInt64) async throws -> MachineLinkReadReceipt {
    let reply = try await base.read(maximumBytes: maximumBytes, timeoutNanoseconds: timeoutNanoseconds)
    guard base.completedWriteCount == staleAt else { return reply }
    return MachineLinkReadReceipt(bytes: reply.bytes, receivedAtMonotonicNanoseconds: 0)
  }
}
