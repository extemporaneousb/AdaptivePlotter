import Foundation
@testable import PortraitArtists
import Testing

@Suite("Observed line variations")
struct PopulationLineVariantTests {
  private func field(blank: Bool = false, missing: Int? = nil) throws -> PopulationMarkField {
    var pixels = [Double](repeating: 1, count: 201 * 101)
    for x in 0...200 where !blank && x != missing { pixels[50 * 201 + x] = 0 }
    return try PopulationMarkField(PortraitRaster(width: 201, height: 101, luminance: pixels,
      provenance: "line-variation-fixture", analysisSummary: "One horizontal ridge"))
  }

  private func mark(_ coordinates: [(Double, Double)], region: PopulationRegion = .surround) -> PopulationMark {
    let points = coordinates.map { CGPoint(x: $0.0 / 200, y: $0.1 / 100) }
    let length = zip(points, points.dropFirst()).reduce(0.0) {
      $0 + hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y)
    }
    return PopulationMark(points: points, region: region, salience: 0.8, length: length, rank: 0)
  }

  @Test("Softening and sharpening have opposite signs and preserve endpoints")
  func bend() throws {
    let field = try field()
    let source = mark([(20, 50), (60, 50.3), (96, 50)], region: .features)
    for op in [PopulationMarkField.Variation.smooth, .angular] {
      let result = try field.variedPaths([source], variation: op, aspect: 2, width: 0.4)
      let path = try #require(result.first)
      try #require(path.count == 3)
      let displacement = (path[1].y - source.points[1].y) * 100
      #expect(op == .smooth ? displacement < 0 : displacement > 0)
      #expect(abs(displacement) <= 0.2 + 1e-10)
      #expect(path.first == source.points.first && path.last == source.points.last)
      try PopulationGeometry.validate(result, aspect: 2, width: 0.4)
      #expect(try field.variedPaths([source], variation: op, aspect: 2, width: 0.4) == result)
    }
  }

  @Test("Shift snaps toward a stronger ridge in Drawing units and respects feature bounds")
  func shift() throws {
    let field = try field()
    for region in [PopulationRegion.surround, .features] {
      let source = mark([(24, 50.6), (88, 50.6)], region: region)
      let paths = try field.variedPaths([source], variation: .shifted, aspect: 2, width: 0.4)
      let result = try #require(paths.first)
      for (p, q) in zip(source.points, result) {
        let delta = (p.y - q.y) * 100
        #expect(p.x == q.x && delta > 0)
        #expect(delta <= (region == .features ? 0.2 : 0.4) + 1e-10)
      }
      try PopulationGeometry.validate(paths, aspect: 2, width: 0.4)
    }
    let aligned = mark([(30, 50), (60, 50), (90, 50)])
    for op in [PopulationMarkField.Variation.shifted, .smooth, .angular] {
      #expect(try field.variedPaths([aligned], variation: op, aspect: 2, width: 0.4).isEmpty)
    }
  }

  @Test("A short supported gap joins either orientation once without changing either path")
  func join() throws {
    let field = try field()
    let a = mark([(25, 50), (72, 50)])
    let b = mark([(125, 50), (74, 50)])
    let result = try field.variedPaths([a, b, mark([(127, 50), (145, 50)])],
      variation: .joined, aspect: 2, width: 0.45)
    #expect(result == [a.points + Array(b.points.reversed())])
    try PopulationGeometry.validate(result, aspect: 2, width: 0.45)
    let interrupted = try self.field(missing: 73)
    #expect(try interrupted.variedPaths([a, b], variation: .joined, aspect: 2, width: 0.45).isEmpty)
    let offCenter = mark([(125, 50), (73.6, 50)])
    #expect(try interrupted.variedPaths([offCenter, a], variation: .joined, aspect: 2, width: 0.45).isEmpty)
    for other in [mark([(74, 50), (125, 50)], region: .features),
                  mark([(74, 50), (74, 80)]), mark([(80, 50), (125, 50)])] {
      #expect(try field.variedPaths([a, other], variation: .joined, aspect: 2, width: 0.45).isEmpty)
    }
  }

  @Test("Uniform pixels and invalid metrics produce no alternate ink")
  func noSupport() throws {
    let flat = try field(blank: true)
    let marks = [mark([(25, 50), (51, 50.3), (72, 50)]), mark([(74, 50), (125, 50)])]
    for op in [PopulationMarkField.Variation.smooth, .angular, .shifted, .joined] {
      #expect(try flat.variedPaths(marks, variation: op, aspect: 2, width: 0.45).isEmpty)
      #expect(try flat.variedPaths(marks, variation: op, aspect: .nan, width: 0.45).isEmpty)
      #expect(try flat.variedPaths(marks, variation: op, aspect: 2, width: 0).isEmpty)
    }
  }
}
