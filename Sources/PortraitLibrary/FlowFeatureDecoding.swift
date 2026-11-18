import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore

extension FlowFeedbackReader {
  static func decodeFeature(_ bytes: Data, specialized: Bool) throws -> FlowPortfolioFeatureCapsule {
    let decoder = JSONDecoder()
    if specialized { return try decoder.decode(FlowFeatureNumericDecoder.self, from: bytes).value }
    return try decoder.decode(FlowPortfolioFeatureCapsule.self, from: bytes)
  }
}

/// Use the primitive Double decoder for large stroke matrices.
private struct FlowFeatureNumericDecoder: Decodable {
  let value: FlowPortfolioFeatureCapsule
  private enum CodingKeys: String, CodingKey { case strokes }

  init(from decoder: any Decoder) throws {
    let metadata = try FlowFeatureMetadata(from: decoder)
    let fields = try decoder.container(keyedBy: CodingKeys.self)
    var rows = try fields.nestedUnkeyedContainer(forKey: .strokes)
    var strokes: [[Double]] = []
    strokes.reserveCapacity(rows.count ?? 0)
    while !rows.isAtEnd {
      var row = try rows.nestedUnkeyedContainer()
      var values: [Double] = []
      values.reserveCapacity(row.count ?? 0)
      while !row.isAtEnd { values.append(try row.decode(Double.self)) }
      strokes.append(values)
    }
    value = metadata.capsule(strokes: strokes)
  }
}

/// Root reuse supplies compact JSON only after the matrix matches the validated root.
struct FlowFeatureMetadata: Decodable {
  let profile: String
  let id: UUID
  let candidateID: UUID
  let sourceID: UUID
  let programDigest: ExchangeDigest
  let rootFeatures: ExchangeAsset?
  let strokeIDs: [StrokeID]
  let recipe: FlowArtistRecipe
  let producer: FlowPortfolioFeatureProvenance
  let extractor: FlowPortfolioFeatureProvenance
  let drawing: [Double]
  let removedIndices: [Int]
  let requiredFeatures: [String]
  func capsule(strokes: [[Double]]) -> FlowPortfolioFeatureCapsule {
    .init(profile: profile, id: id, candidateID: candidateID, sourceID: sourceID,
      programDigest: programDigest, rootFeatures: rootFeatures, strokeIDs: strokeIDs, recipe: recipe,
      producer: producer, extractor: extractor, drawing: drawing, strokes: strokes,
      removedIndices: removedIndices, requiredFeatures: requiredFeatures)
  }
}

/// Finds byte ranges only; JSONDecoder remains the syntax/type authority. Any
/// unusual top-level key spelling, duplicate key, malformed container or trailing
/// content declines this optimization and takes the original full decoder path.
enum FlowFeatureJSON {
  /// Call only after this complete value range matches the validated root's
  /// matrix digest. Replacing its value preserves every surrounding delimiter,
  /// key and metadata byte for the ordinary JSONDecoder syntax/type checks.
  static func replacingVerifiedStrokeRange(_ range: Range<Int>, in bytes: Data) -> Data {
    var result = Data()
    result.reserveCapacity(bytes.count - range.count + 2)
    result.append(bytes[..<range.lowerBound])
    result.append(contentsOf: [0x5b, 0x5d])
    result.append(bytes[range.upperBound...])
    return result
  }

  static func members(_ data: Data) -> [String: Range<Int>]? {
    data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [String: Range<Int>]? in
      var offset = 0
      func whitespace(_ value: UInt8) -> Bool { value == 32 || value == 9 || value == 10 || value == 13 }
      func space() { while offset < bytes.count && whitespace(bytes[offset]) { offset += 1 } }
      space(); guard offset < bytes.count, bytes[offset] == 123 else { return nil }; offset += 1
      var result: [String: Range<Int>] = [:]
      while true {
        space(); guard offset < bytes.count else { return nil }
        if bytes[offset] == 125 {
          offset += 1; space(); return offset == bytes.count ? result : nil
        }
        guard bytes[offset] == 34 else { return nil }; offset += 1
        let keyStart = offset
        while offset < bytes.count && bytes[offset] != 34 {
          // Escaped/non-ASCII keys remain supported through the full decoder.
          guard bytes[offset] >= 32, bytes[offset] < 128, bytes[offset] != 92 else { return nil }
          offset += 1
        }
        guard offset < bytes.count else { return nil }
        let key = String(decoding: bytes[keyStart..<offset], as: UTF8.self)
        guard result[key] == nil else { return nil }
        offset += 1; space(); guard offset < bytes.count, bytes[offset] == 58 else { return nil }
        offset += 1; space(); let start = offset
        var stack: [UInt8] = [], string = false, escaped = false
        while offset < bytes.count {
          let byte = bytes[offset]
          if string {
            if escaped { escaped = false }
            else if byte == 92 { escaped = true }
            else if byte == 34 { string = false }
          } else if byte == 34 { string = true }
          else if byte == 91 || byte == 123 {
            guard stack.count < 64 else { return nil }; stack.append(byte)
          } else if byte == 93 || byte == 125 {
            if stack.isEmpty { break }
            guard stack.removeLast() == (byte == 93 ? 91 : 123) else { return nil }
          } else if byte == 44 && stack.isEmpty { break }
          offset += 1
        }
        guard !string, stack.isEmpty else { return nil }
        var end = offset
        while end > start && whitespace(bytes[end - 1]) { end -= 1 }
        guard end > start else { return nil }; result[key] = start..<end
        space(); guard offset < bytes.count else { return nil }
        if bytes[offset] == 44 {
          offset += 1; space()
          guard offset < bytes.count, bytes[offset] != 125 else { return nil }
        } else if bytes[offset] != 125 { return nil }
      }
    }
  }
}
