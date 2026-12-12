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

  @Test("Active portrait kernels share a normalized, ranked, replayable crop")
  func geometry() throws {
    #expect(PopulationArtist.active == [.flow, .tone, .contour, .sketch])
    let bank = try PopulationMarkBank(raster: fixture)
    #expect(Set(bank.layers.keys) == Set(PopulationArtist.active))
    for artist in PopulationArtist.active {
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
    // Different historic kernels must contribute actual different geometry.
    #expect(bank.layers[.flow] != bank.layers[.tone])
    #expect(bank.layers[.flow] != bank.layers[.sketch])
    #expect(bank.layers[.contour] != bank.layers[.sketch])
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let bytes = try encoder.encode(bank)
    let repeated = try PopulationMarkBank(raster: fixture)
    #expect(try encoder.encode(repeated) == bytes)
    let restored = try JSONDecoder().decode(PopulationMarkBank.self, from: bytes)
    #expect(restored.layers == bank.layers)
  }

  @Test("Face classification alone never draws a prior into empty paper")
  func zeroSignal() throws {
    let blank = try PopulationMarkBank(raster: sample { _, _ in 1 })
    #expect(blank.layers.values.allSatisfy { $0.isEmpty })
    let uniform = try PopulationMarkBank(raster: sample { _, _ in 0.12 })
    #expect(uniform.layers[.flow]?.isEmpty == true)
    #expect(uniform.layers[.sketch]?.isEmpty == true)
    let invalid = sample { _, _ in Double.nan }
    #expect(throws: PortraitDrawingError.self) { try PopulationMarkBank(raster: invalid) }
  }

  @Test("Retired identifiers retain exact saved paths and coding order")
  func retiredLayers() throws {
    let names = ["flow", "stipple", "hatch", "ribbon", "facets"]
    let mark = #"{"points":[[0.1,0.2],[0.4,0.2]],"region":"face","salience":0.8,"length":0.30000000000000004,"rank":0}"#
    let source = Data(("[" + names.map { "{\"artist\":\"\($0)\",\"marks\":[\(mark)]}" }.joined(separator: ",") + "]").utf8)
    let bank = try JSONDecoder().decode(PopulationMarkBank.self, from: source)
    #expect(Set(bank.layers.keys.map(\.rawValue)) == Set(names))
    let encoded = try JSONEncoder().encode(bank)
    let records = try #require(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
    #expect(records.compactMap { $0["artist"] as? String } == names)
    let restored = try JSONDecoder().decode(PopulationMarkBank.self, from: encoded)
    #expect(restored.layers == bank.layers)
    #expect(Set(PopulationArtist.active).isDisjoint(with: [.stipple, .hatch, .ribbon, .facets]))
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
