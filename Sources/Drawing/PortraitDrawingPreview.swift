import Foundation
import CoreGraphics
import ImageIO
import PlotterModel

package enum PortraitDrawingPreview {
  package static let rendererRevision = "drawing-render-geometry-v4"

  package static let comparisonRenderer = "studio-population-canvas/1"
  package static let comparisonSide = 640
  package static let comparisonInset = 8.0

  /// The comparison is a fixed field-space view of the compiled centerlines.
  /// Unknown physical width remains unknown, even when a reference pen is shown.
  package static func referenceGeometry(_ program: DrawingProgram) -> DrawingRenderGeometry<FieldSpace> {
    let authored = DrawingRenderGeometry.authored(program, physicalHeightMM: 100)
    return .init(paths: authored.paths.map {
      .init(id: $0.id, points: $0.points, appearance: .unknown, width: $0.width)
    })
  }

  package static func referenceImage(_ program: DrawingProgram) throws -> CGImage {
    let bounds = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0,
      maxX: program.fieldExtent.width, maxY: program.fieldExtent.height)
    return try referenceImage(field: bounds, geometry: referenceGeometry(program))
  }

  /// Also used when verifying historical, geometry-only comparison evidence.
  package static func referenceImage(field: AxisAlignedBounds<FieldSpace>,
    geometry: DrawingRenderGeometry<FieldSpace>) throws -> CGImage {
    try image(field: field, geometry: geometry, viewport: CGSize(width: comparisonSide, height: comparisonSide),
      backingScale: 1, inset: comparisonInset)
  }

  package static func referencePNG(_ program: DrawingProgram) throws -> Data {
    try png(referenceImage(program))
  }

  package static func png(_ drawing: Drawing, removed: Set<Int> = []) throws -> Data {
    if drawing.usesComparisonPreview && removed.isEmpty { return try referencePNG(drawing.program) }
    let appearance = drawing.referenceAppearance
    return try png(drawing.program, removed: removed,
      physicalHeightMM: drawing.units.intendedPhysicalFieldMM?.height ?? 100, appearance: appearance)
  }

  package static func png(_ program: DrawingProgram, removed: Set<Int> = [],
    physicalHeightMM: Double = 100, appearance: DrawingStrokeAppearance? = nil) throws -> Data {
    let width = program.fieldExtent.width, height = program.fieldExtent.height
    let maximum = max(width, height)
    let size = CGSize(width: max(1, ceil(640 * (width / maximum))),
      height: max(1, ceil(640 * (height / maximum))))
    return try png(image(program, viewport: size, backingScale: 1,
      physicalHeightMM: physicalHeightMM, appearance: appearance, removed: removed),
      revision: rendererRevision)
  }

  package static func image(_ program: DrawingProgram, viewport: CGSize, backingScale: Double,
    physicalHeightMM: Double, appearance: DrawingStrokeAppearance? = nil,
    removed: Set<Int> = []) throws -> CGImage {
    let bounds = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0,
      maxX: program.fieldExtent.width, maxY: program.fieldExtent.height)
    let geometry = DrawingRenderGeometry.authored(program, physicalHeightMM: physicalHeightMM,
      appearance: appearance, excluding: excludedIDs(program, removed))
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

  private static func excludedIDs(_ program: DrawingProgram, _ removed: Set<Int>) -> Set<StrokeID> {
    Set(removed.lazy.filter { program.strokes.indices.contains($0) }.map { program.strokes[$0].id })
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

  package static func png(_ image: CGImage, revision: String? = nil) throws -> Data {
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

extension Drawing {
  package var usesComparisonPreview: Bool {
    // A field-space comparison has no calibrated placement. Artist identity
    // cannot select a renderer or make an unknown physical width known.
    units.intendedPhysicalFieldMM == nil
  }

  package var referenceAppearance: DrawingStrokeAppearance? {
    units.nominalPenWidthMM == nil && !usesComparisonPreview ? .unknown : nil
  }
}
