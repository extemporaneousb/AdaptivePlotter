import CoreGraphics
import Foundation
import PlotterModel
import PortraitCore

/// Optional local CPU inference over the exact analyzed input crop. All model
/// access is through the existing pinned client and all cubic flattening through
/// the canonical converter. It proposes paths to the common Stroke author.
package enum SwiftSketchArtist {
  package static func registration(inference: SwiftSketchInference? = nil) -> StudioFixedArtist {
    .init("swiftsketch", "SwiftSketch", "pencil.and.outline",
      "Predict open curves from the prepared crop using the local CPU model. First inference can take minutes.",
      revision: SwiftSketchConverter.revision + "/fixed-crop-v1", modelRevision: SwiftSketchInference.modelRevision,
      seed: SwiftSketchInference.seed, includeInDrawAll: false, settings: { $0 }) { photo in
        CropArtist(photo: photo) { request, _, _ in
          try Task.checkCancellation()
          guard case .sample(let attempt) = request.attempt, request.seed == SwiftSketchInference.seed else {
            throw SwiftSketchError.invalid("SwiftSketch needs its pinned seed and an explicit attempt.")
          }
          let crop = analyzedCrop(photo.raster)
          let input = try crop.inputPNG()
          let service = inference ?? .shared
          do {
            let output = try await service.infer(input: input, freshAttempt: attempt, capture: request.capture)
            try Task.checkCancellation()
            return try crop.paths(raw: output.raw, style: request.settings)
          } catch is CancellationError {
            // The gallery can drain any artist through its draw task alone.
            await service.waitForCancelledWorker()
            throw CancellationError()
          }
        }
      }
  }

  private static func analyzedCrop(_ raster: PortraitRaster) -> SwiftSketchAnalyzedCrop {
    .init(width: raster.width, height: raster.height, luminance: raster.luminance,
      provenance: raster.provenance, sourceCropWidth: raster.sourceCropExtent?.widthPixels,
      sourceCropHeight: raster.sourceCropExtent?.heightPixels)
  }

  package static func cropRect(for raster: PortraitRaster) throws -> CGRect {
    try analyzedCrop(raster).cropRect()
  }

  package static func inputPNG(for raster: PortraitRaster) throws -> Data {
    try analyzedCrop(raster).inputPNG()
  }

  package static func convertedPaths(raw: Data, raster: PortraitRaster, width: Double) throws -> [[CGPoint]] {
    let style = try StrokeStyle(nominalLineWidth: width, penProfileID: SwiftSketchConverter.defaultPenProfileID)
    return try analyzedCrop(raster).paths(raw: raw, style: style)
  }
}
