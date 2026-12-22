import DrawingLibrary
import Foundation
import PlotterModel
@testable import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Artist gallery lifecycle")
@MainActor struct StudioGalleryTests {
  @Test("One frozen crop survives navigation, explicit save and a cold read without automatic selection")
  func choices() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let model = PortraitAuthoringModel(directory: directory, library: library)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(4), title: "Original")
    let photo = try #require(model.currentPhotoRef)
    let gallery = model.gallery
    let crop = PortraitAnalysisOptions(cropToFace: false, removeBackground: false,
      manualRegion: .init(x: 0, y: 0, width: 0.95, height: 0.875))
    gallery.setup(crop)
    #expect(gallery.height == 200)
    gallery.heightText = "nan"
    gallery.draw(StudioArtists.drawAll, model: model)
    #expect(gallery.review == nil)
    gallery.heightText = "185"
    let artists = StudioArtists.drawAll.filter { ["studio.fixed.flow", "studio.fixed.contour"].contains($0.id) }
    try #require(artists.count == 2)
    gallery.draw(artists, model: model)
    let id = try #require(gallery.review?.id)
    await model.addPhoto(data: FlowAuthoringFixture.image(1), title: "Other")
    await gallery.drain()
    let other = try #require(model.currentPhotoRef)
    #expect(photo != other && !gallery.showing(other) && gallery.displayedRaster(for: other) == nil)
    #expect(await model.returnToGallery(id, isStillCurrent: { false }) == nil)
    #expect(model.currentPhotoRef == other)
    #expect(await model.returnToGallery(id, isStillCurrent: { true }) == photo)
    let batch = try #require(gallery.review)
    #expect(batch.id == id && gallery.showing(photo) && gallery.options == crop)
    let drafts = batch.cards.compactMap(\.draft)
    try #require(drafts.count == 2, "\(batch.cards.compactMap(\.failure))")
    #expect(drafts[0].pendingInput?.reference == drafts[1].pendingInput?.reference)
    let prepared = try #require(batch.prepared)
    for draft in drafts {
      let size = try #require(draft.drawing.units.intendedPhysicalFieldMM)
      #expect(size.height == 185)
      #expect(abs(size.width / size.height - prepared.field.width / prepared.field.height) < 1e-9)
      #expect(draft.artifacts.program == draft.drawing.program)
    }
    let pair = try await StudioComparison.prepare(in: library, drafts: drafts, epoch: UUID())
    let exposure = try StudioDecisionTests().shown(pair)
    let decision = try await StudioDecisionStore(library: library).record(pair: pair, exposure: exposure,
      vote: .neither, predecessor: nil, id: UUID())
    #expect(try await library.drawings(in: .photo(photo)).entries.isEmpty)
    gallery.draw(artists, model: model)
    #expect(gallery.review?.id == id && !gallery.running)
    await gallery.save(batch.cards[0].id, model: model)
    let saved = try #require(gallery.review?.cards[0].saved)
    await gallery.save(batch.cards[0].id, model: model)
    #expect(try await library.drawings(in: .photo(photo)).entries.map(\.reference) == [saved])
    let mixed = try await StudioComparison.prepare(in: library, saved: saved, draft: drafts[1], epoch: UUID())
    #expect(mixed.images == pair.images)
    #expect(await model.shutdown())
    await library.closeLibrary()

    let cold = DrawingLibrary(directoryURL: directory)
    try await cold.open()
    let history = try await StudioDecisionStore(library: cold).history(for: photo, verifying: true)
    #expect(history.ballots.map(\.id) == [decision.id])
    #expect(history.ballots.first?.vote == .neither)
    #expect(try await cold.drawing(saved).program == drafts[0].artifacts.program)
    #expect(try await cold.drawings(in: .photo(other)).entries.isEmpty)
    await cold.closeLibrary()
  }

  @Test("Exercise the full gallery on an operator-supplied local photograph",
    .enabled(if: ProcessInfo.processInfo.environment["STUDIO_GALLERY_SOURCE"] != nil))
  func localPhotograph() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["STUDIO_GALLERY_SOURCE"])
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory)
    await model.open()
    await model.addPhoto(data: try Data(contentsOf: URL(fileURLWithPath: path)), title: "Private test input")
    let library = try #require(model.drawingLibrary)
    let gallery = model.gallery
    gallery.draw(StudioArtists.drawAll, model: model)
    await gallery.drain()
    let batch = try #require(gallery.review)
    let crop = try #require(batch.prepared)
    #expect(batch.cards.map(\.artist.id) == StudioArtists.drawAll.map(\.id))
    var admitted = 0
    var distinct = Set<ExchangeDigest>()
    for card in batch.cards {
      guard let draft = card.draft else {
        #expect(card.failure != nil)
        print("GALLERY_CHECK \(card.artist.id) refused \(card.failure ?? "missing diagnostic")")
        continue
      }
      let program = draft.artifacts.program
      #expect(program.fieldExtent == crop.field)
      #expect(draft.drawing.program == program)
      let png = try draft.artifacts.referencePNG()
      #expect(try PortraitDrawingPreview.png(draft.drawing) == png)
      distinct.insert(.hash(png))
      admitted += 1
      print("GALLERY_CHECK \(card.artist.id) accepted \(program.strokes.count) strokes")
    }
    print("GALLERY_TOTAL \(admitted)/\(batch.cards.count) admitted, \(distinct.count) distinct previews")
    #expect(admitted > 0)
    #expect(try await library.drawings().entries.isEmpty)
    #expect(await model.shutdown())
  }

  @Test("A cancelled batch cannot publish after replacement or shutdown")
  func cancelAndDrain() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(4), title: "Fixture")
    let gallery = model.gallery
    gallery.draw(StudioArtists.drawAll, model: model)
    let id = try #require(gallery.review?.id)
    gallery.cancel()
    gallery.draw(StudioArtists.drawAll, model: model, replacing: true)
    await gallery.drain()
    #expect(gallery.review?.id == id)
    #expect(gallery.review?.cards.allSatisfy { $0.draft == nil && $0.failure == "Cancelled" } == true)
    gallery.draw(StudioArtists.drawAll, model: model)
    #expect(gallery.review?.id != id)
    #expect(await model.shutdown())
    #expect(!gallery.running && gallery.review?.hasUnsaved != true)
  }
}
