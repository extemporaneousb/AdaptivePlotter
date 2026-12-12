import Foundation

extension PopulationMarkField {
  /// Deterministic, progressively thinned stippling. Visit random candidates
  /// across the *whole* crop before truncating. A spatial hash
  /// enforces minimum spacing without a quadratic neighbor search. Every dot is
  /// a short nonzero centerline that the normal Drawing pipeline can preserve.
  func stipple() throws -> [PopulationMark] {
    let spacing = scale * 1.46
    let cellWidth = Int(Double(width - 1) / spacing) + 1
    let cellHeight = Int(Double(height - 1) / spacing) + 1
    var cells = [[CGPoint]](repeating: [], count: cellWidth * cellHeight)
    var dots: [PopulationMarkDraft] = []
    let attempts = Int(62_000 * Double(width * height) / pow(320 * scale, 2))
    let margin = min(Double(width - 1) * 0.2, scale * 0.63)
    let span = Double(width - 1) - 2 * margin
    // SplitMix64. The fixed seed keeps pool identity independent of the
    // number and order of offspring, while avoiding low-discrepancy striping.
    var state = UInt64(0x2718)
    func random() -> Double {
      state &+= 0x9e3779b97f4a7c15
      var x = state
      x = (x ^ (x >> 30)) &* 0xbf58476d1ce4e5b9
      x = (x ^ (x >> 27)) &* 0x94d049bb133111eb
      return Double((x ^ (x >> 31)) >> 11) / 9_007_199_254_740_992
    }
    for n in 0..<attempts {
      if n.isMultiple(of: 128) { try Task.checkCancellation() }
      let point = CGPoint(x: margin + span * random(), y: Double(height - 1) * random())
      let ink = sample(tone, point)
      guard random() < ink * ink * sqrt(ink) else { continue }
      let cx = Int(point.x / spacing), cy = Int(point.y / spacing)
      let nearby = (max(0, cy - 1)...min(cellHeight - 1, cy + 1)).contains { y in
        (max(0, cx - 1)...min(cellWidth - 1, cx + 1)).contains { x in
          cells[y * cellWidth + x].contains { hypot($0.x - point.x, $0.y - point.y) < spacing }
        }
      }
      guard !nearby else { continue }
      cells[cy * cellWidth + cx].append(point)
      let radius = margin * (0.52 + 0.48 * ink)
      let path = [CGPoint(x: point.x - radius, y: point.y), CGPoint(x: point.x + radius, y: point.y)]
      dots.append(.init(path: path, region: region(point), salience: ink,
        priority: 1 - Double(n) / Double(attempts)))
      if dots.count == PopulationArtist.stipple.limit { break }
    }
    // Sort by serpentine strips for travel, independently of tonal ranking.
    dots.sort { a, b in
      let p = a.path[0], q = b.path[0]
      let row = Int(p.y / (spacing * 2)), other = Int(q.y / (spacing * 2))
      if row != other { return row < other }
      return row.isMultiple(of: 2) ? p.x < q.x : p.x > q.x
    }
    return try finish(dots, limit: PopulationArtist.stipple.limit)
  }

  /// Two orthogonal cuts. Interleave thresholds so midtones are open parallel
  /// strokes and deep shadows receive a second, independently clipped pass.
  func engrave() throws -> [PopulationMark] {
    var drafts: [PopulationMarkDraft] = []
    let center = CGPoint(x: Double(width - 1) / 2, y: Double(height - 1) / 2)
    for pass in 0...1 {
      let dx = pass == 0 ? 0.8 : 0.6
      let dy = pass == 0 ? -0.6 : 0.8
      let halfRows = abs(dy) * center.x + abs(dx) * center.y
      let halfLine = abs(dx) * center.x + abs(dy) * center.y
      let spacing = max(1.6, scale * (pass == 0 ? 2.45 : 3.0))
      let rows = Int(halfRows / spacing)
      let samples = Int(ceil(halfLine / max(0.6, scale * 0.85)))
      for row in -rows...rows {
        try Task.checkCancellation()
        let jitter = (Double(row + rows) * 0.61803398875 + 0.17).truncatingRemainder(dividingBy: 1)
        let threshold = pass == 0 ? 0.19 + 0.55 * jitter : 0.58 + 0.39 * jitter
        let x = center.x - dy * Double(row) * spacing
        let y = center.y + dx * Double(row) * spacing
        var cut = PopulationToneCut()
        for i in -samples...samples {
          let t = Double(row.isMultiple(of: 2) ? i : -i) * halfLine / Double(samples)
          let p = CGPoint(x: x + t * dx, y: y + t * dy)
          let inside = p.x >= 0 && p.x <= Double(width - 1) && p.y >= 0 && p.y <= Double(height - 1)
          let ink = inside ? sample(tone, p) : 0
          let label = region(p)
          if ink < threshold || label != cut.region {
            cut.finish(into: &drafts, minimum: 1.5 * scale, priority: 1 - threshold, straight: true)
          }
          if ink >= threshold { cut.add(p, label, ink) }
        }
        cut.finish(into: &drafts, minimum: 1.5 * scale, priority: 1 - threshold, straight: true)
      }
    }
    return try finish(drafts, limit: PopulationArtist.hatch.limit)
  }

  /// Each line is one continuous oscillator. Phase integrates local darkness.
  /// The envelope never reaches the next band and paper white stays unmarked.
  func wavePrint() throws -> [PopulationMark] {
    let pitch = max(1.6, 3.85 * scale), step = max(0.27, 0.58 * scale)
    let rows = max(1, Int(Double(height) / pitch))
    let samples = Int(ceil(Double(width - 1) / step))
    var drafts: [PopulationMarkDraft] = []
    for row in 0..<rows {
      try Task.checkCancellation()
      let center = (Double(row) + 0.5) * Double(height - 1) / Double(rows)
      let phaseStart = (Double(row) * 0.61803398875).truncatingRemainder(dividingBy: 1)
      let threshold = 0.085 + 0.32 * phaseStart
      var phase = 2 * Double.pi * phaseStart
      var band = PopulationToneCut()
      for i in 0...samples {
        let x = Double(row.isMultiple(of: 2) ? i : samples - i) * Double(width - 1) / Double(samples)
        let probe = CGPoint(x: x, y: center)
        let ink = sample(tone, probe), label = region(probe)
        let amplitude = min(0.43 * pitch, center, Double(height - 1) - center)
        phase += 2 * Double.pi * (0.05 + 0.27 * ink * ink) * step / max(scale, 0.45)
        if ink < threshold || label != band.region {
          band.finish(into: &drafts, minimum: 1.5 * scale, priority: 1 - phaseStart)
        }
        if ink >= threshold {
          let p = CGPoint(x: x, y: center + amplitude * ink * sin(phase))
          band.add(p, label, ink)
        }
      }
      band.finish(into: &drafts, minimum: 1.5 * scale, priority: 1 - phaseStart)
    }
    return try finish(drafts, limit: PopulationArtist.ribbon.limit)
  }
}

/// Split a scan at highlights and region transitions so the genome can inherit
/// just the eyes or just the surrounding tone without clipping after crossover.
private struct PopulationToneCut {
  var region: PopulationRegion?
  private var path: [CGPoint] = []
  private var total = 0.0

  mutating func add(_ p: CGPoint, _ label: PopulationRegion, _ ink: Double) {
    path.append(p)
    region = label
    total += ink
  }

  mutating func finish(into drafts: inout [PopulationMarkDraft], minimum: Double, priority: Double,
    straight: Bool = false) {
    guard let region, let first = path.first, let last = path.last else { return }
    if path.count >= 2 && hypot(last.x - first.x, last.y - first.y) >= minimum {
      let importance = total / Double(path.count)
      drafts.append(.init(path: straight ? [first, last] : path, region: region,
        salience: importance, priority: priority + 0.2 * importance))
    }
    path.removeAll(keepingCapacity: true)
    total = 0
    self.region = nil
  }
}
