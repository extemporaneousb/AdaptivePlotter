import Foundation

extension PortraitMarkField {
  /// Reuse the fixed portrait kernels on the shared crop.
  /// Landmarks classify the resulting paths; they never construct a contour.
  func portraitPaths(style: PortraitStyle, limit: Int = 1_200) throws -> [PortraitMark] {
    guard let preparedPortrait else { throw PortraitDrawingError.unreadableImage }
    let paths = try PortraitVectorizer.authoredPaths(prepared: preparedPortrait, style: style, options: portraitOptions)
    return try finish(describe(paths, tonal: style == .hatch || style == .crosshatch), limit: limit)
  }

  /// Sample the whole path at bounded spacing, independently of vertex density.
  /// Structure uses measured local contrast; tone uses observed darkness.
  func describe(_ paths: [[CGPoint]], tonal: Bool = false) throws -> [PortraitMarkDraft] {
    var result: [PortraitMarkDraft] = []
    for path in paths where path.count >= 2 {
      try Task.checkCancellation()
      var labels: [PortraitMarkRegion: Double] = [:]
      var evidence = 0.0, length = 0.0
      for i in path.indices.dropFirst() {
        let a = path[i - 1], b = path[i]
        let dx = b.x - a.x, dy = b.y - a.y, span = hypot(dx, dy)
        guard span > 0 else { continue }
        let count = max(1, Int(ceil(span / max(0.6, scale))))
        let weight = span / Double(count)
        for j in 0..<count {
          let t = (Double(j) + 0.5) / Double(count)
          let point = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
          labels[region(point), default: 0] += weight
          let value = sample(raster.luminance, point)
          let nx = -dy / span * max(1, 1.5 * scale)
          let ny = dx / span * max(1, 1.5 * scale)
          let left = sample(raster.luminance, CGPoint(x: point.x + nx, y: point.y + ny))
          let right = sample(raster.luminance, CGPoint(x: point.x - nx, y: point.y - ny))
          // Center-to-side evidence preserves dark narrow ridges even when
          // their two sides have the same luminance.
          let contrast = max(abs(left - right), abs(value - (left + right) * 0.5))
          evidence += weight * (tonal ? max(0, 1 - value) : min(1, contrast * 4))
        }
        length += span
      }
      guard length > 0 else { continue }
      let feature = labels[.features, default: 0], face = labels[.face, default: 0]
      let label: PortraitMarkRegion = feature >= 0.25 * length ? .features
        : feature + face >= 0.5 * length ? .face : .surround
      let salience = min(1, max(0, evidence / length))
      result.append(.init(path: path, region: label,
        priority: salience * (0.45 + 0.55 * min(1, sqrt(length / (scale * 36))))
          * (label == .features ? 1.7 : 1)))
    }
    return result
  }
}

extension PortraitMarkField {
  /// Four interleaved passes encode tone by line spacing. All curves use
  /// the same warp so neighboring tracks cannot cut across one another.
  func sweptInk(limit: Int) throws -> [PortraitMark] {
    guard width > 2, height > 2 else { return [] }
    let levels = raster.luminance.sorted()
    let black = levels[levels.count / 10], white = levels[levels.count * 9 / 10]
    guard white - black > 0.04 else { return [] }
    let step = max(1.2, Double(height) * 0.009)
    let h = Double(height - 1), w = Double(width - 1)
    let thresholds = [0.78, 0.20, 0.52, 0.34]
    let extra = Int(ceil((0.25 * w + 0.1 * h) / step)) + 2
    var paths = [[CGPoint]]()
    for track in -extra...(Int(ceil(h / step)) + extra) {
      try Task.checkCancellation()
      let threshold = black + thresholds[track & 3] * (white - black)
      var run = [CGPoint]()
      func finishRun() throws {
        if run.count >= 3 {
          paths.append(try PortraitVectorizer.simplify(run, tolerance: max(0.12, scale * 0.25)))
        }
        run.removeAll(keepingCapacity: true)
      }
      for x in 0..<width {
        let u = Double(x) / w
        let y = Double(track) * step - 0.25 * (Double(x) - w / 2) + 0.068 * h * sin(u * 5.6)
        let point = CGPoint(x: Double(x), y: y)
        if y >= 0 && y <= h && sample(raster.luminance, point) <= threshold { run.append(point) }
        else if !run.isEmpty { try finishRun() }
      }
      try finishRun()
    }
    return try finish(describe(paths, tonal: true), limit: limit)
  }
}
