import CoreVideo
import Foundation
import Vision

let input = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
let request = VNGeneratePersonSegmentationRequest()
request.qualityLevel = .accurate
request.outputPixelFormat = kCVPixelFormatType_OneComponent8
try VNImageRequestHandler(url: input, orientation: .up, options: [:]).perform([request])
guard let observation = request.results?.first else { fatalError("Person matte unavailable") }
let buffer = observation.pixelBuffer
CVPixelBufferLockBaseAddress(buffer, .readOnly)
defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
let width = CVPixelBufferGetWidth(buffer)
let height = CVPixelBufferGetHeight(buffer)
let stride = CVPixelBufferGetBytesPerRow(buffer)
let first = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
var data = Data("P5\n\(width) \(height)\n255\n".utf8)
for y in 0..<height { data.append(first.advanced(by: y * stride), count: width) }
try data.write(to: output)
print(width, height, request.revision)
