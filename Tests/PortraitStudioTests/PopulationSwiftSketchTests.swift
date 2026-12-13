import CoreGraphics
import Foundation
import ImageIO
import PortraitArtists
import Testing

@Suite("Population SwiftSketch crop transforms")
struct PopulationSwiftSketchTests {
  @Test("Fractional source aspect, square padding and Y-down restoration agree")
  func sourceMetric() throws {
    // Rounded analysis samples have a different aspect from the actual crop.
    let raster = try image(width: 5, height: 4, sourceWidth: 8, sourceHeight: 3)
    let crop = try PopulationSwiftSketch.cropRect(for: raster)
    #expect(crop == CGRect(x: 0, y: 0.3125, width: 1, height: 0.375))
    let raw = try curves(Array(repeating: line(from: [0, 70], to: [224, 154]), count: 32))
    let paths = try PopulationSwiftSketch.convertedPaths(raw: raw, raster: raster, width: 0.3)
    #expect(paths.count == 32)
    try expect(try #require(paths.first?.first), x: 0, y: 0)
    try expect(try #require(paths.first?.last), x: 1, y: 1)
    let png = try PopulationSwiftSketch.inputPNG(for: raster)
    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == 448 && image.height == 448)
  }

  @Test("Portrait input unpads X without stretching or a second Y flip")
  func tallCrop() throws {
    let raster = try image(width: 4, height: 5, sourceWidth: 3, sourceHeight: 8)
    #expect(try PopulationSwiftSketch.cropRect(for: raster) == CGRect(x: 0.3125, y: 0, width: 0.375, height: 1))
    let raw = try curves(Array(repeating: line(from: [70, 224], to: [154, 0]), count: 32))
    let paths = try PopulationSwiftSketch.convertedPaths(raw: raw, raster: raster, width: 0.3)
    try expect(try #require(paths.first?.first), x: 0, y: 1)
    try expect(try #require(paths.first?.last), x: 1, y: 0)
  }

  @Test("Valid curves entering white padding are discarded whole, in order")
  func discardWithoutClipping() throws {
    let raster = try image(width: 8, height: 4, sourceWidth: 2, sourceHeight: 1)
    let retained = line(from: [0, 56], to: [224, 168])
    let reverse = line(from: [224, 168], to: [0, 56])
    var fixture = Array(repeating: retained, count: 32)
    // Endpoints are inside; the curve's interior leaves the unpadded crop.
    fixture[1] = [[0, 112], [70, 0], [154, 0], [224, 112]]
    fixture[2] = reverse
    // A valid open curve entirely within the square's white padding.
    fixture[3] = line(from: [112, 8], to: [180, 16])
    let paths = try PopulationSwiftSketch.convertedPaths(raw: curves(fixture), raster: raster, width: 0.3)
    #expect(paths.count == 30)
    try expect(try #require(paths[0].first), x: 0, y: 0)
    try expect(try #require(paths[1].first), x: 1, y: 1)
    #expect(paths.allSatisfy { $0.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) } })
  }

  @Test("Degenerate raw curves retain the canonical converter rejection")
  func degenerateRaw() throws {
    let raster = try image(width: 4, height: 4, sourceWidth: 1, sourceHeight: 1)
    let raw = try curves(Array(repeating: Array(repeating: [112.0, 112], count: 4), count: 32))
    #expect(throws: (any Error).self) {
      try PopulationSwiftSketch.convertedPaths(raw: raw, raster: raster, width: 0.3)
    }
  }

  @Test("Raw square violations retain the canonical converter error instead of fabricated curves")
  func invalidRaw() throws {
    let raster = try image(width: 4, height: 4, sourceWidth: 1, sourceHeight: 1)
    let invalid = try curves(Array(repeating: line(from: [-1, 0], to: [224, 224]), count: 32))
    #expect(throws: (any Error).self) {
      try PopulationSwiftSketch.convertedPaths(raw: invalid, raster: raster, width: 0.3)
    }
    let paddingOnly = try curves(Array(repeating: line(from: [0, 0], to: [224, 1]), count: 32))
    let wide = try image(width: 8, height: 4, sourceWidth: 2, sourceHeight: 1)
    #expect(throws: (any Error).self) {
      try PopulationSwiftSketch.convertedPaths(raw: paddingOnly, raster: wide, width: 0.3)
    }
  }

  private func image(width: Int, height: Int, sourceWidth: Double, sourceHeight: Double) throws -> PortraitRaster {
    PortraitRaster(width: width, height: height, luminance: Array(repeating: 0.25, count: width * height),
      provenance: "synthetic-model-crop", analysisSummary: "Synthetic transform fixture",
      sourceCropExtent: try PortraitSourceCropExtent(widthPixels: sourceWidth, heightPixels: sourceHeight))
  }

  private func line(from a: [Double], to b: [Double]) -> [[Double]] {
    [a, [a[0] + (b[0] - a[0]) / 3, a[1] + (b[1] - a[1]) / 3],
      [a[0] + 2 * (b[0] - a[0]) / 3, a[1] + 2 * (b[1] - a[1]) / 3], b]
  }

  private func curves(_ value: [[[Double]]]) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["schema_version": 1, "canvas_width": 224, "canvas_height": 224,
      "coordinate_space": "image-pixels-y-down", "curve_kind": "ordered-open-cubic",
      "refined": value, "refined_normalized": value, "diffusion_normalized": value], options: [.sortedKeys])
  }

  private func expect(_ point: CGPoint, x: Double, y: Double) throws {
    #expect(abs(point.x - x) < 1e-10)
    #expect(abs(point.y - y) < 1e-10)
  }
}
