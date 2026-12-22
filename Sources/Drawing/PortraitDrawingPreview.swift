import Foundation
import CoreGraphics
import ImageIO
import PlotterModel

package enum PortraitDrawingPreview {
  package static let rendererRevision = "drawing-render-geometry-v4"

  package static let artworkRenderer = "studio-artwork/2"
  package static let comparisonRenderer = "studio-population-canvas/1"
  package static let comparisonSide = 640
  package static let comparisonInset = 8.0

  /// Low-level rasterizer shared by admitted artwork and verification of
  /// archived geometry. App views take ArtistArtwork, never arbitrary paths.
  static func referenceImage(field: AxisAlignedBounds<FieldSpace>,
    geometry: DrawingRenderGeometry<FieldSpace>) throws -> CGImage {
    try image(field: field, geometry: geometry, viewport: CGSize(width: comparisonSide, height: comparisonSide),
      backingScale: 1, inset: comparisonInset)
  }

  package static func referencePNG(_ program: DrawingProgram) throws -> Data {
    try ArtistArtwork(program).referencePNG()
  }

  package static func png(_ drawing: Drawing, removed: Set<Int> = []) throws -> Data {
    try ArtistArtwork(drawing: drawing, removed: removed).referencePNG()
  }

  /// Old corpus receipts include the exact historical pixels. Kept solely
  /// for byte verification and offline renderer diagnostics.
  package static func verifiesReference(_ bytes: Data, field: AxisAlignedBounds<FieldSpace>,
    geometry: DrawingRenderGeometry<FieldSpace>) throws -> Bool {
    try png(referenceImage(field: field, geometry: geometry)) == bytes
  }

  package static func verifiesLegacy(_ bytes: Data, program: DrawingProgram,
    physicalHeightMM: Double = 100, appearance: DrawingStrokeAppearance? = nil) throws -> Bool {
    let width = program.fieldExtent.width, height = program.fieldExtent.height
    let maximum = max(width, height)
    let size = CGSize(width: max(1, ceil(640 * (width / maximum))),
      height: max(1, ceil(640 * (height / maximum))))
    return try png(legacyImage(program, viewport: size, backingScale: 1,
      physicalHeightMM: physicalHeightMM, appearance: appearance),
      revision: rendererRevision) == bytes
  }

  static func legacyImage(_ program: DrawingProgram, viewport: CGSize, backingScale: Double,
    physicalHeightMM: Double, appearance: DrawingStrokeAppearance? = nil) throws -> CGImage {
    let bounds = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0,
      maxX: program.fieldExtent.width, maxY: program.fieldExtent.height)
    let geometry = DrawingRenderGeometry.authored(program, physicalHeightMM: physicalHeightMM,
      appearance: appearance)
    return try image(field: bounds, geometry: geometry, viewport: viewport, backingScale: backingScale, inset: 0)
  }

  private static func image(field: AxisAlignedBounds<FieldSpace>, geometry: DrawingRenderGeometry<FieldSpace>,
    viewport: CGSize, backingScale: Double, inset: Double) throws -> CGImage {
    let rect = CGRect(origin: .zero, size: viewport).insetBy(dx: inset, dy: inset)
    guard let transform = DrawingViewportTransform(source: field, in: rect, verticalAxis: .up)
    else { throw DrawingExchangeError.malformed("Invalid drawing preview viewport.") }
    let projected = transform.project(geometry)

    let context = try makeContext(viewport: viewport, backingScale: backingScale)
    context.scaleBy(x: backingScale, y: backingScale)
    context.translateBy(x: 0, y: viewport.height)
    context.scaleBy(x: 1, y: -1)
    context.clip(to: projected.clipRect)
    for line in projected.lines { line.stroke(in: context) }
    guard let image = context.makeImage() else {
      throw DrawingExchangeError.malformed("Cannot create a drawing preview.")
    }
    return image
  }

  private static func makeContext(viewport: CGSize, backingScale: Double) throws -> CGContext {
    let width = ceil(viewport.width * backingScale), height = ceil(viewport.height * backingScale)
    guard backingScale.isFinite, backingScale > 0, width > 0, height > 0,
      width <= 4096, height <= 4096,
      let context = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8,
        bytesPerRow: Int(width) * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
      throw DrawingExchangeError.malformed("Cannot create a drawing preview.")
    }
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setStrokeColor(CGColor(gray: 0, alpha: 1))
    return context
  }

  static func png(_ image: CGImage, revision: String? = nil) throws -> Data {
    let bytes = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)
    else { throw DrawingExchangeError.malformed("Cannot encode a drawing preview.") }
    let properties: CFDictionary? = revision.map {
      [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGSoftware: $0]] as CFDictionary
    }
    CGImageDestinationAddImage(destination, image, properties)
    guard CGImageDestinationFinalize(destination) else {
      throw DrawingExchangeError.malformed("Preview encoding failed.")
    }
    return bytes as Data
  }
}
