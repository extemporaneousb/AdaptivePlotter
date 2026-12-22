import CoreGraphics
@testable import DrawingLibrary
import Foundation
import ImageIO
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Studio visual drawing guides")
struct StudioFlowGuideTests {
  /// The source must have a verified carrier before the draft crop can
  /// reproduce its transforms, just as it does in Studio.
  private func admittedPhoto(_ bytes: Data) async throws -> FrozenPhotoRecord {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("Studio"))
    let reference = try await StudioPhotoStore(library: library).addPhoto(data: bytes, title: "Guide fixture")
    let source = try await library.photo(reference)
    await library.closeLibrary()
    return source
  }

  @Test("The native guide uses the verified nonsquare crop and the exact matched Flow paths")
  func matchedCrop() async throws {
    let bytes = FlowAuthoringFixture.image(4)
    let source = try await admittedPhoto(bytes)
    let photo = try await PortraitAuthoringRenderer().preparedCrop(photo: source, data: bytes,
      options: .init(cropToFace: false, removeBackground: false,
        manualRegion: .init(x: 0.1, y: 0.1, width: 0.8, height: 0.75)), displayedRaster: nil)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let guide = try await StudioFlowGuide.make(photo: photo, style: style)
    let flow = try await StudioArtists.flow.make().matchedFlow(retainedInput: photo.frozen, raster: photo.raster,
      style: style, size: nil, target: nil, budget: StudioComparisonContext.limits)
    let program = flow.drawing.program
    #expect(photo.field.width > photo.field.height)
    #expect(program.fieldExtent == photo.field)
    #expect(guide.strokeCount == program.strokes.count)
    #expect(guide.pointCount == program.strokes.reduce(0) { $0 + $1.path.points.count })
    #expect(guide.png != photo.png)
    let image = try decode(guide.png)
    // The full comparison canvas is square. The nonsquare field must
    // fit inside it without stretching or painting the top and bottom margins.
    #expect(image.width == PortraitDrawingPreview.comparisonSide && image.height == image.width)
    let context = try StudioComparisonContext(input: photo.frozen, field: photo.field, style: style, requestedSize: nil)
    let displayed = try CorpusPreviewRecipe(flow.drawing).render(program)
    #expect(try StudioPresentation.geometry(program, context: context).verifyPixels(displayed))
    let preview = try decode(displayed)
    let pixels = try luminance(image), displayedPixels = try luminance(preview)
    #expect(pixels == displayedPixels)
    let fieldHeight = (Double(image.width) - 2 * PortraitDrawingPreview.comparisonInset)
      * photo.field.height / photo.field.width
    let margin = Int((Double(image.height) - fieldHeight) / 2) * image.width
    #expect(pixels.prefix(margin).allSatisfy { $0 == 255 })
    #expect(pixels.suffix(margin).allSatisfy { $0 == 255 })
    #expect(pixels.contains { $0 < 200 })
    let repeated = try StudioFlowGuide.make(drawing: flow.drawing)
    #expect(repeated.png == guide.png && repeated.geometry == guide.geometry)
    let canonical = try StrokeText.writeCanonical(program).data
    if canonical.count <= StudioFlowGuide.maximumGeometryBytes {
      #expect(Data(guide.geometry.utf8) == canonical)
    }
  }

  @Test("A smaller prepared raster cannot silently trigger new analysis on a changed crop")
  func incompatibleRaster() async throws {
    let bytes = FlowAuthoringFixture.image(4)
    let source = try await admittedPhoto(bytes)
    let options = PortraitAnalysisOptions(cropToFace: false, removeBackground: false)
    let raster = try PortraitImageAnalyzer.analyze(data: bytes, options: options, maximumDimension: 160)
    let photo = try await PortraitAuthoringRenderer().preparedCrop(photo: source, data: bytes,
      options: options, displayedRaster: raster)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    await #expect(throws: DrawingExchangeError.self) {
      try await StudioFlowGuide.make(photo: photo, style: style)
    }
  }

  @Test("A prior draft projects exactly to Stroke with no producer or renderer metadata")
  func priorDraft() throws {
    let program = try StudioDrawingFixture.program()
    let drawing = try StudioDrawingFixture.drawing(program: program)
    let guide = try StudioFlowGuide.make(drawing: drawing)
    let canonical = try StrokeText.writeCanonical(program).data
    #expect(Data(guide.geometry.utf8) == canonical)
    #expect(guide.strokeCount == 4 && guide.pointCount == 9)
    let image = try decode(guide.png)
    #expect(image.bitsPerPixel == 8 && image.colorSpace?.model == .monochrome)
    #expect(guide.png.range(of: Data(PortraitDrawingPreview.rendererRevision.utf8)) == nil)
    let samples = try luminance(image)
    #expect(samples.contains { $0 < 200 })
    #expect(samples.contains(255))
  }

  @Test("Dense guides prioritize complete spans even when the longest path comes last")
  func denseGuide() throws {
    let base = try StudioDrawingFixture.program()
    let style = base.strokes[0].style
    var builder = StrokeDocumentBuilder(id: ProgramID(), fieldExtent: base.fieldExtent, source: base.source)
    for i in 0..<1_000 {
      let y = Double(i) / 20
      try builder.appendStroke([.init(x: 1, y: y), .init(x: 2, y: y)], style: style)
    }
    let path = try (0...4_000).map { i in try Point2<FieldSpace>(x: Double(i) / 40, y: 75) }
    try builder.appendStroke(path, style: style)
    let original = try StudioDrawingFixture.drawing(program: StrokeCompiler.compile(builder.document()))
    #expect(throws: ArtistArtwork.Refusal.clearance) { try StudioFlowGuide.make(drawing: original) }
    // Exercise sampling at safe spacing with the same point and path counts.
    let drawing = try Drawing(program: original.program, input: original.input, parent: original.parent,
      producer: original.producer, units: DrawingUnits(intendedPhysicalFieldMM: .init(width: 1600, height: 1600)))
    let guide = try StudioFlowGuide.make(drawing: drawing)
    #expect(guide.geometry.utf8.count <= 16 * 1024)
    #expect(guide.geometry.hasPrefix("Path landmarks only"))
    #expect(guide.strokeCount == 1_001 && guide.pointCount == 6_001)
    let rows = guide.geometry.split(separator: "\n").filter { $0.hasPrefix("#") }
    #expect(rows.first == "#1001 0.0 75.0 25.0 75.0 50.0 75.0 75.0 75.0 100.0 75.0")
    #expect(rows.count > 1 && rows.count < guide.strokeCount)
    for row in rows.dropFirst() {
      let number = try #require(Int(row.dropFirst().prefix { $0 != " " }))
      let y = Double(number - 1) / 20
      #expect(row == "#\(number) 1.0 \(y) 2.0 \(y)")
    }
    let repeated = try StudioFlowGuide.make(drawing: drawing)
    #expect(repeated.geometry == guide.geometry && repeated.png == guide.png)
  }

  private func decode(_ data: Data) throws -> CGImage {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    #expect(CGImageSourceGetType(source) as String? == "public.png")
    #expect(CGImageSourceGetCount(source) == 1)
    return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
  }

  private func luminance(_ image: CGImage) throws -> Data {
    let gray = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    gray.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let pixels = try #require(gray.data)
    return Data(bytes: pixels, count: gray.bytesPerRow * image.height)
  }
}
