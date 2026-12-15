import CoreGraphics
import Foundation
import PlotterModel
import PortraitCore

/// Optional local CPU inference over the exact analyzed input crop. All model
/// access is through the existing pinned client and all cubic flattening through
/// the canonical converter; this adapter only pads and restores crop coordinates.
package actor PopulationSwiftSketch: Artist {
  package struct Settings: Codable, Sendable {
    let style: StrokeStyle
  }

  package static let identity = ArtistIdentity(artist: "adaptiveplotter.swiftsketch",
    revision: SwiftSketchConverter.revision + "/population-crop-v1", modelRevision: SwiftSketchInference.modelRevision)

  private let raster: PortraitRaster
  private let inference: SwiftSketchInference
  private let temporaryParent: URL?
  private(set) var receipt: SwiftSketchInference.Receipt?

  package init(raster: PortraitRaster, temporaryParent: URL? = nil, inference: SwiftSketchInference = .shared) {
    self.raster = raster
    self.temporaryParent = temporaryParent
    self.inference = inference
  }

  package static func request(raster: PortraitRaster, width: Double, source: Data?,
    seed: UInt64 = SwiftSketchInference.seed, attempt: ArtistAttempt = .replay,
    capture: ArtistCapture? = nil) throws -> ArtistRequest<Settings> {
    let style = try StrokeStyle(nominalLineWidth: width, penProfileID: SwiftSketchConverter.defaultPenProfileID)
    let extent = try PopulationNativeProducer.fieldExtent(for: raster)
    let input = try source.map { try PortraitDrawingImages.artistInput(data: $0, raster: raster, fieldExtent: extent) }
      ?? .unavailable(reason: "Original source bytes were unavailable to the model study.")
    return ArtistRequest(input: input,
      settings: Settings(style: style), identity: identity, seed: seed, attempt: attempt, capture: capture)
  }

  package func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) async throws -> StrokeDocument {
    try Task.checkCancellation()
    guard request.identity == Self.identity else { throw SwiftSketchError.invalid("Unknown SwiftSketch artist or model revision.") }
    guard request.seed == SwiftSketchInference.seed else {
      let requested = request.seed.map { String($0) } ?? "unspecified"
      throw SwiftSketchError.invalid("The pinned SwiftSketch model requires seed 42 (requested \(requested)). Population sampling uses a separate seed.")
    }
    let freshAttempt: UUID?
    switch request.attempt {
    case .replay: freshAttempt = nil
    case .sample(let id): freshAttempt = id
    }
    let style = request.settings.style
    guard style.nominalLineWidth <= 10 else { throw SwiftSketchError.invalid("Invalid SwiftSketch line width.") }
    let extent = try PopulationNativeProducer.fieldExtent(for: raster)
    switch request.input {
    case .image(let image):
      guard raster.provenance.hasPrefix("image=\(image.digest)|"),
        case .image(let verified) = try PortraitDrawingImages.artistInput(data: image.bytes, raster: raster, fieldExtent: extent),
        verified.geometry == image.geometry else {
        throw DrawingExchangeError.digestMismatch("SwiftSketch raster source or crop")
      }
    case .unavailable: break // The offline analyzed-crop route has no original asset.
    case .blank: throw SwiftSketchError.invalid("SwiftSketch requires an analyzed image crop.")
    }
    let input = try Self.inputPNG(for: raster)
    if let capture = request.capture {
      await capture.record(.artifact(.preparedInput, input))
      if let analysis = try? PortraitCandidateCoding.encoder().encode(raster) {
        await capture.record(.artifact(.analysis, analysis))
      }
    }
    let result = try await inference.infer(input: input, freshAttempt: freshAttempt,
      temporaryParent: temporaryParent, capture: request.capture)
    if let capture = request.capture {
      await capture.record(.artifact(.rawOutput, result.raw))
      if let receipt = try? DrawingArtifactCoding.encoder().encode(result.receipt) {
        await capture.record(.artifact(.modelReceipt, receipt))
      }
    }
    try Task.checkCancellation()
    let document = try Self.analyzedCrop(raster).document(raw: result.raw, style: style)
    receipt = result.receipt
    return document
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
