import AppKit
import SwiftUI
import PortraitArtists

/// Oriented original coordinates, top-left origin. Letterboxing never enters the region.
package enum PortraitPhotoRegionGeometry {
  package static func imageRect(image: CGSize, viewport: CGSize) -> CGRect {
    guard image.width > 0, image.height > 0, viewport.width > 0, viewport.height > 0 else { return .zero }
    let scale = min(viewport.width / image.width, viewport.height / image.height)
    let size = CGSize(width: image.width * scale, height: image.height * scale)
    return CGRect(x: (viewport.width - size.width) / 2, y: (viewport.height - size.height) / 2, width: size.width, height: size.height)
  }
  package static func display(_ region: PortraitNormalizedRegion, in rect: CGRect) -> CGRect {
    CGRect(x: rect.minX + region.x * rect.width, y: rect.minY + region.y * rect.height, width: region.width * rect.width, height: region.height * rect.height)
  }
}

package struct PortraitPhotoRegionView: NSViewRepresentable {
  let image: NSImage
  @Binding var region: PortraitNormalizedRegion?
  var selectionOnly: Bool
  var changed: () -> Void
  package func makeNSView(context: Context) -> PortraitPhotoRegionNSView { PortraitPhotoRegionNSView() }
  package func updateNSView(_ view: PortraitPhotoRegionNSView, context: Context) {
    view.image = image; view.region = region; view.selectionOnly = selectionOnly
    view.canEdit = context.environment.isEnabled
    view.changed = { region = $0; changed() }; view.needsDisplay = true
  }
}

package final class PortraitPhotoRegionNSView: NSView {
  package var image: NSImage? {
    didSet { if image !== oldValue { drag = nil } }
  }
  package var region: PortraitNormalizedRegion?
  package var selectionOnly = false {
    didSet { if selectionOnly { drag = nil } }
  }
  var canEdit = true {
    didSet { if !canEdit { drag = nil } }
  }
  package var changed: ((PortraitNormalizedRegion) -> Void)?
  private enum Action {
    case create
    case move(PortraitNormalizedRegion)
    case resize(PortraitNormalizedRegion, left: Bool, top: Bool)
  }
  private var drag: (origin: CGPoint, fit: CGRect, action: Action)?
  override package var isFlipped: Bool { true }
  override package var acceptsFirstResponder: Bool { true }
  override package init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityElement(true); setAccessibilityRole(.image)
    setAccessibilityIdentifier("portraitStudio.regionCanvas")
    setAccessibilityLabel("Photo region. Drag inside to move, drag corners to resize, or drag outside to select a new region.")
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  override package func draw(_ dirtyRect: NSRect) {
    NSColor.controlBackgroundColor.setFill(); bounds.fill()
    guard let image else { return }
    let fit = PortraitPhotoRegionGeometry.imageRect(image: image.size, viewport: bounds.size)
    if selectionOnly, let r = region {
      let source = NSRect(x: r.x * image.size.width, y: (1-r.y-r.height) * image.size.height, width: r.width * image.size.width, height: r.height * image.size.height)
      let target = PortraitPhotoRegionGeometry.imageRect(image: source.size, viewport: bounds.size)
      image.draw(in: target, from: source, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    } else {
      image.draw(in: fit, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      if let region {
        let selection = PortraitPhotoRegionGeometry.display(region, in: fit)
        let shade = NSBezierPath(rect: fit); shade.append(NSBezierPath(rect: selection)); shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.35).setFill(); shade.fill()
        NSColor.controlAccentColor.setStroke(); let path = NSBezierPath(rect: selection); path.lineWidth = 2; path.stroke()
        NSColor.controlAccentColor.setFill()
        for point in corners(selection) { NSBezierPath(ovalIn: CGRect(x: point.x-5, y: point.y-5, width: 10, height: 10)).fill() }
      }
    }
  }
  private func corners(_ rect: CGRect) -> [CGPoint] {
    [.init(x: rect.minX, y: rect.minY), .init(x: rect.maxX, y: rect.minY), .init(x: rect.minX, y: rect.maxY), .init(x: rect.maxX, y: rect.maxY)]
  }
  override package func mouseDown(with event: NSEvent) {
    drag = nil
    guard canEdit, !selectionOnly, let image else { return }
    let point = convert(event.locationInWindow, from: nil)
    let fit = PortraitPhotoRegionGeometry.imageRect(image: image.size, viewport: bounds.size)
    guard !fit.isEmpty else { return }
    if let region {
      let selection = PortraitPhotoRegionGeometry.display(region, in: fit)
      // Small selections can have overlapping hit targets.
      func distance(_ p: CGPoint) -> CGFloat { hypot(p.x - point.x, p.y - point.y) }
      if let corner = corners(selection).min(by: { distance($0) < distance($1) }), distance(corner) < 14 {
        drag = (point, fit, .resize(region, left: corner.x == selection.minX, top: corner.y == selection.minY))
        return
      }
      if selection.contains(point) {
        drag = (point, fit, .move(region))
        return
      }
    }
    if fit.contains(point) { drag = (point, fit, .create) }
  }
  override package func mouseDragged(with event: NSEvent) {
    guard let (origin, fit, action) = drag, let image else { return }
    guard fit == PortraitPhotoRegionGeometry.imageRect(image: image.size, viewport: bounds.size) else {
      drag = nil
      return
    }
    let point = convert(event.locationInWindow, from: nil)
    let dx = (point.x - origin.x) / fit.width, dy = (point.y - origin.y) / fit.height
    let next: PortraitNormalizedRegion
    switch action {
    case .move(let r):
      next = .init(x: max(0, min(1 - r.width, r.x + dx)), y: max(0, min(1 - r.height, r.y + dy)),
        width: r.width, height: r.height)
    case .resize(let r, let left, let top):
      // Keep the opposite corner pinned, even at the minimum size. Use deltas
      // from mouse-down so grabbing the edge of a handle never snaps to its center.
      func resized(_ start: Double, _ length: Double, _ delta: Double, _ leading: Bool) -> (Double, Double) {
        let minimum = min(0.02, length)
        if leading {
          let end = start + length
          let first = max(0, min(end - minimum, start + delta))
          return (first, end - first)
        }
        return (start, min(1 - start, max(minimum, length + delta)))
      }
      let (x, width) = resized(r.x, r.width, dx, left)
      let (y, height) = resized(r.y, r.height, dy, top)
      next = .init(x: x, y: y, width: width, height: height)
    case .create:
      let ox = (origin.x - fit.minX) / fit.width, oy = (origin.y - fit.minY) / fit.height
      let px = max(0, min(1, ox + dx)), py = max(0, min(1, oy + dy))
      let x = min(0.98, min(ox, px)), y = min(0.98, min(oy, py))
      next = .init(x: x, y: y, width: min(1 - x, max(0.02, abs(px - ox))),
        height: min(1 - y, max(0.02, abs(py - oy))))
    }
    region = next; changed?(next); needsDisplay = true
  }
  override package func mouseUp(with event: NSEvent) { drag = nil }
}
