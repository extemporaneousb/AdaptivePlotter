import Foundation
@testable import PortraitArtists
import Testing

@Suite("Population selection diversity")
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

  @Test("All six choices actually contribute before automatic selection")
  func ancestry() throws {
    let index = try fixture()
    var engine = PortraitEvolution(index: index, seed: 97)
    let parents = try engine.start(study: .styles).members
    #expect(parents.count == 6)
    #expect(parents.prefix(5).map(\.name) == PopulationArtist.allCases.prefix(5).map(\.title))
    let children = try engine.evolve(parents: parents, rounds: 1)
    #expect(children.members.first?.lines == parents.first?.lines)
    for parent in parents {
      let descendants = children.steps[0].filter { $0.parents.contains(parent.id) }
      #expect(!descendants.isEmpty)
      let lines = Set(parent.lines)
      #expect(descendants.allSatisfy { !lines.isDisjoint(with: $0.lines) })
    }
  }

  @Test("A crop entirely in one cheek can still mutate")
  func regionOnly() throws {
    let index = try fixture(face: CGRect(x: -3, y: -10, width: 20, height: 20))
    #expect(index.lines.allSatisfy { $0.mark.region == .face })
    var engine = PortraitEvolution(index: index, seed: 73)
    let panel = try engine.start(study: .styles)
    let parent = try #require(panel.members.first { $0.metrics.family == .stipple })
    let children = try engine.evolve(parents: [parent])
    #expect(Set(children.members.map(\.lines)).count == 6)
  }

  @Test("Later artists get a turn in matched feature comparisons")
  func comparisons() throws {
    let index = try fixture()
    var first = Set<String>()
    for seed in 0..<12 {
      var engine = PortraitEvolution(index: index, seed: UInt64(seed))
      let panel = try engine.start(study: .accents)
      let title = try #require(panel.members.first?.name.components(separatedBy: " · ").first)
      first.insert(title)
    }
    #expect(first.contains(PopulationArtist.facets.title))
    #expect(first.count > 1)
  }
}
