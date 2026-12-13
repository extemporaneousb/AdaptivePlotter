import Foundation

extension PopulationMarkField {
  enum Variation: Sendable { case smooth, angular, shifted, joined }

  /// Each operator reads the original, already checked layer exactly once.
  /// The caller resolves collisions and reclassifies these new paths before
  /// admitting them to the same bank as the unmodified marks.
  func variedPaths(_ marks: [PopulationMark], variation: Variation,
    aspect: Double, width pen: Double) throws -> [[CGPoint]] {
    try Task.checkCancellation()
    let fieldWidth = 100 * aspect
    guard fieldWidth.isFinite, fieldWidth > 0, pen.isFinite, pen > 0, min(width, height) >= 3
    else { return [] }
    let field = VariationField(source: self, fieldWidth: fieldWidth, pen: pen)
    if variation == .joined { return try field.join(marks) }
    var result = [[CGPoint]]()
    for mark in marks where mark.points.count >= 2 {
      try Task.checkCancellation()
      if let path = field.adjust(mark, variation) { result.append(path) }
    }
    return result
  }
}

private struct VariationField {
  let source: PopulationMarkField
  let fieldWidth, pen: Double
  private var offset: Double { source.raster.sourceCropExtent == nil ? 0 : 0.5 }
  private var sx: Double { Double(source.width - 1) + 2 * offset }
  private var sy: Double { Double(source.height - 1) + 2 * offset }

  // Points are normalized. Vectors, distances and angles use Drawing units.
  private func vector(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
    CGPoint(x: (b.x - a.x) * fieldWidth, y: (b.y - a.y) * 100)
  }

  private func contrast(_ point: CGPoint, normal: CGPoint) -> (edge: Double, ridge: Double) {
    let x = point.x * sx - offset, y = point.y * sy - offset
    let dx = normal.x * sx / fieldWidth, dy = normal.y * sy / 100
    let span = 1.25 / hypot(dx, dy)
    let nx = dx * span, ny = dy * span
    let pixels = source.raster.luminance
    let left = source.sample(pixels, CGPoint(x: x + nx, y: y + ny))
    let right = source.sample(pixels, CGPoint(x: x - nx, y: y - ny))
    let center = source.sample(pixels, CGPoint(x: x, y: y))
    return (left - right, (left + right) * 0.5 - center)
  }

  func adjust(_ mark: PopulationMark, _ variation: PopulationMarkField.Variation) -> [CGPoint]? {
    let points = mark.points, last = points.count - 1
    let limit = min(0.6, pen) * (mark.region == .features ? 0.5 : 1)
    var changed = points
    for i in points.indices {
      // Keep endpoints fixed when bending a path, and never open a loop.
      if (i == 0 || i == last) && (variation != .shifted || points[0] == points[last]) { continue }
      func neighbor(_ direction: Int) -> CGPoint {
        var j = i
        while points.indices.contains(j + direction), abs(j - i) < 8 {
          j += direction
          let d = vector(points[i], points[j])
          if hypot(d.x, d.y) >= 2 * pen { break }
        }
        return points[j]
      }
      let a = neighbor(-1), b = neighbor(1), p = points[i]
      let chord = vector(a, b), length = hypot(chord.x, chord.y)
      guard length > pen * 0.05 else { continue }
      let normal = CGPoint(x: -chord.y / length, y: chord.x / length)
      func evidence(_ point: CGPoint) -> Double {
        let c = contrast(point, normal: normal)
        return max(0.65 * abs(c.edge), c.ridge)
      }
      let original = evidence(p)
      var threshold = variation == .shifted ? max(0.06, original + 0.025) : max(0.05, original * 0.6)
      func propose(_ delta: Double) {
        guard abs(delta) >= 0.04 * pen else { return }
        let q = CGPoint(x: p.x + normal.x * delta / fieldWidth, y: p.y + normal.y * delta / 100)
        guard (0...1).contains(q.x), (0...1).contains(q.y) else { return }
        let score = evidence(q)
        if score > threshold { changed[i] = q; threshold = score }
      }
      if variation == .shifted {
        for distance in [limit * 0.5, limit] { propose(distance); propose(-distance) }
      } else {
        let v = vector(p, a)
        let bend = (v.x * normal.x + v.y * normal.y) * (variation == .smooth ? 0.5 : -0.35)
        propose(max(-limit, min(limit, bend)))
      }
    }
    return changed == points ? nil : changed
  }

  private struct End {
    let index: Int
    let first: Bool
    let point, outward: CGPoint
  }
  private struct Cell: Hashable { let x, y: Int }

  func join(_ marks: [PopulationMark]) throws -> [[CGPoint]] {
    let gap = min(3, 5 * pen)
    guard max(fieldWidth, 100) / gap < Double(Int.max / 2) else { return [] }
    var cells = [Cell: [End]](), used = Set<Int>(), result = [[CGPoint]]()
    for (i, mark) in marks.enumerated() where mark.points.count >= 2 && mark.points.first != mark.points.last {
      try Task.checkCancellation()
      for first in [true, false] {
        let last = mark.points.count - 1
        let p = mark.points[first ? 0 : last]
        let d = vector(mark.points[first ? 1 : last - 1], p), length = hypot(d.x, d.y)
        guard length > 0 else { continue }
        let end = End(index: i, first: first, point: p, outward: CGPoint(x: d.x / length, y: d.y / length))
        let x = Int(p.x * fieldWidth / gap), y = Int(p.y * 100 / gap)
        var nearest: End?, best = gap
        for row in (y - 1)...(y + 1) {
          for col in (x - 1)...(x + 1) {
            for other in cells[Cell(x: col, y: row)] ?? [] where other.index != i && !used.contains(other.index) {
              guard marks[other.index].region == mark.region else { continue }
              let v = vector(other.point, p), distance = hypot(v.x, v.y)
              guard distance >= pen * 0.05, distance <= best,
                v.x * other.outward.x + v.y * other.outward.y >= 0.87 * distance,
                v.x * end.outward.x + v.y * end.outward.y <= -0.87 * distance,
                supported(other.point, p, normal: CGPoint(x: -v.y / distance, y: v.x / distance)) else { continue }
              nearest = other
              best = distance
            }
          }
        }
        if let other = nearest {
          let previous = marks[other.index].points
          let a = other.first ? Array(previous.reversed()) : previous
          let b = first ? mark.points : Array(mark.points.reversed())
          result.append(a + b)
          used.insert(i)
          used.insert(other.index)
          break
        }
        let key = Cell(x: x, y: y)
        // Bound work even on a dense junction. A mark enters at most one join.
        if cells[key, default: []].count < 16 { cells[key, default: []].append(end) }
      }
    }
    return result
  }

  private func supported(_ a: CGPoint, _ b: CGPoint, normal: CGPoint) -> Bool {
    let dx = b.x - a.x, dy = b.y - a.y
    // Even intervals always visit the midpoint. Also sample each crossed
    // pixel center line so interpolation cannot hide a one-pixel break.
    let count = 2 * max(1, Int(ceil(hypot(dx * sx, dy * sy))))
    let start = contrast(a, normal: normal)
    let ridge = start.ridge > abs(start.edge) * 0.75
    let sign = start.edge < 0 ? -1.0 : 1.0
    func supportedAt(_ t: Double) -> Bool {
      let c = contrast(CGPoint(x: a.x + dx * t, y: a.y + dy * t), normal: normal)
      return (ridge ? c.ridge : c.edge * sign) >= 0.06
    }
    func crossesGap(from start: Double, to end: Double) -> Bool {
      guard start != end else { return false }
      var sample = floor(min(start, end)) + 1
      while sample < max(start, end) {
        if !supportedAt((sample - start) / (end - start)) { return true }
        sample += 1
      }
      return false
    }
    for i in 0...count where !supportedAt(Double(i) / Double(count)) { return false }
    return !crossesGap(from: a.x * sx - offset, to: b.x * sx - offset)
      && !crossesGap(from: a.y * sy - offset, to: b.y * sy - offset)
  }
}
