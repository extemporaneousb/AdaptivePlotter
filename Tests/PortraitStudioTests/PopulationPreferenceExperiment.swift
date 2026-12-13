import Foundation
import PortraitCore
@testable import PortraitArtists
import Testing

/// Offline two-crop experiment. The inputs are COPIES of two frozen, checked
/// line-pool assets. There is deliberately no Library writer or human-review
/// API here. A judge only receives the randomized ink, without scores or names.
struct PopulationPreferenceExperiment {
  private struct Pair: Codable {
    let aspect, width: Double
    let a, b: PopulationMember
    let left, right: [[CGPoint]]
    init(index: PopulationIndex, a: PopulationMember, b: PopulationMember) throws {
      aspect = index.aspect
      width = index.penWidth
      self.a = a
      self.b = b
      left = try index.checkedPaths(for: a)
      right = try index.checkedPaths(for: b)
    }
  }

  private func pool(_ directory: URL, _ name: String) throws -> PortraitLinePool {
    try JSONDecoder().decode(PortraitLinePool.self, from: Data(contentsOf: directory.appendingPathComponent(name + ".json")))
  }

  private func questions(_ pool: PortraitLinePool, count: Int) throws -> [Pair] {
    let expanded = try PortraitLinePool(raster: pool.raster, width: try #require(pool.fieldWidth),
      study: .flowVariants, extending: pool)
    let index = try expanded.indexed()
    var engine = PortraitEvolution(index: index, seed: 414)
    var current = try engine.start(study: .styles)
    let variants = try engine.initialPopulation(study: .flowVariants, rounds: 0)
    #expect(!variants.reserve.isEmpty)
    #expect(variants.population.contains { $0.name == "Contour" })
    #expect(Set(variants.population.map(\.lines)).count == variants.population.count)
    #expect(variants.members.contains { $0.name == "Fine Flow" })
    #expect(variants.members.contains { $0.name == "Broad Flow" })
    for i in 0..<12 {
      var breeder = PortraitEvolution(index: index, seed: UInt64(i + 812))
      current = try breeder.birth(after: current, killed: [], rounds: 0, sparseChoices: 0).search
    }
    let candidates = current.population + variants.members
    var seen = Set<Set<UUID>>(), output = [Pair]()
    for i in 0..<count {
      let pair = PopulationComparison.pair(from: candidates, excluding: seen, preference: nil, seed: UInt64(i + 2047))
      try #require(pair.count == 2)
      seen.insert(Set(pair.map(\.id)))
      output.append(try Pair(index: index, a: pair[0], b: pair[1]))
    }
    return output
  }

  private func report(_ label: String, _ model: PortraitPreference, _ rows: [(PopulationMember, PopulationMember)]) {
    var good = 0, proxy = 0, loss = 0.0, square = 0.0
    for (win, lose) in rows {
      let difference = model.utility(win.metrics) - model.utility(lose.metrics)
      let probability = 1 / (1 + exp(-difference))
      good += difference > 0 ? 1 : 0
      proxy += win.metrics.score > lose.metrics.score ? 1 : 0
      loss -= log(max(probability, 1e-12))
      square += (1 - probability) * (1 - probability)
    }
    let n = Double(rows.count)
    print("FITNESS \(label) n=\(rows.count) correct=\(good) proxy=\(proxy) logLoss=\(loss/n) Brier=\(square/n)")
  }

  @Test("Measure a separate judge on a held-out portrait and run a paired evolution replay",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_FITNESS_REPLAY"] != nil))
  func experiment() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["PORTRAIT_FITNESS_REPLAY"])
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    let training = try pool(directory, "training")
    let holdout = try pool(directory, "holdout")
    try #require(training.raster.provenance.split(separator: "|").first != holdout.raster.provenance.split(separator: "|").first)
    let blind = directory.appendingPathComponent("pairs.json")
    let labels = directory.appendingPathComponent("choices.txt")
    if !FileManager.default.fileExists(atPath: labels.path) {
      let pairs = try questions(training, count: 24) + questions(holdout, count: 12)
      try JSONEncoder().encode(pairs).write(to: blind, options: .withoutOverwriting)
      print("FITNESS exported \(pairs.count) questions, 24 train + 12 held out on a second photo")
      return
    }
    let answers = try String(contentsOf: labels, encoding: .utf8).filter { !$0.isWhitespace }
    let pairs = try JSONDecoder().decode([Pair].self, from: Data(contentsOf: blind))
    try #require(pairs.count == 36 && answers.count == pairs.count && answers.allSatisfy { "AB-".contains($0) })
    var train = [(PopulationMember, PopulationMember)](), test = train
    for (i, answer) in answers.enumerated() where answer != "-" {
      let pair = pairs[i]
      let row = answer == "A" ? (pair.a, pair.b) : (pair.b, pair.a)
      if i < 24 { train.append(row) } else { test.append(row) }
    }
    try #require(!train.isEmpty && !test.isEmpty)
    let learned = try PortraitPreference(train.map { .init(positive: $0.0.metrics.features, negative: $0.1.metrics.features) })
    report("train", learned, train)
    report("holdout", learned, test)
    let challenge = directory.appendingPathComponent("challenge.json")
    let challengeLabels = directory.appendingPathComponent("challenge.txt")
    if FileManager.default.fileExists(atPath: challengeLabels.path) {
      let similar = try JSONDecoder().decode([Pair].self, from: Data(contentsOf: challenge))
      let votes = try String(contentsOf: challengeLabels, encoding: .utf8).filter { !$0.isWhitespace }
      try #require(similar.count == votes.count && votes.allSatisfy { "AB-".contains($0) })
      var matched = [(PopulationMember, PopulationMember)]()
      for (item, answer) in zip(similar, votes) {
        let a = item.a, b = item.b
        try #require(a.metrics.family == .flow && b.metrics.family == .flow)
        let longer = max(a.lines.count, b.lines.count)
        let shorter = min(a.lines.count, b.lines.count)
        let similarLength = longer * 10 <= shorter * 11
        try #require(similarLength)
        if answer != "-" { matched.append(answer == "A" ? (a, b) : (b, a)) }
      }
      if !matched.isEmpty { report("matchedFlow", learned, matched) }
    }
    let index = try holdout.indexed()
    var seed = PortraitEvolution(index: index, seed: 167)
    var fixed = try seed.start(study: .styles), adapted = fixed, unscored = fixed
    let start = fixed.members, lower = try #require(start.map(\.lines.count).min())
    var cross = 0, comparisons = [Pair](), baseline = [Pair]()
    for i in 0..<36 {
      var a = PortraitEvolution(index: index, seed: UInt64(732 + i))
      var b = PortraitEvolution(index: index, seed: UInt64(732 + i), preference: learned)
      var c = PortraitEvolution(index: index, seed: UInt64(732 + i))
      fixed = try a.birth(after: fixed, killed: [], rounds: 2, sparseChoices: 0).search
      adapted = try b.birth(after: adapted, killed: [], rounds: 2, sparseChoices: 0).search
      unscored = try c.birth(after: unscored, killed: [], rounds: 0, sparseChoices: 0).search
      let slot = i % start.count
      let p = fixed.members[slot], q = adapted.members[slot]
      #expect(adapted.population.count == start.count + i + 1)
      #expect(q.lines.count >= Int(Double(lower) * 0.8))
      if q.parents.count > 1 { cross += 1 }
      if (i + 1).isMultiple(of: 3) {
        let swapped = [2,5,11,14,23,32].contains(i)
        comparisons.append(try Pair(index: index, a: swapped ? q : p, b: swapped ? p : q))
        let r = unscored.members[slot]
        let left = [2,8,14,17,26,35].contains(i)
        baseline.append(try Pair(index: index, a: left ? q : r, b: left ? r : q))
      }
    }
    print("FITNESS evolved \(adapted.population.count) living, \(cross)/36 mixed final donors, stroke range \(adapted.population.map(\.lines.count).min()!)...\(adapted.population.map(\.lines.count).max()!)")
    try JSONEncoder().encode(comparisons).write(to: directory.appendingPathComponent("evolved.json"), options: .atomic)
    try JSONEncoder().encode(baseline).write(to: directory.appendingPathComponent("baseline.json"), options: .atomic)
  }

  @Test("Pinned local model admission on a disposable crop",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_LOCAL_MODEL_REPLAY"] != nil))
  func localModel() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["PORTRAIT_LOCAL_MODEL_REPLAY"])
    let url = URL(fileURLWithPath: path)
    let input: PortraitLinePool
    if url.hasDirectoryPath {
      input = try pool(url, "training")
    } else {
      let raster = try PortraitImageAnalyzer.analyze(data: Data(contentsOf: url),
        options: .init(cropToFace: false, removeBackground: false), maximumDimension: 320)
      input = try PortraitLinePool(raster: raster)
    }
    let combined = try await PortraitLinePool.prepare(raster: input.raster, width: 0.4, study: .models, extending: input)
    let paths = try #require(combined.bank.layers[.swiftSketch])
    #expect(!paths.isEmpty)
    #expect(combined.bank.layers[.flow] == input.bank.layers[.flow])
    let repeated = try await PortraitLinePool.prepare(raster: input.raster, width: 0.4, study: .models, extending: combined)
    #expect(repeated.bank.layers == combined.bank.layers)
    let index = try combined.indexed()
    var engine = PortraitEvolution(index: index, seed: 132)
    let study = try engine.initialPopulation(study: .models, rounds: 0)
    #expect(study.reserve.contains { $0.name == "Fine Flow" })
    #expect(study.reserve.contains { $0.name == "Broad Flow" })
    for member in study.population { _ = try index.checkedPaths(for: member) }
    #expect(study.members.contains { $0.name == "SwiftSketch" && !$0.lines.isEmpty })
    print("MODEL admitted \(paths.count) curves, \(study.members.map(\.name))")
  }
}
