import DrawingLibrary
import Foundation
import PlotterModel
import PortraitCore
@testable import PortraitStudioUI
import Testing

@Suite("Only admitted Stroke artwork is visible")
struct StudioArtworkAdmissionTests {
  private func pair() throws -> DrawingProgram {
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    var builder = try StrokeDocumentBuilder(id: ProgramID(), fieldExtent: .init(width: 100, height: 100),
      source: .init(kind: "test", sourceIdentifier: "close-pair"))
    for y in [10.0, 10.61] {
      try builder.appendStroke([.init(x: 10, y: y), .init(x: 90, y: y)], style: style)
    }
    return try StrokeCompiler.compile(builder.document())
  }

  private func drawing(_ program: DrawingProgram, height: Double? = nil, width: Double? = nil,
    pen: Double? = nil) throws -> Drawing {
    let size = try height.map { try Size2<FieldSpace>(width: width ?? $0, height: $0) }
    return try Drawing(program: program, input: .none, parent: .none,
      producer: .init(id: "example.unknown", version: "1", recordJSON: Data("{}".utf8)),
      units: .init(nominalPenWidthMM: pen, intendedPhysicalFieldMM: size))
  }

  @Test("A valid thumbnail cannot be reused after a size or material refusal on the same program")
  func scaleAndPen() throws {
    let program = try pair()
    let normal = try drawing(program)
    let original = StudioArtworkCanvas.Source.drawing(normal, nil)
    let png = try original.resolve().referencePNG()
    #expect(try PortraitDrawingPreview.png(normal) == png)
    for denied in try [drawing(program, height: 96), drawing(program, pen: 0.6)] {
      let source = StudioArtworkCanvas.Source.drawing(denied, nil)
      #expect(source.key != original.key)
      #expect(throws: ArtistArtwork.Refusal.clearance) { try source.resolve() }
      #expect(throws: ArtistArtwork.Refusal.clearance) { try PortraitDrawingPreview.png(denied) }
      #expect(throws: ArtistArtwork.Refusal.clearance) { try CorpusPreviewRecipe(denied).render(program) }
      #expect(throws: ArtistArtwork.Refusal.clearance) { try StudioFlowGuide.make(drawing: denied) }
    }
    let enlarged = try drawing(program, height: 200)
    let art = try ArtistArtwork(drawing: enlarged)
    #expect(art.geometry.paths.first?.width == 0.2)
    #expect(try art.referencePNG() != png)
    #expect(try CorpusPreviewRecipe(enlarged).render(program) == art.referencePNG())
    let distorted = try drawing(program, height: 200, width: 100)
    #expect(throws: ArtistArtwork.Refusal.scale) { try ArtistArtwork(drawing: distorted) }
    #expect(throws: ArtistArtwork.Refusal.scale) { try CorpusPreviewRecipe(distorted).render(program) }
  }

  @Test("Archive masks recompile the exact visible subset and retain its stroke identities")
  func maskedSubset() throws {
    let program = try pair()
    let item = try drawing(program, height: 96)
    let visible = try ArtistArtwork(drawing: item, removed: [0])
    #expect(visible.program.strokes == [program.strokes[1]])
    #expect(visible.program.contentHash != program.contentHash)
    #expect(try visible.referencePNG() == PortraitDrawingPreview.png(item, removed: [0]))
    #expect(throws: DrawingExchangeError.self) { try PortraitDrawingPreview.png(item, removed: [2]) }
    #expect(throws: StrokeDiagnostic.self) { try PortraitDrawingPreview.png(item, removed: [0, 1]) }
  }

  @Test("A private preview needs a matching program and current material admission")
  func corpusEvidence() throws {
    let program = try pair()
    let normal = try drawing(program)
    let png = try PortraitDrawingPreview.png(normal)
    let reviewed = StudioArtworkCanvas.Source.record(program, .init(normal), nil, png)
    #expect(try reviewed.resolve().program == program)
    let swap = StudioArtworkCanvas.Source.record(try StudioDrawingFixture.program(), .init(normal), nil, png)
    #expect(throws: DrawingExchangeError.self) { try swap.resolve() }
    let differentSize = StudioArtworkCanvas.Source.record(program, .init(physicalHeightMM: 96), nil, png)
    #expect(throws: ArtistArtwork.Refusal.clearance) { try differentSize.resolve() }
  }

  @Test("A Stroke file can be structurally valid and still fail preview and save admission")
  func directStroke() async throws {
    let source = "FIELD 100 100\nSTROKE 10 10 90 10\nSTROKE 90 10 10 10\n"
    await #expect(throws: ArtistArtwork.Refusal.clearance) {
      try await StrokeAuthoring.compile(text: source, exactBytes: nil, id: ProgramID())
    }
  }
}

