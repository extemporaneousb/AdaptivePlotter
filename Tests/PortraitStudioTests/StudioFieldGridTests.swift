import CoreGraphics
import DrawingLibrary
import Foundation
import ImageIO
import PortraitArtists
import PortraitLibrary
@testable import PortraitStudio
@testable import PortraitStudioUI
import Testing

@Suite("Studio photo coordinate grid")
struct StudioFieldGridTests {
  private func crop() async throws -> StudioPreparedPhoto {
    let bytes = FlowAuthoringFixture.image(4)
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("Studio"))
    let reference = try await StudioPhotoStore(library: library).addPhoto(data: bytes, title: "Private grid fixture")
    let source = try await library.photo(reference)
    await library.closeLibrary()
    // A 38 x 35 crop whose raster aspect ratio changes slightly under sampling.
    return try await PortraitAuthoringRenderer().preparedCrop(photo: source, data: bytes,
      options: .init(cropToFace: false, removeBackground: false,
        manualRegion: .init(x: 0, y: 0, width: 0.95, height: 0.875)), displayedRaster: nil)
  }

  @Test("A repeatable, metadata-free grid accompanies the unmodified prepared photo")
  func boundedReference() async throws {
    let photo = try await crop()
    let guide = try StudioFlowGuide.grid(photo: photo)
    let repeatGuide = try StudioFlowGuide.grid(photo: photo)
    #expect(guide.png == repeatGuide.png && guide.geometry == repeatGuide.geometry)
    #expect(guide.png != photo.png)
    #expect(guide.strokeCount == 0 && guide.pointCount == 0)
    #expect(guide.geometry.contains("(\(photo.field.width), \(photo.field.height))"))
    #expect(guide.geometry.contains("u / \(photo.raster.width)"))
    #expect(guide.geometry.contains("1 - v / \(photo.raster.height)"))
    #expect(!guide.geometry.contains("Private grid fixture"))
    let input = try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: guide.geometry,
      images: [photo.png], guidePNG: guide.png))
    #expect(input.images == [photo.png, guide.png])
  }

  @Test("Rulers and dashed lines follow the exact field and the lower-left origin")
  func coordinates() async throws {
    let photo = try await crop()
    let guide = try StudioFlowGuide.grid(photo: photo)
    let source = try #require(CGImageSourceCreateWithData(guide.png as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.bitsPerPixel == 8 && image.colorSpace?.model == .monochrome && image.alphaInfo == .none)
    let width = 1024, height = Int((1024 * photo.field.height / photo.field.width).rounded())
    #expect(height != Int((1024 * Double(photo.raster.height) / Double(photo.raster.width)).rounded()))
    try #require(image.width == width + 128 && image.height == height + 88)
    let pixels = try PortraitImageAnalyzer.grayscaleBytes(image, width: image.width, height: image.height)
    func column(_ x: Double) -> Int { 64 + Int(x / photo.field.width * Double(width)) }
    func row(_ y: Double) -> Int { 44 + Int((1 - y / photo.field.height) * Double(height)) }
    func darkPixels(_ columns: Range<Int>, _ rows: Range<Int>) -> Int {
      var count = 0
      for y in rows {
        for x in columns where pixels[y * image.width + x] < 200 { count += 1 }
      }
      return count
    }

    // The fixture has one dark rectangle low on the left. Mirroring or
    // rotating either the image or its field mapping breaks these checks.
    #expect(pixels[row(15) * image.width + column(25)] < 50)
    #expect(pixels[row(85) * image.width + column(25)] > 210)
    #expect(pixels[row(15) * image.width + column(85)] > 210)
    let whiteRows = row(78)..<row(72)
    #expect(darkPixels((column(80) - 1)..<(column(80) + 2), whiteRows) > 10)
    #expect(darkPixels((column(85) - 1)..<(column(85) + 2), whiteRows) == 0)
    #expect(darkPixels(column(82)..<column(88), (row(70) - 1)..<(row(70) + 2)) > 10)
    // The left ruler has three digits at the top and one at the bottom.
    let top = darkPixels(0..<60, (row(100) - 12)..<(row(100) + 12))
    let bottom = darkPixels(0..<60, (row(0) - 12)..<(row(0) + 12))
    #expect(bottom > 0 && top > 2 * bottom)
  }
}
