import Foundation

extension PopulationMarkField {
  /// Retrace the existing analyzed crop at two evidence bandwidths. Neither
  /// recipe introduces landmark geometry or requests another image analysis.
  func alternateFlow(fine: Bool, limit: Int) throws -> [PopulationMark] {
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
        provenance: raster.provenance + "|population-flow=fine-v1",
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
