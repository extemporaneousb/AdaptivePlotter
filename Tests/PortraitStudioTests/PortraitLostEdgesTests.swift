import Foundation
@testable import PortraitArtists
import Testing

@Suite("Lost Edges")
struct PortraitLostEdgesTests {
  private let pen = 1.2
  private func field(light: ClosedRange<Int>? = 90...109, face: Bool = false,
    metric: Bool = false, loop: Bool = false) throws -> PortraitMarkField {
    var pixels = [Double](repeating: 1, count: 201 * 101)
    for x in 0...200 {
      pixels[50 * 201 + x] = light?.contains(x) == true ? 0.94 : 0.04
      if loop { pixels[85 * 201 + x] = 0.04 }
    }
    if loop {
      for y in 50...85 {
        pixels[y * 201 + 40] = 0.04
        pixels[y * 201 + 160] = 0.04
      }
    }
    let extent = try metric ? PortraitSourceCropExtent(widthPixels: 402, heightPixels: 202) : nil
    return try PortraitMarkField(PortraitRaster(width: 201, height: 101, luminance: pixels,
      provenance: "edge-fixture", analysisSummary: "One measured ridge",
      faceBounds: face ? CGRect(x: 0.3, y: 0.35, width: 0.4, height: 0.5) : nil, sourceCropExtent: extent))
  }

  private func mark(_ coordinates: [(Double, Double)], region: PortraitMarkRegion = .surround,
    rank: Double = 0.1, metric: Bool = false) -> PortraitMark {
    let d = metric ? 0.5 : 0.0
    let points = coordinates.map { CGPoint(x: ($0.0 + d) / (200 + 2 * d), y: ($0.1 + d) / (100 + 2 * d)) }
    return PortraitMark(points: points, region: region, rank: rank)
  }

  @Test("Only the lighter run opens, even on two vertices or a crop sampled at pixel centers")
  func interior() throws {
    for metric in [false, true] {
      let field = try field(metric: metric)
      let aspect = field.raster.sourceCropExtent?.aspectRatio ?? 2
      let sparse = mark([(20, 50), (180, 50)], metric: metric)
      let dense = mark([(20, 50), (50, 50), (80, 50), (120, 50), (150, 50), (180, 50)], metric: metric)
      for source in [sparse, dense] {
        let paths = try field.lostEdges([source], aspect: aspect, width: pen)
        try #require(paths.count == 2)
        let a = try #require(paths[0].last), b = try #require(paths[1].first)
        #expect(abs(a.x - 0.45) < 0.015 && abs(b.x - 0.55) < 0.015)
        #expect(paths.flatMap { $0 }.allSatisfy { $0.y == 0.5 })
        #expect(Array(paths[0].dropLast()) + paths[1].dropFirst() == source.points)
        #expect(try field.lostEdges([source], aspect: aspect, width: pen) == paths)
        try PortraitMarkGeometry.validate(paths, aspect: aspect, width: pen)
      }
    }
  }

  @Test("A fading end shortens in either travel direction without adding a fragment")
  func end() throws {
    let field = try field(light: 165...200)
    let forward = mark([(20, 50), (150, 50), (180, 50)])
    let backward = mark([(180, 50), (150, 50), (20, 50)])
    let a = try field.lostEdges([forward], aspect: 2, width: pen)
    let b = try field.lostEdges([backward], aspect: 2, width: pen)
    try #require(a.count == 1 && b.count == 1)
    let endA = try #require(a[0].last), endB = try #require(b[0].first)
    #expect(abs(endA.x - 0.825) < 0.01 && abs(endB.x - endA.x) < 1e-10)
    #expect(a[0].first == forward.points.first && b[0].last == backward.points.last)
  }

  @Test("Neither feature marks nor feature zones crossed by a longer outline lose ink")
  func anchors() throws {
    let source = mark([(20, 50), (180, 50)])
    let feature = mark([(20, 50), (180, 50)], region: .features)
    #expect(try field().lostEdges([feature], aspect: 2, width: pen) == [feature.points])
    #expect(try field(face: true).lostEdges([source], aspect: 2, width: pen) == [source.points])
    #expect(try field(light: nil).lostEdges([source], aspect: 2, width: pen) == [source.points])
  }

  @Test("A pale secondary fleck can disappear whole while the turn beside it survives")
  func flecks() throws {
    let fleck = mark([(92, 50), (98, 50)], rank: 0.7)
    let turn = mark([(102, 50), (106, 50), (106, 53)], rank: 0.7)
    let paths = try field().lostEdges([fleck, turn], aspect: 2, width: pen)
    #expect(paths == [turn.points])
  }

  @Test("A single lift on a loop leaves one continuous line through its original seam")
  func loop() throws {
    let source = mark([(40, 50), (160, 50), (160, 85), (40, 85), (40, 50)])
    let paths = try field(loop: true).lostEdges([source], aspect: 2, width: pen)
    try #require(paths.count == 1)
    #expect(Array(paths[0].dropFirst().dropLast()) == Array(source.points.dropFirst()))
    try PortraitMarkGeometry.validate(paths, aspect: 2, width: pen)
  }

  @Test("The lifted layer is shorter than the observed Flow contours")
  func observedBands() throws {
    let values: [Double] = (0..<(101 * 101)).map { i in
      // Straight bands fade near the right edge but remain continuous.
      let x = i % 101, y = i / 101
      let shade = 0.1 + 0.8 * max(0, min(1, Double(x - 80) / 18))
      return y % 16 < 8 ? 1 : shade
    }
    let raster = PortraitRaster(width: 101, height: 101, luminance: values,
      provenance: "fading-bands", analysisSummary: "Bands of decreasing contrast")
    let field = try PortraitMarkField(raster, preparing: .flow)
    let flow = try field.selectiveFlow(limit: 900)
    let proposed = try field.lostEdges(flow, aspect: 1, width: 0.4)
    let lost = try PortraitMarkGeometry.resolve(proposed, aspect: 1, width: 0.4)
    func length(_ paths: [[CGPoint]]) -> Double {
      var sum = 0.0
      for path in paths {
        for (a, b) in zip(path, path.dropFirst()) { sum += hypot(b.x - a.x, b.y - a.y) }
      }
      return sum
    }
    #expect(!lost.isEmpty && length(lost) < length(flow.map(\.points)))
    try PortraitMarkGeometry.validate(lost, aspect: 1, width: 0.4)
    let blank = PortraitRaster(width: 16, height: 16, luminance: Array(repeating: 1, count: 256),
      provenance: "no-edges", analysisSummary: "Uniform white")
    let empty = try PortraitMarkField(blank, preparing: .flow)
    #expect(try empty.lostEdges(empty.selectiveFlow(limit: 900), aspect: 1, width: 0.4).isEmpty)
  }

  @Test("Field scale limits lifts and prevents sub-pen fragments")
  func scale() throws {
    let field = try field()
    let source = mark([(80, 50), (120, 50)])
    let opened = try field.lostEdges([source], aspect: 2, width: pen)
    #expect(opened.count == 2)
    #expect(try field.lostEdges([source], aspect: 0.3, width: pen) == [source.points])
    #expect(try field.lostEdges([source], aspect: 2, width: 7) == [source.points])
    #expect(try field.lostEdges([source], aspect: .nan, width: pen).isEmpty)
    #expect(try field.lostEdges([source], aspect: 2, width: 0).isEmpty)
    #expect(try field.lostEdges([], aspect: 2, width: pen).isEmpty)
  }
}
