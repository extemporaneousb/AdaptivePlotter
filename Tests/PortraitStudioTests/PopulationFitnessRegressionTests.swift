import Foundation
@testable import PortraitArtists
import Testing

@Suite("Population selection and inheritance regressions")
struct PopulationFitnessRegressionTests {
  @Test("Feature-identical choices do not dilute the gradient or raise the scoring budget")
  func trainingBudget() throws {
    let preference = PortraitPreference.Observation(positive: ["coverage": 1], negative: ["coverage": 0])
    let tie = PortraitPreference.Observation(positive: ["coverage": 1], negative: ["coverage": 1, "face": 0])
    let clean = try PortraitPreference([preference])
    let padded = try PortraitPreference([preference] + Array(repeating: tie, count: 50))
    #expect(padded.weights == clean.weights)
    #expect(padded.count == 51)
    #expect(padded.comparisonCount == 1)
    #expect(padded.recommendedRounds == 1)
    #expect(try PortraitPreference([tie]).recommendedRounds == 0)
    let direct = PortraitPreference.Observation(negative: ["coverage": 1])
    #expect(try PortraitPreference(Array(repeating: direct, count: 64)).recommendedRounds == 1)
    for (pairs, rounds) in [(3, 1), (4, 2), (12, 3), (24, 4), (48, 5)] {
      let model = try PortraitPreference(Array(repeating: preference, count: pairs))
      let restored = try JSONDecoder().decode(PortraitPreference.self, from: JSONEncoder().encode(model))
      #expect(restored.comparisonCount == pairs)
      #expect(restored.recommendedRounds == rounds)
      let next = [4, 12, 24, 48].first { $0 > pairs }
      #expect(restored.nextRoundThreshold == next)
    }
    let legacy = Data(#"{"count":50,"weights":{"coverage":0.1}}"#.utf8)
    let restored = try JSONDecoder().decode(PortraitPreference.self, from: legacy)
    #expect(restored.comparisonCount == 0)
    #expect(restored.selectionScore(metric(.flow)) == 0.05)
  }

  private func metric(_ artist: PopulationArtist) -> PopulationMetrics {
    .init(family: artist, salience: 0.5, coverage: 0.5, featureCoverage: 0.5,
      faceInk: 0, crowding: 0, ink: 1, lifts: 1, shares: [:])
  }

  @Test("The last within-style question remains reachable behind reviewed neighbors")
  func distantMatch() {
    let members = (0..<64).map { i in
      PopulationMember(id: UUID(), name: "Stroke", lines: [i], parents: [],
        metrics: metric(i < 32 ? .flow : .sketch))
    }
    var seen = Set<Set<UUID>>()
    for i in members.indices {
      for j in members.indices where i < j && members[i].metrics.family == members[j].metrics.family {
        seen.insert([members[i].id, members[j].id])
      }
    }
    let remaining = Set([members[0].id, members[31].id])
    seen.remove(remaining)
    for seed in 0..<5 {
      let pair = PopulationComparison.pair(from: members, excluding: seen, preference: nil,
        seed: UInt64(seed), seekMatch: true)
      #expect(Set(pair.map(\.id)) == remaining)
    }
  }

  // Author exact strokes rather than relying on detector behavior. Sixteen
  // marks on the left, two feature marks in one tile on the right.
  private func index(variant: Bool = false) throws -> PopulationIndex {
    struct Layer: Encodable {
      let artist: PopulationArtist
      let marks: [PopulationMark]
    }
    struct Pool: Encodable {
      let raster: PortraitRaster
      let bank: [Layer]
      let order: [PopulationArtist]
      let fieldWidth = 0.4
    }
    let marks: [PopulationMark] = (0..<18).map { i in
      let x = i < 16 ? 0.02 : 0.90
      let y = i < 16 ? 0.1 + Double(i) * 0.01 : 0.20 + Double(i - 16) * 0.01
      return .init(points: [CGPoint(x: x, y: y), CGPoint(x: x + 0.04, y: y)],
        region: i < 16 ? .surround : .features, salience: 0.8, length: 0.04, rank: Double(i) / 100)
    }
    var layers = [Layer(artist: .flow, marks: marks)]
    if variant {
      let extensionMark = PopulationMark(points: marks[0].points + [CGPoint(x: 0.07, y: 0.1)],
        region: .surround, salience: 0.8, length: 0.05, rank: 0, continuationOf: 0)
      layers.insert(Layer(artist: .continuation, marks: [extensionMark]), at: 0)
    }
    let raster = PortraitRaster(width: 8, height: 8, luminance: Array(repeating: 1, count: 64),
      provenance: "fitness-fixture", analysisSummary: "Controlled marks")
    let data = try JSONEncoder().encode(Pool(raster: raster, bank: layers, order: layers.map(\.artist)))
    return try JSONDecoder().decode(PortraitLinePool.self, from: data).indexed()
  }

  private func member(_ ids: [Int], in index: PopulationIndex) -> PopulationMember {
    .init(id: UUID(), name: "Fixture", lines: ids, parents: [], metrics: index.evaluate(ids))
  }

  @Test("A continuation refers to a layer-local index even when its source is not first")
  func layerOffsets() throws {
    let bank = try index(variant: true)
    #expect(bank.alternatives == [0: 1, 1: 0])
    #expect(bank.evaluate([0]).family == .flow)
    #expect(bank.compatible([1, 0]) == [1])
  }

  @Test("A spatial split preserves a protected feature shared by both parents")
  func sharedFeature() throws {
    let bank = try index()
    let a = member(Array(0...16), in: bank)
    let b = member(Array(0..<15) + [16, 17], in: bank)
    var engine = PortraitEvolution(index: bank, seed: 21)
    let children = try engine.proposals(sources: [a, b], anchors: [a, b], excluded: [], limit: 8)
    try #require(!children.isEmpty)
    #expect(children.allSatisfy { $0.lines.contains(16) })
    #expect(children.contains { $0.parents.count == 2 && $0.lines.contains(15) && $0.lines.contains(17) })
  }

  @Test("Nested vocabularies cannot claim an exclusive stroke from each parent")
  func attribution() throws {
    let bank = try index()
    let a = member(Array(0..<16), in: bank)
    let b = member(Array(0..<12), in: bank)
    var engine = PortraitEvolution(index: bank, seed: 37)
    let children = try engine.proposals(sources: [a, b], anchors: [a, b], excluded: [], limit: 16)
    try #require(!children.isEmpty)
    #expect(children.allSatisfy { $0.parents.count == 1 })
  }

  @Test("Archive order cannot swap incompatible structural bounds between parents")
  func reversedRoots() throws {
    let bank = try index()
    let a = member(Array(0..<16), in: bank)
    let b = member(Array(0..<6), in: bank)
    func proposals(_ roots: [PopulationMember]) throws -> [[Int]] {
      var engine = PortraitEvolution(index: bank, seed: 37)
      return try engine.proposals(sources: [a, b], anchors: roots, excluded: [], limit: 8).map(\.lines)
    }
    let forward = try proposals([a, b])
    #expect(!forward.isEmpty)
    #expect(try proposals([b, a]) == forward)
  }

  @Test("An absent required root cannot be replaced by the remaining parent")
  func missingReference() throws {
    let bank = try index()
    let a = member(Array(0..<16), in: bank)
    var b = member(Array(0..<12), in: bank)
    b.anchorIDs = [a.id, UUID()]
    var engine = PortraitEvolution(index: bank, seed: 3)
    #expect(throws: PopulationError.invalidHistory) {
      try engine.evolve(parents: [b], incumbents: [a, b], anchors: [a])
    }
  }

  @Test("A duplicate identity fails before sampling mates")
  func invalidRoster() throws {
    let bank = try index()
    let a = member(Array(0..<16), in: bank)
    let prior = PopulationSearch(seed: 17, study: .styles, steps: [[a, a]])
    var engine = PortraitEvolution(index: bank, seed: 3)
    #expect(throws: PopulationError.invalidHistory) {
      try engine.birth(after: prior, killed: [], rounds: 0, sparseChoices: 0)
    }
  }

  @Test("Scoring excludes displaced and reserve geometry at every step and retains study identity")
  func hiddenSteps() throws {
    let bank = try index()
    let a = member(Array(0...16), in: bank)
    let b = member(Array(0..<15) + [16, 17], in: bank)
    var prior = PopulationSearch(seed: 1, study: .flowVariants, steps: [[a, b]])
    var pilot = PortraitEvolution(index: bank, seed: 8)
    let first = try pilot.birth(after: prior, killed: [], rounds: 0, sparseChoices: 0).search.members[0]
    prior.additionalFounders = [first]
    var engine = PortraitEvolution(index: bank, seed: 8)
    let result = try engine.birth(after: prior, killed: [first.id], rounds: 5, sparseChoices: 0).search
    let previous = Set(prior.population.map(\.lines))
    #expect(result.study == .flowVariants)
    #expect(result.steps.count == 6)
    #expect(result.steps.allSatisfy { !previous.contains($0[0].lines) && $0[1] == b })
  }

  @Test("Undo after migration can restore the fixed root of a scored survivor")
  func undoAfterMigration() throws {
    let bank = try index()
    let a = member(Array(0..<16), in: bank)
    var b = member(Array(0..<15), in: bank)
    b.anchorIDs = [a.id]
    var prior = PopulationSearch(seed: 1, study: .styles, steps: [[a, b]])
    prior.lineage = .init(slot: 1, anchors: [a], eligibleIDs: [a.id, b.id], migrated: false, sparseChoices: 0)
    var engine = PortraitEvolution(index: bank, seed: 11)
    let migrant = try engine.birth(after: prior, killed: [a.id, b.id], rounds: 1, sparseChoices: 0).search
    let lineage = try #require(migrant.lineage)
    #expect(lineage.migrated)
    #expect(lineage.anchors.contains(a))
    #expect(lineage.eligibleIDs == [migrant.members[0].id])
    let next = try engine.birth(after: migrant, killed: [migrant.members[0].id, a.id], rounds: 0, sparseChoices: 0)
    #expect(next.breeders == [b.id])
    #expect(next.search.members[1].anchorIDs == [a.id])
  }
}
