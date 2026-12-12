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

  @Test("A retraced polyline splits without a connector or duplicate ink")
  func retracing() throws {
    let source = [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.4, y: 0.2),
      CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.6, y: 0.2)]
    let result = try PopulationGeometry.resolve([source], aspect: 1, width: 0.4)
    #expect(abs(fieldLength(result) - 50) < 1e-9)
    #expect(result.count == 2)
    #expect(PopulationGeometry.compatibleIndices([source], aspect: 1, width: 0.4).isEmpty)
  }

  @Test("Clearance uses field-space pen width and preserves actual crossings")
  func crowdingAndCrossings() throws {
    let base = line(0.1, 0.5, 0.9, 0.5)
    let crowded = line(0.1, 0.505, 0.9, 0.505)
    let clear = line(0.1, 0.52, 0.9, 0.52)
    let crossing = line(0.1, 0.49, 0.9, 0.51) // near parallel, but genuinely intersects
    #expect(try PopulationGeometry.resolve([base, crowded, clear], aspect: 1, width: 0.4) == [base, clear])
    #expect(PopulationGeometry.compatibleIndices([base, crowded, clear], aspect: 1, width: 0.4) == [0, 2])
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
    #expect(PopulationGeometry.compatibleIndices([valid], aspect: 0, width: 0.4).isEmpty)
  }

  @Test("The precomputed graph uses the same symmetric whole-gene conflicts")
  func conflictGraph() throws {
    let paths = [line(0.1, 0.2, 0.4, 0.2), line(0.3, 0.2, 0.6, 0.2),
      line(0.3, 0.205, 0.6, 0.205), line(0.5, 0.1, 0.5, 0.9)]
    let graph = try PopulationGeometry.conflicts(paths, aspect: 1, width: 0.4)
    #expect(graph == [[1, 2], [0, 2], [0, 1], []])
    var selected: [Int] = []
    for id in paths.indices where !selected.contains(where: { graph[id].contains($0) }) { selected.append(id) }
    #expect(selected == PopulationGeometry.compatibleIndices(paths, aspect: 1, width: 0.4))
    #expect(throws: PlotterModelError.self) {
      try PopulationGeometry.conflicts([line(0.1, 0.2, 0.101, 0.2)], aspect: 1, width: 0.4)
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
    #expect(PopulationGeometry.compatibleIndices(paths, aspect: 1, width: 0.4) == Array(paths.indices))
    #expect(try PopulationGeometry.conflicts(paths, aspect: 1, width: 0.4).allSatisfy(\.isEmpty))
  }
}
