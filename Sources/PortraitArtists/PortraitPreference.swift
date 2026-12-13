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
  /// Marginal pair-choice counts. The Beta(2,2) prior shrinks early results
  /// toward a fair draw. This is a proposal bias, never a causal estimate.
  package struct Direction: Codable, Sendable {
    var more = 0, less = 0
    package var observations: Int { more + less }
    package var mean: Double { Double(more + 2) / Double(observations + 4) }
  }
  package let directions: [String: Direction]?

  package init(_ observations: [Observation]) throws {
    count = observations.count
    var trends = [String: Direction]()
    for row in observations where !row.positive.isEmpty && !row.negative.isEmpty {
      for key in ["lifts", "coverage", "features", "face", "continuity"] {
        guard let a = row.positive[key], let b = row.negative[key],
          abs(a - b) > max(a, b) * 0.05 else { continue }
        if a > b { trends[key, default: .init()].more += 1 }
        else { trends[key, default: .init()].less += 1 }
      }
    }
    directions = trends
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

  /// Stochastic migration preserves exploration even under a strong trend.
  /// A recorded kill or an automatic selection supplies no direction evidence.
  package func proposalProbability(_ a: PopulationMetrics, over b: PopulationMetrics) -> Double {
    guard let directions else { return 0.5 }
    let x = a.features, y = b.features
    var support = 0.0, n = 0
    for key in directions.keys.sorted() {
      guard let left = x[key], let right = y[key], abs(left - right) > max(left, right) * 0.05,
        let direction = directions[key] else { continue }
      support += left > right ? direction.mean : 1 - direction.mean
      n += 1
    }
    return n == 0 ? 0.5 : support / Double(n)
  }

  /// Retained for interpreting older searches; new selection uses utility as
  /// its primary objective rather than adding a capped correction to a proxy.
  package func adjustment(_ metric: PopulationMetrics) -> Double {
    0.20 * tanh(utility(metric)) * min(1, Double(count) / 8)
  }
}
