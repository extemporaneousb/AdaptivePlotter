import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The common display encoding for verified prepared luminance. Encoded
/// original images retain their existing representation for Library thumbnails.
package enum DrawingPreparedRaster {
  package static func pngOrEncodedOriginal(_ asset: DrawingImageAsset) throws -> Data {
    let width: Int, height: Int, rowBytes: Int, pixels: Data
    switch asset.descriptor.asset.encoding {
    case "raw-gray8":
      guard let layout = asset.descriptor.pixelLayout, layout.supportedSemantics,
        layout.pixelFormat == "gray", layout.orientation == "up" else {
        throw DrawingExchangeError.unsupportedFeature("Thumbnail raw raster layout")
      }
      try layout.validate(asset.bytes)
      width = layout.width; height = layout.height; rowBytes = layout.rowStride; pixels = asset.bytes
    case "array-float64":
      guard let layout = asset.descriptor.arrayLayout, let dimensions = asset.descriptor.dimensions,
        layout.dtype == "float64", layout.layout == "row-major", layout.byteOrder == "little",
        layout.units == "normalized-luminance", layout.shape == [dimensions.height, dimensions.width],
        dimensions.width > 0, dimensions.height > 0,
        dimensions.width <= DrawingArtifactLimits.maximumImageDimension,
        dimensions.height <= DrawingArtifactLimits.maximumImageDimension,
        dimensions.width <= DrawingArtifactLimits.maximumImagePixels / dimensions.height,
        try layout.validate(asset.bytes) else {
        throw DrawingExchangeError.unsupportedFeature("Thumbnail luminance array layout")
      }
      width = dimensions.width; height = dimensions.height; rowBytes = width
      var gray = [UInt8](repeating: 0, count: try layout.elementCount())
      try asset.bytes.withUnsafeBytes { source in
        for index in gray.indices {
          let bits = UInt64(littleEndian: source.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self))
          let value = Double(bitPattern: bits)
          guard value.isFinite, (0...1).contains(value) else {
            throw DrawingExchangeError.malformed("Thumbnail luminance must be finite and normalized")
          }
          gray[index] = UInt8((value * 255).rounded())
        }
      }
      pixels = Data(gray)
    default: return asset.bytes
    }
    guard let provider = CGDataProvider(data: pixels as CFData),
      let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
        bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
      throw DrawingExchangeError.malformed("Preview raster")
    }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
      throw DrawingExchangeError.malformed("Preview encoding")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw DrawingExchangeError.malformed("Preview encoding") }
    return data as Data
  }
}
