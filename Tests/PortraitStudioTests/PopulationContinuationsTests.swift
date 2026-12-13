import CoreGraphics
import Foundation
@testable import PortraitArtists
import Testing

@Suite("Observed population endpoint continuations")
struct PopulationContinuationsTests {
  @Test("A photographed curving ridge continues a Flow endpoint without moving original vertices")
  func supportedCurve() throws {
    let fixture = try make(curved: true, extends: true, metric: true)
    let variants = try fixture.field.continuations(of: [fixture.mark], aspect: fixture.aspect, width: 0.4)
    let variant = try #require(variants.first)
    #expect(variants.count == 1 && variant.source == 0)
    let base = fixture.mark, mark = variant.mark
    #expect(mark.points.starts(with: base.points))
    #expect(mark.points.count >= base.points.count + 2)
    #expect(mark.points.dropFirst(base.points.count).contains { $0.y > base.points.last!.y + 0.0001 })
    #expect(mark.points.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
    #expect(mark.region == base.region && mark.salience == base.salience && mark.rank == base.rank)
    let measured = zip(mark.points, mark.points.dropFirst()).reduce(0.0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    #expect(abs(mark.length - measured) < 1e-12)
    #expect(mark.length > base.length)
    try PopulationGeometry.validate([mark.points], aspect: fixture.aspect, width: 0.4)
    let extra = Array(mark.points.dropFirst(base.points.count - 1))
    let reach = zip(extra, extra.dropFirst()).reduce(0.0) { sum, segment in
      let dx = Double(segment.1.x - segment.0.x) * fixture.aspect
      let dy = Double(segment.1.y - segment.0.y)
      return sum + 100 * hypot(dx, dy)
    }
    #expect(reach <= 3 + 1e-10)
  }

  @Test("Uniform pixels and a real photographed ending do not authorize extrapolation")
  func unsupported() throws {
    let ended = try make(curved: false, extends: false, metric: false)
    #expect(try ended.field.continuations(of: [ended.mark], aspect: ended.aspect, width: 0.4).isEmpty)
    let flat = PortraitRaster(width: 128, height: 96, luminance: Array(repeating: 0.5, count: 128 * 96),
      provenance: "synthetic-flat", analysisSummary: "No observed extension")
    let field = try PopulationMarkField(flat, traceFlow: false)
    #expect(try field.continuations(of: [ended.mark], aspect: ended.aspect, width: 0.4).isEmpty)
  }

  @Test("Beginning continuations preserve the original stored direction as an exact suffix")
  func beginning() throws {
    let fixture = try make(curved: true, extends: true, metric: false)
    let reversed = Array(fixture.mark.points.reversed())
    let base = PopulationMark(points: reversed, region: fixture.mark.region, salience: fixture.mark.salience,
      length: fixture.mark.length, rank: fixture.mark.rank)
    let variants = try fixture.field.continuations(of: [base], aspect: fixture.aspect, width: 0.4)
    let mark = try #require(variants.first?.mark)
    #expect(mark.points.suffix(base.points.count).elementsEqual(base.points))
    #expect(mark.points.count >= base.points.count + 2)
    try PopulationGeometry.validate([mark.points], aspect: fixture.aspect, width: 0.4)
  }

  @Test("Alternatives are resource bounded and invalid original geometry is not repaired")
  func limits() throws {
    let fixture = try make(curved: true, extends: true, metric: false)
    let marks = (0..<40).map { index in
      PopulationMark(points: fixture.mark.points, region: .features, salience: 0.9,
        length: fixture.mark.length, rank: Double(index) / 40)
    }
    let variants = try fixture.field.continuations(of: marks, aspect: fixture.aspect, width: 0.4)
    #expect(!variants.isEmpty && variants.count <= 32)
    #expect(Set(variants.map(\.source)).count == variants.count)
    for variant in variants {
      #expect(variant.mark.points.starts(with: marks[variant.source].points)
        || variant.mark.points.suffix(marks[variant.source].points.count).elementsEqual(marks[variant.source].points))
    }
    let invalid = PopulationMark(points: [CGPoint(x: -0.01, y: 0.5), CGPoint(x: 0.4, y: 0.5)],
      region: .features, salience: 0.9, length: 0.41, rank: 0)
    #expect(try fixture.field.continuations(of: [invalid], aspect: fixture.aspect, width: 0.4).isEmpty)
  }

  private func make(curved: Bool, extends: Bool, metric: Bool) throws -> (field: PopulationMarkField, mark: PopulationMark, aspect: Double) {
    let w = 128, h = 96
    var values = [Double](repeating: 1, count: w * h)
    for y in 0..<h {
      for x in 28...(extends ? 110 : 68) {
        let turn = curved ? 0.06 * pow(max(0, Double(x) - 68), 2) : 0
        let center = 46 + turn
        values[y * w + x] = 1 - 0.9 * exp(-0.5 * pow((Double(y) - center) / 0.65, 2))
      }
    }
    let extent = try metric ? PortraitSourceCropExtent(widthPixels: 301, heightPixels: 203) : nil
    let raster = PortraitRaster(width: w, height: h, luminance: values, provenance: "synthetic-observed-ridge",
      analysisSummary: "Known ridge and true ending", sourceCropExtent: extent)
    let offset = metric ? 0.5 : 0.0
    let points = [28.0, 48, 68].map { CGPoint(x: ($0 + offset) / (Double(w - 1) + 2 * offset),
      y: (46 + offset) / (Double(h - 1) + 2 * offset)) }
    let length = zip(points, points.dropFirst()).reduce(0.0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    let mark = PopulationMark(points: points, region: .features, salience: 0.9, length: length, rank: 0.1)
    return (try PopulationMarkField(raster, traceFlow: false), mark, extent?.aspectRatio ?? Double(w) / Double(h))
  }
}
