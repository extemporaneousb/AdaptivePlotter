import Foundation
@testable import PortraitArtists
@testable import PortraitLibrary
import Testing

@Suite("Population birth lifecycle")
struct PopulationLifecycleTests {
  private func fixture() throws -> PopulationIndex {
    let n = 80
    var pixels = [Double]()
    for y in 0..<n {
      for x in 0..<n {
        let radius = hypot(Double(x - 40), Double(y - 40))
        let eyes = (25...49).contains(x) && (23...28).contains(y)
        pixels.append(radius > 35 ? 1 : eyes || abs(radius - 28) < 2 ? 0.02 : 0.22 + Double(x) * 0.006)
      }
    }
    return try PortraitLinePool(raster: .init(width: n, height: n, luminance: pixels,
      provenance: "lifecycle-fixture", analysisSummary: "Synthetic lifecycle fixture",
      faceBounds: CGRect(x: 0.15, y: 0.1, width: 0.7, height: 0.8))).indexed()
  }

  @Test("Only material paired differences update marginal proposal directions")
  func directions() throws {
    let observations: [PortraitPreference.Observation] = [
      .init(positive: ["lifts": 0.6], negative: ["lifts": 0.3]),
      .init(positive: ["lifts": 0.6], negative: ["lifts": 0.59]),
      .init(negative: ["lifts": 0.8]),
      .init(positive: ["lifts": 0.7])
    ]
    let model = try PortraitPreference(observations)
    let direction = try #require(model.directions?["lifts"])
    #expect(direction.observations == 1)
    #expect(direction.mean == 0.6)
    let decoded = try JSONDecoder().decode(PortraitPreference.self, from: JSONEncoder().encode(model))
    #expect(decoded.directions?["lifts"]?.mean == direction.mean)
  }

  private func cells(_ member: PopulationMember, index: PopulationIndex, features: Bool = false) -> Set<Int> {
    Set(member.lines.filter { !features || index.lines[$0].mark.region == .features }
      .flatMap { index.lines[$0].footprint.map(\.cell) })
  }

  private func withinFixedBounds(_ child: PopulationMember, root: PopulationMember, index: PopulationIndex) -> Bool {
    let n = root.lines.count
    guard child.lines.count >= max(1, min(n - 1, Int(ceil(Double(n) * 0.8)))),
      child.lines.count <= max(n + 1, Int(ceil(Double(n) * 1.25))),
      child.metrics.ink >= 0.8 * root.metrics.ink,
      child.metrics.ink <= 1.25 * root.metrics.ink,
      child.metrics.coverage + 1e-12 >= 0.85 * root.metrics.coverage,
      child.metrics.featureCoverage + 1e-12 >= 0.9 * root.metrics.featureCoverage else { return false }
    let original = cells(root, index: index), features = cells(root, index: index, features: true)
    return cells(child, index: index).intersection(original).count >= Int(ceil(Double(original.count) * 0.85))
      && cells(child, index: index, features: true).intersection(features).count >= Int(ceil(Double(features.count) * 0.9))
  }

  /// A stroke with a supported endpoint extension has a different bank ID.
  /// Verify the complete original centerline before counting it as inherited.
  private func inheritedMarks(_ member: PopulationMember, index: PopulationIndex) throws -> Set<Int> {
    try Set(member.lines.map { id in
      guard index.lines[id].artist == .continuation else { return id }
      let base = try #require(index.alternatives[id])
      let original = index.lines[base].mark.points, extended = index.lines[id].mark.points
      try #require(extended.count > original.count)
      try #require(extended.starts(with: original) || extended.suffix(original.count).elementsEqual(original))
      return base
    })
  }

  @Test("108 births grow a stable multi-generation population under a sparsity model", arguments: [173, 809])
  func repeatedBirths(seed: Int) throws {
    let index = try fixture()
    // Deliberately hostile synthetic training fixture; automatic births must
    // never turn this fitted utility into fabricated human-review events.
    let preference = try PortraitPreference([.init(negative: ["coverage": 1, "lifts": 1])])
    #expect(preference.weights["coverage", default: 0] < 0)
    #expect(preference.weights["lifts", default: 0] < 0)
    var initial = PortraitEvolution(index: index, seed: UInt64(seed))
    var search = try initial.start(study: .styles)
    let founders = search.members, founderIDs = Set(founders.map(\.id))
    let fixed = Dictionary(uniqueKeysWithValues: founders.map { ($0.id, $0) })
    var known = fixed, depth = Dictionary(uniqueKeysWithValues: founders.map { ($0.id, 0) })
    var review = PopulationReview(round: UUID(), search: search, previous: nil)
    var genuineCrosses = 0, styleCrosses = 0
    for tick in 0..<108 {
      let before = search
      let previousIDs = Set(before.population.map(\.id))
      let previousInk = Set(before.population.map(\.lines))
      var breeder = PortraitEvolution(index: index, seed: UInt64(seed * 10_000 + tick), preference: preference)
      let birth = try breeder.birth(after: before, killed: review.killed, rounds: tick % 12 == 0 ? 1 : 0,
        sparseChoices: review.sparseChoices(in: before))
      search = birth.search
      let lineage = try #require(search.lineage), slot = lineage.slot
      #expect(slot == tick % founders.count)
      #expect(!lineage.migrated)
      #expect(lineage.sparseChoices == 0)
      #expect(birth.breeders.count == 2)
      #expect(Set(birth.breeders).isSubset(of: previousIDs))
      #expect(search.population.count == founders.count + tick + 1)
      #expect(Set(search.population.map(\.id)).count == search.population.count)
      #expect(previousIDs.isSubset(of: Set(search.population.map(\.id))))
      #expect(lineage.reserve.last == before.members[slot])
      if let usedModel = search.preference {
        #expect(usedModel.count == preference.count)
        #expect(usedModel.weights == preference.weights)
      }
      #expect(Set(search.population.map(\.lines)).count == search.population.count)
      #expect(Set(lineage.eligibleIDs) == Set(search.population.map(\.id)))
      #expect(!previousInk.contains(search.members[slot].lines))
      for root in lineage.anchors { #expect(fixed[root.id] == root) }
      for step in search.steps {
        for position in step.indices where position != slot { #expect(step[position] == before.members[position]) }
        let child = step[slot]
        if known[child.id] == nil {
          let anchorIDs = Set(child.anchorIDs ?? [])
          #expect(!anchorIDs.isEmpty)
          #expect(anchorIDs.isSubset(of: founderIDs))
          #expect(anchorIDs.compactMap { fixed[$0] }.contains { withinFixedBounds(child, root: $0, index: index) })
          let sources = try child.parents.map { try #require(known[$0]) }
          #expect(!sources.isEmpty)
          let ink = try inheritedMarks(child, index: index)
          let marks = try sources.map { try inheritedMarks($0, index: index) }
          for source in marks { #expect(!ink.isDisjoint(with: source)) }
          if sources.count == 2 {
            let a = marks[0], b = marks[1]
            try #require(!ink.isDisjoint(with: a.subtracting(b)))
            try #require(!ink.isDisjoint(with: b.subtracting(a)))
            genuineCrosses += 1
            let artists = Set(child.lines.map { index.lines[$0].artist })
            if sources[0].metrics.family != sources[1].metrics.family && artists.count > 1 { styleCrosses += 1 }
          }
          depth[child.id] = 1 + (child.parents.compactMap { depth[$0] }.max() ?? 0)
          known[child.id] = child
          _ = try index.checkedPaths(for: child)
        }
      }
      review = PopulationReview(round: UUID(), search: search, previous: review)
      #expect(review.events.isEmpty)
      #expect(try review.observations().isEmpty)
      #expect(review.sparseChoices(in: search) == 0)
    }
    #expect(genuineCrosses > 0)
    #expect(styleCrosses > 0)
    #expect((depth.values.max() ?? 0) >= 3)
    #expect(search.population.count == founders.count + 108)
  }

  @Test("A killed individual cannot breed; killing every live member migrates exactly one position")
  func killsAndMigration() throws {
    let index = try fixture()
    var engine = PortraitEvolution(index: index, seed: 411)
    let initial = try engine.start(study: .styles)
    var review = PopulationReview(round: UUID(), search: initial, previous: nil)
    let killed = initial.members[1]
    try review.apply(.init(.reject, [killed.id]))
    let first = try engine.birth(after: initial, killed: review.killed, rounds: 0, sparseChoices: review.sparseChoices(in: initial))
    #expect(!first.breeders.contains(killed.id))
    #expect(first.search.lineage?.eligibleIDs.contains(killed.id) == false)
    #expect(first.search.lineage?.migrated == false)
    let inherited = PopulationReview(round: UUID(), search: first.search, previous: review)
    #expect(inherited.killed.contains(killed.id))
    #expect(inherited.events.isEmpty)
    #expect(try inherited.observations().isEmpty)
    for position in initial.members.indices where position != 0 { #expect(first.search.members[position] == initial.members[position]) }

    var allRejected = PopulationReview(round: UUID(), search: initial, previous: nil)
    for member in initial.members { try allRejected.apply(.init(.reject, [member.id])) }
    let migration = try engine.birth(after: initial, killed: allRejected.killed, rounds: 1,
      sparseChoices: allRejected.sparseChoices(in: initial))
    let state = try #require(migration.search.lineage)
    #expect(migration.breeders.isEmpty)
    #expect(state.migrated)
    #expect(state.slot == 0)
    #expect(state.reserve == [initial.members[0]])
    #expect(state.sparseChoices == 0)
    #expect(state.anchors.first == migration.search.steps[0][0])
    #expect(state.anchors.contains(initial.members[0]))
    #expect(Set(state.eligibleIDs) == Set([migration.search.members[0].id]))
    for step in migration.search.steps {
      #expect(step[0].lines != initial.members[0].lines)
      for position in initial.members.indices where position != 0 { #expect(step[position] == initial.members[position]) }
    }
    let next = try engine.birth(after: migration.search, killed: allRejected.killed, rounds: 0, sparseChoices: 0)
    #expect(next.breeders == [migration.search.members[0].id])
    #expect(next.search.lineage?.migrated == false)
    #expect(next.search.lineage?.eligibleIDs.count == 2)
  }

  private func withSparseCount(_ search: PopulationSearch, _ count: Int) -> PopulationSearch {
    var result = search
    let existing = search.lineage
    result.lineage = .init(slot: existing?.slot ?? -1, anchors: existing?.anchors ?? search.steps[0],
      eligibleIDs: existing?.eligibleIDs ?? search.population.map(\.id), migrated: false,
      sparseChoices: count, reserve: existing?.reserve ?? [])
    return result
  }

  @Test("Only repeated material human comparisons or broad explicit rejection permit a lighter baseline")
  func explicitSparseEvidence() throws {
    let index = try fixture()
    var engine = PortraitEvolution(index: index, seed: 921)
    var search = try engine.start(study: .styles)
    for _ in 0..<8 { search = try engine.birth(after: search, killed: [], rounds: 0, sparseChoices: 0).search }
    let ordered = search.population.sorted { $0.lines.count < $1.lines.count }
    let light = Array(ordered.prefix(3)), heavy = Array(ordered.suffix(3))
    try #require(light.count == 3 && heavy.count == 3)
    try #require(Double(light[2].lines.count) <= 0.9 * Double(heavy[0].lines.count))
    var count = 0
    for turn in 0..<3 {
      search = withSparseCount(search, count)
      var review = PopulationReview(round: UUID(), search: search, previous: nil)
      try review.apply(.init(.preferFirst, [light[turn].id, heavy[turn].id]), in: search)
      #expect(try review.observations().count == 1)
      // Repeating the same click inside one turn does not add another vote
      // toward the structural-baseline threshold.
      try review.apply(.init(.preferFirst, [light[turn].id, heavy[turn].id]), in: search)
      count = review.sparseChoices(in: search)
      #expect(count == turn + 1)
      #expect(try review.observations().count == 1)
    }
    let founderIDs = Set(search.steps[0].filter { $0.parents.isEmpty }.map(\.id))
    let originalRoots = Set((search.lineage?.anchors ?? []).map(\.id)).union(founderIDs)
    // Killing roots leaves actual descendants as the only breeders. The
    // three explicit reviewed turns, rather than their automatic survival,
    // authorize those selected descendants as new fixed references.
    let reset = try engine.birth(after: search, killed: originalRoots, rounds: 0, sparseChoices: count)
    #expect(reset.search.lineage?.sparseChoices == 0)
    let child = reset.search.members[try #require(reset.search.lineage?.slot)]
    #expect(Set(child.anchorIDs ?? []).isSubset(of: Set(reset.breeders)))
    #expect(!Set(child.anchorIDs ?? []).isEmpty)
    #expect(Set(reset.breeders).isDisjoint(with: originalRoots))

    let pending = withSparseCount(search, 2)
    var conflict = PopulationReview(round: UUID(), search: pending, previous: nil)
    try conflict.apply(.init(.preferFirst, [heavy[0].id, light[0].id]), in: pending)
    #expect(conflict.sparseChoices(in: pending) == 0)
    var positive = PopulationReview(round: UUID(), search: pending, previous: nil)
    for member in light { try positive.apply(.init(.parent, [member.id]), in: pending) }
    #expect(positive.sparseChoices(in: pending) == 2)
    var skipped = PopulationReview(round: UUID(), search: pending, previous: nil)
    try skipped.apply(.init(.skip, [light[0].id, heavy[0].id]), in: pending)
    #expect(skipped.sparseChoices(in: pending) == 2)

    // Explicitly rejecting every heavier specimen leaves only the reviewed
    // lighter subset; a single isolated dislike supplies no such evidence.
    let smallPanel = light + heavy
    let smallSearch = withSparseCount(.init(seed: 1, study: .styles, steps: [smallPanel]), 2)
    var rejection = PopulationReview(round: UUID(), search: smallSearch, previous: nil)
    try rejection.apply(.init(.reject, [heavy[0].id]))
    #expect(rejection.sparseChoices(in: smallSearch) == 2)
    for member in heavy.dropFirst() { try rejection.apply(.init(.reject, [member.id])) }
    #expect(rejection.sparseChoices(in: smallSearch) == 3)
  }
}
