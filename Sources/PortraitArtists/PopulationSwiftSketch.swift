import CoreGraphics
import Foundation
import ImageIO
import PortraitCore

/// Optional local CPU inference over the exact analyzed input crop. All model
/// access is through the existing pinned client and all cubic flattening through
/// the canonical converter; this adapter only pads and restores crop coordinates.
package enum PopulationSwiftSketch {
  package static func paths(for raster: PortraitRaster, width: Double) async throws -> [[CGPoint]] {
    try Task.checkCancellation()
    let input = try inputPNG(for: raster)
    let manager = FileManager.default
    let runtime = manager.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/PortraitStudio/SwiftSketchRuntime", isDirectory: true)
    let temporary = manager.temporaryDirectory.appendingPathComponent("population-swiftsketch-\(UUID().uuidString)", isDirectory: true)
    defer { try? manager.removeItem(at: temporary) }
    let configuration = SwiftSketchWorkerConfiguration(
      pythonExecutable: runtime.appendingPathComponent("venv/bin/python"),
      workerScript: runtime.appendingPathComponent("adapter/worker.py"),
      modelManifest: runtime.appendingPathComponent("manifest.json"),
      proofReceipt: runtime.appendingPathComponent("proof.json"), attemptRoot: temporary)
    let client = SwiftSketchClient(configuration: configuration)
    let availability = await client.availability()
    guard availability.available else {
      throw SwiftSketchError.unavailable("Model studies require the proven local SwiftSketch CPU runtime at \(runtime.path). \(availability.reason) Install or repair that runtime and its matching proof receipt, or choose a native study.")
    }
    let result = try await client.generate(request: SwiftSketchRequest(inputPNG: input))
    try Task.checkCancellation()
    if result.status == .cancelled { throw CancellationError() }
    guard result.status == .succeeded, let raw = result.rawOutputJSON else {
      throw SwiftSketchError.unavailable("Local SwiftSketch inference \(result.status.rawValue): \(result.reason ?? "no complete model output"). Check the pinned CPU runtime or choose a native study.")
    }
    return try convertedPaths(raw: raw, raster: raster, width: width)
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
    let crop = try cropRect(for: raster)
    guard width.isFinite, width > 0, width <= 10 else { throw SwiftSketchError.invalid("Invalid SwiftSketch line width.") }
    // Conversion uses a 100-unit square. Account for later unpadding so the
    // canonical flattening tolerance is at most min(0.05, width / 4) in the
    // population's 100-unit-high field, even for wide crops.
    let aspect = crop.width / crop.height
    let pen = min(width, 0.2) / max(1, aspect)
    let program = try SwiftSketchConverter.program(raw: raw, fieldWidthMM: 100, fieldHeightMM: 100,
      nominalPenWidthMM: pen, sourceIdentifier: "population-swiftsketch-crop-v1")
    var paths = [[CGPoint]]()
    for stroke in program.strokes {
      try Task.checkCancellation()
      let points = stroke.path.points.map { point in
        CGPoint(x: (point.x / 100 - crop.minX) / crop.width,
          y: (1 - point.y / 100 - crop.minY) / crop.height)
      }
      // Whole curves outside the input crop are discarded; never clip, close,
      // clamp, join or reorder the model's open curves.
      guard points.count > 1, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) }),
        let first = points.first, points.dropFirst().contains(where: { $0 != first }) else { continue }
      paths.append(points)
    }
    guard !paths.isEmpty else {
      throw SwiftSketchError.invalid("SwiftSketch returned no nondegenerate curves wholly inside the selected crop. Try a wider crop or choose a native study.")
    }
    return paths
  }
}
