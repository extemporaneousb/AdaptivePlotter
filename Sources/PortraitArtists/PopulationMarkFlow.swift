import Foundation

extension PopulationMarkField {
  /// Keep native observed ridges. Tone streamlines are deliberately off here.
  /// Score along the actual curve so a long rim can survive with a quiet cheek
  /// beside it. Neither a template nor the feature map creates any geometry.
  func selectiveFlow() throws -> [PopulationMark] {
    guard min(width, height) >= 3 else { return [] }
    let options = PortraitVectorOptions(minimumContourLength: max(2.2, 3.2 * scale),
      simplificationTolerance: 0.25, tonalStrength: 0, sketchThreshold: 0.009)
    let curves = try PortraitFlowRenderer.layers(from: raster, options: options).structure
    var drafts: [PopulationMarkDraft] = []
    for path in curves where path.count > 1 {
      try Task.checkCancellation()
      var count = 0, features = 0, skin = 0
      var contrast = 0.0, continuity = 0.0, length = 0.0
      for i in path.indices.dropFirst() {
        let p = path[i], last = path[i - 1]
        length += hypot(p.x - last.x, p.y - last.y)
        guard i % 2 == 1 else { continue }
        let a = path[max(i - 3, 0)], b = path[min(i + 3, path.count - 1)]
        let dx = b.x - a.x, dy = b.y - a.y
        let distance = max(0.001, hypot(dx, dy))
        func normalContrast(_ span: Double) -> Double {
          let x = dy * span / distance, y = dx * span / distance
          let left = sample(raster.luminance, CGPoint(x: p.x - x, y: p.y + y))
          let right = sample(raster.luminance, CGPoint(x: p.x + x, y: p.y - y))
          return abs(left - right)
        }
        let near = normalContrast(1.35), far = normalContrast(max(2.6, 3.8 * scale))
        // Narrow dark rims have weak contrast at the larger baseline.
        let evidence = max(near, 0.55 * near + 0.45 * far)
        contrast += min(1, 2.25 * evidence)
        continuity += min(1, 7 * evidence)
        switch region(p) {
        case .features: features += 1
        case .face: skin += 1
        case .surround: break
        }
        count += 1
      }
      let region: PopulationRegion = features * 4 >= count ? .features
        : (skin + features) * 2 >= count ? .face : .surround
      let support = (0.73 * contrast + 0.27 * continuity) / Double(count)
      let span = min(1, sqrt(length / (scale * 36)))
      let salience = support * (0.45 + 0.55 * span)
      if region == .face, salience < 0.23 { continue }
      if region == .surround, salience < 0.13 { continue }
      // The Flow kernel returns dense subpixel resampling of fitted paths.
      // Elide straight-run samples only, retaining every change of direction.
      var compact: [CGPoint] = [path[0]]
      for i in 1..<(path.count - 1) {
        let a = path[i - 1], b = path[i], c = path[i + 1]
        let ux = b.x - a.x, uy = b.y - a.y, vx = c.x - b.x, vy = c.y - b.y
        if abs(ux * vy - uy * vx) > 1e-9 || ux * vx + uy * vy < 0 { compact.append(b) }
      }
      compact.append(path[path.count - 1])
      drafts.append(.init(path: compact, region: region, salience: salience,
        priority: salience * (region == .features ? 1.7 : 1)))
    }
    return try finish(drafts, limit: PopulationArtist.flow.limit)
  }
}
