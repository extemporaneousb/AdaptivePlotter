import DrawingLibrary
import Foundation
import Observation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary

/// One review batch per window. A batch owns its exact photo, crop and
/// attempts across navigation. No generation, fitness or automatic retention.
@Observable @MainActor
package final class StudioGallery {
  struct Card: Identifiable {
    let id = UUID()
    let artist: StudioFixedArtist
    let intent = DrawingLibraryRetentionIntent()
    var draft: StudioArtistDraft<ArtistArtwork>?
    var failure: String?
    var saved: DrawingRef?
  }

  struct Review: Identifiable {
    let id = UUID()
    let photo: PhotoRef
    let crop: PortraitAnalysisOptions
    let height: Double
    var cards: [Card]
    var prepared: StudioPreparedPhoto?
    var hasUnsaved: Bool { cards.contains { $0.draft != nil && $0.saved == nil } }
  }

  var options = PortraitAuthoringRenderer.analysisOptions
  var heightText = "200"
  var height: Double? {
    guard let value = Double(heightText), value.isFinite, value > 0, value <= 100_000 else { return nil }
    return value
  }
  package var retentionRevision: UInt64 = 0
  private(set) var review: Review?
  private(set) var running = false
  private var editing = true
  @ObservationIgnored private var work: Task<Void, Never>?

  func showing(_ photo: PhotoRef?) -> Bool { !editing && photo != nil && photo == review?.photo }
  func displayedRaster(for photo: PhotoRef) -> PortraitRaster? {
    showing(photo) ? review?.prepared?.raster : nil
  }
  func setup(_ options: PortraitAnalysisOptions) {
    self.options = options
    editing = true
  }
  func editCrop() { editing = true }
  func resume() {
    guard let review else { return }
    options = review.crop
    heightText = String(review.height)
    editing = false
  }

  /// Cancel cooperatively. Until the active call returns we cannot start a
  /// second inference, or accept a late result from a cancelled call.
  func cancel() { work?.cancel() }
  func drain() async { await work?.value }
  func discard() {
    cancel()
    review = nil
    editing = true
  }

  func draw(_ artists: [StudioFixedArtist], model: PortraitAuthoringModel, replacing: Bool = false) {
    guard !running, !artists.isEmpty, let height, replacing || review?.hasUnsaved != true,
      model.acceptsChanges, !model.isBusy, !model.needsRecovery, let source = model.loadedPhoto,
      model.hasLoadedPhoto(source.reference), let library = model.drawingLibrary else { return }
    let batch = Review(photo: source.reference, crop: options, height: height,
      cards: artists.map { Card(artist: $0) })
    let renderer = model.renderer, style = model.strokeStyle
    running = true
    review = batch
    editing = false
    work = Task {
      defer {
        if review?.id == batch.id {
          for i in batch.cards.indices where review?.cards[i].draft == nil && review?.cards[i].failure == nil {
            review?.cards[i].failure = "Cancelled"
          }
        }
        running = false
        work = nil
      }
      do {
        try Task.checkCancellation()
        if model.committedAnalysisOptions != batch.crop, let store = model.photoStore {
          let intent = DrawingLibraryCommitIntent()
          await model.perform("Saving photo crop…") {
            try await store.setAuthoringOptions(batch.photo, options: batch.crop, intent: intent)
            let saved = try await store.load(batch.photo)
            if model.hasLoadedPhoto(batch.photo) { model.loadedPhoto = saved }
          }
        }
        try Task.checkCancellation()
        let original = try await library.photo(batch.photo)
        let prepared = try await renderer.preparedCrop(photo: original, data: source.data,
          options: batch.crop, displayedRaster: nil)
        try Task.checkCancellation()
        let size = try Size2<MachineSpace>(width: height * prepared.field.width / prepared.field.height, height: height)
        review?.prepared = prepared
        for (i, card) in batch.cards.enumerated() {
          try Task.checkCancellation()
          do {
            let draft = try await card.artist.draw(photo: prepared, style: style, size: size, attempt: card.id)
            try Task.checkCancellation()
            review?.cards[i].draft = draft
          } catch {
            try Task.checkCancellation()
            review?.cards[i].failure = error.localizedDescription
          }
        }
      } catch {
        guard !Task.isCancelled else { return }
        for i in batch.cards.indices { review?.cards[i].failure = error.localizedDescription }
      }
    }
  }

  func save(_ id: UUID, model: PortraitAuthoringModel) async {
    guard let library = model.drawingLibrary, let batch = review,
      let index = batch.cards.firstIndex(where: { $0.id == id }) else { return }
    let card = batch.cards[index]
    guard let draft = card.draft, card.saved == nil else { return }
    await model.perform("Saving \(card.artist.title)…") {
      let ref = try await StudioArtistProof.retain(draft, in: library, title: card.artist.title, intent: card.intent)
      if self.review?.id == batch.id { self.review?.cards[index].saved = ref }
      self.retentionRevision &+= 1
    }
  }
}

extension PortraitAuthoringModel {
  package func returnToGallery(_ id: UUID, isStillCurrent: @escaping @MainActor () -> Bool) async -> PhotoRef? {
    guard let review = gallery.review, review.id == id, isStillCurrent() else { return nil }
    if !hasLoadedPhoto(review.photo) {
      guard await selectPhoto(review.photo, preservingPreviousPhotoOnFailure: true,
        isStillCurrent: { isStillCurrent() && self.gallery.review?.id == id }) == nil else { return nil }
    }
    guard !Task.isCancelled, isStillCurrent(), gallery.review?.id == id, hasLoadedPhoto(review.photo) else { return nil }
    gallery.resume()
    return review.photo
  }
}
