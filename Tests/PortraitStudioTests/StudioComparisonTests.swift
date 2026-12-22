import CoreGraphics
@testable import DrawingLibrary
import Foundation
import PlotterModel
@testable import PortraitArtists
import PortraitCore
import PortraitLibrary
import Testing

@Suite("Ordinary Studio comparison proof")
struct StudioComparisonTests {
  private let source = FlowAuthoringFixture.image(4)
  private let paths: [[CGPoint]] = [
    [.init(x: 0.1, y: 0.1), .init(x: 0.25, y: 0.1)],
    [.init(x: 0.4, y: 0.2), .init(x: 0.42, y: 0.2)],
  ]

  private func fixture(_ library: DrawingLibrary, aliases: Bool = false) async throws -> (PopulationRecord, StrokeStyle) {
    let photo = try await StudioPhotoStore(library: library).addPhoto(data: source, title: "Synthetic comparison")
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
    var record = try PopulationNativeFixture.record(photo: photo, raster: raster, paths: paths)
    if aliases {
      let a = record.search.members[0]
      let b = PopulationMember(id: UUID(), name: "Same ink", lines: a.lines, parents: [], metrics: a.metrics)
      let search = PopulationSearch(seed: 71, study: .styles, steps: [[a, b]])
      record = .init(summary: record.summary, pool: record.pool, index: record.index, poolDigest: record.poolDigest,
        search: search, decisionIDs: [], review: .init(round: record.summary.id, search: search, previous: nil))
    }
    try await StudioPopulationStore(library: library).publishPopulation(record,
      newPool: StudioPopulationStore.populationAsset(record.pool))
    return (record, try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID()))
  }

  @Test("A masked, unsaved member and native Flow replay cold before an explicit and retryable save")
  func cold() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (record, style) = try await fixture(library)
    let member = record.search.members[0], photo = record.summary.photo, epoch = UUID()
    let before = try await library.recordRevision()
    let pair = try await StudioComparison.prepare(in: library, record: record, member: member,
      style: style, epoch: epoch, flowFirst: true)
    let proof = pair.presentation
    #expect(proof.context.mask != nil && proof.context.photo == photo)
    #expect(proof.context.budget == .init(maximumStrokes: 1_500, maximumPoints: 20_000, maximumFeedbackCalls: 0))
    #expect(proof.context.target == nil && proof.context.appearance == .unknown && proof.context.requestedSize == nil)
    #expect(proof.candidates.map(\.priorPreview) == [false, true])
    #expect(proof.candidates[1].source == .member(round: record.summary.id, member: member.id,
      pool: record.poolDigest, indices: member.lines))
    #expect(pair.programs[1].id.rawValue == member.id)
    #expect(proof.commitments[0].input == proof.commitments[1].input)
    #expect(proof.commitments.map(\.program) == pair.programs.map { ExchangeDigest($0.contentHash) })
    #expect(try await library.recordRevision() == before)
    #expect(try await library.inputs(for: photo).entries.isEmpty)
    #expect(try await library.drawings(in: .photo(photo)).entries.isEmpty)
    let bytes = try DrawingArtifactCoding.encoder().encode(proof)
    #expect(bytes.count < 16_384)
    await library.closeLibrary()

    let cold = DrawingLibrary(directoryURL: root)
    let replay = try await StudioComparison.replay(in: cold,
      presentation: JSONDecoder().decode(StudioPresentation.self, from: bytes))
    #expect(pair.images == replay.images && pair.referencePNG == replay.referencePNG)
    #expect(pair.programs == replay.programs && pair.presentation == replay.presentation)
    let display = try proof.displayed(images: replay.images, reference: replay.referencePNG, epoch: epoch)
    let repeatPair = try replay.reversed(exposure: display, epoch: UUID())
    #expect(repeatPair.images == Array(pair.images.reversed()))
    #expect(repeatPair.presentation.purpose == .diagnostic && repeatPair.presentation.id != proof.id)
    #expect(repeatPair.presentation.candidates.map(\.attempt) == Array(proof.candidates.map(\.attempt).reversed()))
    #expect(repeatPair.presentation.candidates.map(\.priorPreview) == [true, true])
    let repeated = try await StudioComparison.replay(in: cold, presentation: repeatPair.presentation)
    #expect(repeated.images == repeatPair.images)
    #expect(throws: CorpusError.self) {
      try repeatPair.presentation.validate(exposure: display, epoch: repeatPair.presentation.epoch)
    }
    #expect(try await cold.drawings(in: .photo(photo)).entries.isEmpty)
    #expect(try await cold.inputs(for: photo).entries.isEmpty)
    let intent = DrawingLibraryRetentionIntent()
    try await cold.editFault(.afterSQLCommit)
    await #expect(throws: (any Error).self) {
      try await replay.saveFlow(in: cold, intent: intent, title: "Native Flow")
    }
    try await cold.editFault(nil)
    let saved = try await replay.saveFlow(in: cold, intent: intent, title: "Native Flow")
    #expect(try await replay.saveFlow(in: cold, intent: intent, title: "Native Flow") == saved)
    #expect(try await cold.drawings(in: .photo(photo)).entries.map(\.reference) == [saved])
    #expect(try await cold.inputs(for: photo).entries.map(\.reference) == [proof.commitments[0].input])
    let drawing = try await cold.drawing(saved)
    #expect(drawing.program == pair.programs[0] && drawing.units.nominalPenWidthMM == nil)
    let claim = try JSONDecoder().decode(PortraitFlowProducerClaim.self, from: drawing.producer.originalJSON)
    #expect(claim.matched?.attempt == .sample(proof.candidates[0].attempt))
    #expect(claim.matched?.budget == proof.context.budget && claim.settings.recipe == .standard)
    await cold.closeLibrary()
  }

  @Test("Re-pinning a different visible path or source cannot make it a reviewed member")
  func substitution() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (record, style) = try await fixture(library)
    let pair = try await StudioComparison.prepare(in: library, record: record, members: record.search.members,
      style: style, epoch: UUID())
    let proof = pair.presentation
    let photo = try await library.photo(record.summary.photo)
    let input = try #require(try PortraitDrawingImages.input(raster: pair.raster, field: proof.context.field,
      data: source, photo: photo, identity: .init(issuer: photo.reference.issuer, revision: record.summary.root)))
    let first = pair.programs[0], second = pair.programs[1]
    let strokes = first.strokes
    let retraced = try DrawingProgram(id: first.id, fieldExtent: first.fieldExtent, strokes: [
      .init(id: strokes[0].id, path: strokes[1].path, style: style, ordering: strokes[0].ordering), strokes[1],
    ], source: first.source)
    #expect(throws: ArtistArtwork.Refusal.clearance) {
      try StudioPresentation.make(context: proof.context, epoch: proof.epoch,
        candidates: proof.candidates, programs: [retraced, second], inputs: [input, input], id: proof.id)
    }
    // A physically valid substitution still fails independent source replay.
    let shifted = try Polyline<FieldSpace>(points: strokes[0].path.points.map { try Point2(x: $0.x, y: $0.y - 2) })
    let altered = try DrawingProgram(id: first.id, fieldExtent: first.fieldExtent, strokes: [
      .init(id: strokes[0].id, path: shifted, style: style, ordering: strokes[0].ordering), strokes[1],
    ], source: first.source)
    let substitution = try StudioPresentation.make(context: proof.context, epoch: proof.epoch,
      candidates: proof.candidates, programs: [altered, second], inputs: [input, input], id: proof.id)
    try substitution.presentation.validate()
    #expect(substitution.presentation.digest != proof.digest)
    await #expect(throws: DrawingExchangeError.self) {
      try await StudioComparison.replay(in: library, presentation: substitution.presentation)
    }
    let a = proof.candidates[0]
    let wrong = StudioPresentation.Candidate(id: a.id, attempt: a.attempt,
      source: .member(round: record.summary.id, member: a.id, pool: .hash(Data()), indices: [0, 1]), priorPreview: true)
    let sourceSubstitution = try StudioPresentation.make(context: proof.context, epoch: proof.epoch,
      candidates: [wrong, proof.candidates[1]], programs: pair.programs, inputs: [input, input], id: proof.id)
    await #expect(throws: DrawingExchangeError.self) {
      try await StudioComparison.replay(in: library, presentation: sourceSubstitution.presentation)
    }
    #expect(try await library.drawings(in: .photo(photo.reference)).entries.isEmpty)
    await library.closeLibrary()
    let missing = DrawingLibrary(directoryURL: root.appendingPathComponent("empty"))
    await #expect(throws: (any Error).self) {
      try await StudioComparison.replay(in: missing, presentation: proof)
    }
    await missing.closeLibrary()
  }

  @Test("Separate population occurrences with identical visible marks are aliases")
  func aliases() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (record, style) = try await fixture(library, aliases: true)
    let pair = try await StudioComparison.prepare(in: library, record: record, members: record.search.members,
      style: style, epoch: UUID())
    #expect(pair.presentation.aliases)
    #expect(pair.programs[0].id != pair.programs[1].id)
    #expect(pair.presentation.candidates.map(\.id) == record.search.members.map(\.id))
    #expect(pair.presentation.commitments[0].program != pair.presentation.commitments[1].program)
    #expect(pair.images[0] == pair.images[1])
    await library.closeLibrary()
  }
}
