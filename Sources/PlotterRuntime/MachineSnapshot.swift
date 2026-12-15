import Foundation
import PlotterModel

public enum MachineConnectionState: String, Codable, Hashable, Sendable {
  case disconnected
  case connecting
  case connected
  case probing
  case moving
  case actuatingPen
  case blocked
}

/// One received controller status line. Reading this value never changes its age.
/// This is controller telemetry, not physical pen, paper, or ink evidence.
public struct ControllerStatusSample: Codable, Hashable, Sendable {
  public let report: ControllerStatusReport
  public let receivedAt: RuntimeTimestamp
  public let sequence: UInt64

  public init(report: ControllerStatusReport, receivedAt: RuntimeTimestamp, sequence: UInt64) {
    self.report = report
    self.receivedAt = receivedAt
    self.sequence = sequence
  }
}

public struct MachineSnapshot: Codable, Hashable, Sendable {
  public let connection: MachineConnectionState
  public let latestStatusSample: ControllerStatusSample?
  public let link: MachineLinkDescriptor
  public let lastProbe: PassiveProbeResult?
  private let capturedDrawingCapabilities: DrawingDeviceCapabilities?

  public var drawingDeviceCapabilities: DrawingDeviceCapabilities? {
    guard let capturedDrawingCapabilities, stickyAmbiguity == nil, blockers.isEmpty,
      connection == .connected || connection == .moving || connection == .actuatingPen,
      capturedDrawingCapabilities.configuration.link == link,
      capturedDrawingCapabilities.probeID == lastProbe?.probeID else { return nil }
    return capturedDrawingCapabilities
  }
  public let blockers: [MachineBlocker]
  public let controllerState: ControllerState?
  public let position: MachinePosition?
  public let pins: ControllerPins
  /// Last controller-commanded pen state. This is not visual proof of the physical pen pose.
  public let penState: PenState
  public let motionGuardState: MotionGuardState
  public let stickyAmbiguity: MotionAmbiguity?
  public let operationInFlight: Bool
  public let lastMotionOutcome: MotionOutcome?
  public let lastDrawingStrokeOutcome: DrawingStrokeOutcome?
  public let lastPenOutcome: PenOutcome?
  public let lastAlarmClearOutcome: ControllerAlarmClearOutcome?
  public let jogCancellationInFlight: Bool
  public let lastJogCancelOutcome: JogCancelOutcome?
  public let controllerAxisFeedLimits: ControllerAxisFeedLimits?

  public init(
    connection: MachineConnectionState,
    link: MachineLinkDescriptor,
    lastProbe: PassiveProbeResult?,
    blockers: [MachineBlocker],
    controllerState: ControllerState? = nil,
    position: MachinePosition? = nil,
    pins: ControllerPins = ControllerPins(rawValue: ""),
    penState: PenState = .unknown,
    motionGuardState: MotionGuardState = .inactive,
    stickyAmbiguity: MotionAmbiguity? = nil,
    operationInFlight: Bool = false,
    lastMotionOutcome: MotionOutcome? = nil,
    lastDrawingStrokeOutcome: DrawingStrokeOutcome? = nil,
    lastPenOutcome: PenOutcome? = nil,
    lastAlarmClearOutcome: ControllerAlarmClearOutcome? = nil,
    jogCancellationInFlight: Bool = false,
    lastJogCancelOutcome: JogCancelOutcome? = nil,
    controllerAxisFeedLimits: ControllerAxisFeedLimits? = nil,
    latestStatusSample: ControllerStatusSample? = nil,
    drawingDeviceCapabilities: DrawingDeviceCapabilities? = nil
  ) {
    self.connection = connection
    self.latestStatusSample = latestStatusSample
    capturedDrawingCapabilities = drawingDeviceCapabilities
    self.link = link
    self.lastProbe = lastProbe
    self.blockers = blockers
    self.controllerState = controllerState
    self.position = position
    self.pins = pins
    self.penState = penState
    self.motionGuardState = motionGuardState
    self.stickyAmbiguity = stickyAmbiguity
    self.operationInFlight = operationInFlight
    self.lastMotionOutcome = lastMotionOutcome
    self.lastDrawingStrokeOutcome = lastDrawingStrokeOutcome
    self.lastPenOutcome = lastPenOutcome
    self.lastAlarmClearOutcome = lastAlarmClearOutcome
    self.jogCancellationInFlight = jogCancellationInFlight
    self.lastJogCancelOutcome = lastJogCancelOutcome
    self.controllerAxisFeedLimits = controllerAxisFeedLimits
  }
}

extension MachineSnapshot {
  public var controllerAlarmClearReadiness: ControllerAlarmClearReadiness {
    guard blockers.contains(where: {
      if case .controllerAlarm = $0 { return true }
      return false
    }) else { return .unavailable }

    if let lastAlarmClearOutcome {
      switch lastAlarmClearOutcome {
      case .refused(.axisLimitAsserted(let pins)):
        return .blockedByAxisLimit(pins)
      case .refused(.currentLimitStateUnknown(_)), .unconfirmed(_), .acknowledged:
        return .limitStateUnknown
      case .refused(.controllerNoLongerAlarmed(_)), .refused(.noCurrentAlarmEvidence):
        return .unavailable
      case .refused(.noSerialDeviceSelected), .refused(.operationInFlight),
        .refused(.stickyAmbiguity(_)), .controllerRejected(_):
        break
      }
    }

    guard lastProbe?.link == link, let status = lastProbe?.latestStatusReport,
      status.controllerState.isAlarm
    else { return .limitStateUnknown }
    if status.controllerPins.hasAxisLimitAsserted {
      return .blockedByAxisLimit(status.controllerPins.rawValue)
    }
    return .armed
  }
}

public enum SerialSelectionResult: Sendable, Equatable {
  case selected(MachineLinkDescriptor)
  case blocked(MachineBlocker)

  public static func resolve(
    _ descriptors: [MachineLinkDescriptor],
    selectedIdentifier: String? = nil
  ) -> SerialSelectionResult {
    if let selectedIdentifier,
      let selected = descriptors.first(where: { $0.identifier == selectedIdentifier })
    {
      return .selected(selected)
    }
    if descriptors.isEmpty { return .blocked(.noSerialDevice) }
    if descriptors.count == 1, let only = descriptors.first { return .selected(only) }
    return .blocked(.multipleSerialDevices(descriptors))
  }
}
