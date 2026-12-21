import Foundation

extension PopulationMarkField {
  /// An entire treatment of the checked Flow layer. A lift removes ink only.
  /// No chord is drawn across a gap, and retained bends use the source vertices.
  func lostEdges(_ marks: [PopulationMark], aspect: Double, width pen: Double) throws -> [[CGPoint]] {
    try Task.checkCancellation()
    let fieldWidth = 100 * aspect
    guard fieldWidth.isFinite, fieldWidth > 0, pen.isFinite, pen > 0,
      min(width, height) >= 3 else { return [] }
    let offset = raster.sourceCropExtent == nil ? 0.0 : 0.5
    let sx = Double(width - 1) + 2 * offset, sy = Double(height - 1) + 2 * offset
    let treatment = LostEdges(source: self, fieldWidth: fieldWidth, pen: pen,
      offset: offset, sx: sx, sy: sy)
    var paths = [[CGPoint]]()
    for mark in marks where mark.points.count >= 2 {
      try Task.checkCancellation()
      guard mark.points.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else { continue }
      if mark.region == .features {
        paths.append(mark.points)
      } else {
        paths += try treatment.open(mark)
      }
    }
    return paths
  }
}

private struct LostEdges {
  let source: PopulationMarkField
  let fieldWidth, pen, offset, sx, sy: Double

  private func vector(_ p: CGPoint, _ q: CGPoint) -> CGPoint {
    CGPoint(x: (q.x - p.x) * fieldWidth, y: (q.y - p.y) * 100)
  }

  private func distance(_ p: CGPoint, _ q: CGPoint) -> Double {
    let v = vector(p, q)
    return hypot(v.x, v.y)
  }

  /// Strength of the photographed edge or narrow dark ridge, with extra
  /// weight for the shadow side. Measure the normal in Drawing coordinates
  /// and convert back to the sampling lattice of this crop.
  private func evidence(_ a: CGPoint, _ b: CGPoint) -> (strength: Double, protected: Bool) {
    let p = CGPoint(x: (a.x + b.x) * sx / 2 - offset, y: (a.y + b.y) * sy / 2 - offset)
    let d = vector(a, b)
    let nx = -d.y * sx / fieldWidth, ny = d.x * sy / 100
    let length = hypot(nx, ny)
    guard length > 0, length.isFinite else { return (1, true) }
    let span = max(1.25, 1.6 * source.scale) / length
    let values = source.raster.luminance
    let center = source.sample(values, p)
    let left = source.sample(values, CGPoint(x: p.x + nx * span, y: p.y + ny * span))
    let right = source.sample(values, CGPoint(x: p.x - nx * span, y: p.y - ny * span))
    let contrast = max(abs(left - right), (left + right) / 2 - center)
    let darkness = 1 - min(center, left, right)
    return (0.65 * min(1, 3 * contrast) + 0.35 * darkness, source.region(p) == .features)
  }

  /// Uniform arc samples for decisions only. A compact two-vertex edge
  /// receives the same inspection as a densely sampled one.
  func open(_ mark: PopulationMark) throws -> [[CGPoint]] {
    let path = mark.points
    var arc = [0.0]
    for i in path.indices.dropFirst() {
      if i.isMultiple(of: 1024) { try Task.checkCancellation() }
      arc.append(arc[i - 1] + distance(path[i - 1], path[i]))
    }
    let length = arc[path.count - 1]
    let unit = max(pen, min(fieldWidth / sx, 100 / sy))
    let steps = ceil(length / (0.75 * unit))
    guard (1...2048).contains(steps) else { return [path] }
    let n = Int(steps), step = length / Double(n)
    var samples = [path[0]], segment = 1
    for i in 1..<n {
      let s = Double(i) * step
      while arc[segment] < s { segment += 1 }
      let t = (s - arc[segment - 1]) / (arc[segment] - arc[segment - 1])
      let a = path[segment - 1], b = path[segment]
      samples.append(CGPoint(x: a.x + t * (b.x - a.x), y: a.y + t * (b.y - a.y)))
    }
    samples.append(path[path.count - 1])

    // Keep the knee of a turn even when the local light washes it out.
    // Use a two-step baseline so that small tracing noise rarely vetoes a lift.
    let loop = path.first == path.last
    var ink = [0.0], anchors = [0]
    for i in 0..<n {
      let observed = evidence(samples[i], samples[i + 1])
      let a = samples[loop && n > 2 ? (i + n - 2) % n : max(0, i - 2)]
      let b = samples[loop && n > 2 ? (i + 3) % n : min(n, i + 3)]
      let u = vector(a, samples[i + 1]), v = vector(samples[i], b)
      let corner = u.x * v.x + u.y * v.y < 0.87 * hypot(u.x, u.y) * hypot(v.x, v.y)
      let protected = observed.protected || corner
      ink.append(ink[i] + observed.strength)
      anchors.append(anchors[i] + (protected ? 1 : 0))
    }
    // Omit small, faint secondary flecks whole rather than shortening them.
    if length < 10 * pen, anchors[n] == 0, mark.rank >= 0.4, ink[n] < 0.34 * Double(n) {
      return []
    }
    guard let gap = try opening(samples, step: step, ink: ink, anchors: anchors) else { return [path] }

    // Keep the original polyline on both sides, interpolating only the two
    // new ends. Snap a nearly coincident cut back onto the retained vertex.
    var head = [CGPoint](), tail = [CGPoint]()
    if gap.lowerBound > 0 {
      let s = Double(gap.lowerBound) * step
      head = arc.indices.prefix { arc[$0] <= s }.map { path[$0] }
      if s - arc[head.count - 1] >= 0.01 * pen { head.append(samples[gap.lowerBound]) }
    }
    if gap.upperBound < n {
      let s = Double(gap.upperBound) * step
      let first = arc.firstIndex(where: { $0 >= s }) ?? (path.count - 1)
      if arc[first] - s >= 0.01 * pen { tail.append(samples[gap.upperBound]) }
      tail += path[first...]
    }
    if loop, !head.isEmpty, !tail.isEmpty {
      return [tail + head.dropFirst()]
    }
    return [head, tail].filter { !$0.isEmpty }
  }

  /// Look for one light run the viewer can interpolate from its darker
  /// shoulders, or a fading end. Adjacent samples must agree on the lift.
  /// Prefix sums bound each comparison independently of the vertex count.
  private func opening(_ samples: [CGPoint], step: Double, ink: [Double], anchors: [Int]) throws -> Range<Int>? {
    let n = samples.count - 1
    guard Double(n) * step >= 6 * pen else { return nil }
    let shoulder = max(2, Int(ceil(3 * pen / step)))
    let limit = min(n / 2, 8 * shoulder)
    guard limit >= shoulder else { return nil }
    func mean(_ a: Int, _ b: Int) -> Double { (ink[b] - ink[a]) / Double(b - a) }
    var best: Range<Int>?, score = 0.0
    for start in 0...(n - shoulder) where start == 0 || start >= shoulder {
      if start.isMultiple(of: 128) { try Task.checkCancellation() }
      for count in shoulder...min(n - start, limit) {
        let end = start + count
        guard anchors[end] == anchors[start] else { break }
        guard end == n || n - end >= shoulder else { continue }
        let level = mean(start, end)
        guard level < 0.66, distance(samples[start], samples[end]) >= 0.95 * Double(count) * step
        else { continue }
        let before = start == 0 ? nil : mean(start - shoulder, start)
        let after = end == n ? nil : mean(end, end + shoulder)
        let support = min(before ?? 1, after ?? 1)
        let value = (support - level - 0.09) * sqrt(Double(count))
        if value > score { best = start..<end; score = value }
      }
    }
    return best
  }
}
