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
  // Searches saved before adaptive scoring only recorded the total, which
  // also includes direct labels. Never infer a pair count from that total.
  private let informativePairs: Int?
  package var comparisonCount: Int { informativePairs ?? 0 }

  /// Compute budget, not a confidence or accuracy estimate. A direct label can
  /// turn on ranking, but only contrasts the model can see raise the budget.
  private static let roundThresholds = [4, 12, 24, 48]
  package var nextRoundThreshold: Int? {
    Self.roundThresholds.first { comparisonCount < $0 }
  }
  package var recommendedRounds: Int {
    guard isTrained else { return 0 }
    return 1 + Self.roundThresholds.prefix { comparisonCount >= $0 }.count
  }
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
    var pairs = 0
    var rows = [[(String, Double)]]()
    var trends = [String: Direction]()
    for row in observations {
      try Task.checkCancellation()
      let difference = Set(row.positive.keys).union(row.negative.keys).sorted().compactMap { key -> (String, Double)? in
        let value = row.positive[key, default: 0] - row.negative[key, default: 0]
        return value == 0 ? nil : (key, value)
      }
      // Zero-contrast rows have zero gradient. Including them only in the
      // denominator would dilute every earlier vote and amplify weight decay.
      guard !difference.isEmpty else { continue }
      rows.append(difference)
      guard !row.positive.isEmpty, !row.negative.isEmpty else { continue }
      pairs += 1
      for key in ["lifts", "coverage", "features", "face", "continuity"] {
        guard let a = row.positive[key], let b = row.negative[key],
          abs(a - b) > max(a, b) * 0.05 else { continue }
        if a > b { trends[key, default: .init()].more += 1 }
        else { trends[key, default: .init()].less += 1 }
      }
    }
    informativePairs = pairs
    directions = trends
    var w = [String: Double]()
    for _ in 0..<24 where !rows.isEmpty {
      try Task.checkCancellation()
      var gradient = [String: Double]()
      for row in rows {
        let logit = row.reduce(0.0) { $0 + w[$1.0, default: 0] * $1.1 }
        let residual = 1 / (1 + exp(logit))
        for (key, value) in row { gradient[key, default: 0] += residual * value }
      }
      for (key, delta) in gradient {
        w[key] = 0.94 * w[key, default: 0] + 0.42 * delta / Double(rows.count)
      }
    }
    weights = w
  }

  package var isTrained: Bool { count > 0 && weights.values.contains { $0.isFinite && $0 != 0 } }

  /// Bradley–Terry utility. Its difference is the pairwise preference logit.
  package func utility(_ metric: PopulationMetrics) -> Double {
    utility(features: metric.features)
  }

  func utility(features f: [String: Double]) -> Double {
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

}
