import CoreGraphics
import Foundation
import DrawingLibrary
import ImageIO
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
import PortraitStudioUI
import Testing

enum FlowAuthoringFixture {
  static func image(_ index: Int) -> Data {
    let context = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(gray: 0.9, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
    context.setFillColor(CGColor(gray: Double(index % 7) / 10, alpha: 1)); context.fill(CGRect(x: 4, y: 4, width: 15 + index, height: 25))
    let bytes = NSMutableData(), destination = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil); CGImageDestinationFinalize(destination)
    return bytes as Data
  }
}
