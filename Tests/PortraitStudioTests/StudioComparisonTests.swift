import CoreGraphics
@testable import DrawingLibrary
import Foundation
import PlotterModel
@testable import PortraitArtists
import PortraitCore
import PortraitLibrary
import Testing

@Suite("Studio comparison of unsaved trials")
struct StudioComparisonTests {
  private let fixture = StudioSavedComparisonTests()

  @Test("A masked crop and two drafts produce a compact exposure with no Drawing or image variant")
  func masked() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let source = FlowAuthoringFixture.image(4)
    let ref = try await StudioPhotoStore(library: library).addPhoto(data: source, title: "Synthetic comparison")
    let photo = try await library.photo(ref)
    let prepared = try PortraitImageAnalyzer.prepareSource(data: source, faceAnalyzer: { image in
      PortraitFaceLandmarkAnalyzer.retain(observations: [], width: image.width, height: image.height)
    }, personMaskAnalyzer: { image in
      let width = image.width, height = image.height
      let alpha = Data((0..<(width * height)).map { $0 % width < 4 ? UInt8(0) : UInt8(255) })
      let provider = try #require(CGDataProvider(data: alpha as CFData))
      let mask = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
        bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
      return .init(image: mask, status: .applied, requestRevision: 1)
    })
    let raster = try PortraitImageAnalyzer.analyze(preparedSource: prepared,
      options: .init(cropToFace: false, removeBackground: true),
      maximumDimension: PortraitImageAnalyzer.analysisMaximumDimension(for: .flowEdges))
    let input = try #require(try PortraitDrawingImages.input(raster: raster, field: PortraitVectorizer.fieldExtent(for: raster),
      data: source, photo: photo, identity: .init(issuer: ref.issuer)))
    let crop = try await StudioPreparedPhoto.verify(input, photo: ref)
    let a = try await fixture.draft(10, crop: crop, artist: "example.first")
    let b = try await fixture.draft(70, crop: crop, artist: "example.second")
    let epoch = UUID()
    let before = try await library.recordRevision()
    let pair = try await StudioComparison.prepare(in: library, drafts: [b, a], epoch: epoch)
    let proof = pair.presentation
    #expect(proof.context.mask != nil && proof.context.photo == ref)
    #expect(proof.context.budget == .comparison)
    #expect(proof.context.target == nil && proof.context.appearance == .unknown && proof.context.requestedSize == nil)
    #expect(proof.candidates.map(\.artist) == [b.provenance.identity, a.provenance.identity])
    #expect(proof.candidates.map(\.source) == [.draft, .draft])
    #expect(proof.candidates.map(\.receipt) == [b.drawing.producer.record, a.drawing.producer.record])
    #expect(proof.commitments.map(\.input) == [input.reference, input.reference])
    #expect(proof.commitments.map(\.program) == pair.programs.map { ExchangeDigest($0.contentHash) })
    #expect(pair.programs == [b.artifacts.program, a.artifacts.program])
    #expect(try pair.images == [b.artifacts.referencePNG(), a.artifacts.referencePNG()])
    #expect(try await library.recordRevision() == before)
    #expect(try await library.inputs(for: ref).entries.isEmpty)
    #expect(try await library.drawings(in: .photo(ref)).entries.isEmpty)
    let bytes = try DrawingArtifactCoding.encoder().encode(proof)
    #expect(bytes.count < 16_384)
    let restored = try JSONDecoder().decode(StudioPresentation.self, from: bytes)
    let display = try restored.displayed(images: pair.images, reference: pair.referencePNG, epoch: epoch)
    let repeatPair = try pair.reversed(exposure: display, epoch: UUID())
    #expect(repeatPair.images == Array(pair.images.reversed()))
    #expect(repeatPair.presentation.purpose == .diagnostic && repeatPair.presentation.id != proof.id)
    #expect(repeatPair.presentation.candidates == Array(proof.candidates.reversed()))
    #expect(throws: CorpusError.self) {
      try repeatPair.presentation.validate(exposure: display, epoch: repeatPair.presentation.epoch)
    }
    // A compact receipt does not confer authority to regenerate unsaved ink.
    await #expect(throws: DrawingExchangeError.self) {
      try await StudioComparison.replay(in: library, presentation: restored)
    }
    await library.closeLibrary()
  }

  @Test("Both drafts must carry the same crop, budget, style and physical size")
  func constraints() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (photo, drafts) = try await fixture.sample(library)
    let other = try await fixture.crop(2, in: library)
    let pen = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let wrongPhoto = try await fixture.draft(25, crop: other)
    let wrongPen = try await fixture.draft(25, crop: photo, style: pen)
    let wrongSize = try await fixture.draft(25, crop: photo, size: .init(width: 60, height: 60))
    let wrongBudget = try await fixture.draft(25, crop: photo, budget: .standard)
    let a = drafts[0]
    for invalid in [[a], [a, wrongPhoto], [wrongPen, a], [a, wrongSize], [a, wrongBudget]] {
      await #expect(throws: DrawingExchangeError.self) {
        try await StudioComparison.prepare(in: library, drafts: invalid, epoch: UUID())
      }
    }
    await #expect(throws: (any Error).self) {
      try await StudioComparison.prepare(in: library, drafts: [a, a], epoch: UUID())
    }
    let missing = DrawingLibrary(directoryURL: root.appendingPathComponent("other"))
    await #expect(throws: (any Error).self) {
      try await StudioComparison.prepare(in: missing, drafts: drafts, epoch: UUID())
    }
    await missing.closeLibrary()
    #expect(try await library.drawings().entries.isEmpty)
    await library.closeLibrary()
  }

  @Test("Equal ink from distinct invocations cannot earn a preference")
  func aliases() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let photo = try await fixture.crop(4, in: library)
    let a = try await fixture.draft(20, crop: photo)
    let b = try await fixture.draft(20, crop: photo, artist: "example.another")
    let pair = try await StudioComparison.prepare(in: library, drafts: [a, b], epoch: UUID())
    #expect(pair.presentation.aliases)
    #expect(pair.programs[0].id != pair.programs[1].id)
    #expect(pair.presentation.commitments[0].program != pair.presentation.commitments[1].program)
    #expect(pair.images[0] == pair.images[1])
    let exposure = try StudioDecisionTests().shown(pair)
    await #expect(throws: StudioDecisionError.self) {
      try await StudioDecisionStore(library: library).record(pair: pair, exposure: exposure,
        vote: .preferFirst, predecessor: nil, id: UUID())
    }
    await library.closeLibrary()
  }
}
