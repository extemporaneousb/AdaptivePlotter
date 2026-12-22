import CoreGraphics
import PlotterModel
import PortraitCore

/// Selection and native paint use the same projected paths and line widths.
package struct PortraitLineSelectionGeometry {
  package typealias Line = DrawingViewportGeometry.Line

  package let transform: DrawingViewportTransform<FieldSpace>?
  let projected: DrawingViewportGeometry
  package var lines: [Line] { projected.lines }
  package var page: CGRect { transform?.rect ?? .zero }
  package var clipRect: CGRect { projected.clipRect }

  package init(artwork: ArtistArtwork, size: CGSize) {
    self.init(extent: artwork.program.fieldExtent, size: size, artwork: artwork)
  }

  init(blank extent: Size2<FieldSpace>, size: CGSize) {
    self.init(extent: extent, size: size, artwork: nil)
  }

  private init(extent: Size2<FieldSpace>, size: CGSize, artwork: ArtistArtwork?) {
    let field = try? AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0,
      maxX: extent.width, maxY: extent.height)
    let margin = max(0, min(16, (min(size.width, size.height) - 1) / 2))
    let area = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin)
    transform = field.flatMap { DrawingViewportTransform(source: $0, in: area, verticalAxis: .up) }
    let source = artwork?.geometry ?? DrawingRenderGeometry<FieldSpace>(paths: [])
    projected = transform?.project(source) ?? DrawingViewportGeometry(DrawingRenderGeometry<FieldSpace>(paths: []),
      point: { _ in .zero }, widthScale: 1, clipRect: .zero)
  }

  package func hit(_ point: CGPoint, excluding: Set<StrokeID>, tolerance: CGFloat = 7) -> StrokeID? {
    projected.hit(point, excluding: excluding, tolerance: tolerance)
  }

  package func lasso(_ polygon: [CGPoint], excluding: Set<StrokeID>) -> Set<StrokeID> {
    projected.lasso(polygon, excluding: excluding)
  }
}
