import DrawingLibrary
import Foundation
import PlotterModel
@testable import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

enum FixedArtistFixture {
  @MainActor static func draw(_ model: PortraitAuthoringModel) async throws -> StudioGallery.Card {
    let artist = try #require(StudioArtists.drawAll.first { $0.id == "studio.fixed.contour" })
    model.gallery.draw([artist], model: model)
    await model.gallery.drain()
    let card = try #require(model.gallery.review?.cards.first)
    try #require(card.draft != nil, "Contour failed with \(card.failure ?? "no diagnostic")")
    return card
  }

  @MainActor static func drawAndSave(_ model: PortraitAuthoringModel) async throws -> DrawingRef {
    let card = try await draw(model)
    await model.gallery.save(card.id, model: model)
    return try #require(model.gallery.review?.cards.first?.saved)
  }

  static func crop() async throws -> StudioPreparedPhoto {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let bytes = FlowAuthoringFixture.image(1)
    let ref = try await StudioPhotoStore(library: library).addPhoto(data: bytes, title: "Artist fixture")
    let source = try await library.photo(ref)
    await library.closeLibrary()
    return try await PortraitAuthoringRenderer().preparedCrop(photo: source, data: bytes,
      options: .init(cropToFace: false, removeBackground: false,
        manualRegion: .init(x: 0, y: 0, width: 0.95, height: 0.875)), displayedRaster: nil)
  }
}

@Suite("Fixed portrait artists")
struct FixedArtistTests {
  @Test("Registration requires no model, library or special display adapter")
  func registration() throws {
    try StudioArtists.validate(StudioArtists.artwork)
    let names = Set(StudioArtists.drawAll.map(\.id))
    #expect(names.isSuperset(of: ["studio.fixed.contour", "studio.fixed.sketch", "studio.fixed.hatch",
      "studio.fixed.flow", "studio.fixed.rightangle", "studio.fixed.lostedges", "studio.fixed.sweep"]))
    #expect(!names.contains("studio.fixed.swiftsketch"))
    let explicit = Set(StudioArtists.individualOnly.map(\.id))
    #expect(explicit.contains("studio.fixed.swiftsketch"))
    #expect(names.isDisjoint(with: explicit))
    #expect(names.union(explicit) == Set(StudioArtists.gallery.map(\.id)))
    let guide = try StudioArtists.guide()
    for artist in StudioArtists.gallery {
      #expect(guide.contains(artist.title))
      #expect(guide.contains(artist.help))
      #expect(artist.descriptor.availability(.photo).ready)
      #expect(!artist.descriptor.availability(.blank).ready)
    }
  }

  @Test("Every built-in artist returns the admitted Stroke program on the exact prepared crop")
  func gallery() async throws {
    let photo = try await FixedArtistFixture.crop()
    try #require(photo.field.width > photo.field.height)
    let height = 110.0
    let size = try Size2<MachineSpace>(width: height * photo.field.width / photo.field.height, height: height)
    let style = try StrokeStyle(nominalLineWidth: 0.35, penProfileID: PenProfileID())
    var images = Set<Data>()
    for artist in StudioArtists.drawAll {
      let attempt = UUID()
      let draft = try await artist.draw(photo: photo, style: style, size: size, attempt: attempt)
      let drawing = draft.drawing, program = drawing.program
      #expect(drawing.producer.id == artist.id)
      #expect(drawing.input == .present(photo.frozen.reference))
      #expect(draft.pendingInput?.reference == photo.frozen.reference)
      #expect(draft.provenance.identity.artist == artist.id)
      #expect(draft.provenance.requestedSize == size)
      #expect(draft.provenance.attempt == .sample(attempt))
      #expect(draft.provenance.budget == .comparison)
      try StudioArtists.validateInvocation(drawing, input: photo.frozen.reference, attempt: attempt,
        budget: .comparison, size: size)
      #expect(program.fieldExtent == photo.field)
      #expect(!program.strokes.isEmpty)
      #expect(program.strokes.allSatisfy { $0.style == style && $0.semanticRole == .drawing })
      #expect(program.strokes.count <= 1_500)
      #expect(program.strokes.reduce(0) { $0 + $1.path.points.count } <= 20_000)
      #expect(try StrokeCompiler.compile(StrokeCompiler.decompile(program)) == program)
      #expect(draft.artifacts.program == program)
      let image = try draft.artifacts.referencePNG()
      #expect(try ArtistArtwork(drawing: drawing).referencePNG() == image)
      images.insert(image)
      if artist.id == "studio.fixed.rightangle" {
        for stroke in program.strokes {
          let points = stroke.path.points
          #expect(zip(points, points.dropFirst()).allSatisfy { ($0.x == $1.x) != ($0.y == $1.y) })
        }
      }
      if artist.id == "studio.fixed.contour" {
        let rerun = try await artist.draw(photo: photo, style: style, size: size, attempt: UUID())
        #expect(rerun.drawing.program == program)
        #expect(rerun.drawing.producer.record != drawing.producer.record)
      }
    }
    #expect(images.count >= 5)
  }

  private struct Independent: Artist {
    let photo: StudioPreparedPhoto
    let override: StrokeStyle?

    func draw(_ request: ArtistRequest<StrokeStyle>, using context: ArtistContext) throws -> StrokeDocument {
      var builder = try StrokeDocumentBuilder(id: ProgramID(), fieldExtent: photo.field,
        source: .init(kind: "example", sourceIdentifier: "crop"))
      let x = Double(photo.raster.width) / Double(photo.raster.width + 1) * photo.field.width
      try builder.appendStroke([.init(x: 0.1 * photo.field.width, y: 10), .init(x: x, y: 10)],
        style: override ?? request.settings)
      return builder.document()
    }
  }

  @Test("An independent implementation can join the catalog but cannot substitute its own pen or stretch the crop")
  func independent() async throws {
    let photo = try await FixedArtistFixture.crop()
    let style = StudioArtists.referenceStyle
    func independent(_ override: StrokeStyle?) -> StudioFixedArtist {
      .init("example", "Example", "line.diagonal", "One line", settings: { $0 }) { photo in
        Independent(photo: photo, override: override)
      }
    }
    let artist = independent(nil)
    let draft = try await artist.draw(photo: photo, style: style, size: nil, attempt: UUID())
    #expect(draft.drawing.producer.id == artist.id)
    #expect(draft.artifacts.program == draft.drawing.program)
    let wrongWidth = try StrokeStyle(nominalLineWidth: 0.1, penProfileID: style.penProfileID)
    let wrongPen = try StrokeStyle(nominalLineWidth: style.nominalLineWidth, penProfileID: PenProfileID())
    for other in [wrongWidth, wrongPen] {
      await #expect(throws: ArtistArtwork.Refusal.penOrRole) {
        try await independent(other).draw(photo: photo, style: style, size: nil, attempt: UUID())
      }
    }
    let stretched = try Size2<MachineSpace>(width: 100, height: 100)
    await #expect(throws: ArtistArtwork.Refusal.scale) {
      try await artist.draw(photo: photo, style: style, size: stretched, attempt: UUID())
    }
  }
}
