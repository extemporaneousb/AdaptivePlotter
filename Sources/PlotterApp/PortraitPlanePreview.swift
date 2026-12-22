import Foundation
import PlotterModel
import PortraitStudioUI
import SwiftUI

struct PortraitPlaneRenderGeometry {
  let regionRect: CGRect
  let regionOutline: [CGPoint]?
  let viewport: DrawingViewportGeometry
  let screenScale: Double

  var paths: [[CGPoint]] { viewport.lines.map(\.points) }
  var lineWidth: Double { viewport.lines.first?.paintWidth() ?? 1 }
}

/// Project a prepared schedule onto the drawing plane. The plan contributes
/// the viewport and placement only. All marks, widths and frame tags come
/// from the schedule, including any rounding or coalescing on the wire.
struct PortraitPlanePreview: Equatable {
  private let key: DrawingStudioPreview.ScheduledRenderKey
  private let bounds: AxisAlignedBounds<MachineSpace>
  private let camera: DrawingCameraGeometry?
  private let renderGeometry: DrawingRenderGeometry<MachineSpace>

  init(_ schedule: DrawingStudioPreview.Schedule) {
    key = schedule.key
    bounds = schedule.plan.drawableRegion.effectiveBounds
    camera = schedule.plan.placement.cameraGeometry
    renderGeometry = schedule.geometry
  }

  func geometry(in size: CGSize) -> PortraitPlaneRenderGeometry? {
    guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
    let viewport = CGRect(origin: .zero, size: size)
    if let camera {
      guard let corners = try? bounds.corners.map({ try camera.cameraFromMachine.applying(to: $0) }),
        let minX = corners.map(\.x).min(), let maxX = corners.map(\.x).max(),
        let minY = corners.map(\.y).min(), let maxY = corners.map(\.y).max(),
        let cameraBounds = try? AxisAlignedBounds<CameraPixelSpace>(minX: minX,
          minY: minY, maxX: maxX, maxY: maxY),
        let transform = DrawingViewportTransform(source: cameraBounds, in: viewport, verticalAxis: .down),
        let projected = try? renderGeometry.projected(using: camera.cameraFromMachine.applying(to:),
          widthScale: camera.maximumPixelsPerControllerUnit) else { return nil }
      return .init(regionRect: transform.rect, regionOutline: corners.map(transform.point),
        viewport: transform.project(projected), screenScale: transform.scale)
    }
    guard let transform = DrawingViewportTransform(source: bounds, in: viewport, verticalAxis: .up)
    else { return nil }
    return .init(regionRect: transform.rect, regionOutline: nil,
      viewport: transform.project(renderGeometry), screenScale: transform.scale)
  }
}

/// Screen-space commands shared by the cached and uncached SwiftUI preview.
struct PortraitPlaneDrawing {
  let outline: Path
  var paths: [Path] { artwork.paths }
  var lineWidth: Double { artwork.widths.first ?? 1 }
  let pointCount: Int
  private let artwork: DrawingViewportPaint

  init?(preview: PortraitPlanePreview, size: CGSize) {
    guard let geometry = preview.geometry(in: size) else { return nil }
    let region = geometry.regionOutline.map { points in
      Path { path in
        path.addLines(points)
        path.closeSubpath()
      }
    }
    outline = region ?? Path(geometry.regionRect)
    artwork = DrawingViewportPaint(geometry.viewport, clippingPath: region)
    pointCount = geometry.viewport.lines.reduce(0) { $0 + $1.points.count }
  }

  func draw(in context: inout GraphicsContext) {
    artwork.draw(in: context)
    context.stroke(outline, with: .color(.gray.opacity(0.5)), lineWidth: 1)
  }
}

/// One viewport-sized entry per mounted preview. Mutable cache state is confined
/// to the view's main actor; Canvas receives only immutable drawing commands.
@MainActor
final class PortraitPlanePreviewCache: ObservableObject {
  private let maximumPoints: Int
  private let maximumStrokes: Int

  init(maximumPoints: Int = 200_000, maximumStrokes: Int = 10_000) {
    self.maximumPoints = maximumPoints
    self.maximumStrokes = maximumStrokes
  }

  // The schedule's immutable path buffers are shared with the mounted view.
  private var key: PortraitPlanePreview?
  private var size: CGSize?
  private var drawing: PortraitPlaneDrawing?
  private(set) var buildCount = 0
  private(set) var hitCount = 0
  var retainedPointCount: Int { drawing?.pointCount ?? 0 }

  func resolve(_ preview: PortraitPlanePreview, size: CGSize) -> PortraitPlaneDrawing? {
    if key == preview, self.size == size {
      hitCount += 1
      return drawing
    }
    buildCount += 1
    let result = PortraitPlaneDrawing(preview: preview, size: size)
    // Oversized drawings still paint in full, but never become retained buffers.
    if let result, result.pointCount <= maximumPoints,
      result.paths.count <= maximumStrokes {
      key = preview
      self.size = size
      drawing = result
    } else {
      key = nil
      self.size = nil
      drawing = nil
    }
    return result
  }
}
