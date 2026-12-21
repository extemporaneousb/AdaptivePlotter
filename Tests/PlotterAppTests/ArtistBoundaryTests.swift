import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("End-to-end artist boundary")
struct ArtistBoundaryTests {
  /// Deliberately exists only in the consumer test target. The host receives
  /// no renderer, score, preview bytes, save adapter, or motion instructions.
  private struct Comb: Artist {
    struct Settings: Codable, Sendable {
      let pen: StrokeStyle
      let teeth: Int
      var pitch: Double = 10
      var role: SemanticRole = .drawing
      var lastPen: StrokeStyle?
    }

    func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) throws -> StrokeDocument {
      var builder = try StrokeDocumentBuilder(id: ProgramID(), fieldExtent: .init(width: 100, height: 100),
        source: .init(kind: "test", sourceIdentifier: "comb"))
      let s = request.settings
      for i in 0..<s.teeth {
        let x = 10 + Double(i) * s.pitch
        let pen = i + 1 == s.teeth ? s.lastPen ?? s.pen : s.pen
        try builder.appendStroke([.init(x: x, y: 10), .init(x: x, y: 90)], style: pen, semanticRole: s.role)
      }
      return builder.document()
    }
  }

  @Test("An unregistered local artist goes from one request through decision replay and simulated wire output")
  func completePath() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let bytes = try portraitTestImage()
    let reference = try await StudioPhotoStore(library: library).addPhoto(data: bytes, title: "Boundary fixture")
    let source = try await library.photo(reference)
    let crop = try await PortraitAuthoringRenderer().preparedCrop(photo: source, data: bytes,
      options: .init(cropToFace: false, removeBackground: false,
        manualRegion: .init(x: 0, y: 0.125, width: 1, height: 0.75)), displayedRaster: nil)
    let identity = ArtistIdentity(artist: "test.comb", revision: "1")
    #expect(!StudioArtists.artwork.contains { $0.id == identity.artist })
    let pen = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let image = try StudioRanking.Image(raster: crop.raster)
    var drawings = [DrawingRef](), programs = [DrawingProgram](), previews = [Data]()
    var features = [StudioRanking.Features]()
    for count in [3, 7] {
      let request = ArtistRequest(input: .image(crop.input), instructions: "private test instruction",
        settings: Comb.Settings(pen: pen, teeth: count), identity: identity, attempt: .sample(UUID()),
        budget: StudioComparisonContext.limits)
      let draft = try await StudioArtists.draw(Comb(), request: request, input: crop)
      let artwork = draft.artifacts
      #expect(artwork.program.strokes.count == count)
      #expect(artwork.program == draft.drawing.program)
      #expect(!draft.drawing.producer.originalJSON.contains(Data("private test instruction".utf8)))
      #expect(artwork.geometry.paths.map(\.id) == artwork.program.strokes.map(\.id))
      let png = try artwork.referencePNG()
      #expect(try CorpusPreviewRecipe(draft.drawing).render(artwork.program) == png)
      features.append(try StudioRanking.features(image: image, artwork: artwork))
      let intent = DrawingLibraryRetentionIntent()
      let saved = try await StudioArtistProof.retain(draft, in: library, title: "Comb", intent: intent)
      #expect(try await StudioArtistProof.retain(draft, in: library, title: "Comb", intent: intent) == saved)
      drawings.append(saved)
      previews.append(png)
      programs.append(artwork.program)
    }
    #expect(previews[0] != previews[1])
    #expect(features[0] != features[1])
    let ranker = try StudioRanking.fit([.init(first: features[0], second: features[1], preferFirst: true)])
    #expect(try ranker.score(features[0]) > ranker.score(features[1]))
    await library.closeLibrary()

    let cold = DrawingLibrary(directoryURL: directory)
    try await cold.open()
    let pair = try await StudioComparison.prepare(in: cold, drawings: drawings, epoch: UUID())
    #expect(pair.images == previews)
    #expect(pair.programs == programs)
    let proof = pair.presentation
    let exposure = try proof.displayed(images: pair.images, reference: pair.referencePNG, epoch: proof.epoch)
    let decision = try await StudioDecisionStore(library: cold).record(pair: pair, exposure: exposure,
      vote: .preferFirst, predecessor: nil, id: UUID())
    #expect(decision.winner == drawings[0].revision)
    #expect(try await StudioComparison.replay(in: cold, presentation: proof).images == previews)
    let drawing = try await cold.drawing(drawings[0])
    #expect(drawing.program == programs[0])
    #expect(!drawing.capabilities.producerVerified)
    #expect(try PortraitDrawingPreview.png(drawing) == previews[0])
    try await verifyArtistPlotBoundary(drawing)
    await cold.closeLibrary()
  }

  @Test("An artist cannot override the host budget, pen clearance, field, or built-in approval path")
  func refusal() async throws {
    let pen = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    func request(_ pitch: Double, id: String = "test.comb", budget: ArtistBudget = .standard)
      -> ArtistRequest<Comb.Settings> {
      .init(input: .blank, settings: .init(pen: pen, teeth: 2, pitch: pitch),
        identity: .init(artist: id, revision: "1"), budget: budget)
    }
    let otherPen = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    for settings in [Comb.Settings(pen: pen, teeth: 2, role: .trainingProbe),
      Comb.Settings(pen: pen, teeth: 2, lastPen: otherPen)] {
      await #expect(throws: ArtistArtwork.Refusal.penOrRole) {
        try await StudioArtists.draw(Comb(), request: .init(input: .blank, settings: settings,
          identity: .init(artist: "test.comb", revision: "1")))
      }
    }
    await #expect(throws: ArtistArtwork.Refusal.clearance) {
      try await StudioArtists.draw(Comb(), request: request(0.1))
    }
    await #expect(throws: ArtistDiagnostic.self) {
      try await StudioArtists.draw(Comb(), request: request(100))
    }
    await #expect(throws: ArtistDiagnostic.self) {
      try await StudioArtists.draw(Comb(), request: request(10,
        budget: .init(maximumStrokes: 1, maximumPoints: 4, maximumFeedbackCalls: 0)))
    }
    await #expect(throws: DrawingExchangeError.self) {
      try await StudioArtists.draw(Comb(), request: request(10, id: StudioArtists.codex.descriptor.id))
    }
  }
}
