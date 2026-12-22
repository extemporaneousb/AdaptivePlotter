import CoreGraphics
@testable import DrawingLibrary
import Foundation
import ImageIO
import PlotterModel
@testable import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

// Exact ordered geometry for the portable and device gates. Decode the same
// bank wire format that a reopened population uses and run the registered route.
enum PopulationNativeFixture {
  static func record(photo: PhotoRef, raster: PortraitRaster, paths: [[CGPoint]], id: UUID = UUID(),
    root: UUID = UUID()) throws -> PopulationRecord {
    struct Layer: Encodable { let artist: PopulationMarkSource; let marks: [PopulationMark] }
    struct Bank: Encodable {
      let raster: PortraitRaster
      let bank: [Layer]
      let order: [PopulationMarkSource]
      let fieldWidth: Double
    }
    let marks = paths.enumerated().map { i, path in
      PopulationMark(points: path, region: .face, salience: 0.7,
        length: hypot(path[1].x - path[0].x, path[1].y - path[0].y), rank: Double(i) / Double(paths.count))
    }
    let bank = Bank(raster: raster, bank: [.init(artist: .flow, marks: marks)], order: [.flow], fieldWidth: 0.4)
    let pool = try JSONDecoder().decode(PortraitLinePool.self, from: JSONEncoder().encode(bank))
    let index = try pool.indexed()
    let lines = Array(marks.indices)
    let members = [PopulationMember(id: id, name: "Two marks", lines: lines, parents: [], metrics: index.evaluate(lines)),
      PopulationMember(id: UUID(), name: "A short stroke", lines: [1], parents: [], metrics: index.evaluate([1]))]
    let search = PopulationSearch(seed: 71, study: .styles, steps: [members])
    let summary = PopulationSummary(id: root, photo: photo, title: "Geometry", previous: nil,
      createdAt: Date(timeIntervalSince1970: 100))
    return .init(summary: summary, pool: pool, index: index,
      poolDigest: try StudioPopulationStore.populationAsset(pool).descriptor.asset.object,
      search: search, decisionIDs: [], review: .init(round: root, search: search, previous: nil))
  }

  static func selection(source: Data, raster: PortraitRaster, paths: [[CGPoint]], style: StrokeStyle,
    id: UUID = UUID()) async throws -> DrawingProgram {
    let photo = try PortraitDrawingImages.photo(data: source, issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: Date())
    let value = try record(photo: photo.reference, raster: raster, paths: paths, id: id)
    let proof = try value.provenance(value.search.members[0], style: style)
    return try await StudioArtists.population.make().produce(photo: photo, source: source, pool: value.pool,
      index: value.index, provenance: proof).drawing.program
  }
}

@Suite("Selected population drawings")
struct PopulationNativeTests {
  private let source = FlowAuthoringFixture.image(3)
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
    let model = PortraitAuthoringModel(directory: root)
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
  func preview() async throws {
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let program = try await PopulationNativeFixture.selection(source: source, raster: analysis(source),
      paths: paths, style: style)
    #expect(program.fieldExtent.width == 50 && program.fieldExtent.height == 100)
    #expect(program.strokes[0].path.start.x == 5 && program.strokes[0].path.start.y == 90)
    let png = try PortraitDrawingPreview.referencePNG(program)
    let data = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(data, 0, nil))
    let w = image.width, h = image.height
    #expect(w == 640 && h == w)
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
    let record = try PopulationNativeFixture.record(photo: photo.reference, raster: raster, paths: paths, id: id, root: pool)
    let provenance = try record.provenance(record.search.members[0], style: style)
    let host = ArtistHost()
    func prepare(_ owner: DrawingLibrary) async throws -> DrawingLibraryPreparedRetention {
      let member = record.search.members[0]
      let draft = try await PopulationNativeDrawing.draft(in: owner, record: record, member: member,
        source: source, style: style, host: host)
      let sheet = try PopulationSheet(record, profile: style.penProfileID)
      let displayed = try #require(sheet.geometry(for: member))
      #expect(sheet.artwork(for: member)?.program == draft.drawing.program)
      let reference = try #require(sheet.artwork(for: member)).referencePNG()
      #expect(try PortraitDrawingPreview.png(draft.drawing) == reference)
      #expect(try CorpusPreviewRecipe(draft.drawing).render(draft.drawing.program) == reference)
      #expect(draft.artifacts.pool == record.poolDigest && draft.artifacts.candidateID == member.id)
      #expect(draft.artifacts.marks.map(\.index) == member.lines)
      #expect(draft.artifacts.marks.map(\.stroke) == displayed.paths.map(\.id))
      #expect(draft.artifacts.marks.map(\.stroke) == draft.drawing.program.strokes.map(\.id))
      #expect(draft.drawing.program.strokes.map(\.path.points) == displayed.paths.map(\.points))
      #expect(draft.drawing.program.strokes.allSatisfy { $0.style == style })
      #expect(draft.dependencies.isEmpty && draft.provenance.seed == record.search.seed)
      return try await PopulationNativeDrawing.prepare(in: owner, draft: draft, title: member.name)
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
    let counts = await host.statistics()
    #expect(counts.compilations == 1 && counts.cacheHits == 1)
    try await publish(retry, in: reopened)
    #expect(try await reopened.record(key)?.drawings == [ref])
    let page = try await reopened.drawings(in: .photo(photo.reference))
    #expect(page.entries.map(\.reference) == [ref])
    #expect(page.entries.first?.title == "Two marks")
    #expect(try await reopened.drawings(in: .photo(sameBytes.reference)).entries.isEmpty)
    let second = record.search.members[1]
    let siblingDraft = try await PopulationNativeDrawing.draft(in: reopened, record: record, member: second,
      source: source, style: style)
    let sibling = try await PopulationNativeDrawing.prepare(in: reopened, draft: siblingDraft, title: second.name)
    #expect(try await reopened.commitRetention(sibling).reference != ref)
    let inputs = try await reopened.inputs(for: photo.reference)
    #expect(inputs.entries.map(\.reference.revision) == [pool])
    let destination = root.appendingPathComponent("selected.drawingexchange")
    try await reopened.exportDrawing(ref, to: destination)
    await reopened.closeLibrary()

    let receiver = DrawingLibrary(directoryURL: root.appendingPathComponent("receiver"))
    #expect(try await receiver.importDrawings(from: destination) == [ref])
    let drawing = try await receiver.drawing(ref)
    let original = prepared.drawing.program
    try PopulationNativeProducer.verify(drawing, photo: photo, pool: record.pool, index: record.index)
    #expect(drawing.program == original)
    #expect(try PortraitDrawingPreview.png(drawing) == PortraitDrawingPreview.referencePNG(original))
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

  @Test("A frozen selection gives search and publication the same Stroke input and budget failures")
  func selectionContract() async throws {
    let photo = try PortraitDrawingImages.photo(data: source, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: Date())
    let raster = try analysis(source)
    let record = try PopulationNativeFixture.record(photo: photo.reference, raster: raster, paths: paths)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let member = record.search.members[0]
    let receipt = try record.provenance(member, style: style)
    let reviewed = try record.index.artwork(for: member, style: style, provenance: receipt)
    let artist = try PopulationSelection(index: record.index, member: member, style: style,
      provenance: receipt, populationSeed: record.search.seed)
    let input = try PortraitDrawingImages.artistInput(data: source, raster: raster, fieldExtent: reviewed.program.fieldExtent)
    let host = ArtistHost()
    func request(_ settings: PopulationSelection.Settings, budget: ArtistBudget = .standard)
      -> ArtistRequest<PopulationSelection.Settings> {
      ArtistRequest(input: input, settings: settings, identity: PopulationSelection.identity,
        seed: record.search.seed, budget: budget)
    }
    let result = try await host.draw(artist, request: request(artist.settings))
    #expect(result.document == StrokeCompiler.decompile(reviewed.program))
    #expect(result.program == reviewed.program)

    let budget = ArtistBudget(maximumStrokes: 2, maximumPoints: 3, maximumFeedbackCalls: 0)
    #expect(throws: ArtistDiagnostic.pointBudget(maximum: 3)) {
      try ArtistHost.compileForReview(artist.document, budget: budget)
    }
    let refused = try await host.draw(artist, request: request(artist.settings, budget: budget))
    #expect(refused.program == nil && refused.diagnostics == [.pointBudget(maximum: 3)])

    let sibling = record.search.members[1]
    let other = try PopulationSelection(index: record.index, member: sibling, style: style,
      provenance: record.provenance(sibling, style: style), populationSeed: record.search.seed)
    await #expect(throws: ArtistInvocationFailure.self) { try await host.draw(artist, request: request(other.settings)) }
    #expect(await host.statistics().compilations == 1)

    // Reusing all centerlines in a different field changes the picture.
    let program = reviewed.program
    let resized = try DrawingProgram(id: program.id, fieldExtent: Size2(width: 100, height: 100),
      strokes: program.strokes, source: program.source)
    let changed = try ArtistArtwork(resized)
    #expect(throws: PopulationError.invalidHistory) {
      try record.index.metrics(for: changed, member: member)
    }
  }

  @Test("Refuse mismatched source pixels, stale analysis and degenerate marks")
  func safeguards() async throws {
    let photo = try PortraitDrawingImages.photo(data: source, issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: Date())
    let other = FlowAuthoringFixture.image(5)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let raster = try analysis(source)
    let record = try PopulationNativeFixture.record(photo: photo.reference, raster: raster, paths: paths)
    let member = record.search.members[0]
    let proof = try record.provenance(member, style: style)
    let host = ArtistHost()
    let producer = StudioArtists.population.make(host: host)
    await #expect(throws: DrawingExchangeError.self) {
      try await producer.produce(photo: photo, source: other, pool: record.pool, index: record.index, provenance: proof)
    }
    let stale = try PopulationNativeFixture.record(photo: photo.reference, raster: analysis(other), paths: paths)
    await #expect(throws: DrawingExchangeError.self) {
      try await producer.produce(photo: photo, source: source, pool: stale.pool, index: stale.index, provenance: proof)
    }
    let substituted = try PopulationNativeFixture.record(photo: photo.reference, raster: raster, paths: Array(paths.reversed()))
    await #expect(throws: PopulationError.self) {
      try await producer.produce(photo: photo, source: source, pool: substituted.pool, index: substituted.index, provenance: proof)
    }
    await #expect(throws: PopulationError.self) {
      try await producer.produce(photo: photo, source: source, pool: record.pool, index: substituted.index, provenance: proof)
    }
    await #expect(throws: ArtistDiagnostic.self) {
      try await producer.produce(photo: photo, source: source, pool: record.pool, index: record.index,
        provenance: proof, budget: .init(maximumStrokes: 1, maximumPoints: 10, maximumFeedbackCalls: 0))
    }
    #expect(await host.statistics().compilations == 0)
    let draft = try await producer.produce(photo: photo, source: source, pool: record.pool, index: record.index, provenance: proof)
    #expect(draft.provenance.identity.artist == "adaptiveplotter.population")
    #expect(draft.provenance.attempt == .replay)
    guard case .image(let digest, let crop, let ref) = draft.provenance.input else {
      Issue.record("The selected member lost its exact crop provenance")
      return
    }
    #expect(digest == photo.record.original.object && ref == draft.drawing.input)
    #expect(crop.cropX == 10 && crop.cropY == 0 && crop.cropWidth == 20 && crop.cropHeight == 40)
    let swapped = try await producer.produce(photo: photo, source: source, pool: record.pool, index: record.index,
      provenance: record.provenance(record.search.members[1], style: style))
    let wrong = try Drawing(program: swapped.drawing.program, input: draft.drawing.input, parent: .none,
      producer: draft.drawing.producer, units: draft.drawing.units)
    #expect(throws: PopulationError.self) {
      try PopulationNativeProducer.verify(wrong, photo: photo, pool: record.pool, index: record.index)
    }
    let otherRaster = try PortraitImageAnalyzer.analyze(data: source,
      options: .init(cropToFace: false, removeBackground: false), maximumDimension: 40)
    let foreign = try #require(try PortraitDrawingImages.input(raster: otherRaster, field: draft.drawing.program.fieldExtent,
      data: source, photo: photo, identity: .init(issuer: photo.reference.issuer, revision: record.summary.root)))
    let wrongCrop = try Drawing(program: draft.drawing.program, input: .present(foreign.reference), parent: .none,
      producer: draft.drawing.producer, units: draft.drawing.units)
    #expect(wrongCrop.input != draft.drawing.input)
    #expect(throws: PopulationError.self) {
      try PopulationNativeProducer.verify(wrongCrop, photo: photo, pool: record.pool, index: record.index)
    }
    let attempt = ArtistAttempt.sample(UUID())
    let sample = try await producer.produce(photo: photo, source: source, pool: record.pool, index: record.index,
      provenance: proof, attempt: attempt)
    #expect(sample.provenance.attempt == attempt)
    #expect(sample.drawing.program == draft.drawing.program)
    guard case .compilerReplay = sample.use else { Issue.record("Comparison unexpectedly recompiled"); return }
    let degenerate = [[CGPoint.zero, .zero], paths[1]]
    #expect(throws: PortraitDrawingError.self) {
      try PopulationNativeFixture.record(photo: photo.reference, raster: raster, paths: degenerate)
    }
  }
}
