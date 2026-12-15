import CoreGraphics
import DrawingLibrary
import Foundation
import ImageIO
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Selected population drawings")
struct PopulationNativeTests {
  private let source = FlowAuthoringFixture.image(3)
  private let provenance = Data(#"{"generation":2,"layers":["flow","stippling"]}"#.utf8)
  private let paths: [[CGPoint]] = [
    [.init(x: 0.1, y: 0.1), .init(x: 0.25, y: 0.1)],
    [.init(x: 0.4, y: 0.2), .init(x: 0.42, y: 0.2)],
  ]

  private func analysis(_ bytes: Data) throws -> PortraitRaster {
    let prepared = try PortraitImageAnalyzer.prepareSource(data: bytes, faceAnalyzer: { image in
      PortraitFaceLandmarkAnalyzer.retain(observations: [], width: image.width, height: image.height)
    }, personMaskAnalyzer: { _ in .init(status: .notRequested, requestRevision: 0) })
    return try PortraitImageAnalyzer.analyze(preparedSource: prepared, options: .init(
      cropToFace: false, removeBackground: false,
      manualRegion: .init(x: 0.25, y: 0, width: 0.5, height: 1)), maximumDimension: 40)
  }

  @Test("A pen width change reuses the analyzed crop and builds a new mark bank")
  @MainActor func cropReuseAcrossWidth() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: source, title: "Width control")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 42)
    let original = try #require(model.population.current)
    model.updateStrokeStyle(try StrokeStyle(nominalLineWidth: 0.52, penProfileID: model.strokeStyle.penProfileID))
    model.newPopulation()
    await model.generatePopulation(seed: 42)
    let changed = try #require(model.population.current)
    #expect(original.pool.raster == changed.pool.raster)
    let sharedPixels = original.pool.raster.luminance.withUnsafeBufferPointer { originalPixels in
      changed.pool.raster.luminance.withUnsafeBufferPointer { $0.baseAddress == originalPixels.baseAddress }
    }
    #expect(sharedPixels)
    #expect(original.pool.fieldWidth == 0.4 && changed.pool.fieldWidth == 0.52)
    #expect(original.poolDigest != changed.poolDigest)
    #expect(await model.shutdown())
  }

  @Test("A normalized mark in the top left stays there in the actual retained PNG preview")
  func preview() throws {
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let program = try PopulationNativeProducer.program(raster: analysis(source), paths: paths,
      style: style, candidateID: UUID(), provenance: provenance)
    #expect(program.fieldExtent.width == 50 && program.fieldExtent.height == 100)
    #expect(program.strokes[0].path.start.x == 5 && program.strokes[0].path.start.y == 90)
    let png = try PortraitDrawingPreview.png(program)
    let data = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(data, 0, nil))
    let w = image.width, h = image.height
    #expect(w * 2 == h)
    var bytes = [UInt8](repeating: 0, count: w * h)
    try bytes.withUnsafeMutableBytes { buffer in
      let context = try #require(CGContext(data: buffer.baseAddress, width: w, height: h,
        bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue))
      context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    let ink = bytes.indices.filter { bytes[$0] < 128 }
    #expect(!ink.isEmpty)
    #expect(ink.allSatisfy { $0 % w < w / 2 && $0 / w < h / 2 })
  }

  @Test("Exact crop, photo occurrence, recipe and editable geometry survive retries and portable export")
  func retention() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("author")
    let library = DrawingLibrary(directoryURL: directory)
    func newPhoto() throws -> FrozenPhotoRecord {
      try PortraitDrawingImages.photo(data: source, issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: Date())
    }
    let photo = try newPhoto(), sameBytes = try newPhoto()
    try await library.commitRecords([], closure: .init(photo: photo))
    try await library.commitRecords([], closure: .init(photo: sameBytes))
    let id = UUID(), pool = UUID(), event = UUID(), raster = try analysis(source)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    func prepare(_ owner: DrawingLibrary) async throws -> DrawingLibraryPreparedRetention {
      try await PopulationNativeDrawing.prepare(in: owner, photo: photo.reference, source: source,
        raster: raster, paths: paths, style: style, title: "Two marks",
        provenance: provenance, candidateID: id, inputID: pool)
    }
    let key = DrawingLibraryRecordKey(kind: "test.population-selection", id: pool)
    func publish(_ prepared: DrawingLibraryPreparedRetention, in owner: DrawingLibrary) async throws {
      let record = DrawingLibraryRecord(kind: key.kind, id: key.id,
        payload: provenance, drawings: [prepared.reference], photos: [photo.reference])
      _ = try await owner.commitRetentions([prepared], records: [record], intent: .init(id: event))
    }
    let prepared = try await prepare(library)
    #expect(try await library.drawings(in: .photo(photo.reference)).entries.isEmpty)
    try await publish(prepared, in: library)
    let ref = prepared.reference
    await library.closeLibrary()
    let reopened = DrawingLibrary(directoryURL: directory)
    let retry = try await prepare(reopened)
    #expect(retry.reference == ref)
    try await publish(retry, in: reopened)
    #expect(try await reopened.record(key)?.drawings == [ref])
    let page = try await reopened.drawings(in: .photo(photo.reference))
    #expect(page.entries.map(\.reference) == [ref])
    #expect(page.entries.first?.title == "Two marks")
    #expect(try await reopened.drawings(in: .photo(sameBytes.reference)).entries.isEmpty)
    let sibling = try await PopulationNativeDrawing.prepare(in: reopened, photo: photo.reference,
      source: source, raster: raster, paths: [paths[1]], style: style, title: "A short stroke",
      provenance: Data(#"{"generation":3,"layers":["stippling"]}"#.utf8), candidateID: UUID(), inputID: pool)
    #expect(try await reopened.commitRetention(sibling).reference != ref)
    let inputs = try await reopened.inputs(for: photo.reference)
    #expect(inputs.entries.map(\.reference.revision) == [pool])
    let destination = root.appendingPathComponent("selected.drawingexchange")
    try await reopened.exportDrawing(ref, to: destination)
    await reopened.closeLibrary()

    let receiver = DrawingLibrary(directoryURL: root.appendingPathComponent("receiver"))
    #expect(try await receiver.importDrawings(from: destination) == [ref])
    let drawing = try await receiver.drawing(ref)
    let original = try PopulationNativeProducer.program(raster: raster, paths: paths,
      style: style, candidateID: id, provenance: provenance)
    #expect(drawing.program == original)
    #expect(drawing.units.nominalPenWidthMM == nil)
    #expect(drawing.producer.id == "adaptiveplotter.population")
    #expect(drawing.producer.originalJSON == provenance)
    #expect(drawing.parent == .none)
    try drawing.capabilities.require(.plot)
    try drawing.capabilities.require(.preview)
    let edit = try drawing.applying(.remove([original.strokes[0].id]), to: ref, programID: ProgramID())
    #expect(edit.program.strokes == [original.strokes[1]])
    #expect(edit.input == drawing.input && edit.parent == .present(ref))
    guard case .present(let inputRef) = drawing.input else {
      Issue.record("Selected population member lost its exact image input")
      return
    }
    let input = try await receiver.input(inputRef)
    #expect(input.photo.reference == photo.reference)
    #expect(input.record.sourceToInput.values == [1, 0, -10, 0, 1, 0, 0, 0, 1])
    #expect(input.record.inputToField.values == [2.5, 0, 0, 0, -2.5, 100, 0, 0, 1])
    #expect(input.assets.contains { $0.bytes == source })
    await receiver.closeLibrary()
  }

  @Test("Refuse mismatched source pixels, stale analysis and degenerate marks")
  func safeguards() async throws {
    let photo = try PortraitDrawingImages.photo(data: source, issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: Date())
    let other = FlowAuthoringFixture.image(5)
    let settings = try PopulationNativeProducer.Settings(candidateID: UUID(),
      style: StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID()),
      nominalPenWidthMM: nil, provenance: provenance)
    let raster = try analysis(source)
    let producer = PopulationNativeProducer()
    await #expect(throws: DrawingExchangeError.self) {
      try await producer.produce(input: .init(photo: photo, source: other, raster: raster, paths: paths), settings: settings)
    }
    let stale = try analysis(other)
    await #expect(throws: DrawingExchangeError.self) {
      try await producer.produce(input: .init(photo: photo, source: source, raster: stale, paths: paths), settings: settings)
    }
    do {
      _ = try await producer.produce(input: .init(photo: photo, source: source, raster: raster,
        paths: [[.zero, .zero]]), settings: settings)
      Issue.record("A degenerate selected mark reached retention")
    } catch let refusal as ArtistInvocationFailure {
      #expect(refusal.underlyingError as? PlotterModelError == .invalidValue("Population stroke contains redundant microsegments"))
      #expect(refusal.provenance.identity.artist == "adaptiveplotter.population")
      #expect(refusal.provenance.attempt == .replay)
      guard case .image(let digest, let crop, _) = refusal.provenance.input else {
        Issue.record("The failed selection lost its exact crop provenance")
        return
      }
      #expect(digest == photo.record.original.object)
      #expect(crop.cropX == 10 && crop.cropY == 0 && crop.cropWidth == 20 && crop.cropHeight == 40)
    }
  }
}
