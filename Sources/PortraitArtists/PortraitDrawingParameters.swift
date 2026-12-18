import Foundation

/// Historical shared coordinates retained for saved-recipe compatibility. New
/// authoring edits each renderer's native parameters independently.
package struct PortraitDrawingParameters: Codable, Hashable, Sendable {
  package var detail = 0.5
  package var tone = 1.0
  package var smoothness = 0.5
  package var minimumLine = 0.0125

  package var bounded: Self {
    var result = self
    result.detail = Self.clamp(detail, to: 0...1, fallback: 0.5)
    result.tone = Self.clamp(tone, to: 0.4...2, fallback: 1)
    result.smoothness = Self.clamp(smoothness, to: 0...1, fallback: 0.5)
    result.minimumLine = Self.clamp(minimumLine, to: 0...0.075, fallback: 0.0125)
    return result
  }

  private static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
    value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
  }

  package init(
    detail: Double = 0.5,
    tone: Double = 1.0,
    smoothness: Double = 0.5,
    minimumLine: Double = 0.0125
  ) {
    self.detail = detail
    self.tone = tone
    self.smoothness = smoothness
    self.minimumLine = minimumLine
  }
}

extension PortraitDrawingParameters {
  private enum CodingKeys: String, CodingKey { case revision, detail, tone, smoothness, minimumLine }

  package init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    guard try values.decode(String.self, forKey: .revision) == "portrait-drawing-parameters-v1" else {
      throw PortraitCandidateError.integrityMismatch
    }
    self.init(detail: try values.decode(Double.self, forKey: .detail),
      tone: try values.decode(Double.self, forKey: .tone),
      smoothness: try values.decode(Double.self, forKey: .smoothness),
      minimumLine: try values.decode(Double.self, forKey: .minimumLine))
    self = bounded
  }

  package func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    let value = bounded
    try values.encode("portrait-drawing-parameters-v1", forKey: .revision)
    try values.encode(value.detail, forKey: .detail)
    try values.encode(value.tone, forKey: .tone)
    try values.encode(value.smoothness, forKey: .smoothness)
    try values.encode(value.minimumLine, forKey: .minimumLine)
  }
}

extension PortraitVectorOptions {
  /// Resolve historical shared recipes at the kernel boundary, before material
  /// floors. Stored shared coordinates retain their original interpretation.
  package func resolved(rasterHeight: Int) -> Self {
    guard let parameters = drawingParameters?.bounded else { return bounded }
    var result = bounded
    let height = Double(rasterHeight)
    result.contourLevels = Int((3 + parameters.detail * 6).rounded())
    result.hatchSpacing = Int((13 - parameters.detail * 10).rounded())
    result.sketchThreshold = 0.022 - parameters.detail * 0.02
    result.tonalStrength = parameters.tone
    result.smoothing = height * 0.005 * parameters.smoothness
    result.minimumContourLength = height * parameters.minimumLine
    result.simplificationTolerance = height * (0.001 + (1 - parameters.detail) * 0.004)
    return result.bounded
  }
}
