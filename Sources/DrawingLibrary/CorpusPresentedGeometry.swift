import CoreGraphics
import Foundation
import ImageIO
import PlotterModel
import PortraitCore

/// The exact ordered paths and appearance used by the population canvas.
/// Its portable raster is a reference viewport rather than a screen capture.
public struct CorpusPresentedGeometry: Codable, Equatable, Sendable {
  public static let renderer = "studio-population-canvas/1"
  public static let viewportInset = 8.0
  public static let referenceViewportSide = 640

  public let revision: String
  public let field: AxisAlignedBounds<FieldSpace>
  private let paths: [Path]

  private struct Path: Codable, Equatable, Sendable {
    let id: StrokeID
    let points: [Point2<FieldSpace>]
    let appearance: DrawingStrokeAppearance
    let width: Double?
    let isFrame: Bool
  }

  public init(field: AxisAlignedBounds<FieldSpace>, geometry: DrawingRenderGeometry<FieldSpace>) {
    revision = Self.renderer
    self.field = field
    paths = geometry.paths.map {
      Path(id: $0.id, points: $0.points, appearance: $0.appearance, width: $0.width, isFrame: $0.isFrame)
    }
  }

  func matchesArtwork(of program: DrawingProgram) -> Bool {
    field.minX == 0 && field.minY == 0 && field.maxX == program.fieldExtent.width &&
      field.maxY == program.fieldExtent.height && paths.count == program.strokes.count &&
      zip(paths, program.strokes).allSatisfy { $0.points == $1.path.points }
  }

  public func render() throws -> Data {
    guard revision == Self.renderer, paths.count <= DrawingExchangeLimits.maximumStrokes else {
      throw CorpusError.invalid("Unsupported presentation geometry.")
    }
    var pointsRemaining = DrawingExchangeLimits.maximumPoints
    var ids = Set<StrokeID>()
    for path in paths {
      guard path.points.count >= 2, path.points.count <= pointsRemaining,
        path.width.map({ $0.isFinite && $0 > 0 }) ?? true,
        ids.insert(path.id).inserted else { throw CorpusError.invalid("Invalid presented path.") }
      pointsRemaining -= path.points.count
    }
    let geometry = DrawingRenderGeometry(paths: paths.map {
      DrawingRenderPath(id: $0.id, points: $0.points, appearance: $0.appearance, width: $0.width, isFrame: $0.isFrame)
    })
    let side = Self.referenceViewportSide
    let viewport = CGRect(x: 0, y: 0, width: side, height: side)
    guard let transform = DrawingViewportTransform(source: field,
      in: viewport.insetBy(dx: Self.viewportInset, dy: Self.viewportInset), verticalAxis: .up),
      let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
      throw CorpusError.invalid("Invalid reference viewport.")
    }
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(viewport)
    context.translateBy(x: 0, y: viewport.height)
    context.scaleBy(x: 1, y: -1)
    context.setStrokeColor(CGColor(gray: 0, alpha: 1))
    let projected = transform.project(geometry)
    context.clip(to: projected.clipRect)
    for line in projected.lines { line.stroke(in: context) }

    let bytes = NSMutableData()
    guard let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil) else {
      throw CorpusError.invalid("The reference viewport could not be encoded.")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
      throw CorpusError.invalid("The reference viewport could not be encoded.")
    }
    return bytes as Data
  }
}
