import CryptoKit
import Foundation

public struct StrongID<Tag>: Hashable, Codable, Sendable, CustomStringConvertible {
  public let rawValue: UUID

  public init(_ rawValue: UUID = UUID()) {
    self.rawValue = rawValue
  }

  public var description: String { rawValue.uuidString.lowercased() }
}

extension StrongID: Comparable {
  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.description < rhs.description
  }
}

public enum ProgramIDTag: Sendable {}
public enum StrokeIDTag: Sendable {}
public enum RunIDTag: Sendable {}
public enum CameraConfigurationIDTag: Sendable {}
public enum PenProfileIDTag: Sendable {}
public enum DrawingModelRevisionIDTag: Sendable {}
public enum DrawingRegistrationRevisionIDTag: Sendable {}
public enum PlanCheckpointIDTag: Sendable {}
public enum DrawingEvidenceRecordIDTag: Sendable {}

public typealias ProgramID = StrongID<ProgramIDTag>
public typealias StrokeID = StrongID<StrokeIDTag>
public typealias RunID = StrongID<RunIDTag>
public typealias CameraConfigurationID = StrongID<CameraConfigurationIDTag>
public typealias PenProfileID = StrongID<PenProfileIDTag>
public typealias DrawingModelRevisionID = StrongID<DrawingModelRevisionIDTag>
public typealias DrawingRegistrationRevisionID = StrongID<DrawingRegistrationRevisionIDTag>
public typealias PlanCheckpointID = StrongID<PlanCheckpointIDTag>
public typealias DrawingEvidenceRecordID = StrongID<DrawingEvidenceRecordIDTag>

package func stableModelUUID(seed: String) -> UUID {
  var bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
  bytes[6] = (bytes[6] & 0x0f) | 0x50
  bytes[8] = (bytes[8] & 0x3f) | 0x80
  return UUID(
    uuid: (
      bytes[0], bytes[1], bytes[2], bytes[3],
      bytes[4], bytes[5], bytes[6], bytes[7],
      bytes[8], bytes[9], bytes[10], bytes[11],
      bytes[12], bytes[13], bytes[14], bytes[15]
    ))
}
