import Foundation

/// A small, inspectable regularized logistic model. Independent votes use
/// absolute features, decisive comparisons use their difference (Bradley–Terry).
/// It never sees proxy scores, passive browsing, saves or an unvoted drawing.
package struct PortraitPreference: Codable, Sendable {
  package struct Observation: Sendable {
    let positive: [String: Double]
    let negative: [String: Double]
    package init(positive: [String: Double] = [:], negative: [String: Double] = [:]) {
      self.positive = positive
      self.negative = negative
    }
  }

  package let weights: [String: Double]
  package let count: Int

  package init(_ observations: [Observation]) throws {
    count = observations.count
    let rows = observations.map { sample -> [(String, Double)] in
      Set(sample.positive.keys).union(sample.negative.keys).sorted().map {
        ($0, sample.positive[$0, default: 0] - sample.negative[$0, default: 0])
      }
    }
    var w = [String: Double]()
    for _ in 0..<24 where count > 0 {
      try Task.checkCancellation()
      var gradient = [String: Double]()
      for row in rows {
        let logit = row.reduce(0.0) { $0 + w[$1.0, default: 0] * $1.1 }
        let residual = 1 / (1 + exp(logit))
        for (key, value) in row { gradient[key, default: 0] += residual * value }
      }
      for (key, delta) in gradient {
        w[key] = 0.94 * w[key, default: 0] + 0.42 * delta / Double(count)
      }
    }
    weights = w
  }

  package var isTrained: Bool { count > 0 && weights.values.contains { $0.isFinite && $0 != 0 } }

  /// Bradley–Terry utility. Its difference is the pairwise preference logit.
  package func utility(_ metric: PopulationMetrics) -> Double {
    let f = metric.features
    return f.keys.sorted().reduce(0.0) { $0 + weights[$1, default: 0] * f[$1, default: 0] }
  }

  /// The value actually used for survival and shown by search review.
  package func selectionScore(_ metric: PopulationMetrics) -> Double {
    isTrained ? utility(metric) : metric.score
  }

  /// Retained for interpreting older searches; new selection uses utility as
  /// its primary objective rather than adding a capped correction to a proxy.
  package func adjustment(_ metric: PopulationMetrics) -> Double {
    0.20 * tanh(utility(metric)) * min(1, Double(count) / 8)
  }
}
