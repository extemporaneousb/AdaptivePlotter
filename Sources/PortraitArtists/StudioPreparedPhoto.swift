import Drawing
import Foundation
import ImageIO
import PlotterModel
import PortraitCore

/// Reconstruct a native photo input and its reference PNG from retained evidence.
/// Draft authoring and cold comparison replay verify exactly the same pixels.
package struct StudioPreparedPhoto: Sendable {
  package let frozen: FrozenImageInputRecord
  package let input: ArtistImageInput
  package let raster: PortraitRaster
  package let luminance: Data
  package let field: Size2<FieldSpace>
  package let png: Data

  /// Use the same verified grayscale projection for a draft crop and for a
  /// saved variant. A draft has no Library input link until Save succeeds.
  package static func verify(_ frozen: FrozenImageInputRecord, photo: PhotoRef?) async throws -> Self {
    try Task.checkCancellation()
    let work = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      guard photo == nil || photo == frozen.photo.reference,
        // A fresh transform comes from the native factory. Its in-memory
        // input has no carrier admission yet. Both paths require the original
        // Photo's carrier proof and independently reproduce both matrices.
        frozen.photo.record.supportsSourceProjection,
        let original = frozen.photo.assets.first(where: { $0.descriptor.asset == frozen.photo.record.original }),
        let asset = frozen.assets.first(where: { $0.descriptor.asset == frozen.record.raster }),
        asset.descriptor.asset.encoding == "array-float64",
        let preparation = try ExchangeJSON.validate(frozen.record.originalJSON)["preparation"] as? [String: Any],
        preparation["id"] as? String == "adaptiveplotter.portrait-preparation",
        let revision = preparation["version"] as? String,
        ["portrait-analysis-v1", "portrait-analysis-v2"].contains(revision),
        let object = preparation["record"] as? String,
        let evidence = frozen.assets.first(where: { $0.descriptor.asset.object.description == object }) else {
        throw StudioCropError.cropUnavailable
      }
      let raster = try JSONDecoder().decode(PortraitRaster.self, from: evidence.bytes)
      let field = try PortraitVectorizer.fieldExtent(for: raster)
      guard raster.analysisGeometry?.preprocessingRevision == revision,
        case .image(let input) = try PortraitDrawingImages.artistInput(data: original.bytes,
        raster: raster, fieldExtent: field, reference: .present(frozen.reference)) else { throw StudioCropError.cropUnavailable }
      guard input.geometry.encodedSourceToInput == frozen.record.sourceToInput,
        input.geometry.inputToField == frozen.record.inputToField,
        raster.width == frozen.record.preparedSize.width, raster.height == frozen.record.preparedSize.height,
        raster.luminance.count * 8 == asset.bytes.count else { throw StudioCropError.cropGeometry }
      let matches = asset.bytes.withUnsafeBytes { bytes in
        raster.luminance.enumerated().allSatisfy { index, value in
          UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self)) == value.bitPattern
        }
      }
      guard matches else { throw StudioCropError.cropPixels }
      // The prepared pixels alone cannot prove the mask, EXIF orientation or
      // ordered operations. Reproduce the complete input commitment locally.
      let identity = ExchangeIdentity(issuer: frozen.reference.issuer, revision: frozen.reference.revision)
      guard try PortraitDrawingImages.input(raster: raster, field: field, data: original.bytes,
        photo: frozen.photo, identity: identity)?.reference == frozen.reference else { throw StudioCropError.cropPixels }
      let png = try DrawingPreparedRaster.pngOrEncodedOriginal(asset)
      guard let image = CGImageSourceCreateWithData(png as CFData, nil),
        CGImageSourceGetType(image) as String? == "public.png" else { throw StudioCropError.cropUnavailable }
      try Task.checkCancellation()
      return Self(frozen: frozen, input: input, raster: raster, luminance: asset.bytes, field: field, png: png)
    }
    return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
  }
}

package enum StudioCropError: LocalizedError {
  case cropUnavailable, cropGeometry, cropPixels, fieldMismatch

  package var errorDescription: String? {
    switch self {
    case .cropUnavailable: "The selected photo variant does not have a supported, verifiable prepared crop."
    case .cropGeometry: "The crop dimensions or transforms differ from the photo preparation."
    case .cropPixels: "The pixels differ from the prepared crop."
    case .fieldMismatch: "The previously prepared field does not match this authoring field."
    }
  }
}
