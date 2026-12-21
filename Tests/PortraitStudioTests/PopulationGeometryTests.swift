import Foundation
import PlotterModel
import PortraitArtists
import Testing

@Suite("Population Drawing geometry gate")
struct PopulationGeometryTests {
  private func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> [CGPoint] {
    [CGPoint(x: x1, y: y1), CGPoint(x: x2, y: y2)]
  }
  private func fieldLength(_ paths: [[CGPoint]], aspect: Double = 1) -> Double {
    paths.reduce(0) { total, path in
      total + zip(path, path.dropFirst()).reduce(0) {
        $0 + hypot(Double($1.1.x - $1.0.x) * 100 * aspect, Double($1.1.y - $1.0.y) * 100)
      }
    }
  }

  @Test("Repeated, reversed, subdivided and partially overlapping ink is traversed once")
  func overlapUnion() throws {
    let a = line(0.1, 0.2, 0.4, 0.2)
    let b = line(0.6, 0.2, 0.2, 0.2)
    let split = [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.25, y: 0.2), CGPoint(x: 0.4, y: 0.2)]
    let result = try PopulationGeometry.resolve([a, a.reversed().map { $0 }, b, split], aspect: 1, width: 0.4)
    #expect(abs(fieldLength(result) - 50) < 1e-9)
    try PopulationGeometry.validate(result, aspect: 1, width: 0.4)
    #expect(try PopulationGeometry.resolve(result, aspect: 1, width: 0.4) == result)
    #expect(throws: PlotterModelError.self) { try PopulationGeometry.validate([a, b], aspect: 1, width: 0.4) }
  }

  @Test("Distinct collinear marks cannot close a positive break under round pen caps")
  func caps() throws {
    let a = line(0.1, 0.2, 0.4, 0.2)
    let b = line(0.403, 0.2, 0.6, 0.2)
    let c = line(0.605, 0.2, 0.7, 0.2)
    let inputs = [a, b, c]
    #expect(try PopulationGeometry.resolve(inputs, aspect: 1, width: 0.4) == [a, c])
    #expect(try PopulationGeometry.conflicts(inputs, aspect: 1, width: 0.4) == [[1], [0], []])
    #expect(PopulationGeometry.compatibleSelection(inputs, aspect: 1, width: 0.4).indices == [0, 2])
  }

  @Test("A retraced polyline splits without a connector or duplicate ink")
  func retracing() throws {
    let source = [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.4, y: 0.2),
      CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.6, y: 0.2)]
    let result = try PopulationGeometry.resolve([source], aspect: 1, width: 0.4)
    #expect(abs(fieldLength(result) - 50) < 1e-9)
    #expect(result.count == 2)
    let selected = PopulationGeometry.compatibleSelection([source], aspect: 1, width: 0.4)
    #expect(selected.indices.isEmpty)
    #expect(selected.analysisIsComplete)
  }

  @Test("A retrace cut cannot admit pieces whose original crossing was removed")
  func recheckTrimmedCrossings() throws {
    let base = line(0.10, 0.10, 0.30, 0.10)
    let crossingMiddle = line(0.18, 0.0997, 0.22, 0.1003)
    let longCrossing = line(0.10, 0.0985, 0.30, 0.1015)
    try PopulationGeometry.validate([base, crossingMiddle], aspect: 1, width: 0.4)
    try PopulationGeometry.validate([base, longCrossing], aspect: 1, width: 0.4)
    let resolved = try PopulationGeometry.resolve([base, crossingMiddle, longCrossing], aspect: 1, width: 0.4)
    #expect(resolved.map(\.count) == [2, 2])
    #expect(zip(resolved.flatMap { $0 }, (base + crossingMiddle)).allSatisfy {
      hypot($0.x - $1.x, $0.y - $1.y) < 1e-12
    })
    try PopulationGeometry.validate(resolved, aspect: 1, width: 0.4)
  }

  @Test("Clearance uses field-space pen width and preserves actual crossings")
  func crowdingAndCrossings() throws {
    let base = line(0.1, 0.5, 0.9, 0.5)
    let crowded = line(0.1, 0.505, 0.9, 0.505)
    let clear = line(0.1, 0.52, 0.9, 0.52)
    let crossing = line(0.1, 0.49, 0.9, 0.51) // near parallel, but genuinely intersects
    #expect(try PopulationGeometry.resolve([base, crowded, clear], aspect: 1, width: 0.4) == [base, clear])
    let selected = PopulationGeometry.compatibleSelection([base, crowded, clear], aspect: 1, width: 0.4)
    #expect(selected.indices == [0, 2])
    #expect(selected.analysisIsComplete)
    try PopulationGeometry.validate([base, crossing], aspect: 1, width: 0.4)
    try PopulationGeometry.validate([base, line(0.5, 0.1, 0.5, 0.9)], aspect: 1, width: 0.4)
    #expect(throws: PlotterModelError.self) { try PopulationGeometry.validate([base, crowded], aspect: 1, width: 0.4) }
  }

  @Test("Short strokes and redundant samples are authoring decisions before review")
  func fieldMetricAndMicrosegments() throws {
    let tiny = line(0.1, 0.2, 0.103, 0.2)
    #expect(try PopulationGeometry.resolve([tiny], aspect: 1, width: 0.4).isEmpty)
    #expect(try PopulationGeometry.resolve([tiny], aspect: 2, width: 0.4) == [tiny])
    let sampled = [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.1, y: 0.2),
      CGPoint(x: 0.10001, y: 0.2), CGPoint(x: 0.2, y: 0.2)]
    let resolved = try PopulationGeometry.resolve([sampled], aspect: 1, width: 0.4)
    #expect(resolved == [line(0.1, 0.2, 0.2, 0.2)])
    #expect(throws: PlotterModelError.self) { try PopulationGeometry.validate([sampled], aspect: 1, width: 0.4) }
    #expect(throws: PlotterModelError.self) { try PopulationGeometry.validate([tiny], aspect: 1, width: 0.4) }
  }

  @Test("Invalid, degenerate and oversized native geometry fails closed")
  func invalidGeometry() throws {
    let valid = line(0.1, 0.2, 0.2, 0.2)
    for aspect in [0, -1, Double.nan, Double.infinity] {
      #expect(throws: PlotterModelError.self) { try PopulationGeometry.resolve([valid], aspect: aspect, width: 0.4) }
    }
    for width in [0, -1, Double.nan, Double.infinity] {
      #expect(throws: PlotterModelError.self) { try PopulationGeometry.validate([valid], aspect: 1, width: width) }
    }
    for bad in [line(-0.1, 0.2, 0.2, 0.2), line(0.1, 0.2, Double.nan, 0.2)] {
      #expect(throws: PlotterModelError.self) { try PopulationGeometry.resolve([bad], aspect: 1, width: 0.4) }
    }
    #expect(throws: PlotterModelError.self) { try PopulationGeometry.validate([], aspect: 1, width: 0.4) }
    #expect(throws: PlotterModelError.self) { try PopulationGeometry.validate([[.zero, .zero]], aspect: 1, width: 0.4) }
    #expect(try PopulationGeometry.resolve([[.zero, .zero]], aspect: 1, width: 0.4).isEmpty)
    #expect(throws: PlotterModelError.self) {
      try PopulationGeometry.resolve(Array(repeating: valid, count: 100_001), aspect: 1, width: 0.4)
    }
    let invalidMetric = PopulationGeometry.compatibleSelection([valid], aspect: 0, width: 0.4)
    #expect(invalidMetric.indices.isEmpty)
    #expect(!invalidMetric.analysisIsComplete)
  }

  @Test("The precomputed graph uses the same symmetric whole-gene conflicts")
  func conflictGraph() throws {
    let paths = [line(0.1, 0.2, 0.4, 0.2), line(0.3, 0.2, 0.6, 0.2),
      line(0.3, 0.205, 0.6, 0.205), line(0.5, 0.1, 0.5, 0.9)]
    let graph = try PopulationGeometry.conflicts(paths, aspect: 1, width: 0.4)
    #expect(graph == [[1, 2], [0, 2], [0, 1], []])
    var selected: [Int] = []
    for id in paths.indices where !selected.contains(where: { graph[id].contains($0) }) { selected.append(id) }
    let whole = PopulationGeometry.compatibleSelection(paths, aspect: 1, width: 0.4)
    #expect(whole.indices == selected)
    #expect(whole.analysisIsComplete)
    #expect(throws: PlotterModelError.self) {
      try PopulationGeometry.conflicts([line(0.1, 0.2, 0.101, 0.2)], aspect: 1, width: 0.4)
    }
  }

  @Test("The asymmetric pair reproduction uses one decision in every authoring path")
  func orderAndDirectionCounterexample() throws {
    let a = line(0.10, 0.10, 0.11, 0.10), b = line(0.1098, 0.104, 0.1198, 0.105)
    for first in [a, Array(a.reversed())] {
      for second in [b, Array(b.reversed())] {
        for paths in [[first, second], [second, first]] {
          #expect(throws: PlotterModelError.self) {
            try PopulationGeometry.validate(paths, aspect: 1, width: 0.4)
          }
          #expect(try PopulationGeometry.conflicts(paths, aspect: 1, width: 0.4) == [[1], [0]])
          let selected = PopulationGeometry.compatibleSelection(paths, aspect: 1, width: 0.4)
          #expect(selected.indices == [0])
          #expect(selected.analysisIsComplete)
          let repaired = try PopulationGeometry.resolve(paths, aspect: 1, width: 0.4)
          #expect(repaired.count == 1)
          try PopulationGeometry.validate(repaired, aspect: 1, width: 0.4)
        }
      }
    }
  }

  @Test("Topology exempts closing joints and shallow crossings, with strict crowded-hatch and retrace checks")
  func topologyAndHatching() throws {
    let base = line(0.1, 0.1, 0.3, 0.1)
    let closed = [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.3, y: 0.1),
      CGPoint(x: 0.3, y: 0.12), CGPoint(x: 0.1, y: 0.1)]
    let retrace = base + [base[0]]
    let revisit = [base[1], base[0], CGPoint(x: 0.05, y: 0.15), CGPoint(x: 0.1, y: 0.2), base[0],
      CGPoint(x: 0.3, y: 0.104)]
    let crossing = line(0.1, 0.096, 0.3, 0.104)
    let crowded = line(0.1, 0.103, 0.3, 0.103)
    let clear = line(0.1, 0.107, 0.3, 0.107)
    try PopulationGeometry.validate([closed], aspect: 1, width: 0.4)
    try PopulationGeometry.validate([base, crossing], aspect: 1, width: 0.4)
    try PopulationGeometry.validate([base, clear], aspect: 1, width: 0.4)
    for paths in [[retrace], [revisit], [base, crowded]] {
      #expect(throws: PlotterModelError.self) {
        try PopulationGeometry.validate(paths, aspect: 1, width: 0.4)
      }
    }
  }

  @Test("Finished authoring refuses exhausted work while breeding retains a proven prefix")
  func proofCompleteness() throws {
    let base = line(0.10, 0.20, 0.30, 0.20)
    let crossing = line(0.11, 0.199, 0.29, 0.201)
    let paths = [base, crossing]
    let exact = PopulationGeometry.Limits(pairs: 1)
    let exhausted = PopulationGeometry.Limits(pairs: 0)
    let whole = PopulationGeometry.compatibleSelection(paths, aspect: 1, width: 0.4, limits: exact)
    #expect(whole.indices == [0, 1])
    #expect(whole.analysisIsComplete)
    try PopulationGeometry.validate(paths, aspect: 1, width: 0.4, limits: exact)
    let prefix = PopulationGeometry.compatibleSelection(paths, aspect: 1, width: 0.4, limits: exhausted)
    #expect(prefix.indices == [0])
    #expect(!prefix.analysisIsComplete)
    #expect(throws: DrawingMaterialGeometryBudgetError.self) {
      try PopulationGeometry.validate(paths, aspect: 1, width: 0.4, limits: exhausted)
    }
    #expect(throws: DrawingMaterialGeometryBudgetError.self) {
      try PopulationGeometry.conflicts(paths, aspect: 1, width: 0.4, limits: exhausted)
    }
    #expect(throws: DrawingMaterialGeometryBudgetError.self) {
      try PopulationGeometry.resolve(paths, aspect: 1, width: 0.4, limits: exhausted)
    }
  }

  @Test("Spatially separated panels retain their order deterministically")
  func manyMarks() throws {
    let paths = (0..<1_000).map { i in
      let x = 0.01 + Double(i % 20) * 0.04, y = 0.01 + Double(i / 20) * 0.015
      return line(x, y, x + 0.008, y)
    }
    let result = try PopulationGeometry.resolve(paths, aspect: 1, width: 0.4)
    #expect(result.count == paths.count)
    for (actual, expected) in zip(result, paths) {
      #expect(actual.count == expected.count)
      #expect(zip(actual, expected).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 1e-12 })
    }
    let selected = PopulationGeometry.compatibleSelection(paths, aspect: 1, width: 0.4)
    #expect(selected.indices == Array(paths.indices))
    #expect(selected.analysisIsComplete)
    #expect(try PopulationGeometry.conflicts(paths, aspect: 1, width: 0.4).allSatisfy(\.isEmpty))
  }
}
