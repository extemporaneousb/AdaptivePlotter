import Foundation
import PortraitArtists
import Testing

@Suite("Population artist layers")
struct PopulationMarkTests {
  private func sample(size: Int = 96, value: (Int, Int) -> Double) -> PortraitRaster {
    let values = (0..<(size * size)).map { value($0 % size, $0 / size) }
    return PortraitRaster(width: size, height: size, luminance: values, provenance: "test",
      analysisSummary: "Synthetic", faceBounds: CGRect(x: 0.18, y: 0.15, width: 0.64, height: 0.7))
  }

  private var fixture: PortraitRaster {
    sample { x, y in
      let d = hypot(Double(x) - 48, Double(y) - 48)
      if d > 42 { return 1 }
      if abs(d - 33) < 2 || (28...33).contains(y) && (24...72).contains(x) { return 0.04 }
      return 0.22 + Double(x) * 0.005
    }
  }

  @Test("Independent mark grammars share a normalized, ranked, replayable crop")
  func geometry() throws {
    let bank = try PopulationMarkBank(raster: fixture)
    #expect(Set(bank.layers.keys) == Set(PopulationArtist.allCases))
    for artist in PopulationArtist.allCases {
      let marks = try #require(bank.layers[artist])
      #expect(!marks.isEmpty)
      #expect(marks.allSatisfy {
        $0.length.isFinite && $0.length > 0 && (0...1).contains($0.salience) && $0.points.count >= 2
          && $0.points.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) }
      })
      for group in Dictionary(grouping: marks, by: \.region).values {
        let ranks = group.map(\.rank).sorted()
        #expect(ranks == group.indices.map { Double($0) / Double(group.count) })
      }
    }
    let dots = try #require(bank.layers[.stipple])
    #expect(Set(dots.map(\.region)) == Set(PopulationRegion.allCases))
    #expect(dots.allSatisfy { $0.points.count == 2 && $0.length < 0.005 })
    let hatch = try #require(bank.layers[.hatch])
    #expect(hatch.allSatisfy { $0.points.count == 2 })
    #expect(hatch.contains { $0.length > 0.08 })
    #expect(bank.layers[.ribbon]?.contains(where: { $0.points.count > 20 }) == true)
    #expect(bank.layers[.facets]?.contains(where: { $0.points.first == $0.points.last }) == true)

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let bytes = try encoder.encode(bank)
    let repeated = try PopulationMarkBank(raster: fixture)
    #expect(try encoder.encode(repeated) == bytes)
    let restored = try JSONDecoder().decode(PopulationMarkBank.self, from: bytes)
    #expect(restored.layers == bank.layers)
  }

  @Test("Stippling spends marks on dark evidence and avoids white page and collapsed dots")
  func toneResponse() throws {
    let raster = sample { x, _ in x < 32 ? 0 : x < 64 ? 0.65 : 1 }
    let bank = try PopulationMarkBank(raster: raster)
    let dots = try #require(bank.layers[.stipple])
    let centers = dots.map { ($0.points[0].x + $0.points[1].x) * 0.5 }
    let dark = centers.filter { $0 < 0.32 }.count
    let light = centers.filter { (0.36...0.65).contains($0) }.count
    #expect(dark > max(100, 4 * light))
    #expect(centers.allSatisfy { $0 < 0.69 })
    #expect(dots.allSatisfy { $0.points[0] != $0.points[1] })
  }

  @Test("Face classification alone never draws a prior into empty paper")
  func zeroSignal() throws {
    let blank = try PopulationMarkBank(raster: sample { _, _ in 1 })
    #expect(blank.layers.values.allSatisfy { $0.isEmpty })
    let uniform = try PopulationMarkBank(raster: sample { _, _ in 0.12 })
    #expect(uniform.layers[.flow]?.isEmpty == true)
    #expect(uniform.layers[.facets]?.isEmpty == true)
    let invalid = sample { _, _ in Double.nan }
    #expect(throws: PortraitDrawingError.self) { try PopulationMarkBank(raster: invalid) }
  }

  @Test("Older banks can contain fewer artists, never duplicate layers")
  func historicalSubset() throws {
    let prior = Data(#"[{"artist":"flow","marks":[]}]"#.utf8)
    let bank = try JSONDecoder().decode(PopulationMarkBank.self, from: prior)
    #expect(Set(bank.layers.keys) == [.flow])
    let repeated = Data(#"[{"artist":"flow","marks":[]},{"artist":"flow","marks":[]}]"#.utf8)
    #expect(throws: PortraitDrawingError.self) {
      try JSONDecoder().decode(PopulationMarkBank.self, from: repeated)
    }
  }
}
