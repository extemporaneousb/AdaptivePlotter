import Foundation

/// The artist's bounded native Flow Edge coordinates. No legacy shared controls,
/// alternate renderer, semantic warp, or physical placement enters this space.
package struct FlowArtistRecipe: Codable, Hashable, Sendable {
  package static let revision = "flow-artist-recipe-v2"
  private static let names = ["spacing", "minimumLength", "simplification", "tone",
    "coherence", "edgeThreshold", "rectilinearity", "toneSupport", "structureSupport",
    "evidenceScale", "seedIrregularity", "angularity"]
  private static let bounds: [ClosedRange<Double>] = [1...12, 0.5...18, 0.05...2.5,
    0...1.8, 0...4, 0.003...0.065, 0...1, 0...1, 0...1, 0...1, 0...1, 0...1]
  /// Normalized [0,1] coordinates in the retained recipe format.
  package let values: [Double]
  package let marks: FlowArtistMarks?

  package init(values: [Double], marks: FlowArtistMarks? = nil) {
    self.values = Self.names.indices.map { index in
      let value = index < values.count ? values[index] : 0.5
      return value.isFinite ? min(1, max(0, value)) : 0.5
    }
    self.marks = marks?.isActive == true ? marks : nil
  }

  package static let standard = Self(nativeValues: [2, 3, 0.35, 0.7, 1, 0.012, 0, 0.4, 0, 0.5, 0, 0])

  package init(nativeValues: [Double], marks: FlowArtistMarks? = nil) {
    self.init(values: zip(nativeValues, Self.bounds).map { ($0 - $1.lowerBound) / ($1.upperBound - $1.lowerBound) }, marks: marks)
  }

  package var vectorOptions: PortraitVectorOptions {
    let p = zip(values, Self.bounds).map { $1.lowerBound + $0 * ($1.upperBound - $1.lowerBound) }
    return PortraitVectorOptions(minimumContourLength: p[1], simplificationTolerance: p[2],
      hatchSpacing: Int(p[0].rounded()), tonalStrength: p[3], smoothing: p[4], sketchThreshold: p[5],
      flowRectilinearity: p[6], flowSupport: p[7], flowStructureSupport: p[8],
      flowSupportScale: p[9], flowSeedIrregularity: p[10],
      flowMarks: marks,
      regionalTreatment: p[11] == 0 ? nil : .init(scope: .face, skinSuppression: 0,
        featureProtection: 0.7, angularity: p[11], shadowStrength: 0, contourEmphasis: 0))
  }

  private enum CodingKeys: String, CodingKey { case values, marks }
  package init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let values = try container.decode([Double].self, forKey: .values)
    guard values.count == Self.names.count, values.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
      throw DecodingError.dataCorruptedError(forKey: .values, in: container, debugDescription: "Invalid Flow artist recipe coordinates")
    }
    self.values = values
    let marks = try container.decodeIfPresent(FlowArtistMarks.self, forKey: .marks)
    self.marks = marks?.isActive == true ? marks : nil
  }
  package func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(values, forKey: .values)
    try container.encodeIfPresent(marks, forKey: .marks)
  }
}
