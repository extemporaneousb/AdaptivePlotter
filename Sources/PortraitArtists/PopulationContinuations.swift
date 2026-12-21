import Foundation

extension PopulationMarkField {
  /// Dormant whole-path alternatives, traced only where the cached input
  /// supports an endpoint continuation. Original vertices are never moved.
  func continuations(of marks: [PopulationMark], aspect: Double, width penWidth: Double) throws -> [(source: Int, mark: PopulationMark)] {
    guard width >= 8, height >= 8, aspect.isFinite, aspect > 0,
      penWidth.isFinite, penWidth > 0 else { return [] }
    let offset = raster.sourceCropExtent == nil ? 0.0 : 0.5
    let sx = Double(width - 1) + 2 * offset, sy = Double(height - 1) + 2 * offset
    func pixel(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * sx - offset, y: point.y * sy - offset) }
    func normalized(_ point: CGPoint) -> CGPoint { CGPoint(x: (point.x + offset) / sx, y: (point.y + offset) / sy) }
    func fieldDistance(_ a: CGPoint, _ b: CGPoint) -> Double {
      hypot((a.x - b.x) / sx * 100 * aspect, (a.y - b.y) / sy * 100)
    }
    let ranked = marks.indices.filter { marks[$0].salience >= 0.25 && (2...4096).contains(marks[$0].points.count) }
      .sorted { marks[$0].salience == marks[$1].salience ? $0 < $1 : marks[$0].salience > marks[$1].salience }
      .prefix(64)
    let step = max(0.65, min(1, scale))
    let span = max(0.85, min(1.5, 1.3 * scale))
    let turns = [0.0, -0.15, 0.15, -0.30, 0.30, -0.48, 0.48]
    func inside(_ point: CGPoint) -> Bool {
      point.x >= span && point.y >= span && point.x <= Double(width - 1) - span && point.y <= Double(height - 1) - span
    }
    // Hold the observed endpoint's contrast mode and polarity while tracing.
    // This preserves a narrow dark ridge even when its sides have equal tone.
    func contrast(_ point: CGPoint, _ heading: Double) -> (edge: Double, ridge: Double)? {
      guard inside(point) else { return nil }
      let nx = -sin(heading) * span, ny = cos(heading) * span
      let left = sample(raster.luminance, CGPoint(x: point.x + nx, y: point.y + ny))
      let right = sample(raster.luminance, CGPoint(x: point.x - nx, y: point.y - ny))
      let center = sample(raster.luminance, point)
      return (left - right, (left + right) * 0.5 - center)
    }
    var output = [(source: Int, mark: PopulationMark)]()
    for source in ranked {
      try Task.checkCancellation()
      guard output.count < PopulationMarkSource.continuation.limit else { break }
      let mark = marks[source]
      guard (try? PopulationGeometry.validate([mark.points], aspect: aspect, width: penWidth)) != nil else { continue }
      let original = mark.points.map(pixel)
      let originalLength = zip(original, original.dropFirst()).reduce(0.0) { $0 + fieldDistance($1.0, $1.1) }
      let reach = min(3, max(3 * penWidth, 0.15 * originalLength))
      var best: (points: [CGPoint], strength: Double)?
      for reverse in [false, true] {
        let ordered = reverse ? Array(original.reversed()) : original
        let endpoint = ordered[ordered.count - 1]
        // Measure the endpoint tangent over a nontrivial baseline rather than
        // amplifying a tiny final segment's numerical direction.
        guard let prior = ordered.dropLast().reversed().first(where: { hypot(endpoint.x - $0.x, endpoint.y - $0.y) >= 1.25 }) else { continue }
        let initial = atan2(endpoint.y - prior.y, endpoint.x - prior.x)
        guard let observed = contrast(endpoint, initial) else { continue }
        let ridge = observed.ridge >= abs(observed.edge) * 0.75
        let initialStrength = ridge ? observed.ridge : abs(observed.edge)
        guard initialStrength >= 0.08 else { continue }
        let polarity = observed.edge >= 0 ? 1.0 : -1.0
        let threshold = max(0.06, initialStrength * 0.30)
        func evidence(_ point: CGPoint, _ heading: Double) -> Double {
          guard let measured = contrast(point, heading) else { return -.infinity }
          return ridge ? measured.ridge : measured.edge * polarity
        }
        var position = endpoint, heading = initial, length = 0.0, totalEvidence = 0.0
        var added = [CGPoint]()
        for _ in 0..<16 {
          try Task.checkCancellation()
          var choice: (point: CGPoint, heading: Double, strength: Double, value: Double)?
          for turn in turns {
            let angle = heading + turn
            let globalTurn = abs(atan2(sin(angle - initial), cos(angle - initial)))
            guard globalTurn <= .pi / 3 else { continue }
            let next = CGPoint(x: position.x + cos(angle) * step, y: position.y + sin(angle) * step)
            let distance = fieldDistance(position, next)
            guard length + distance <= reach else { continue }
            // Both half-segments need measured support. A tangent alone may
            // not bridge an unobserved gap into another photographed edge.
            let q1 = CGPoint(x: position.x * 0.75 + next.x * 0.25, y: position.y * 0.75 + next.y * 0.25)
            let q3 = CGPoint(x: position.x * 0.25 + next.x * 0.75, y: position.y * 0.25 + next.y * 0.75)
            let strength = min(evidence(next, angle), evidence(q1, angle), evidence(q3, angle))
            guard strength >= threshold else { continue }
            let value = strength - 0.07 * abs(turn)
            if choice == nil || value > choice!.value { choice = (next, angle, strength, value) }
          }
          guard let choice else { break }
          length += fieldDistance(position, choice.point)
          position = choice.point; heading = choice.heading
          totalEvidence += choice.strength
          added.append(normalized(position))
        }
        guard added.count >= 2, length >= penWidth else { continue }
        let points = reverse ? Array(added.reversed()) + mark.points : mark.points + added
        // Validation only. A resolver could trim the original reviewed path.
        guard (try? PopulationGeometry.validate([points], aspect: aspect, width: penWidth)) != nil else { continue }
        let strength = totalEvidence / Double(added.count) * length
        if best == nil || strength > best!.strength { best = (points, strength) }
      }
      guard let best else { continue }
      let length = zip(best.points, best.points.dropFirst()).reduce(0.0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
      output.append((source, PopulationMark(points: best.points, region: mark.region,
        salience: mark.salience, length: length, rank: mark.rank)))
    }
    return output
  }
}
