import Foundation
import PlotterModel

/// One completed read from the current controller session. Equal settings from
/// a later probe refresh evidence without invalidating an identical preparation.
public struct DrawingDeviceCapabilities: Codable, Hashable, Sendable {
  public struct Configuration: Codable, Hashable, Sendable {
    public let link: MachineLinkDescriptor
    public let sessionID: UUID
    public let axisResolution: DrawingTarget.AxisResolution
    public let motionLimits: DrawingControllerMotionLimits
  }

  public let configuration: Configuration
  public let probeID: UUID
  public let observedAt: RuntimeTimestamp

  var resolutionEvidence: DrawingTarget.ResolutionEvidence {
    DrawingTarget.ResolutionEvidence(
      source: configuration.link.transport == .simulated ? .simulation : .controllerReadback,
      probeID: probeID, observedAtMonotonicNanoseconds: observedAt.monotonicNanoseconds)
  }

  public func isCurrent(_ machine: MachineSnapshot?) -> Bool {
    guard let current = machine?.drawingDeviceCapabilities else { return false }
    return current.configuration == configuration
      && current.observedAt.monotonicNanoseconds >= observedAt.monotonicNanoseconds
  }

  init?(link: MachineLinkDescriptor, sessionID: UUID, probe: PassiveProbeResult?,
    parsedReadback: ControllerMotionReadback? = nil) {
    guard let probe, probe.link == link, probe.blockers.isEmpty else { return nil }
    let settings = parsedReadback ?? ControllerMotionReadback(probe.exchanges)
    guard let axes = settings.axisResolution, settings.feedLimits != nil else { return nil }
    configuration = Configuration(link: link, sessionID: sessionID,
      axisResolution: axes, motionLimits: settings.motionLimits)
    probeID = probe.probeID
    observedAt = probe.completedAt
  }
}

/// The last completed configuration exchange is the authority for all drawing
/// settings. Duplicate or malformed keys cannot borrow from older readback.
struct ControllerMotionReadback {
  private let values: [String: Double]
  /// Legacy manual motion continues to honor the lowest reported feed
  /// ceiling even if ambiguous readback cannot establish ordinary admission.
  private let observedFeedCeilings: [String: Double]

  init(_ exchanges: [PassiveProbeExchange]) {
    guard let configuration = exchanges.last(where: { $0.query == .configuration }),
      configuration.completed, configuration.blocker == nil else {
      values = [:]
      observedFeedCeilings = [:]
      return
    }
    var parsed: [String: Double] = [:]
    var ceilings: [String: Double] = [:]
    var seen: Set<String> = []
    for line in configuration.lines {
      guard case .configuration(let key, let raw) = line.kind else { continue }
      let first = seen.insert(key).inserted
      guard let value = Double(raw), value.isFinite, key == "$11" ? value >= 0 : value > 0 else {
        parsed[key] = nil
        continue
      }
      if key == "$110" || key == "$111" {
        ceilings[key] = min(ceilings[key] ?? value, value)
      }
      parsed[key] = first ? value : nil
    }
    values = parsed
    observedFeedCeilings = ceilings
  }

  var axisResolution: DrawingTarget.AxisResolution? {
    guard let x = values["$100"], let y = values["$101"] else { return nil }
    return try? DrawingTarget.AxisResolution(xStepsPerMM: x, yStepsPerMM: y)
  }

  var feedLimits: ControllerAxisFeedLimits? {
    guard let x = values["$110"], let y = values["$111"] else { return nil }
    return ControllerAxisFeedLimits(maximumXFeedMMPerMinute: x, maximumYFeedMMPerMinute: y)
  }

  var conservativeFeedLimits: ControllerAxisFeedLimits? {
    guard let x = observedFeedCeilings["$110"], let y = observedFeedCeilings["$111"] else { return nil }
    return ControllerAxisFeedLimits(maximumXFeedMMPerMinute: x, maximumYFeedMMPerMinute: y)
  }

  var motionLimits: DrawingControllerMotionLimits {
    // The parser has already verified the finite and positivity requirements.
    try! DrawingControllerMotionLimits(maximumXFeedMMPerMinute: values["$110"],
      maximumYFeedMMPerMinute: values["$111"], xAccelerationMMPerSecondSquared: values["$120"],
      yAccelerationMMPerSecondSquared: values["$121"], junctionDeviationMM: values["$11"])
  }
}
