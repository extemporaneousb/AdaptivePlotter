import CoreGraphics
import Foundation
import ImageIO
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
    seed: UInt64 = SwiftSketchInference.seed, attempt: ArtistAttempt = .replay) throws -> ArtistRequest<Settings> {
    let style = try StrokeStyle(nominalLineWidth: width, penProfileID: SwiftSketchConverter.defaultPenProfileID)
    let extent = try PopulationNativeProducer.fieldExtent(for: raster)
    let input = try source.map { try PortraitDrawingImages.artistInput(data: $0, raster: raster, fieldExtent: extent) }
      ?? .unavailable(reason: "Original source bytes were unavailable to the model study.")
    return ArtistRequest(input: input,
      settings: Settings(style: style), identity: identity, seed: seed, attempt: attempt)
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
    let result = try await inference.infer(input: input, freshAttempt: freshAttempt, temporaryParent: temporaryParent)
    try Task.checkCancellation()
    let shape = try Self.convertedShape(raw: result.raw, raster: raster, style: style)
    let strokes = try shape.paths.map { path in
      let points = try path.points.map {
        try Point2<FieldSpace>(x: $0.x * extent.width, y: (1 - $0.y) * extent.height)
      }
      return try LogicalStroke(id: path.id, path: Polyline(points: points), style: style, ordering: path.order)
    }
    receipt = result.receipt
    return StrokeDocument(id: shape.square.id, fieldExtent: extent, strokes: strokes, source: shape.square.source)
  }

  /// White square padding uses the original crop metric, not the rounded sample
  /// dimensions. The same fractional rectangle is inverted for returned curves.
  package static func cropRect(for raster: PortraitRaster) throws -> CGRect {
    guard raster.width > 0, raster.height > 0, raster.width <= 4096, raster.height <= 4096,
      raster.luminance.count == raster.width * raster.height,
      raster.luminance.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
      throw SwiftSketchError.invalid("SwiftSketch requires a bounded finite analyzed input crop.")
    }
    let aspect = raster.sourceCropExtent?.aspectRatio ?? Double(raster.width) / Double(raster.height)
    guard aspect.isFinite, aspect > 0 else { throw SwiftSketchError.invalid("Invalid SwiftSketch crop aspect ratio.") }
    let size = CGSize(width: min(1, aspect), height: min(1, 1 / aspect))
    return CGRect(x: (1 - size.width) / 2, y: (1 - size.height) / 2, width: size.width, height: size.height)
  }

  package static func inputPNG(for raster: PortraitRaster) throws -> Data {
    let crop = try cropRect(for: raster)
    let side = 448
    var bytes = [UInt8](repeating: 255, count: side * side * 3)
    for y in 0..<side {
      try Task.checkCancellation()
      for x in 0..<side {
        let u = ((Double(x) + 0.5) / Double(side) - crop.minX) / crop.width
        let v = ((Double(y) + 0.5) / Double(side) - crop.minY) / crop.height
        guard (0..<1).contains(u), (0..<1).contains(v) else { continue }
        let px = max(0, min(Double(raster.width - 1), u * Double(raster.width) - 0.5))
        let py = max(0, min(Double(raster.height - 1), v * Double(raster.height) - 0.5))
        let x0 = Int(px), y0 = Int(py), x1 = min(raster.width - 1, x0 + 1), y1 = min(raster.height - 1, y0 + 1)
        let dx = px - Double(x0), dy = py - Double(y0)
        let top = raster.luminance[y0 * raster.width + x0] * (1 - dx) + raster.luminance[y0 * raster.width + x1] * dx
        let bottom = raster.luminance[y1 * raster.width + x0] * (1 - dx) + raster.luminance[y1 * raster.width + x1] * dx
        let value = UInt8(((top * (1 - dy) + bottom * dy) * 255).rounded())
        let index = (y * side + x) * 3
        bytes[index] = value; bytes[index + 1] = value; bytes[index + 2] = value
      }
    }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let provider = CGDataProvider(data: Data(bytes) as CFData),
      let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 24,
        bytesPerRow: side * 3, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
      throw SwiftSketchError.invalid("Cannot encode the analyzed crop for SwiftSketch.")
    }
    let encoded = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(encoded, "public.png" as CFString, 1, nil) else {
      throw SwiftSketchError.invalid("Cannot create the local SwiftSketch PNG input.")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw SwiftSketchError.invalid("SwiftSketch input PNG encoding failed.") }
    return encoded as Data
  }

  package static func convertedPaths(raw: Data, raster: PortraitRaster, width: Double) throws -> [[CGPoint]] {
    let style = try StrokeStyle(nominalLineWidth: width, penProfileID: SwiftSketchConverter.defaultPenProfileID)
    return try convertedShape(raw: raw, raster: raster, style: style).paths.map(\.points)
  }

  private struct RestoredCurve {
    let id: StrokeID
    let order: UInt32
    let points: [CGPoint]
  }

  private static func convertedShape(raw: Data, raster: PortraitRaster, style: StrokeStyle) throws
    -> (square: StrokeDocument, paths: [RestoredCurve]) {
    let crop = try cropRect(for: raster)
    let width = style.nominalLineWidth
    guard width.isFinite, width > 0, width <= 10 else { throw SwiftSketchError.invalid("Invalid SwiftSketch line width.") }
    // Conversion uses a 100-unit square. Account for later unpadding so the
    // canonical flattening tolerance is at most min(0.05, width / 4) in the
    // population's 100-unit-high field, even for wide crops.
    let aspect = crop.width / crop.height
    let pen = min(width, 0.2) / max(1, aspect)
    let analysis = ExchangeDigest.hash(Data(raster.provenance.utf8))
    let source = "population-swiftsketch-crop-v1|analysis=\(analysis)|style-width=\(width)|model=\(SwiftSketchInference.modelRevision)"
    let square = try SwiftSketchConverter.document(raw: raw, fieldWidthMM: 100, fieldHeightMM: 100,
      nominalPenWidthMM: pen, sourceIdentifier: source, penProfileID: style.penProfileID)
    var paths = [RestoredCurve]()
    for stroke in square.strokes {
      try Task.checkCancellation()
      let points = stroke.path.points.map { point in
        CGPoint(x: (point.x / 100 - crop.minX) / crop.width,
          y: (1 - point.y / 100 - crop.minY) / crop.height)
      }
      // Whole curves outside the input crop are discarded; never clip, close,
      // clamp, join or reorder the model's open curves.
      guard points.count > 1, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) }),
        let first = points.first, points.dropFirst().contains(where: { $0 != first }) else { continue }
      paths.append(.init(id: stroke.id, order: stroke.ordering, points: points))
    }
    guard !paths.isEmpty else {
      throw SwiftSketchError.invalid("SwiftSketch returned no nondegenerate curves wholly inside the selected crop. Try a wider crop or choose a native study.")
    }
    return (square, paths)
  }
}
