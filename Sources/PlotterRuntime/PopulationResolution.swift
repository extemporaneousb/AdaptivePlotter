import Foundation
import PlotterModel

/// An additive veto for population-authored geometry at its final physical
/// scale. This does not alter geometry, controller settings, or run authority.
public enum PopulationResolution {
  public enum Refusal: Error, LocalizedError, Equatable, Sendable {
    case configurationUnavailable
    case programPlanMismatch
    case invalidWireGeometry
    case unrepresentableStroke(StrokeID)

    public var errorDescription: String? {
      switch self {
      case .configurationUnavailable: "Population drawing needs valid controller $100 and $101 readback."
      case .programPlanMismatch: "Population drawing does not match its immutable execution plan."
      case .invalidWireGeometry: "Population drawing cannot be represented by the controller wire schedule."
      case .unrepresentableStroke: "A population stroke is smaller than the configured controller step resolution at this scale."
      }
    }
  }

  public static func applies(to source: DrawingSourceProvenance) -> Bool {
    // Native edits retain program.source, so the same scope follows their
    // exact derived geometry. Unrelated portrait and historical sources bypass.
    source.kind == "portrait" && source.sourceIdentifier.hasPrefix("population-v1|candidate=")
  }

  public static func validate(program: DrawingProgram, plan: ExecutionPlanRevision,
    probe: PassiveProbeResult?) throws {
    guard applies(to: program.source) else { return }
    guard plan.sourceProgramID == program.id, plan.sourceProgramContentHash == program.contentHash else {
      throw Refusal.programPlanMismatch
    }
    guard let probe, probe.blockers.isEmpty else { throw Refusal.configurationUnavailable }
    try validate(plan: plan, exchanges: probe.exchanges)
  }

  static func validate(plan: ExecutionPlanRevision, exchanges: [PassiveProbeExchange]) throws {
    // Use one completed configuration read, never assemble axes from different
    // reads or retain a stale valid value after a malformed later readback.
    guard let configuration = exchanges.last(where: { $0.query == .configuration }),
      configuration.completed, configuration.blocker == nil else { throw Refusal.configurationUnavailable }
    var axes = [String: Double]()
    var seen = Set<String>()
    for line in configuration.lines {
      guard case .configuration(let key, let raw) = line.kind, key == "$100" || key == "$101" else { continue }
      guard seen.insert(key).inserted, let value = Double(raw), value.isFinite, value > 0 else {
        throw Refusal.configurationUnavailable
      }
      axes[key] = value
    }
    guard let xSteps = axes["$100"], let ySteps = axes["$101"] else { throw Refusal.configurationUnavailable }
    let schedule: DrawingWireSchedule
    do { schedule = try DrawingWireSchedule(plan: plan) }
    catch { throw Refusal.invalidWireGeometry }
    for stroke in schedule.strokes {
      var x = 0.0, y = 0.0
      var minX = 0.0, maxX = 0.0, minY = 0.0, maxY = 0.0
      for segment in stroke.segments {
        x += segment.delta.dx; y += segment.delta.dy
        let sx = x * xSteps, sy = y * ySteps
        guard sx.isFinite, sy.isFinite else { throw Refusal.invalidWireGeometry }
        minX = min(minX, sx); maxX = max(maxX, sx)
        minY = min(minY, sy); maxY = max(maxY, sy)
      }
      let spanX = maxX - minX, spanY = maxY - minY
      guard spanX.isFinite, spanY.isFinite else { throw Refusal.invalidWireGeometry }
      // A full configured step of cumulative axis span guarantees distinct
      // lattice positions independently of the unrecorded fractional phase.
      // Admit only floating-point residue at the one-step boundary.
      let epsilon = 16 * Double.ulpOfOne
      guard spanX >= 1 || spanY >= 1 || abs(spanX - 1) <= epsilon || abs(spanY - 1) <= epsilon else {
        throw Refusal.unrepresentableStroke(stroke.strokeID)
      }
    }
    // This is a conservative motor-resolution veto, not evidence of ink,
    // backlash, pen contact, or physical motion accuracy.
  }
}
