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
  // Optional for searches archived before exemplar features. The linear
  // score alone cannot prefer an intermediate style over both extremes.
  private let exemplars: [[String: Double]]?
  package var exemplarCount: Int { exemplars?.count ?? 0 }

  /// Fit at most eight radial basis functions, centered on drawings that
  /// won against at least three distinct feature vectors. No stroke IDs or
  /// photo pixels enter the model. Counts have a separate interpretable term.
  private static func centers(_ observations: [Observation]) throws -> [[String: Double]] {
    typealias Vector = [String: Double]
    var wins = [Vector: Set<Vector>](), order = [Vector]()
    for row in observations where !row.positive.isEmpty && !row.negative.isEmpty {
      try Task.checkCancellation()
      let a = row.positive.filter { $0.value != 0 }
      let b = row.negative.filter { $0.value != 0 }
      guard a != b else { continue }
      if wins[a] == nil { order.append(a) }
      wins[a, default: []].insert(b)
    }
    return order.filter { wins[$0, default: []].count >= 3 }
      .sorted { wins[$0, default: []].count > wins[$1, default: []].count }
      .prefix(8).map { $0.filter { $0.key != "strokeLog" && $0.key != "lifts" } }
  }

  private static func similarity(_ vector: [String: Double], _ center: [String: Double]) -> Double {
    var distance = 0.0
    for key in Set(vector.keys).union(center.keys).sorted() where key != "strokeLog" && key != "lifts" {
      let difference = vector[key, default: 0] - center[key, default: 0]
      distance += difference * difference
    }
    return 2 * exp(-2 * distance)
  }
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
    package fileprivate(set) var more = 0, less = 0
    package var observations: Int { more + less }
    package var mean: Double { Double(more + 2) / Double(observations + 4) }
  }
  package let directions: [String: Direction]?

  package init(_ observations: [Observation]) throws {
    count = observations.count
    let centers = try Self.centers(observations)
    exemplars = centers.isEmpty ? nil : centers
    var pairs = 0
    var rows = [[(String, Double)]]()
    var trends = [String: Direction]()
    for row in observations {
      try Task.checkCancellation()
      var difference = Set(row.positive.keys).union(row.negative.keys).sorted().compactMap { key -> (String, Double)? in
        if key == "strokeLog" { return nil }
        let value = row.positive[key, default: 0] - row.negative[key, default: 0]
        return value == 0 ? nil : (key, value)
      }
      // Counts in saved reviews were scaled by 4,000. For a pair use
      // log ratios: 40 vs 80 has the same leverage as 200 vs 400. A kill
      // alone cannot tell us that adding or removing strokes caused it.
      if let a = Self.logCount(row.positive), let b = Self.logCount(row.negative), a != b {
        difference.append(("countRatio", 2 * (a - b)))
      }
      for (i, center) in centers.enumerated() where !row.positive.isEmpty && !row.negative.isEmpty {
        let delta = Self.similarity(row.positive, center) - Self.similarity(row.negative, center)
        if delta != 0 { difference.append(("exemplar.\(i)", delta)) }
      }
      // Zero-contrast rows have zero gradient. Including them only in the
      // denominator would dilute every earlier vote and amplify weight decay.
      guard !difference.isEmpty else { continue }
      rows.append(difference)
      guard !row.positive.isEmpty, !row.negative.isEmpty else { continue }
      pairs += 1
      for key in ["lifts", "coverage", "features", "face", "continuity"] {
        let a = key == "lifts" ? Self.logCount(row.positive).map(expm1) : row.positive[key]
        let b = key == "lifts" ? Self.logCount(row.negative).map(expm1) : row.negative[key]
        guard let a, let b, abs(a - b) > max(a, b) * 0.05 else { continue }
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

  private static func logCount(_ features: [String: Double]) -> Double? {
    if let encoded = features["strokeLog"] { return encoded * log(100_001.0) }
    return features["lifts"].map { log1p(4_000 * $0) }
  }

  /// The intercept cancels in a comparison. Center the plot at 100 strokes.
  private func countTerm(_ value: Double) -> Double {
    2 * (value - log(101.0)) * weights["countRatio", default: 0]
  }

  func utility(features f: [String: Double]) -> Double {
    var term = Self.logCount(f).map(countTerm) ?? 0
    for (i, center) in (exemplars ?? []).enumerated() {
      term += Self.similarity(f, center) * weights["exemplar.\(i)", default: 0]
    }
    return f.keys.sorted().reduce(term) { $0 + weights[$1, default: 0] * f[$1, default: 0] }
  }

  /// Exact change in utility as count alone varies, holding all other inputs
  /// at the reference values. This is a model slice, not a feasible drawing.
  package func strokeEffect(_ count: Int, relativeTo reference: Int) -> Double {
    func value(_ n: Int) -> Double {
      countTerm(log1p(Double(n))) + weights["lifts", default: 0] * min(1, Double(n) / 4000)
    }
    return value(count) - value(reference)
  }

  /// Require repeated, consistent contrasts before changing proposal shape.
  var countDirection: Int {
    guard let votes = directions?["lifts"], votes.observations >= 3 else { return 0 }
    if votes.mean >= 0.7 && weights["countRatio", default: 0] > 0 { return 1 }
    if votes.mean <= 0.3 && weights["countRatio", default: 0] < 0 { return -1 }
    return 0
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
