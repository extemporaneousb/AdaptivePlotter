import Foundation
import PortraitCore
@testable import PortraitArtists
import Testing

/// Offline counterfactual replay. Only copies of three crops and an output
/// directory are required. No Studio library or human judgments are accessed.
struct PopulationSteeringExperiment {
  // The optional longer run uses the full Adaptive budget at 16 pairs.
  // Hold the fixed arm to that same scoring budget for a fair comparison.
  private static let rounds = ProcessInfo.processInfo.environment["PORTRAIT_STEERING_EXTENDED"] == "1" ? 3 : 1
  private static let ticks = 12 * rounds, questions = 16
  private static let founderSeed: UInt64 = 414
  private static let questionSeed: UInt64 = 2_047
  private static let birthSeed: UInt64 = 732

  private struct Report: Encodable {
    let version = 1
    let ticks = PopulationSteeringExperiment.ticks
    let rounds = PopulationSteeringExperiment.rounds
    let founderSeed = PopulationSteeringExperiment.founderSeed
    let questionSeed = PopulationSteeringExperiment.questionSeed
    let birthSeed = PopulationSteeringExperiment.birthSeed
    let cases: [Trial]
  }

  private struct Trial: Encodable {
    let tag: String
    let aspect, width: Double
    let target: Int
    let founders: [Drawing]
    let pairs: [[Int]]
    let targetOpponents: [Int]
    let arms: [Arm]
  }

  private struct Drawing: Encodable {
    let name, family: String
    let strokes: Int
    let paths: [[[Double]]]

    init(_ member: PopulationMember, in index: PopulationIndex) throws {
      name = member.name
      family = member.metrics.family.rawValue
      strokes = member.lines.count
      paths = try index.checkedPaths(for: member).map { path in
        path.map { [Double($0.x), Double($0.y)] }
      }
    }
  }

  private struct Arm: Encodable {
    let name: String
    let comparisons: Int
    let trajectory: [Step]
    let births, final: [Drawing]
  }

  private struct Step: Encodable {
    let step, slot: Int
    let mean: Double
    let max, families: Int
    let distance, rasterDistance, dice, bestDice: Double
  }

  /// Occupied centerline cells, 96 high with square cells in the Drawing
  /// field. This is independent of both the model features and line IDs.
  private struct Ink {
    let cells: [Set<Int>]

    init(_ index: PopulationIndex) {
      let h = 96, w = max(1, Int((96 * index.aspect).rounded()))
      cells = index.lines.map { line in
        var result = Set<Int>()
        for (p, q) in zip(line.mark.points, line.mark.points.dropFirst()) {
          let dx = (q.x - p.x) * Double(w), dy = (q.y - p.y) * Double(h)
          let n = max(1, Int(ceil(4 * max(abs(dx), abs(dy)))))
          for i in 0...n {
            let t = Double(i) / Double(n)
            let x = min(w - 1, Int(p.x * Double(w) + t * dx))
            let y = min(h - 1, Int(p.y * Double(h) + t * dy))
            result.insert(y * w + x)
          }
        }
        return result
      }
    }

    func mask(_ member: PopulationMember) -> Set<Int> {
      member.lines.reduce(into: Set<Int>()) { $0.formUnion(cells[$1]) }
    }

    func dice(_ a: Set<Int>, _ b: Set<Int>) -> Double {
      2 * Double(a.intersection(b).count) / Double(a.count + b.count)
    }

    func measure(_ search: PopulationSearch, step: Int, target: PopulationMember) throws -> Step {
      let panel = search.members, masks = panel.map(mask), reference = mask(target)
      let scores = panel.indices.filter { panel[$0].lines != target.lines }.map { dice(masks[$0], reference) }
      try #require(!scores.isEmpty && panel.count == PopulationStudy.panelSize)
      var pairs = 0.0, distance = 0.0, rasterDistance = 0.0
      for i in panel.indices {
        for j in 0..<i {
          pairs += 1
          distance += panel[i].inkDistance(to: panel[j])
          rasterDistance += 1 - dice(masks[i], masks[j])
        }
      }
      let counts = panel.map(\.lines.count)
      return Step(step: step, slot: search.lineage?.slot ?? -1,
        mean: Double(counts.reduce(0, +)) / Double(counts.count), max: counts.max() ?? 0,
        families: Set(panel.map(\.metrics.family)).count,
        distance: distance / pairs, rasterDistance: rasterDistance / pairs,
        dice: scores.reduce(0, +) / Double(scores.count), bestDice: scores.max() ?? 0)
    }
  }

  /// Freeze one ordered question sequence before training either density
  /// policy. Skip equal counts. A reversed answer is the only difference.
  private func sample(_ members: [PopulationMember]) throws -> [[Int]] {
    var seen = Set<Set<UUID>>(), pairs = [[Int]]()
    let positions = Dictionary(uniqueKeysWithValues: members.enumerated().map { ($1.id, $0) })
    for attempt in 0..<(4 * Self.questions) {
      guard let question = PopulationComparison.question(from: members, controls: [], excluding: seen,
        preference: nil, seed: Self.questionSeed + UInt64(attempt),
        seekMatch: attempt % 3 == 2, seekDensity: attempt % 3 == 1) else { break }
      let pair = [question.a, question.b]
      seen.insert(Set(pair.map(\.id)))
      if pair[0].lines.count == pair[1].lines.count { continue }
      pairs.append(try pair.map { try #require(positions[$0.id]) })
      if pairs.count == Self.questions { break }
    }
    try #require(pairs.count == Self.questions)
    return pairs
  }

  private func trial(_ tag: String, directory: URL) async throws -> Trial {
    let photo = try Data(contentsOf: directory.appendingPathComponent(tag + ".png"))
    let raster = try PortraitImageAnalyzer.analyze(data: photo,
      options: .init(cropToFace: false, removeBackground: false), maximumDimension: 320)
    let pool = try await PortraitLinePool.prepare(raster: raster, width: 0.4, study: .audition, extending: nil)
    let index = try pool.indexed(), ink = Ink(index)
    var engine = PortraitEvolution(index: index, seed: Self.founderSeed)
    let start = try engine.initialPopulation(study: .audition, rounds: 0)
    let members = start.population
    // The first reserve drawing is fixed before scoring. It may breed
    // but cannot itself earn credit for convergence on the visible panel.
    let target = start.members.count
    try #require(members.count > Self.questions && target == PopulationStudy.panelSize)
    let pairs = try sample(members)
    var used: Set<Int> = [target]
    let opponents = Array((pairs.flatMap { $0 } + Array(members.indices))
      .filter { used.insert($0).inserted }.prefix(Self.questions))

    func choice(_ winner: Int, _ loser: Int) -> PortraitPreference.Observation {
      .init(positive: members[winner].metrics.features, negative: members[loser].metrics.features)
    }
    let ordered = pairs.map { pair -> (Int, Int) in
      let i = pair[0], j = pair[1]
      return members[i].lines.count > members[j].lines.count ? (i, j) : (j, i)
    }
    let policies: [(String, [PortraitPreference.Observation])] = [
      ("fixed", []), ("more", ordered.map { choice($0.0, $0.1) }),
      ("fewer", ordered.map { choice($0.1, $0.0) }), ("target", opponents.map { choice(target, $0) })
    ]
    var arms = [Arm]()
    let first = try ink.measure(start, step: 0, target: members[target])
    for (name, rows) in policies {
      let model = rows.isEmpty ? nil : try PortraitPreference(rows)
      var search = start, trajectory = [first], births = [Drawing]()
      for i in 0..<Self.ticks {
        try Task.checkCancellation()
        var breeder = PortraitEvolution(index: index, seed: Self.birthSeed + UInt64(i), preference: model)
        search = try breeder.birth(after: search, killed: [], rounds: Self.rounds, sparseChoices: 0).search
        let point = try ink.measure(search, step: i + 1, target: members[target])
        try #require(search.members.indices.contains(point.slot))
        births.append(try Drawing(search.members[point.slot], in: index))
        trajectory.append(point)
      }
      let final = try search.members.map { try Drawing($0, in: index) }
      arms.append(Arm(name: name, comparisons: model?.comparisonCount ?? 0,
        trajectory: trajectory, births: births, final: final))
      if let last = trajectory.last {
        print("STEERING \(tag) \(name) mean=\(last.mean) max=\(last.max) inkDistance=\(last.rasterDistance) targetDice=\(last.dice)")
      }
    }
    return Trial(tag: tag, aspect: index.aspect, width: index.penWidth, target: target,
      founders: try members.map { try Drawing($0, in: index) }, pairs: pairs, targetOpponents: opponents, arms: arms)
  }

  @Test("Compare four steering policies on identical isolated photo populations",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_STEERING_DIRECTORY"]?.hasPrefix("/") == true))
  func replay() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["PORTRAIT_STEERING_DIRECTORY"])
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    var cases = [Trial]()
    for tag in ["p104", "p106", "p201"] {
      cases.append(try await trial(tag, directory: directory))
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try encoder.encode(Report(cases: cases)).write(to: directory.appendingPathComponent("steering.json"), options: .atomic)
  }
}
