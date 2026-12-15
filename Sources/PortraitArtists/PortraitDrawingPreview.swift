import Foundation
import CoreGraphics
import ImageIO
import PlotterModel
import PortraitCore

package enum PortraitDrawingPreview {
  package static let rendererRevision = "drawing-render-geometry-v4"

  package static func png(_ drawing: Drawing, removed: Set<Int> = []) throws -> Data {
    let appearance: DrawingStrokeAppearance? = drawing.units.nominalPenWidthMM == nil ? .unknown : nil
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
    let rect = CGRect(origin: .zero, size: viewport)
    guard let transform = DrawingViewportTransform(source: bounds, in: rect, verticalAxis: .up)
    else { throw DrawingExchangeError.malformed("Invalid drawing preview viewport.") }
    let geometry = DrawingRenderGeometry.authored(program, physicalHeightMM: physicalHeightMM,
      appearance: appearance, excluding: excludedIDs(program, removed))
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

  /// Replay of an older training item with no retained PNG. The former field
  /// metric and bitmap dimensions remain part of that recorded presentation.
  package static func historicalPNG(_ program: DrawingProgram, removed: Set<Int> = []) throws -> Data {
    let scale = 640 / max(program.fieldExtent.width, program.fieldExtent.height)
    let size = CGSize(width: max(1, ceil(program.fieldExtent.width * scale)),
      height: max(1, ceil(program.fieldExtent.height * scale)))
    let geometry = DrawingRenderGeometry.authored(program, physicalHeightMM: program.fieldExtent.height,
      excluding: excludedIDs(program, removed))
    let projected = DrawingViewportGeometry(geometry, point: { CGPoint(x: $0.x * scale, y: $0.y * scale) },
      widthScale: scale, clipRect: CGRect(origin: .zero, size: size))
    let context = try makeContext(viewport: size, backingScale: 1)
    for line in projected.lines { line.stroke(in: context) }
    guard let image = context.makeImage() else {
      throw DrawingExchangeError.malformed("Cannot create a drawing preview.")
    }
    return try png(image)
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

  private static func png(_ image: CGImage, revision: String? = nil) throws -> Data {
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
