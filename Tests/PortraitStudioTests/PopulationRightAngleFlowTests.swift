import Foundation
import PlotterModel
@testable import PortraitArtists
import Testing

@Suite("Right-angle Flow")
struct PopulationRightAngleFlowTests {
  private func raster(_ value: (Int, Int) -> Double) -> PortraitRaster {
    let pixels = (0..<(201 * 101)).map { value($0 % 201, $0 / 201) }
    return PortraitRaster(width: 201, height: 101, luminance: pixels,
      provenance: "right-angle-fixture", analysisSummary: "Synthetic geometry")
  }

  private func mark(_ points: [CGPoint], region: PopulationRegion = .surround) -> PopulationMark {
    let length = zip(points, points.dropFirst()).reduce(0.0) { $0 + hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y) }
    return PopulationMark(points: points, region: region, salience: 0.75, length: length, rank: 0)
  }

  private func check(_ path: [CGPoint], aspect: Double, minimum: Double) throws {
    try #require(path.count >= 2)
    #expect(path.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
    var horizontal: Bool?
    for (a, b) in zip(path, path.dropFirst()) {
      #expect((a.x == b.x) != (a.y == b.y))
      #expect(horizontal != (a.y == b.y))
      horizontal = a.y == b.y
      #expect(hypot((b.x - a.x) * 100 * aspect, (b.y - a.y) * 100) >= minimum - 1e-10)
    }
  }

  @Test("The same diagonal chooses opposite elbows on opposite image ridges")
  func elbows() throws {
    let a = CGPoint(x: 0.25, y: 0.25), b = CGPoint(x: 0.27, y: 0.29)
    for horizontal in [true, false] {
      let source = raster { x, y in
        let row = horizontal ? 25 : 29, column = horizontal ? 54 : 50
        return y == row || x == column ? 0 : 1
      }
      let field = try PopulationMarkField(source)
      let result = try field.rightAngleFlow([mark([a, b])], aspect: 2, width: 1)
      let corner = horizontal ? CGPoint(x: b.x, y: a.y) : CGPoint(x: a.x, y: b.y)
      #expect(result == [[a, corner, b]])
      try PopulationGeometry.validate(result, aspect: 2, width: 1)
    }
  }

  @Test("A closed contour starts at a turn and stays closed through geometry resolution")
  func closure() throws {
    let field = try PopulationMarkField(raster { _, _ in 1 })
    let seam = CGPoint(x: 0.5, y: 0)
    let rectangle = mark([seam, CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1),
      CGPoint(x: 0, y: 1), .zero, seam])
    let diamond = mark([seam, CGPoint(x: 1, y: 0.5), CGPoint(x: 0.5, y: 1),
      CGPoint(x: 0, y: 0.5), seam])
    for source in [rectangle, diamond] {
      let raw = try field.rightAngleFlow([source], aspect: 2, width: 0.6)
      let resolved = try PopulationGeometry.resolve(raw, aspect: 2, width: 0.6)
      try #require(resolved.count == 1)
      let path = resolved[0]
      try #require(path.count >= 5)
      #expect(path.first == path.last)
      #expect((path[0].x == path[1].x) != (path[path.count - 2].x == path[0].x))
      try check(path, aspect: 2, minimum: DrawingMaterialGeometryPolicy.minimumCenterlineSpacing(width: 0.6))
      if source == rectangle { #expect(path.count == 5) }
    }
  }

  @Test("Drawing aspect and pen width control which details survive")
  func scale() throws {
    let field = try PopulationMarkField(raster { _, _ in 1 })
    let slash = mark([.zero, CGPoint(x: 0.01, y: 0.01)])
    #expect(try field.rightAngleFlow([slash], aspect: 1, width: 1).isEmpty)
    let wide = try field.rightAngleFlow([slash], aspect: 2, width: 1)
    #expect(wide == [[CGPoint(x: 0, y: 0.005), CGPoint(x: 0.01, y: 0.005)]])
    let diagonal = (0...500).map { CGPoint(x: Double($0) / 500, y: Double($0) / 500) }
    let marks = [mark(diagonal), mark(diagonal, region: .features)]
    let paths = try field.rightAngleFlow(marks, aspect: 0.5, width: 0.4)
    try #require(paths.count == 2)
    #expect(paths[0].count < paths[1].count && paths[1].count < diagonal.count)
    for path in paths {
      try check(path, aspect: 0.5, minimum: DrawingMaterialGeometryPolicy.minimumCenterlineSpacing(width: 0.4))
      #expect(path.first == diagonal.first && path.last == diagonal.last)
    }
    #expect(try field.rightAngleFlow(marks, aspect: 0.5, width: 0.4) == paths)
    #expect(try field.rightAngleFlow(marks, aspect: .nan, width: 0.4).isEmpty)
    #expect(try field.rightAngleFlow(marks, aspect: 0.5, width: 0).isEmpty)
  }

  @Test("A saved audition pool and the entire artist range retain only right angles")
  func artistRange() throws {
    let source = raster { x, y in
      let dx = Double(x % 40 - 20), dy = Double(y % 50 - 25)
      return abs(hypot(dx, dy) - 13) < 2 ? 0 : 1
    }
    let pool = try PortraitLinePool(raster: source, study: .audition)
    let encoded = try JSONEncoder().encode(pool)
    let restored = try JSONDecoder().decode(PortraitLinePool.self, from: encoded)
    let layer = try #require(restored.bank.layers[.rightAngleFlow])
    #expect(pool.bank.layers[.rightAngleFlow] == layer)
    #expect(layer.contains { $0.points.count >= 3 })
    let index = try restored.indexed()
    var engine = PortraitEvolution(index: index, seed: 314)
    let range = try engine.artistRange(.rightAngleFlow)
    #expect(range.selectedArtist == .rightAngleFlow)
    #expect(range.members.count >= 2)
    let audition = try engine.initialPopulation(study: .audition, rounds: 0)
    let cards = audition.population.filter { $0.name.hasPrefix(PopulationMarkSource.rightAngleFlow.title) }
    #expect(!cards.isEmpty)
    for member in range.members + cards {
      #expect(member.lines.allSatisfy { index.lines[$0].artist == .rightAngleFlow })
      let paths = try index.checkedPaths(for: member)
      try PopulationGeometry.validate(paths, aspect: index.aspect, width: index.penWidth)
      for path in paths { try check(path, aspect: index.aspect, minimum: index.penWidth * 0.01) }
    }
    let blank = try PopulationMarkBank(raster: raster { _, _ in 1 }, study: .audition)
    #expect(blank.layers[.rightAngleFlow]?.isEmpty == true)
  }
}
