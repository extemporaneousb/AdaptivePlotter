import Foundation

enum PassiveReplyDecision {
  case continueReading
  case complete
  case invalid(String)
  case alarm(String)
  case controllerError(String)
}

struct PassiveReplyValidator {
  private static let coordinateReportNames: Set<String> = [
    "G54", "G55", "G56", "G57", "G58", "G59", "G28", "G30", "G92", "TLO", "PRB",
  ]

  let query: PassiveQuery
  private var hasExpectedEvidence = false

  init(query: PassiveQuery) {
    self.query = query
  }

  mutating func consume(_ line: ParsedControllerLine, afterTerminal: Bool) -> PassiveReplyDecision {
    switch line.kind {
    case .alarm:
      return .alarm(line.text)
    case .error:
      return .controllerError(line.text)
    case .status(let status) where status.controllerState == .alarm:
      return .alarm(line.text)
    default:
      break
    }

    if afterTerminal {
      switch line.kind {
      case .greeting:
        return .invalid("controller reset after the terminal reply")
      case .status where query == .status:
        return .invalid("multiple status reports in one passive status receipt")
      case .status(let status) where status.controllerState != .idle ||
        status.controllerPins.hasRelevantLimitAsserted || status.machinePosition == nil:
        return .invalid("unsafe status after the terminal reply")
      case .acknowledgement:
        return .invalid("extra acknowledgement after the terminal reply")
      case .configuration where query == .configuration:
        return .invalid("extra configuration after the terminal reply")
      default:
        return .continueReading
      }
    }

    if query == .status {
      switch line.kind {
      case .status(let status):
        guard status.controllerState.isRecognized else {
          return .invalid("status report has an empty or unrecognized controller state")
        }
        return .complete
      case .acknowledgement:
        return .invalid("status query received terminal acknowledgement instead of status")
      default:
        return .continueReading
      }
    }

    if isExpectedEvidence(line.kind) { hasExpectedEvidence = true }
    guard line.kind == .acknowledgement else { return .continueReading }
    guard hasExpectedEvidence else {
      return .invalid("terminal acknowledgement arrived before expected \(query.rawValue) report")
    }
    return .complete
  }

  private func isExpectedEvidence(_ kind: ControllerLineKind) -> Bool {
    switch (query, kind) {
    case (.buildInfo, .bracketReport(let name?, let value)):
      return name.caseInsensitiveCompare("VER") == .orderedSame && !value.isEmpty
    case (.parserState, .bracketReport(let name?, let value)):
      return name.caseInsensitiveCompare("GC") == .orderedSame && !value.isEmpty
    case (.configuration, .configuration(let key, let value)):
      let digits = key.dropFirst()
      return key.first == "$" && !digits.isEmpty && digits.allSatisfy(\.isNumber)
        && Double(value)?.isFinite == true
    case (.coordinateOffsets, .bracketReport(let name?, let value)):
      return Self.coordinateReportNames.contains(name.uppercased())
        && Self.isValidCoordinateReport(name: name, value: value)
    default:
      return false
    }
  }

  private static func isValidCoordinateReport(name: String, value: String) -> Bool {
    let name = name.uppercased()
    if name == "TLO" { return Double(value)?.isFinite == true }
    let coordinateText = value.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
    let components = coordinateText.split(separator: ",", omittingEmptySubsequences: false)
    guard components.count >= 3 else { return false }
    return components.prefix(3).allSatisfy { Double($0)?.isFinite == true }
  }
}
