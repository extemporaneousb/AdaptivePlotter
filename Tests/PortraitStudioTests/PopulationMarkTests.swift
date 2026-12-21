import Foundation
@testable import PortraitArtists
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
    #expect(PopulationMarkSource.active == [.flow, .tone, .contour, .sketch])
    let bank = try PopulationMarkBank(raster: fixture)
    #expect(Set(bank.layers.keys) == Set(PopulationMarkSource.active))
    for artist in PopulationMarkSource.active {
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
    #expect(Set(PopulationMarkSource.active).isDisjoint(with: [.stipple, .hatch, .ribbon, .facets]))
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

  @Test("Every shipped registration appears in the linked guide and preserves its stable wire key")
  func catalog() throws {
    let guide = try PopulationMarkSource.guide()
    #expect(guide.components(separatedBy: "\n## ").count == PopulationMarkSource.catalog.count + 1)
    for artist in PopulationMarkSource.allCases {
      let key = try JSONEncoder().encode(artist)
      #expect(try JSONDecoder().decode(String.self, from: key) == artist.rawValue)
      #expect(try JSONDecoder().decode(PopulationMarkSource.self, from: key) == artist)
      #expect(guide.contains("## \(artist.title)\n") == PopulationMarkSource.catalog.contains(artist))
    }
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(PopulationMarkSource.self, from: Data(#""unknown-artist""#.utf8))
    }
  }

  @Test("The registry preserves every archived key, study composition and derivation order")
  func registeredSources() throws {
    try StudioArtists.validateComponents()
    #expect(StudioArtists.components.map(\.id) == [
      "flow", "stipple", "hatch", "ribbon", "facets", "tone", "contour", "sketch", "fineFlow",
      "broadFlow", "swiftSketch", "continuation", "smooth", "angular", "shifted", "joined", "sweep", "planes",
      "parallelHatch", "crosshatch", "sketchHatch", "rightAngleFlow", "lostEdges"
    ])
    let base = ["flow", "tone", "contour", "sketch"]
    let flow = ["fineFlow", "broadFlow"], lines = ["smooth", "angular", "shifted", "joined"]
    let fixed = ["parallelHatch", "crosshatch", "sketchHatch", "rightAngleFlow", "lostEdges"]
    let studies: [(PopulationStudy, [String])] = [
      (.styles, base), (.audition, base + flow + lines + ["sweep", "planes"] + fixed),
      (.flowVariants, base + flow), (.linework, base + lines), (.models, base + flow + ["swiftSketch"]),
      (.restraint, base), (.accents, base), (.omission, ["flow", "lostEdges"])
    ]
    #expect(StudioArtists.studies == studies.map { $0.0 })
    for (study, sources) in studies {
      #expect(PopulationMarkSource.sources(for: study).map(\.id) == sources)
      #expect(PopulationMarkSource.continuation.studies.contains(study))
    }
  }

  @Test("Duplicate, cyclic, missing and unsupported component registrations are refused")
  func rejectedGraphs() {
    func derived(_ id: String, from upstream: PopulationMarkSource, input: PopulationMarkSource.Input = .crop,
      studies: [PopulationStudy] = [.styles]) -> PopulationMarkSource {
      PopulationMarkSource(id, id, "Test transform", studies: studies, input: input,
        proposal: .derived(upstream) { _, marks, _, _ in marks.map(\.points) })
    }
    let first = derived("first", from: .flow)
    let second = derived("second", from: first)
    let cycle = derived("first", from: second)
    let invalid: [[PopulationMarkSource]] = [
      [.flow], [second], [cycle, second], [derived("archived", from: .stipple)],
      [derived("face", from: .flow, input: .face)], [derived("mismatch", from: .swiftSketch)],
      [derived("repeated", from: .flow, studies: [.styles, .styles])]
    ]
    for extra in invalid {
      #expect(throws: (any Error).self) {
        try StudioArtists.validate(components: StudioArtists.components + extra, studies: StudioArtists.studies)
      }
    }
    #expect(throws: (any Error).self) {
      try StudioArtists.validate(components: StudioArtists.components, studies: StudioArtists.studies + [.styles])
    }
  }

  @Test("Narrowing a cached study restores the exact original vocabulary and geometry")
  func studyIsolation() async throws {
    let raster = fixture
    let base = try PortraitLinePool(raster: raster)
    let expanded = try await PortraitLinePool.prepare(raster: raster, width: 0.4, study: .flowVariants, extending: base)
    #expect(expanded.order.contains(.fineFlow))
    var engine = PortraitEvolution(index: try expanded.indexed(), seed: 414)
    let variants = try engine.initialPopulation(study: .flowVariants, rounds: 0)
    #expect(variants.members.contains { $0.name == "Fine Flow" })
    #expect(variants.members.contains { $0.name == "Broad Flow" })
    #expect(variants.reserve.contains { $0.name == "Contour" })
    #expect(Set(variants.population.map(\.lines)).count == variants.population.count)
    for (key, layer) in base.bank.layers { #expect(expanded.bank.layers[key] == layer) }
    let narrowed = try await PortraitLinePool.prepare(raster: raster, width: 0.4, study: .restraint, extending: expanded)
    #expect(narrowed.order == base.order)
    #expect(narrowed.bank.layers == base.bank.layers)
    #expect(throws: PopulationError.self) { try PortraitLinePool(raster: raster, width: 0.8, extending: base) }
    let other = sample { _, _ in 1 }
    let blank = try await PortraitLinePool.prepare(raster: other, width: 0.4, study: .styles, extending: expanded)
    #expect(blank.bank.layers.values.allSatisfy { $0.isEmpty })
  }

  @Test("Complete older banks still receive missing alternatives without re-tracing the base")
  func addAlternatives() throws {
    let full = try PortraitLinePool(raster: fixture)
    let bytes = try JSONEncoder().encode(full)
    var json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    let layers = try #require(json["bank"] as? [[String: Any]])
    json["bank"] = layers.filter { ($0["artist"] as? String) != "continuation" }
    json["order"] = PopulationMarkSource.active.map(\.id)
    let old = try JSONDecoder().decode(PortraitLinePool.self, from: JSONSerialization.data(withJSONObject: json))
    let extended = try PortraitLinePool(raster: old.raster, extending: old)
    #expect(extended.order.contains(.continuation))
    #expect(extended.bank.layers[.continuation] == full.bank.layers[.continuation])
    #expect(extended.bank.layers[.flow] == old.bank.layers[.flow])
  }

  @Test("New curves are opt-in and travel through the same validation, save and breeding contract")
  func linework() async throws {
    let base = try PortraitLinePool(raster: fixture)
    let expanded = try await PortraitLinePool.prepare(raster: base.raster, width: 0.4, study: .linework, extending: base)
    #expect(expanded.bank.layers[.flow] == base.bank.layers[.flow])
    #expect(base.bank.layers[.smooth] == nil)
    let index = try expanded.indexed()
    var engine = PortraitEvolution(index: index, seed: 17)
    let start = try engine.initialPopulation(study: .linework, rounds: 1)
    #expect(start.members.count >= 2)
    // Transformed artists also participate in Style auditions. Check that
    // actual linework geometry survived, independent of other study listings.
    #expect(start.members.contains { member in member.lines.contains { id in
      let artist = index.lines[id].artist
      return artist.studies.contains(.linework) && artist.sourceFamily == .flow && artist.family != .flow
    } })
    let next = try engine.birth(after: start, killed: [], rounds: 1).search
    #expect(next.study == .linework)
    for member in next.population {
      try PopulationGeometry.validate(index.checkedPaths(for: member), aspect: index.aspect, width: index.penWidth)
    }
    let restored = try JSONDecoder().decode(PortraitLinePool.self, from: JSONEncoder().encode(expanded))
    #expect(restored.bank.layers == expanded.bank.layers)
  }
}
