import PlotterModel
import SwiftUI

/// SwiftUI host for the portable viewport paths. Host-specific overlays and
/// guides can draw separately around this clipped artwork.
package struct DrawingViewportPaint {
  package let paths: [Path]
  package let widths: [Double]
  private let clip: Path

  package init(_ geometry: DrawingViewportGeometry, clippingPath: Path? = nil) {
    paths = geometry.lines.map { Path($0.cgPath) }
    widths = geometry.lines.map { $0.paintWidth() }
    clip = clippingPath ?? Path(geometry.clipRect)
  }

  package func draw(in context: GraphicsContext, color: Color = .black) {
    var artwork = context
    artwork.clip(to: clip)
    for (path, width) in zip(paths, widths) {
      artwork.stroke(path, with: .color(color),
        style: SwiftUI.StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
  }
}
