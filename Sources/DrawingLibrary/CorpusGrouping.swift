import CryptoKit
import Foundation
import PortraitCore

public enum CorpusSplit: String, Codable, Hashable, Sendable {
  case training, heldOut
}

/// Local keyed fingerprints let an erased session retain its grouping decision
/// without retaining source names, paths, program bytes or original digests.
struct CorpusGroupIndex: Codable {
  var key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
  var groups: [String: String] = [:]
  var aliases: [String: String] = [:]
  var reservations: [String: [CorpusSplit]] = [:]

  func token(_ kind: String, _ value: String) -> String {
    let message = Data((kind + "\0" + value.precomposedStringWithCanonicalMapping).utf8)
    return HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: key))
      .map { String(format: "%02x", $0) }.joined()
  }

  func root(_ group: String) -> String {
    var result = group
    while let parent = aliases[result] { result = parent }
    return result
  }

  func group(for anchor: String) -> String? { groups[anchor].map(root) }

  mutating func join(_ anchors: [String]) throws {
    let connected = Set(anchors.compactMap { group(for: $0) }).sorted()
    // A newly observed edge must not rename an existing independent group.
    guard let group = connected.first ?? anchors.min() else { return }
    for other in connected.dropFirst() {
      aliases[other] = group
      for split in reservations.removeValue(forKey: other) ?? [] { reserve(split, group: group) }
    }
    for anchor in anchors where groups[anchor] == nil { groups[anchor] = group }
    guard groups.count <= CorpusLimits.groupNodes, aliases.count <= CorpusLimits.groupNodes else {
      throw CorpusError.limit("Persistent split aliases.")
    }
  }

  func splits(in group: String) -> [CorpusSplit] { reservations[root(group)] ?? [] }

  mutating func reserve(_ split: CorpusSplit, group: String) {
    let group = root(group)
    var splits = Set(reservations[group] ?? [])
    splits.insert(split)
    reservations[group] = splits.sorted { $0.rawValue < $1.rawValue }
  }

  func defaultSplit(for group: String) -> CorpusSplit {
    // Roughly 20% hold-out sampled from an opaque per-Library group token.
    guard let prefix = UInt8(group.prefix(2), radix: 16) else { return .heldOut }
    return prefix < 51 ? .heldOut : .training
  }

  func verify() throws {
    guard key.count == 32, groups.count <= CorpusLimits.groupNodes, aliases.count <= CorpusLimits.groupNodes else { throw CorpusError.invalid("Invalid grouping index bounds.") }
    let valid: (String) -> Bool = { (try? ExchangeDigest($0)) != nil }
    guard groups.allSatisfy({ valid($0.key) && valid($0.value) }),
      aliases.allSatisfy({ valid($0.key) && valid($0.value) && $0.value < $0.key }),
      reservations.allSatisfy({ valid($0.key) && aliases[$0.key] == nil && (1...2).contains($0.value.count) &&
        Set($0.value).count == $0.value.count }) else {
      throw CorpusError.invalid("Invalid grouping aliases or reservations.")
    }
  }
}

struct CorpusLinks {
  var anchors: [String] = []
  var requiredRecords: [UUID] = []
  var unresolved: [String] = []
  var sourceExcluded = false

  mutating func merge(_ other: Self) {
    anchors += other.anchors
    requiredRecords += other.requiredRecords
    unresolved += other.unresolved
    sourceExcluded = sourceExcluded || other.sourceExcluded
  }
}

extension CorpusLimits {
  static let groupNodes = 32_768
}
