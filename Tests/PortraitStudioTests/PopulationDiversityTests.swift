import Foundation
@testable import PortraitArtists
import Testing

@Suite("Selected phenotype inheritance")
struct PopulationDiversityTests {
  private func fixture(face: CGRect = CGRect(x: 0.15, y: 0.1, width: 0.7, height: 0.8)) throws -> PopulationIndex {
    let n = 96
    var values = [Double]()
    for y in 0..<n {
      for x in 0..<n {
        let d = hypot(Double(x - 48), Double(y - 48))
        let stripe = (31...58).contains(x) && (26...34).contains(y)
        values.append(d > 42 ? 1 : stripe || abs(d - 33) < 2 ? 0.02 : 0.22 + Double(x) * 0.005)
      }
    }
    return try PortraitLinePool(raster: .init(width: n, height: n, luminance: values,
      provenance: "test", analysisSummary: "Synthetic", faceBounds: face)).indexed()
  }

  private func genes(_ ids: [Int], in index: PopulationIndex) -> Set<Int> {
    Set(ids.map { index.lines[$0].artist == .continuation ? (index.alternatives[$0] ?? $0) : $0 })
  }

  private func traceable(_ id: Int, to roots: [PopulationMember], in index: PopulationIndex) -> Bool {
    let line = index.lines[id]
    return roots.contains { root in
      if genes(root.lines, in: index).contains(genes([id], in: index).first!) { return true }
      let occupied = Set(root.lines.flatMap { index.lines[$0].footprint.map(\.cell) })
      return root.lines.contains { original in
        let source = index.lines[original]
        return source.artist.family == line.artist.family && source.mark.region == line.mark.region
          && abs(source.tile % 12 - line.tile % 12) + abs(source.tile / 12 - line.tile / 12) <= 1
          && !Set(line.footprint.map(\.cell)).isDisjoint(with: occupied)
      }
    }
  }

  @Test("Single-parent geometry and local same-artist evidence stay traceable through all rounds", arguments: [17, 73, 97])
  func selectedSupport(seed: Int) throws {
    let index = try fixture()
    var engine = PortraitEvolution(index: index, seed: UInt64(seed))
    let panel = try engine.start(study: .styles).members
    let parent = try #require(panel.first), slot = panel.count - 1
    let children = try engine.evolve(parents: [parent], rounds: 5, incumbents: panel, slot: slot, anchors: [parent])
    #expect(children.steps.count == 6)
    var known = Dictionary(uniqueKeysWithValues: panel.map { ($0.id, $0) })
    let fixedFeatures = genes(Array(index.featureAnchors(parent.lines)), in: index)
    for step in children.steps {
      for i in step.indices where i != slot { #expect(step[i] == panel[i]) }
      #expect(Set(step.map(\.lines)).count == step.count)
      let child = step[slot]
      #expect(child.lines != parent.lines)
      #expect(child.lines.allSatisfy { traceable($0, to: [parent], in: index) })
      #expect(!child.parents.isEmpty)
      for id in child.parents {
        let source = try #require(known[id])
        #expect(!genes(child.lines, in: index).isDisjoint(with: genes(source.lines, in: index)))
      }
      #expect(fixedFeatures.isSubset(of: genes(child.lines, in: index)))
      assertHealthy(child, roots: [parent], in: index)
      _ = try index.checkedPaths(for: child)
      known[child.id] = child
    }
  }

  @Test("Multiple selected sources provide authentic ancestry and no foreign mark vocabulary")
  func ancestry() throws {
    let index = try fixture()
    var engine = PortraitEvolution(index: index, seed: 97)
    let panel = try engine.start(study: .styles).members
    let parents = Array(panel.prefix(3)), slot = panel.count - 1
    let children = try engine.evolve(parents: parents, rounds: 3, incumbents: panel, slot: slot, anchors: parents)
    var known = Dictionary(uniqueKeysWithValues: panel.map { ($0.id, $0) })
    #expect(!Set(children.steps[0][slot].parents).isDisjoint(with: parents.map(\.id)))
    for step in children.steps {
      for i in step.indices where i != slot { #expect(step[i] == panel[i]) }
      let child = step[slot]
      let sources = try child.parents.map { try #require(known[$0]) }
      #expect(!sources.isEmpty)
      #expect(child.lines.allSatisfy { traceable($0, to: parents, in: index) })
      #expect(sources.allSatisfy { !genes(child.lines, in: index).isDisjoint(with: genes($0.lines, in: index)) })
      #expect(index.compatible(child.lines) == child.lines)
      assertHealthy(child, roots: parents, in: index)
      _ = try index.checkedPaths(for: child)
      known[child.id] = child
    }
  }

  @Test("Sparse parents explore distinct continuations of observed ridges")
  func sparseSupport() throws {
    // Two known measured ridges avoid depending on the incidental endpoints
    // the full Flow detector chooses on a closed circle.
    struct Layer: Codable { let artist: PopulationArtist; let marks: [PopulationMark] }
    struct Pool: Encodable {
      let raster: PortraitRaster
      let bank: [Layer]
      let order: [PopulationArtist] = [.flow, .continuation]
      let fieldWidth = 0.4
    }
    let w = 128, h = 96
    var luma = [Double](repeating: 1, count: w * h)
    var marks = [PopulationMark]()
    for y in [32, 64] {
      for row in (y - 4)...(y + 4) {
        let shade = 1 - 0.9 * exp(-0.5 * pow(Double(row - y) / 0.65, 2))
        for x in 28...110 { luma[row * w + x] = shade }
      }
      let points = [28, 48, 68].map { CGPoint(x: Double($0) / 127, y: Double(y) / 95) }
      marks.append(.init(points: points, region: .features, salience: 0.9, length: 40.0 / 127, rank: 0.1))
    }
    let raster = PortraitRaster(width: w, height: h, luminance: luma,
      provenance: "two-ridges", analysisSummary: "Two ridge endpoints")
    let field = try PopulationMarkField(raster, traceFlow: false)
    let extended = try field.continuations(of: marks, aspect: Double(w) / Double(h), width: 0.4).map {
      var mark = $0.mark
      mark.continuationOf = $0.source
      return mark
    }
    try #require(extended.count == 2)
    let layers = [Layer(artist: .flow, marks: marks), Layer(artist: .continuation, marks: extended)]
    let data = try JSONEncoder().encode(Pool(raster: raster, bank: layers))
    let index = try JSONDecoder().decode(PortraitLinePool.self, from: data).indexed()
    let ids = [0, 1]
    let parent = PopulationMember(id: UUID(), name: "Sparse", lines: ids, parents: [], metrics: index.evaluate(ids))
    var phenotypes = Set<[Int]>()
    for seed in 73..<81 {
      var engine = PortraitEvolution(index: index, seed: UInt64(seed))
      let result = try engine.evolve(parents: [parent], incumbents: [parent], anchors: [parent])
      let child = result.members[0]
      #expect(child.lines != parent.lines)
      #expect(child.parents == [parent.id])
      #expect(child.lines.allSatisfy { traceable($0, to: [parent], in: index) })
      assertHealthy(child, roots: [parent], in: index)
      _ = try index.checkedPaths(for: child)
      phenotypes.insert(child.lines)
    }
    #expect(phenotypes.count >= 2)
  }

  @Test("Protected shortest feature refuses an exhausted singleton")
  func exhaustedSupport() throws {
    let index = try fixture()
    let id = try #require(index.lines.indices.filter {
      index.lines[$0].mark.region == .features && index.lines[$0].artist != .flow && index.lines[$0].artist != .continuation
    }.min { index.lines[$0].length < index.lines[$1].length })
    let one = PopulationMember(id: UUID(), name: "One", lines: [id], parents: [], metrics: index.evaluate([id]))
    var engine = PortraitEvolution(index: index, seed: 73)
    do {
      _ = try engine.evolve(parents: [one], incumbents: [one], anchors: [one])
      Issue.record("Protected shortest feature has no admissible additional ink or continuation")
    } catch PopulationError.noVariation {}
  }

  @Test("A trained comparative utility owns survival scoring rather than a bounded correction")
  func learnedScoring() throws {
    let preferred = PopulationMetrics(family: .flow, salience: 0, coverage: 0, featureCoverage: 0,
      faceInk: 0, crowding: 0, ink: 1, lifts: 1, shares: [:])
    let proxyWinner = PopulationMetrics(family: .flow, salience: 1, coverage: 1, featureCoverage: 1,
      faceInk: 0, crowding: 0, ink: 1, lifts: 1, shares: [:])
    let learned = try PortraitPreference([.init(positive: ["coverage": 0], negative: ["coverage": 1])])
    #expect(preferred.score < proxyWinner.score)
    #expect(learned.isTrained)
    #expect(learned.selectionScore(preferred) > learned.selectionScore(proxyWinner))
    let empty = try PortraitPreference([])
    #expect(!empty.isTrained)
    #expect(empty.selectionScore(proxyWinner) == proxyWinner.score)
  }

  @Test("A crop entirely in one cheek still varies selected geometry")
  func regionOnly() throws {
    let index = try fixture(face: CGRect(x: -3, y: -10, width: 20, height: 20))
    #expect(index.lines.allSatisfy { $0.mark.region == .face })
    var engine = PortraitEvolution(index: index, seed: 73)
    let panel = try engine.start(study: .styles).members
    let parent = try #require(panel.first { $0.lines.count >= 6 })
    let children = try engine.evolve(parents: [parent], incumbents: panel, slot: panel.count - 1, anchors: [parent])
    let child = children.members[panel.count - 1]
    #expect(child.lines != parent.lines)
    #expect(child.lines.allSatisfy { traceable($0, to: [parent], in: index) })
    #expect(child.lines.allSatisfy { index.lines[$0].mark.region == .face })
    assertHealthy(child, roots: [parent], in: index)

  }
}

extension PopulationDiversityTests {
  @Test("Scored survival follows learned utility and preserves the exact human reference")
  func scoredSurvival() throws {
    let index = try fixture()
    let preference = try PortraitPreference([.init(negative: ["coverage": 1])])
    var engine = PortraitEvolution(index: index, seed: 809, preference: preference)
    let panel = try engine.start(study: .styles, rounds: 2)
    let parent = try #require(panel.members.first { $0.lines.count >= 10 })
    let slot = panel.members.count - 1
    let evolved = try engine.evolve(parents: [parent], rounds: 3, incumbents: panel.members, slot: slot, anchors: [parent])
    for step in panel.steps.dropFirst() {
      #expect(step.map(\.name) == panel.steps[0].map(\.name))
      for (root, member) in zip(panel.steps[0], step) {
        assertHealthy(member, roots: [root], in: index)
        #expect(member.lines.allSatisfy { traceable($0, to: [root], in: index) })
      }
    }
    let anchors = genes(Array(index.featureAnchors(parent.lines)), in: index)
    for (previous, step) in zip(evolved.steps, evolved.steps.dropFirst()) {
      for i in step.indices where i != slot { #expect(step[i] == panel.members[i]) }
      let before = previous[slot], member = step[slot]
      #expect(preference.selectionScore(member.metrics) >= preference.selectionScore(before.metrics))
      #expect(anchors.isSubset(of: genes(member.lines, in: index)))
      assertHealthy(member, roots: [parent], in: index)
    }

  }
}


extension PopulationDiversityTests {
  private func occupied(_ member: PopulationMember, in index: PopulationIndex, features: Bool = false) -> Set<Int> {
    Set(member.lines.filter { !features || index.lines[$0].mark.region == .features }
      .flatMap { index.lines[$0].footprint.map(\.cell) })
  }

  private func assertHealthy(_ child: PopulationMember, roots: [PopulationMember], in index: PopulationIndex) {
    #expect(roots.contains { root in
      child.lines.count >= max(1, min(root.lines.count - 1, Int(ceil(Double(root.lines.count) * 0.8))))
        && child.lines.count <= max(root.lines.count + 1, Int(ceil(Double(root.lines.count) * 1.25)))
        && child.metrics.ink >= root.metrics.ink * 0.8
        && child.metrics.ink <= root.metrics.ink * 1.25
        && occupied(child, in: index).intersection(occupied(root, in: index)).count
          >= Int(ceil(Double(occupied(root, in: index).count) * 0.85))
        && occupied(child, in: index, features: true).intersection(occupied(root, in: index, features: true)).count
          >= Int(ceil(Double(occupied(root, in: index, features: true).count) * 0.9))
    })
  }

  @Test("Every slot search step preserves all other incumbents exactly")
  func orderedSlot() throws {
    let index = try fixture()
    var engine = PortraitEvolution(index: index, seed: 821)
    let panel = try engine.start(study: .styles).members
    let parent = try #require(panel.first { $0.lines.count >= 8 })
    let slot = panel.count - 1
    let search = try engine.evolve(parents: [parent], rounds: 5, incumbents: panel, slot: slot, anchors: [parent])
    #expect(search.steps.count == 6)
    #expect(search.steps[0][slot].lines != panel[slot].lines)
    #expect(search.steps[0][slot].lines != parent.lines)
    for step in search.steps {
      #expect(step.count == panel.count)
      #expect(Set(step.map(\.lines)).count == step.count)
      for i in step.indices where i != slot { #expect(step[i] == panel[i]) }
      _ = try index.checkedPaths(for: step[slot])
      assertHealthy(step[slot], roots: [parent], in: index)
    }
    // An unrelated incumbent's metrics cannot influence candidate ranking.
    var changed = panel
    let other = (slot + 1) % panel.count
    let old = changed[other]
    changed[other] = .init(id: old.id, name: "Unselected", lines: old.lines, parents: old.parents,
      metrics: .init(family: old.metrics.family, salience: -100, coverage: -100, featureCoverage: -100,
        faceInk: 100, crowding: 100, ink: old.metrics.ink, lifts: old.lines.count, shares: [:]))
    var repeatEngine = PortraitEvolution(index: index, seed: 821)
    // start consumes the same random stream as the first engine.
    _ = try repeatEngine.start(study: .styles)
    let repeatSearch = try repeatEngine.evolve(parents: [parent], rounds: 5, incumbents: changed, slot: slot, anchors: [parent])
    #expect(search.steps.map { $0[slot].lines } == repeatSearch.steps.map { $0[slot].lines })
  }

  @Test("Repeated negative-coverage selection stays within fixed root bounds", arguments: [false, true])
  func repeatedSlot(multiple: Bool) throws {
    let index = try fixture()
    let preference = try PortraitPreference([.init(negative: ["coverage": 1, "features": 1, "lifts": 1])])
    var initialEngine = PortraitEvolution(index: index, seed: 73)
    var panel = try initialEngine.start(study: .styles).members
    let roots = Array(panel.filter { $0.lines.count >= 8 }.prefix(multiple ? 2 : 1))
    #expect(roots.count == (multiple ? 2 : 1))
    var selected = roots
    var successful = 0
    for tick in 0..<100 {
      var engine = PortraitEvolution(index: index, seed: UInt64(1000 + tick), preference: preference)
      let slot = tick % panel.count
      let before = panel
      do {
        let result = try engine.evolve(parents: selected, rounds: tick < 50 ? 2 : 0,
          incumbents: panel, slot: slot, anchors: roots)
        for step in result.steps {
          for i in step.indices where i != slot { #expect(step[i] == before[i]) }
          assertHealthy(step[slot], roots: roots, in: index)
          _ = try index.checkedPaths(for: step[slot])
          // A recruited mark must be traceable to a selected fixed root's
          // artist, anatomical region and nearby occupied footprint.
          for id in step[slot].lines {
            let line = index.lines[id]
            #expect(roots.contains { root in
              root.lines.contains(id) || root.lines.contains { original in
                let source = index.lines[original]
                return source.artist.family == line.artist.family && source.mark.region == line.mark.region
                  && abs(source.tile % 12 - line.tile % 12) + abs(source.tile / 12 - line.tile / 12) <= 1
                  && !Set(line.footprint.map(\.cell)).isDisjoint(with: occupied(root, in: index))
              }
            })
          }
        }
        panel = result.members
        selected = multiple ? [panel[slot], roots[1]] : [panel[slot]]
        successful += 1
      } catch PopulationError.noVariation {
        // Distinct-or-stop is an explicit feasible-space result, never a
        // fresh ID attached to identical geometry or a weakening of roots.
        break
      }
    }
    #expect(successful >= 50)
  }

  @Test("A genuine cross transmits exclusive compatible geometry from both selected sources")
  func slotCross() throws {
    let index = try fixture()
    var engine = PortraitEvolution(index: index, seed: 97)
    let source = try #require(engine.start(study: .styles).members.first { $0.lines.count >= 15 })
    let half = source.lines.count / 2
    let aLines = source.lines.enumerated().filter { $0.offset != half }.map(\.element)
    let bLines = source.lines.enumerated().filter { $0.offset != half + 1 }.map(\.element)
    let a = PopulationMember(id: UUID(), name: "A", lines: aLines, parents: [], metrics: index.evaluate(aLines))
    let b = PopulationMember(id: UUID(), name: "B", lines: bLines, parents: [], metrics: index.evaluate(bLines))
    let result = try engine.evolve(parents: [a, b], incumbents: [a, b], slot: 0, anchors: [a, b])
    let child = result.members[0]
    #expect(genes(child.lines, in: index).contains(source.lines[half]))
    #expect(genes(child.lines, in: index).contains(source.lines[half + 1]))
    #expect(Set(child.parents) == Set([a.id, b.id]))
  }

  @Test("Scored founders keep independent named family lineages")
  func founderDiversity() throws {
    let index = try fixture()
    let preference = try PortraitPreference([.init(negative: ["coverage": 1, "lifts": 1])])
    var engine = PortraitEvolution(index: index, seed: 97, preference: preference)
    let result = try engine.start(study: .styles, rounds: 5)
    let founders = result.steps[0]
    #expect(Set(result.members.map(\.lines)).count == founders.count)
    #expect(Set(result.members.map(\.metrics.family)).count >= 2)
    for step in result.steps.dropFirst() {
      for (founder, member) in zip(founders, step) {
        #expect(member.name == founder.name)
        assertHealthy(member, roots: [founder], in: index)
        #expect(Set(member.lines.map { index.lines[$0].artist.family }).isSubset(of:
          Set(founder.lines.map { index.lines[$0].artist.family })))
      }
    }
  }

  @Test("Slot reproduction reports exhausted geometry and never silently resets recorded roots")
  func slotExhaustion() throws {
    let index = try fixture()
    let id = try #require(index.lines.indices.filter {
      index.lines[$0].mark.region == .features && index.lines[$0].artist != .flow && index.lines[$0].artist != .continuation
    }.min { index.lines[$0].length < index.lines[$1].length })
    var member = PopulationMember(id: UUID(), name: "One feature", lines: [id], parents: [], metrics: index.evaluate([id]))
    var engine = PortraitEvolution(index: index, seed: 73)
    do {
      _ = try engine.evolve(parents: [member], incumbents: [member], anchors: [member])
      Issue.record("Protected singleton has no admissible distinct phenotype")
    } catch PopulationError.noVariation {}
    member.anchorIDs = [UUID()]
    do {
      _ = try engine.evolve(parents: [member], incumbents: [member])
      Issue.record("A missing immutable root must not silently reset structural bounds")
    } catch PopulationError.invalidHistory {}
  }

  @Test("Migration replaces one slot and persists its new fixed root")
  func migration() throws {
    let index = try fixture()
    var engine = PortraitEvolution(index: index, seed: 97)
    let panel = try engine.start(study: .styles).members
    let result = try engine.migrate(incumbents: panel, slot: 2, rounds: 3)
    let root = result.steps[0][2]
    #expect(root.anchorIDs == [root.id])
    #expect(!panel.contains { $0.lines == root.lines })
    for step in result.steps {
      for i in step.indices where i != 2 { #expect(step[i] == panel[i]) }
      assertHealthy(step[2], roots: [root], in: index)
    }
  }
}


extension PopulationDiversityTests {
  private func comparisonMember(_ id: Int, coverage: Double = 0.5, contrast: Double = 0) -> PopulationMember {
    .init(id: UUID(), name: "Question \(id)", lines: [id], parents: [],
      metrics: .init(family: .flow, salience: 0.5, coverage: coverage, featureCoverage: 0.5,
        faceInk: 0, crowding: 0, ink: 1, lifts: 1, shares: ["contrast": contrast]))
  }

  @Test("Within-style questions prefer close stroke counts and fall back without repeating")
  func matchedComparison() {
    func member(_ count: Int, _ artist: PopulationArtist) -> PopulationMember {
      .init(id: UUID(), name: artist.title, lines: Array(0..<count), parents: [],
        metrics: .init(family: artist, salience: 0.5, coverage: 0.5, featureCoverage: 0.5,
          faceInk: 0, crowding: 0, ink: 1, lifts: count, shares: [:]))
    }
    let a = member(100, .flow), b = member(110, .flow)
    let c = member(101, .sketch), d = member(125, .flow)
    let roster = [a, b, c, d], match = Set([a.id, b.id])
    for seed in 0..<8 {
      let next = PopulationComparison.pair(from: roster, excluding: [], preference: nil, seed: UInt64(seed), seekMatch: true)
      #expect(Set(next.map(\.id)) == match)
      let fallback = PopulationComparison.pair(from: roster, excluding: [match], preference: nil, seed: UInt64(seed), seekMatch: true)
      #expect(fallback.count == 2)
      #expect(Set(fallback.map(\.id)) != match)
    }
  }

  @Test("A/B questions exhaust all distinct live phenotype pairs without repeating")
  func comparisonExhaustion() throws {
    let members = (0..<8).map { comparisonMember($0, contrast: Double($0) / 8) }
    var seen = Set<Set<UUID>>()
    var exposure = Set<UUID>()
    var directions = Set<Bool>()
    for seed in 0..<28 {
      let pair = PopulationComparison.pair(from: members, excluding: seen, preference: nil, seed: UInt64(seed))
      #expect(pair.count == 2)
      guard pair.count == 2 else { return }
      #expect(pair[0].lines != pair[1].lines)
      let ids = Set(pair.map(\.id))
      #expect(!seen.contains(ids))
      seen.insert(ids)
      exposure.formUnion(ids)
      directions.insert(pair[0].lines[0] < pair[1].lines[0])
    }
    #expect(exposure == Set(members.map(\.id)))
    #expect(directions.count == 2)
    #expect(PopulationComparison.pair(from: members, excluding: seen, preference: nil, seed: 100).isEmpty)
    let newer = members + [comparisonMember(100)]
    #expect(PopulationComparison.pair(from: newer, excluding: seen, preference: nil, seed: 100).contains { $0.lines == [100] })
  }

  @Test("A/B aliases of the same ink cannot repeat an answered question")
  func comparisonAliases() {
    let a = comparisonMember(0), b = comparisonMember(1)
    let alias = PopulationMember(id: UUID(), name: "Same ink", lines: a.lines, parents: [a.id], metrics: a.metrics)
    let seen: Set<Set<UUID>> = [Set([alias.id, b.id])]
    #expect(PopulationComparison.pair(from: [a, b, alias], excluding: seen, preference: nil, seed: 73).isEmpty)
    #expect(PopulationComparison.pair(from: [a, alias], excluding: [], preference: nil, seed: 73).isEmpty)
  }

  @Test("A/B sampler is reproducible, favors uncertain utility, and explores diversity")
  func comparisonInformation() throws {
    let members = [comparisonMember(0, coverage: 0, contrast: 0),
      comparisonMember(1, coverage: 0.02, contrast: 1), comparisonMember(2, coverage: 10, contrast: 0.5)]
    let preference = try PortraitPreference([.init(positive: ["coverage": 1])])
    var close = 0, explored = 0
    for seed in 0..<50 {
      let first = PopulationComparison.pair(from: members, excluding: [], preference: preference, seed: UInt64(seed))
      let repeated = PopulationComparison.pair(from: members, excluding: [], preference: preference, seed: UInt64(seed))
      #expect(first.map(\.id) == repeated.map(\.id))
      if Set(first.map(\.id)) == Set(members.prefix(2).map(\.id)) { close += 1 }
      else { explored += 1 }
    }
    #expect(close > 30)
    #expect(explored > 0)
  }

  @Test("A/B selection spans a large growing roster with bounded candidate sampling")
  func comparisonLargeRoster() {
    let members = (0..<1500).map { comparisonMember($0, coverage: Double($0 % 17) / 17, contrast: Double($0 % 29) / 29) }
    var seen = Set<Set<UUID>>()
    var exposure = Set<UUID>()
    for seed in 0..<20 {
      let pair = PopulationComparison.pair(from: members, excluding: seen, preference: nil, seed: UInt64(seed))
      #expect(pair.count == 2)
      #expect(Set(pair.map(\.id)).count == 2)
      seen.insert(Set(pair.map(\.id)))
      exposure.formUnion(pair.map(\.id))
    }
    #expect(exposure.count >= 25)
  }
}
