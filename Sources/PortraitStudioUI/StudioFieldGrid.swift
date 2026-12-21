import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PortraitArtists
import PortraitCore
import PortraitLibrary

extension StudioFlowGuide {
  /// The grid uses only the approved pixels. The original photo and uncropped
  /// face analysis stay local. The rulers lie outside the drawing field.
  static func grid(photo: StudioPreparedPhoto) throws -> Self {
    try Task.checkCancellation()
    guard let source = CGImageSourceCreateWithData(photo.png as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw StudioCropError.cropUnavailable }

    // The prepared raster dimensions are rounded independently. Restore the
    // actual field aspect ratio and compute each axis from its two edges.
    let field = photo.field
    let longest = max(field.width, field.height)
    let width = max(1, Int((1024 * (field.width / longest)).rounded()))
    let height = max(1, Int((1024 * (field.height / longest)).rounded()))
    let marginX = 64, marginY = 44
    let area = CGRect(x: marginX, y: marginY, width: width, height: height)
    let canvasWidth = width + 2 * marginX, canvasHeight = height + 2 * marginY
    guard let context = CGContext(data: nil, width: canvasWidth, height: canvasHeight, bitsPerComponent: 8,
      bytesPerRow: canvasWidth, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { throw PortraitDrawingError.unreadableImage }
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))
    context.draw(image, in: area)

    let font = CTFontCreateWithName("Menlo-Bold" as CFString, 22, nil)
    context.setFillColor(gray: 0, alpha: 1)
    func label(_ value: Double, x: CGFloat, y: CGFloat) {
      let text = NSAttributedString(string: String(format: "%.0f", value),
        attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
      let line = CTLineCreateWithAttributedString(text)
      let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
      context.textPosition = CGPoint(x: x - bounds.midX, y: y - bounds.midY)
      CTLineDraw(line, context)
    }

    // At most 14 intervals keep adjacent labels legible on wider fields.
    let step = 10 * ceil(longest / 140)
    let lines = CGMutablePath()
    for x in stride(from: 0.0, through: field.width, by: step) {
      let column = area.minX + area.width * (x / field.width)
      lines.move(to: CGPoint(x: column, y: area.minY))
      lines.addLine(to: CGPoint(x: column, y: area.maxY))
      label(x, x: column, y: area.minY / 2)
      label(x, x: column, y: area.maxY + area.minY / 2)
    }
    for y in stride(from: 0.0, through: field.height, by: step) {
      let row = area.minY + area.height * (y / field.height)
      lines.move(to: CGPoint(x: area.minX, y: row))
      lines.addLine(to: CGPoint(x: area.maxX, y: row))
      label(y, x: area.minX / 2, y: row)
      label(y, x: area.maxX + area.minX / 2, y: row)
    }

    // A light halo keeps the dashed lines readable over both dark and light areas.
    context.setStrokeColor(gray: 1, alpha: 0.55)
    context.setLineWidth(3)
    context.addPath(lines)
    context.strokePath()
    context.setStrokeColor(gray: 0, alpha: 0.55)
    context.stroke(area, width: 1)
    context.setLineWidth(1.5)
    context.setLineDash(phase: 0, lengths: [7, 4])
    context.addPath(lines)
    context.strokePath()
    guard let pixels = context.makeImage() else { throw PortraitDrawingError.unreadableImage }
    let geometry = """
      Dashed lines every \(step) field units. Read X rightward and Y upward from the lower-left photo corner. \
      The upper-right corner is (\(field.width), \(field.height)). For a point (u, v) measured from the \
      top left of the clean photo in pixels, X = \(field.width) * u / \(image.width), \
      Y = \(field.height) * (1 - v / \(image.height)). Omit the grid, frame, margins and labels from the drawing.
      """
    return try Self(png: PortraitImageAnalyzer.encodedImage(pixels), geometry: geometry, strokeCount: 0, pointCount: 0)
  }
}
