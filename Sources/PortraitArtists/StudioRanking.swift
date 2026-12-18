import Foundation

/// A local Bradley–Terry utility. The Library owns selection of admissible
/// pairs, crop and split isolation, and rejection of visible-ink aliases.
/// No fit can inspect a candidate's artist, ID, bank, user or birth history.
package enum StudioRanking {
  package static let revision = "studio-pairwise-logistic/1"
  package static let configuration =
    "grid32-center-gradient-v1|midpoint-2-per-cell|log1p(strokes)/log(1501),log1p(length/diagonal)/log(20001),crowding,edge-coverage,tangent-agreement|default=5|ablation=eye,rim,face-contour|mean-loss|l2=0.04|gradient=256x0.45|no-bias|tie=slate-order"

  package enum Failure: LocalizedError {
    case invalidInput, invalidModel, noContrast

    package var errorDescription: String? {
      switch self {
      case .invalidInput: "The comparison geometry or features are outside the ranking limits."
      case .invalidModel: "The ranking model does not match the current policy."
      case .noContrast: "The available comparisons give no ranking direction."
      }
    }
  }

  package struct Features: Codable, Equatable, Sendable {
    package let values: [Double]

    package init(values: [Double]) throws {
      self.values = values
      try validate()
    }

    func validate() throws {
      guard values.count == 8, values.allSatisfy({ (0...1).contains($0) }) else { throw Failure.invalidInput }
    }
  }

  package struct Example: Codable, Equatable, Sendable {
    package let first: Features
    package let second: Features
    package let preferFirst: Bool

    package init(first: Features, second: Features, preferFirst: Bool) {
      self.first = first
      self.second = second
      self.preferFirst = preferFirst
    }
  }

  package struct Model: Codable, Equatable, Sendable {
    let revision: String
    let configuration: String
    let includeLandmarks: Bool
    let weights: [Double]
    package let informative: Int

    package func score(_ features: Features) throws -> Double {
      try Task.checkCancellation()
      try features.validate()
      guard revision == StudioRanking.revision, configuration == StudioRanking.configuration,
        (1...maxPairs).contains(informative), weights.count == (includeLandmarks ? 8 : 5),
        weights.allSatisfy({ abs($0) <= 25 }), weights.contains(where: { $0 != 0 })
      else { throw Failure.invalidModel }
      return dot(weights, features.values)
    }

    package func probability(first: Features, second: Features) throws -> Double {
      let difference = try score(first) - score(second)
      return 1 / (1 + exp(-difference))
    }
  }

  private static let maxPairs = 8_192
  private static func dot(_ weights: [Double], _ values: [Double]) -> Double {
    var sum = 0.0
    for i in weights.indices { sum += weights[i] * values[i] }
    return sum
  }

  /// Fit winner-minus-loser differences in canonical order. Equal vectors
  /// contribute neither support nor regularization dilution. With inputs in
  /// [0, 1], Lipschitz constant <= 8/4 + 0.04, so a fixed 0.45 step is safe.
  package static func fit(_ examples: [Example], includeLandmarks: Bool = false) throws -> Model {
    try Task.checkCancellation()
    guard examples.count <= maxPairs else { throw Failure.invalidInput }
    var weights = [Double](repeating: 0, count: includeLandmarks ? 8 : 5)
    var contrasts = [[Double]]()
    for example in examples {
      try example.first.validate()
      try example.second.validate()
      let delta = weights.indices.map { i in
        (example.first.values[i] - example.second.values[i]) * (example.preferFirst ? 1 : -1)
      }
      if delta.contains(where: { $0 != 0 }) { contrasts.append(delta) }
    }
    guard !contrasts.isEmpty else { throw Failure.noContrast }
    contrasts.sort { $0.lexicographicallyPrecedes($1) }
    for _ in 0..<256 {
      try Task.checkCancellation()
      var ascent = [Double](repeating: 0, count: weights.count)
      for row in contrasts {
        let residual = 1 / (1 + exp(dot(weights, row)))
        for i in weights.indices { ascent[i] += residual * row[i] }
      }
      for i in weights.indices {
        weights[i] += 0.45 * (ascent[i] / Double(contrasts.count) - 0.04 * weights[i])
      }
    }
    guard weights.allSatisfy(\.isFinite) else { throw Failure.invalidModel }
    guard weights.contains(where: { abs($0) > 1e-12 }) else { throw Failure.noContrast }
    return Model(revision: revision, configuration: configuration, includeLandmarks: includeLandmarks,
      weights: weights, informative: contrasts.count)
  }
}
