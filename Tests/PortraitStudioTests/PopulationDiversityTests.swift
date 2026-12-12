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

  @Test("Single-parent support stays closed through all automatic rounds", arguments: [17, 73, 97])
  func selectedSupport(seed: Int) throws {
    let index = try fixture()
    var engine = PortraitEvolution(index: index, seed: UInt64(seed))
    let parent = try #require(engine.start(study: .styles).members.first)
    let allowed = Set(parent.lines)
    let children = try engine.evolve(parents: [parent], rounds: 5)
    #expect(children.steps.count == 6)
    var previous = [parent.id: parent]
    for step in children.steps {
      #expect(step.first?.lines == parent.lines)
      #expect(Set(step.map(\.lines)).count == step.count)
      for child in step {
        #expect(Set(child.lines).isSubset(of: allowed))
        #expect(child.parents.count == 1)
        let source = try #require(previous[child.parents[0]])
        #expect(Set(child.lines).isSubset(of: Set(source.lines)))
      }
      // The protected specimen persists by identity; it still references the
      // original selected occurrence, rather than inventing a self-parent.
      previous.merge(Dictionary(uniqueKeysWithValues: step.map { ($0.id, $0) })) { _, new in new }
    }
  }

  @Test("Multiple selections contribute real lines and never admit foreign support")
  func ancestry() throws {
    let index = try fixture()
    var engine = PortraitEvolution(index: index, seed: 97)
    let parents = Array(try engine.start(study: .styles).members.prefix(3))
    let allowed = Set(parents.flatMap(\.lines))
    let children = try engine.evolve(parents: parents, rounds: 3)
    var known = Dictionary(uniqueKeysWithValues: parents.map { ($0.id, $0) })
    for parent in parents {
      #expect(children.steps[0].contains { $0.parents.contains(parent.id) && !Set($0.lines).isDisjoint(with: parent.lines) })
    }
    for step in children.steps {
      #expect(Set(step.map(\.lines)).count == step.count)
      for child in step {
        let sources = try child.parents.map { try #require(known[$0]) }
        #expect(!sources.isEmpty)
        #expect(Set(child.lines).isSubset(of: allowed))
        #expect(Set(child.lines).isSubset(of: Set(sources.flatMap(\.lines))))
        #expect(sources.allSatisfy { !Set(child.lines).isDisjoint(with: $0.lines) })
        #expect(index.compatible(child.lines) == child.lines)
      }
      known.merge(Dictionary(uniqueKeysWithValues: step.map { ($0.id, $0) })) { _, new in new }
    }
  }

  @Test("Sparse parents return the feasible distinct panel and refuse a no-op")
  func sparseSupport() throws {
    let index = try fixture()
    var engine = PortraitEvolution(index: index, seed: 73)
    let source = try #require(engine.start(study: .styles).members.first { $0.lines.count >= 2 })
    let ids = Array(source.lines.prefix(2))
    let parent = PopulationMember(id: UUID(), name: "Sparse", lines: ids, parents: [], metrics: index.evaluate(ids))
    let children = try engine.evolve(parents: [parent])
    #expect(children.members.count == 3)
    #expect(Set(children.members.map(\.lines)) == Set([ids, [ids[0]], [ids[1]]]))
    let one = PopulationMember(id: UUID(), name: "One", lines: [ids[0]], parents: [], metrics: index.evaluate([ids[0]]))
    do {
      _ = try engine.evolve(parents: [one])
      Issue.record("A one-line parent must report no variation")
    } catch PopulationError.noVariation {
      // Expected: the only nonempty phenotype is the selected reference.
    }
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
    let parent = try #require(engine.start(study: .styles).members.first { $0.lines.count >= 6 })
    let children = try engine.evolve(parents: [parent])
    #expect(children.members.count == 6)
    #expect(children.members.allSatisfy { Set($0.lines).isSubset(of: Set(parent.lines)) })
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
    let evolved = try engine.evolve(parents: [parent], rounds: 3)
    for step in panel.steps.dropFirst() {
      let coverage = step.map(\.metrics.coverage)
      #expect(coverage == coverage.sorted())
    }
    let anchors = index.featureAnchors(parent.lines)
    for step in evolved.steps.dropFirst() {
      #expect(step.first?.isReference == true)
      #expect(step.first?.lines == parent.lines)
      let coverage = step.dropFirst().map(\.metrics.coverage)
      #expect(coverage == coverage.sorted())
      for member in step where member.lines.count > anchors.count {
        #expect(anchors.isSubset(of: member.lines))
      }
    }
  }
}
