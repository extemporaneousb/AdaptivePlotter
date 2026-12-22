import Drawing
import Foundation
import PlotterModel
@testable import PortraitArtists
import Testing

@Suite("Physical constraints on proposed portrait marks")
struct PortraitMarkGeometryTests {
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
    let result = try PortraitMarkGeometry.resolve([a, a.reversed().map { $0 }, b, split], aspect: 1, width: 0.4)
    #expect(abs(fieldLength(result) - 50) < 1e-9)
    try PortraitMarkGeometry.validate(result, aspect: 1, width: 0.4)
    #expect(try PortraitMarkGeometry.resolve(result, aspect: 1, width: 0.4) == result)
    #expect(throws: PlotterModelError.self) { try PortraitMarkGeometry.validate([a, b], aspect: 1, width: 0.4) }
  }

  @Test("Distinct collinear marks cannot close a positive break under round pen caps")
  func caps() throws {
    let a = line(0.1, 0.2, 0.4, 0.2)
    let b = line(0.403, 0.2, 0.6, 0.2)
    let c = line(0.605, 0.2, 0.7, 0.2)
    let inputs = [a, b, c]
    #expect(try PortraitMarkGeometry.resolve(inputs, aspect: 1, width: 0.4) == [a, c])
  }

  @Test("Cap checks apply at physical open ends, including a split that exposes an interior vertex")
  func openCaps() throws {
    let base = line(0.1, 0.2, 0.4, 0.2)
    let diagonal = line(0.402, 0.202, 0.54, 0.34)
    let side = line(0.402, 0.202, 0.402, 0.6)
    let policy = try #require(PortraitPlotEstimate.Policy(requestedHeightMM: 100, referencePenWidthMM: 0.4))
    for next in [diagonal, side] {
      let marks = [base, next]
      #expect(try PortraitMarkGeometry.resolve(marks, aspect: 1, policy: policy) == [base])
      #expect(try PortraitMarkGeometry.resolve(marks, aspect: 1, policy: policy, checkOpenCaps: false) == marks)
      #expect(throws: PlotterModelError.self) {
        try PortraitMarkGeometry.validate(marks, aspect: 1, width: 0.4)
      }
    }
    // The second leg doubles back along the first. Removing it turns a bend
    // into a free endpoint that would have closed the gap to the base.
    let doubled = [side[1], side[0], side[1]]
    #expect(try PortraitMarkGeometry.resolve([base, doubled], aspect: 1, policy: policy) == [base])
  }

  @Test("A retraced polyline splits without a connector or duplicate ink")
  func retracing() throws {
    let source = [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.4, y: 0.2),
      CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.6, y: 0.2)]
    let result = try PortraitMarkGeometry.resolve([source], aspect: 1, width: 0.4)
    #expect(abs(fieldLength(result) - 50) < 1e-9)
    #expect(result.count == 2)
  }

  @Test("A retrace cut cannot admit pieces whose original crossing was removed")
  func recheckTrimmedCrossings() throws {
    let base = line(0.10, 0.10, 0.30, 0.10)
    let crossingMiddle = line(0.18, 0.0997, 0.22, 0.1003)
    let longCrossing = line(0.10, 0.0985, 0.30, 0.1015)
    try PortraitMarkGeometry.validate([base, crossingMiddle], aspect: 1, width: 0.4)
    try PortraitMarkGeometry.validate([base, longCrossing], aspect: 1, width: 0.4)
    let resolved = try PortraitMarkGeometry.resolve([base, crossingMiddle, longCrossing], aspect: 1, width: 0.4)
    #expect(resolved.map(\.count) == [2, 2])
    #expect(zip(resolved.flatMap { $0 }, (base + crossingMiddle)).allSatisfy {
      hypot($0.x - $1.x, $0.y - $1.y) < 1e-12
    })
    try PortraitMarkGeometry.validate(resolved, aspect: 1, width: 0.4)
  }

  @Test("Clearance uses field-space pen width and preserves actual crossings")
  func crowdingAndCrossings() throws {
    let base = line(0.1, 0.5, 0.9, 0.5)
    let crowded = line(0.1, 0.505, 0.9, 0.505)
    let clear = line(0.1, 0.52, 0.9, 0.52)
    let crossing = line(0.1, 0.49, 0.9, 0.51) // near parallel, but genuinely intersects
    #expect(try PortraitMarkGeometry.resolve([base, crowded, clear], aspect: 1, width: 0.4) == [base, clear])
    try PortraitMarkGeometry.validate([base, crossing], aspect: 1, width: 0.4)
    try PortraitMarkGeometry.validate([base, line(0.5, 0.1, 0.5, 0.9)], aspect: 1, width: 0.4)
    #expect(throws: PlotterModelError.self) { try PortraitMarkGeometry.validate([base, crowded], aspect: 1, width: 0.4) }
  }

  @Test("Short strokes and redundant samples are authoring decisions before review")
  func fieldMetricAndMicrosegments() throws {
    let tiny = line(0.1, 0.2, 0.103, 0.2)
    #expect(try PortraitMarkGeometry.resolve([tiny], aspect: 1, width: 0.4).isEmpty)
    #expect(try PortraitMarkGeometry.resolve([tiny], aspect: 2, width: 0.4) == [tiny])
    let sampled = [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.1, y: 0.2),
      CGPoint(x: 0.10001, y: 0.2), CGPoint(x: 0.2, y: 0.2)]
    let resolved = try PortraitMarkGeometry.resolve([sampled], aspect: 1, width: 0.4)
    #expect(resolved == [line(0.1, 0.2, 0.2, 0.2)])
    #expect(throws: PlotterModelError.self) { try PortraitMarkGeometry.validate([sampled], aspect: 1, width: 0.4) }
    #expect(throws: PlotterModelError.self) { try PortraitMarkGeometry.validate([tiny], aspect: 1, width: 0.4) }
  }

  @Test("Invalid, degenerate and oversized native geometry fails closed")
  func invalidGeometry() throws {
    let valid = line(0.1, 0.2, 0.2, 0.2)
    for aspect in [0, -1, Double.nan, Double.infinity] {
      #expect(throws: PlotterModelError.self) { try PortraitMarkGeometry.resolve([valid], aspect: aspect, width: 0.4) }
    }
    for width in [0, -1, Double.nan, Double.infinity] {
      #expect(throws: PlotterModelError.self) { try PortraitMarkGeometry.validate([valid], aspect: 1, width: width) }
    }
    for bad in [line(-0.1, 0.2, 0.2, 0.2), line(0.1, 0.2, Double.nan, 0.2)] {
      #expect(throws: PlotterModelError.self) { try PortraitMarkGeometry.resolve([bad], aspect: 1, width: 0.4) }
    }
    #expect(throws: PlotterModelError.self) { try PortraitMarkGeometry.validate([], aspect: 1, width: 0.4) }
    #expect(throws: PlotterModelError.self) { try PortraitMarkGeometry.validate([[.zero, .zero]], aspect: 1, width: 0.4) }
    #expect(try PortraitMarkGeometry.resolve([[.zero, .zero]], aspect: 1, width: 0.4).isEmpty)
    #expect(throws: PlotterModelError.self) {
      try PortraitMarkGeometry.resolve(Array(repeating: valid, count: 100_001), aspect: 1, width: 0.4)
    }
  }

  @Test("The asymmetric pair reproduction uses one decision in every authoring path")
  func orderAndDirectionCounterexample() throws {
    let a = line(0.10, 0.10, 0.11, 0.10), b = line(0.1098, 0.104, 0.1198, 0.105)
    for first in [a, Array(a.reversed())] {
      for second in [b, Array(b.reversed())] {
        for paths in [[first, second], [second, first]] {
          #expect(throws: PlotterModelError.self) {
            try PortraitMarkGeometry.validate(paths, aspect: 1, width: 0.4)
          }
          let repaired = try PortraitMarkGeometry.resolve(paths, aspect: 1, width: 0.4)
          #expect(repaired.count == 1)
          try PortraitMarkGeometry.validate(repaired, aspect: 1, width: 0.4)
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
    try PortraitMarkGeometry.validate([closed], aspect: 1, width: 0.4)
    try PortraitMarkGeometry.validate([base, crossing], aspect: 1, width: 0.4)
    try PortraitMarkGeometry.validate([base, clear], aspect: 1, width: 0.4)
    for paths in [[retrace], [revisit], [base, crowded]] {
      #expect(throws: PlotterModelError.self) {
        try PortraitMarkGeometry.validate(paths, aspect: 1, width: 0.4)
      }
    }
  }

  @Test("Finished authoring refuses exhausted work")
  func proofCompleteness() throws {
    let base = line(0.10, 0.20, 0.30, 0.20)
    let crossing = line(0.11, 0.199, 0.29, 0.201)
    let paths = [base, crossing]
    let exact = PortraitMarkGeometry.Limits(pairs: 1)
    let exhausted = PortraitMarkGeometry.Limits(pairs: 0)
    try PortraitMarkGeometry.validate(paths, aspect: 1, width: 0.4, limits: exact)
    #expect(throws: DrawingMaterialGeometryBudgetError.self) {
      try PortraitMarkGeometry.validate(paths, aspect: 1, width: 0.4, limits: exhausted)
    }
    #expect(throws: DrawingMaterialGeometryBudgetError.self) {
      try PortraitMarkGeometry.resolve(paths, aspect: 1, width: 0.4, limits: exhausted)
    }
  }

  @Test("Spatially separated panels retain their order deterministically")
  func manyMarks() throws {
    let paths = (0..<1_000).map { i in
      let x = 0.01 + Double(i % 20) * 0.04, y = 0.01 + Double(i / 20) * 0.015
      return line(x, y, x + 0.008, y)
    }
    let result = try PortraitMarkGeometry.resolve(paths, aspect: 1, width: 0.4)
    #expect(result.count == paths.count)
    for (actual, expected) in zip(result, paths) {
      #expect(actual.count == expected.count)
      #expect(zip(actual, expected).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 1e-12 })
    }
  }
}
