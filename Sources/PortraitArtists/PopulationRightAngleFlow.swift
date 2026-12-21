import Foundation
import PlotterModel

extension PopulationMarkField {
  /// Fit a separate grid to each observed contour, so neighboring marks do
  /// not jump to the same global rows. All distances use the Drawing field.
  func rightAngleFlow(_ marks: [PopulationMark], aspect: Double, width pen: Double) throws -> [[CGPoint]] {
    try Task.checkCancellation()
    let fieldWidth = 100 * aspect
    let minimum = DrawingMaterialGeometryPolicy.minimumCenterlineSpacing(width: pen)
    guard fieldWidth.isFinite, fieldWidth > 0, minimum.isFinite, minimum > 0, min(width, height) >= 3
    else { return [] }

    var output = [[CGPoint]]()
    for mark in marks where mark.points.count >= 2 {
      try Task.checkCancellation()
      guard mark.points.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else { continue }
      let pitch = pen * (mark.region == .features ? 2 : 3.5)
      let points = mark.points.map { CGPoint(x: $0.x * fieldWidth, y: $0.y * 100) }
      let x = FlowAxis(points.map(\.x), pitch: pitch, minimum: minimum, pixels: width)
      let y = FlowAxis(points.map(\.y), pitch: pitch, minimum: minimum, pixels: height)
      let anchors = try PortraitVectorizer.simplify(points, tolerance: 0.4 * pitch).map {
        CGPoint(x: x.index($0.x), y: y.index($0.y))
      }
      func unit(_ p: CGPoint) -> CGPoint {
        CGPoint(x: x.coordinate(p.x) / fieldWidth, y: y.coordinate(p.y) / 100)
      }
      let closed = anchors.first == anchors.last
      var area = 0.0
      if closed {
        for (a, b) in zip(anchors, anchors.dropFirst()) { area += a.x * b.y - b.x * a.y }
      }

      // Coalesce straight runs and cancel immediate backtracking. A diagonal
      // chord needs one decision per row or column crossed on its shorter axis.
      var path = [CGPoint]()
      func straight(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Bool {
        (a.x == b.x && b.x == c.x) || (a.y == b.y && b.y == c.y)
      }
      func append(_ p: CGPoint) {
        if path.count >= 2, straight(path[path.count - 2], path[path.count - 1], p) {
          path.removeLast()
        }
        if path.last != p { path.append(p) }
      }
      append(unit(anchors[0]))
      for (previous, target) in zip(anchors, anchors.dropFirst()) {
        let dx = target.x - previous.x, dy = target.y - previous.y
        let count = max(1, Int(min(abs(dx), abs(dy))))
        for i in 1...count {
          if i.isMultiple(of: 64) { try Task.checkCancellation() }
          let t = Double(i) / Double(count)
          let next = CGPoint(x: previous.x + (dx * t).rounded(), y: previous.y + (dy * t).rounded())
          let a = path[path.count - 1], b = unit(next)
          if a.x != b.x && a.y != b.y {
            let horizontal = CGPoint(x: b.x, y: a.y), vertical = CGPoint(x: a.x, y: b.y)
            let h = support(a, horizontal) + support(horizontal, b)
            let v = support(a, vertical) + support(vertical, b)
            // Equal evidence on a loop favors the outside corner so a small
            // diamond does not fold back over its center.
            let tie = closed ? (dx * dy > 0) == (area > 0) : a.x < b.x
            append(h > v || (h == v && tie) ? horizontal : vertical)
          }
          append(b)
        }
      }
      // A loop may start halfway along a run. Move its seam to a true turn.
      var first = 0
      while closed, path.count - first >= 5, straight(path[path.count - 2], path[first], path[first + 1]) {
        first += 1
        append(path[first])
      }
      if path.count - first >= (closed ? 5 : 2) {
        output.append(first == 0 ? path : Array(path[first...]))
      }
    }
    return output
  }

  /// Measure both edges and narrow ridges across each candidate leg.
  private func support(_ a: CGPoint, _ b: CGPoint) -> Double {
    let offset = raster.sourceCropExtent == nil ? 0.0 : 0.5
    let w = Double(width - 1) + 2 * offset, h = Double(height - 1) + 2 * offset
    let dx = (b.x - a.x) * w, dy = (b.y - a.y) * h
    let nx = dy == 0 ? 0.0 : 1.25, ny = dx == 0 ? 0.0 : 1.25
    var total = 0.0
    for t in [0.25, 0.5, 0.75] {
      let x = a.x * w - offset + dx * t, y = a.y * h - offset + dy * t
      let center = sample(raster.luminance, CGPoint(x: x, y: y))
      let left = sample(raster.luminance, CGPoint(x: x - nx, y: y - ny))
      let right = sample(raster.luminance, CGPoint(x: x + nx, y: y + ny))
      total += max(abs(left - right), abs(center - (left + right) * 0.5))
    }
    return total * (abs(dx) + abs(dy))
  }
}

/// Spread whole intervals between observed extrema. A sub-spacing excursion
/// becomes a single centerline, and even a very fine pen cannot force more
/// intervals than there are pixels in the analysis.
private struct FlowAxis {
  let low, high, intervals: Double

  init(_ values: [CGFloat], pitch: Double, minimum: Double, pixels: Int) {
    low = values.min() ?? 0
    high = values.max() ?? 0
    let span = high - low
    intervals = span <= minimum ? 0 : min(Double(pixels), max(1, floor(span / pitch)))
  }

  func index(_ value: Double) -> Double {
    intervals == 0 ? 0 : ((value - low) / (high - low) * intervals).rounded()
  }

  func coordinate(_ index: Double) -> Double {
    if intervals == 0 { return low + (high - low) * 0.5 }
    if index == intervals { return high }
    return low + (high - low) * (index / intervals)
  }
}
