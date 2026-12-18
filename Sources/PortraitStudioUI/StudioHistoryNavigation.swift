import DrawingLibrary
import Foundation
import PortraitCore
import PortraitLibrary

extension PortraitAuthoringModel {
  struct GenerationPage {
    var rows: [PopulationSummary] = []
    var next: DrawingLibraryRecordCursor?
    var indexRequired = false
    var issue: String?
    var stale = false
  }

  /// The caller publishes this together with its verified photo, after checking
  /// the navigation epoch. Unavailable history never invalidates the original.
  func generationHistory(for photo: PhotoRef?, after cursor: DrawingLibraryRecordCursor? = nil) async -> GenerationPage {
    guard let photo, let populationStore else { return GenerationPage() }
    do {
      let page = try await populationStore.populationHistory(for: photo, after: cursor)
      return GenerationPage(rows: page.summaries, next: page.next,
        issue: page.unavailable == 0 ? nil : "\(page.unavailable) saved generations could not be read.")
    } catch DrawingLibraryError.staleSelection {
      return GenerationPage(issue: "The generation list changed. Reopen the photo to refresh it.", stale: true)
    } catch StudioPopulationHistoryError.indexRequired {
      return GenerationPage(indexRequired: true, issue: "Index this photo to browse its older generations.")
    } catch {
      blockOnOwnershipFailure(error)
      return GenerationPage(issue: "Generation history unavailable. " + error.localizedDescription)
    }
  }

  func publishHistory(_ page: GenerationPage) {
    population.rounds = page.rows
    population.historyIssue = page.issue
    earlierGenerations = page.next
    generationIndexRequired = page.indexRequired
  }

  func loadEarlierGenerations() async {
    guard acceptsChanges, !isBusy, !loadingGenerations,
      let photo = currentPhotoRef, let cursor = earlierGenerations else { return }
    let epoch = photoPresentationRevision
    loadingGenerations = true
    defer { loadingGenerations = false }
    var page = await generationHistory(for: photo, after: cursor)
    // A new write invalidates an old page token. Start from the current
    // head instead of concatenating pages of different revisions.
    let restart = page.stale
    if restart { page = await generationHistory(for: photo) }
    guard acceptsChanges, !Task.isCancelled, !isBusy, currentPhotoRef == photo,
      photoPresentationRevision == epoch else { return }
    if !restart {
      let known = Set(population.rounds.map(\.id))
      page.rows = population.rounds + page.rows.filter { !known.contains($0.id) }
    }
    publishHistory(page)
  }

  func indexGenerations() async {
    guard acceptsChanges, !isBusy, !loadingGenerations, let photo = currentPhotoRef,
      let populationStore else { return }
    let epoch = photoPresentationRevision
    loadingGenerations = true
    defer { loadingGenerations = false }
    await perform("Indexing earlier generations…", kind: .read, isStillCurrent: {
      self.photoPresentationRevision == epoch && self.currentPhotoRef == photo
    }) {
      while self.acceptsChanges, self.photoPresentationRevision == epoch, self.currentPhotoRef == photo {
        try Task.checkCancellation()
        if try await populationStore.indexPopulationHistory(for: photo, limit: 32) {
          let page = await self.generationHistory(for: photo)
          guard self.acceptsChanges, self.photoPresentationRevision == epoch, self.currentPhotoRef == photo else { return }
          self.publishHistory(page)
          return
        }
      }
    }
  }
}
