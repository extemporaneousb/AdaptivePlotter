import Foundation

extension PopulationMarkField {
  /// Reuse the fixed portrait kernels on the shared crop.
  /// Landmarks classify the resulting paths; they never construct a contour.
  func portraitPaths(style: PortraitStyle, artist: PopulationMarkSource) throws -> [PopulationMark] {
    guard let preparedPortrait else { throw PopulationError.invalidHistory }
    let paths = try PortraitVectorizer.authoredPaths(prepared: preparedPortrait, style: style, options: portraitOptions)
    return try finish(describe(paths, tonal: artist.ranksByDarkness), limit: artist.limit)
  }

  /// Geometry resolution can split or join paths. Recompute metadata on its
  /// actual centerlines rather than assigning a former path's labels to a join.
  func resolved(_ paths: [[CGPoint]], artist: PopulationMarkSource) throws -> [PopulationMark] {
    let offset = raster.sourceCropExtent == nil ? 0.0 : 0.5
    let w = Double(width - 1) + 2 * offset, h = Double(height - 1) + 2 * offset
    let pixels = paths.map { path in
      path.map { CGPoint(x: $0.x * w - offset, y: $0.y * h - offset) }
    }
    return try finish(describe(pixels, tonal: artist.ranksByDarkness), limit: artist.limit)
  }

  /// Sample the whole path at bounded spacing, independently of vertex density.
  /// Structure uses measured local contrast; tone uses observed darkness.
  func describe(_ paths: [[CGPoint]], tonal: Bool = false) throws -> [PopulationMarkDraft] {
    var result: [PopulationMarkDraft] = []
    for path in paths where path.count >= 2 {
      try Task.checkCancellation()
      var labels: [PopulationRegion: Double] = [:]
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
      let label: PopulationRegion = feature >= 0.25 * length ? .features
        : feature + face >= 0.5 * length ? .face : .surround
      let salience = min(1, max(0, evidence / length))
      result.append(.init(path: path, region: label, salience: salience,
        priority: salience * (0.45 + 0.55 * min(1, sqrt(length / (scale * 36))))
          * (label == .features ? 1.7 : 1)))
    }
    return result
  }
}
