import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore

/// One off-main worker retains expensive source analysis for a crop.
package actor PortraitAuthoringRenderer {
  package nonisolated static let analysisOptions = PortraitAnalysisOptions(cropToFace: true, removeBackground: true, faceCropMargin: 0.18)
  let preparationCache = PortraitFlowPreparationCache()
  func preparedSource(data: Data) async throws -> PortraitSourcePreparation {
    try await preparationCache.preparedSource(data: data)
  }

  package init() {}
}

extension PortraitAuthoringRenderer {
  func preparedCrop(photo: FrozenPhotoRecord, data: Data, options: PortraitAnalysisOptions,
    displayedRaster: PortraitRaster?) async throws -> StudioPreparedPhoto {
    let raster: PortraitRaster
    if let displayedRaster {
      raster = displayedRaster
    } else {
      let source = try await preparedSource(data: data)
      raster = try PortraitImageAnalyzer.analyze(preparedSource: source, options: options, maximumDimension: 320)
    }
    try Task.checkCancellation()
    let digest = ExchangeDigest.hash(try DrawingArtifactCoding.encoder().encode(raster))
    let revision = PortraitVectorizer.stableID("studio-codex-crop-v1|\(photo.reference.digest)|\(digest)")
    guard let frozen = try PortraitDrawingImages.input(raster: raster, field: PortraitVectorizer.fieldExtent(for: raster),
      data: data, photo: photo, identity: .init(issuer: photo.reference.issuer, revision: revision)) else {
      throw StudioCropError.cropUnavailable
    }
    return try await StudioPreparedPhoto.verify(frozen, photo: photo.reference)
  }
}
