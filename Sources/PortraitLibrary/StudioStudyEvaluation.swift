import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore

extension StudioStudy {
  static let evaluation = """
    crop-study/1. 20 disconnected groups, 8 support, 2 broad and 2 same-family <=1.10 queries,
    1 reversed query repeat. Raw unit-logit differences, clip 1e-6, tied scores half credit.
    Below 4 informative or failed fit use fixed. 12 births x 5 attempts per arm, <=12 renders.
    Stable first maximum among unexposed outputs, unscored first valid. Separate blind acceptance,
    learned vs fixed first. Require evidence in both strata for every group and >=16 fits.
    Require >=15/20 wins, lower overall loss, no worse matched loss or no-keeper count.
    2,000 whole-group bootstrap replicates. Synthetic results never authorize deployment.
    """

  struct Birth: Codable {
    let seed: UInt64
    let attempts, refused, duplicates, invalid: Int
    let slates: [[Int]]
    let scores: [Double]
    let selected: Int?
    let ink: ExchangeDigest?
  }

  struct PolicyResult: Codable {
    let arm: Arm
    let births: [Birth]
    let output: ExchangeDigest?
    let elapsedMS: Double
    let distinctOutputs: Int
  }

  /// The candidate cap applies before admission. A rejection spends an
  /// attempt. Final selection has a separate bound of one render per birth.
  static func runPolicy(_ arm: Arm, model: StudioRanking.Model?, record: PopulationRecord,
    schedule: Schedule, visible: Set<ExchangeDigest>) throws -> (PolicyResult, Data?) {
    let start = ContinuousClock.now
    let index = record.index
    var search = record.search
    var best: (score: Double, image: Data)?
    var births = [Birth]()
    let field = try PopulationNativeProducer.fieldExtent(for: record.pool.raster)
    let bounds = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0, maxX: field.width, maxY: field.height)
    let scorer: PopulationScorer = switch arm {
    case .fixed: .fixed
    case .unscored: .unscored
    case .learned: model.map(PopulationScorer.learned) ?? .fixed
    }
    for step in 0..<12 {
      try Task.checkCancellation()
      let seed = schedule.seed &+ UInt64(step)
      var engine = PortraitEvolution(index: index, seed: seed)
      let slate = try engine.slate(after: search, killed: [], visibleIDs: nil, attempts: 5)
      guard slate.attempted == 5,
        slate.invalid + slate.duplicates + slate.refused + slate.candidates.count == 5 else { throw invalid }
      let scores = try scorer.scores(slate.candidates, index: index)
      guard scores.count == slate.candidates.count, scores.allSatisfy({ $0.isFinite }) else { throw invalid }
      let selected = scores.indices.max { scores[$0] < scores[$1] }
      var ink: ExchangeDigest?
      if let selected {
        search = try slate.selected(at: selected)
        let winner = slate.candidates[selected]
        let paths = try index.fieldPaths(for: winner)
        guard paths.count <= 1_500, paths.reduce(0, { $0 + $1.count }) <= 20_000 else { throw invalid }
        let raster = try CorpusPresentedGeometry(field: bounds, geometry: .init(paths: paths.enumerated().map { i, points in
          DrawingRenderPath(id: StrokeID(PortraitVectorizer.stableID("study|\(i)")), points: points,
            appearance: .unknown, width: record.pool.fieldWidth)
        })).render()
        let key = ExchangeDigest.hash(raster)
        ink = key
        if !visible.contains(key), best.map({ scores[selected] > $0.score }) ?? true { best = (scores[selected], raster) }
      }
      births.append(Birth(seed: seed, attempts: slate.attempted, refused: slate.refused,
        duplicates: slate.duplicates, invalid: slate.invalid, slates: slate.candidates.map(\.lines),
        scores: scores, selected: selected, ink: ink))
    }
    let elapsed = start.duration(to: .now).components
    let time = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
    return (.init(arm: arm, births: births, output: best.map { .hash($0.image) }, elapsedMS: time,
      distinctOutputs: Set(births.compactMap(\.ink)).count), best?.image)
  }

  struct Scores: Codable, Sendable {
    let count: Int
    let logLoss: Double
    let brier: Double
    let accuracy: Double
  }

  package struct Report: Codable, Sendable {
    package let synthetic: Bool
    package let protocolPin: ExchangeDigest
    package let groups, fits, wins: Int
    package let outcome: String
    let responseCounts: [String: Int]
    let repeatChecks, agreements: Int
    let noKeeper, missing: [String: Int]
    let perGroup: [[String: Scores]]
    let averages: [String: Scores]
    let pairedIntervals: [String: [Double]]
  }

  static func summarize(_ results: [Result], pin: ExchangeDigest, synthetic: Bool, seed: UInt64) throws -> Report {
    guard results.count == 20, Set(results.map(\.group)).count == results.count else { throw invalid }
    var groups = [[String: Scores]]()
    var counts = [String: Int](), missing = [String: Int](), noKeeper = [String: Int]()
    for result in results {
      for arm in Arm.allCases {
        guard let run = result.policies.first(where: { $0.arm == arm }) else { throw invalid }
        let choice = result.acceptance[arm.rawValue]?.choice.rawValue ?? "missing"
        counts[arm.rawValue + "." + choice, default: 0] += 1
        if run.output == nil { missing[arm.rawValue, default: 0] += 1 }
        if result.acceptance[arm.rawValue]?.choice != .keep { noKeeper[arm.rawValue, default: 0] += 1 }
      }
      for ballot in result.ballots { counts[ballot.role.rawValue + "." + ballot.answer.choice.rawValue, default: 0] += 1 }
      counts["primary." + (result.primary?.choice.rawValue ?? "missing"), default: 0] += 1
      var metrics = [String: Scores]()
      let queries = result.ballots.filter { ($0.role == .matched || $0.role == .broad) && $0.answer.choice.decisive }
      for subset in ["overall", "matched", "broad"] {
        let rows = queries.filter { subset == "overall" || $0.role.rawValue == subset }
        if rows.isEmpty { continue }
        for arm in ["random", "fixed", "learned"] {
          var loss = 0.0, brier = 0.0, correct = 0.0
          for row in rows {
            guard let p = row.probabilities[arm], (0...1).contains(p) else { throw invalid }
            let observed = min(0.999999, max(0.000001, row.answer.choice == .first ? p : 1 - p))
            loss -= log(observed)
            brier += (1 - observed) * (1 - observed)
            correct += observed > 0.5 ? 1 : observed == 0.5 ? 0.5 : 0
          }
          let n = Double(rows.count)
          metrics[subset + "." + arm] = .init(count: rows.count, logLoss: loss / n, brier: brier / n, accuracy: correct / n)
        }
      }
      groups.append(metrics)
    }
    var averages = [String: Scores](), intervals = [String: [Double]]()
    for key in Set(groups.flatMap { $0.keys }) {
      let rows = groups.compactMap { $0[key] }
      let n = Double(rows.count)
      let loss = rows.map(\.logLoss).reduce(0.0, +) / n
      let brier = rows.map(\.brier).reduce(0.0, +) / n
      let accuracy = rows.map(\.accuracy).reduce(0.0, +) / n
      averages[key] = Scores(count: rows.count, logLoss: loss, brier: brier, accuracy: accuracy)
    }
    for label in ["overall", "broad", "matched"] {
      let deltas = groups.compactMap { scores -> Double? in
        guard let a = scores[label + ".learned"], let b = scores[label + ".fixed"] else { return nil }
        return a.logLoss - b.logLoss
      }
      guard deltas.count == results.count else { continue }
      var random = PopulationRandom(state: seed)
      var means = [Double]()
      for _ in 0..<2_000 {
        var sum = 0.0
        for _ in deltas.indices { sum += deltas[random.pick(deltas.count)] }
        means.append(sum / Double(deltas.count))
      }
      means.sort()
      intervals[label] = [means[49], means[1949]]
    }
    let fits = results.filter { !$0.fallback }.count, wins = results.filter(\.win).count
    var outcome = "inconclusive"
    if intervals.count == 3, fits >= 16, let all = averages["overall.learned"], let fixed = averages["overall.fixed"],
      let matched = averages["matched.learned"], let baseline = averages["matched.fixed"] {
      let meets = wins >= 15 && all.logLoss < fixed.logLoss && matched.logLoss <= baseline.logLoss &&
        noKeeper["learned", default: 0] <= noKeeper["fixed", default: 0]
      outcome = meets ? "threshold met pending integrity review" : "retain fixed"
    }
    let repeats = results.compactMap(\.repeatAgrees)
    return Report(synthetic: synthetic, protocolPin: pin, groups: groups.count, fits: fits, wins: wins,
      outcome: synthetic ? "engineering only" : outcome, responseCounts: counts,
      repeatChecks: repeats.count, agreements: repeats.filter { $0 }.count, noKeeper: noKeeper,
      missing: missing, perGroup: groups, averages: averages, pairedIntervals: intervals)
  }
}
