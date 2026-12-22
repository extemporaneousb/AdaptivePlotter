import Foundation

extension PortraitMarkField {
  /// Keep native observed ridges from the shared structural/tonal preparation.
  /// Score along the actual curve so a long rim can survive with a quiet cheek
  /// beside it. Neither a template nor the feature map creates any geometry.
  func selectiveFlow(limit: Int) throws -> [PortraitMark] {
    guard min(width, height) >= 3 else { return [] }
    let curves = flowLayers.structure
    var drafts: [PortraitMarkDraft] = []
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
      let region: PortraitMarkRegion = features * 4 >= count ? .features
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
      drafts.append(.init(path: compact, region: region,
        priority: salience * (region == .features ? 1.7 : 1)))
    }
    return try finish(drafts, limit: limit)
  }
}

extension PortraitMarkField {
  /// Retrace the existing analyzed crop at two evidence bandwidths. Neither
  /// recipe introduces landmark geometry or requests another image analysis.
  func alternateFlow(fine: Bool, limit: Int) throws -> [PortraitMark] {
    guard min(width, height) >= 3 else { return [] }
    try Task.checkCancellation()

    let source: PortraitRaster
    let options: PortraitVectorOptions
    if fine {
      // A modest unsharp residual strengthens narrow observed rims before
      // Flow's fixed noise blur. Lower hysteresis retains connected weak edges;
      // small-scale support avoids requiring a rim to survive a broad average.
      let lowPass = try PortraitVectorizer.preparedRaster(raster,
        options: .init(tonalStrength: 1, smoothing: max(0.45, 0.65 * scale)))
      var values = raster.luminance
      for i in values.indices {
        if i.isMultiple(of: 4096) { try Task.checkCancellation() }
        values[i] = min(1, max(0, values[i] + 0.45 * (values[i] - lowPass.luminance[i])))
      }
      source = PortraitRaster(width: width, height: height, luminance: values,
        provenance: raster.provenance + "|flow=fine-v1",
        analysisSummary: raster.analysisSummary, faceBounds: raster.faceBounds,
        sourceCropExtent: raster.sourceCropExtent, analysisGeometry: raster.analysisGeometry,
        personMask: raster.personMask, faceAnalysis: raster.faceAnalysis)
      options = .init(minimumContourLength: max(1.5, 2 * scale),
        simplificationTolerance: 0.16, hatchSpacing: max(3, Int((6 * scale).rounded())),
        tonalStrength: 0, smoothing: 0.6 * scale, sketchThreshold: 0.0062,
        flowStructureSupport: 0.32, flowSupportScale: 0.12)
    } else {
      // Trace the broad image itself: Gaussian averaging removes narrow skin
      // texture, and lifted shadows reduce dark-region edge emphasis. Longer
      // paths and higher hysteresis favor silhouettes over shading fragments.
      source = try PortraitVectorizer.preparedRaster(raster,
        options: .init(tonalStrength: 0.82, smoothing: max(0.8, 1.8 * scale)))
      options = .init(minimumContourLength: max(3.5, 6 * scale),
        simplificationTolerance: 0.3, hatchSpacing: max(4, Int((8 * scale).rounded())),
        tonalStrength: 0, smoothing: 2 * scale, sketchThreshold: 0.014,
        flowStructureSupport: 0.65, flowSupportScale: 0.85)
    }

    let layers = try PortraitFlowRenderer.layers(from: source, options: options)
    // Rank both variants against the unchanged crop, retaining complete curves
    // and the same region/physical-normalization contract as the other sources.
    return try finish(describe(layers.structure), limit: limit)
  }
}
