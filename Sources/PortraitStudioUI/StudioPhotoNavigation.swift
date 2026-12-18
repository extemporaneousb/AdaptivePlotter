import DrawingLibrary
import Foundation
import os
import PortraitArtists
import PortraitCore
import PortraitLibrary

package enum StudioPhotoBoundary: Equatable {
  case willReadPhoto(PhotoRef)
  case photoRead(PhotoRef)
}

extension PortraitAuthoringModel {
  /// Presentation authority is frozen before acquisition starts. Retention never
  /// depends on this lease; moving away and back cannot revive it.
  @MainActor package struct PhotoAcquisitionIntent {
    fileprivate let revision: UInt64
    fileprivate let navigation: UInt64
    fileprivate let generation: UInt64
    fileprivate let source: PhotoRef?
    fileprivate let routeIsCurrent: @MainActor () -> Bool
  }
  /// Disclosure follows new requests, rather than internal adoption completion
  /// or a window publishing/revoking its route after the request has finished.
  package var navigationIntentRevision: UInt64 { navigationRevision }
  /// Read-only presentation lease for tree navigation that changes Photo itself.
  package var photoPresentationRevision: UInt64 { acquisitionRevision }
  package func beginPhotoAcquisition(isStillCurrent: @escaping @MainActor () -> Bool = { true }) -> PhotoAcquisitionIntent {
    navigationRevision &+= 1
    acquisitionRevision &+= 1
    return PhotoAcquisitionIntent(revision: acquisitionRevision, navigation: photoSelectionRevision,
      generation: generationRevision, source: currentPhotoRef, routeIsCurrent: isStillCurrent)
  }
  package func acquisitionIsCurrent(_ intent: PhotoAcquisitionIntent) -> Bool {
    acceptsChanges && intent.revision == acquisitionRevision && intent.navigation == photoSelectionRevision
      && intent.generation == generationRevision && intent.source == currentPhotoRef && intent.routeIsCurrent()
  }
  package func photoAcquisitionOwnsPresentation(_ intent: PhotoAcquisitionIntent) -> Bool {
    acceptsChanges && intent.revision == acquisitionRevision && intent.routeIsCurrent()
  }
  package func invalidatePhotoAcquisition() {
    acquisitionRevision &+= 1
    population.stopClock()
  }

  /// Each operation reports its own exact retained references and failures. A
  /// failed file cannot accidentally reveal a previously selected photograph.
  package func addPhoto(data: Data, title: String, mediaType: String = "image/png") async {
    _ = await addPhoto(data: data, title: title, mediaType: mediaType, intent: beginPhotoAcquisition())
  }
  @discardableResult package func addPhoto(data: Data, title: String, mediaType: String = "image/png",
    intent: PhotoAcquisitionIntent, adopting: Bool = true) async -> PortraitPhotoAcquisitionResult {
    let occurrence = UUID()
    return await retainPhoto(intent: intent, adopting: adopting, input: data) { store in
      [try await store.addPhoto(data: data, title: title, intent: occurrence)]
    }
  }
  package func addCapturedPhoto(_ photo: PortraitPhoto, title: String) async {
    _ = await addCapturedPhoto(photo, title: title, intent: beginPhotoAcquisition())
  }
  @discardableResult package func addCapturedPhoto(_ photo: PortraitPhoto, title: String,
    intent: PhotoAcquisitionIntent) async -> PortraitPhotoAcquisitionResult {
    return await retainPhoto(intent: intent, input: photo.data) { store in
      [try await store.addCapturedPhoto(photo, title: title, fresh: true)]
    }
  }
  package func importPhotoCollection(_ directory: URL) async {
    _ = await importPhotoCollection(directory, intent: beginPhotoAcquisition())
  }
  @discardableResult package func importPhotoCollection(_ directory: URL,
    intent: PhotoAcquisitionIntent, adopting: Bool = true,
    load: @escaping @Sendable (URL) async throws -> StudioPhotoCollection = { try await PortraitPhotoAcquisition.loadCollection($0) }) async -> PortraitPhotoAcquisitionResult {
    do {
      let collection = try await load(directory)
      return await retainPhoto(intent: intent, adopting: adopting) { store in
        try await store.importPhotoCollection(collection)
      }
    } catch {
      if acquisitionIsCurrent(intent) { self.error = error.localizedDescription }
      return .init(failures: [error.localizedDescription], presentationIsCurrent: { self.photoAcquisitionOwnsPresentation(intent) })
    }
  }

  private func retainPhoto(intent: PhotoAcquisitionIntent, adopting: Bool = true, input: Data? = nil,
    operation: @escaping @MainActor (StudioPhotoStore) async throws -> [PhotoRef]) async -> PortraitPhotoAcquisitionResult {
    let current: @MainActor @Sendable () -> Bool = { self.photoAcquisitionOwnsPresentation(intent) }
    guard let photoStore, acceptsChanges else {
      return .init(failures: [error ?? "The drawing session is unavailable."], presentationIsCurrent: current)
    }
    var result = PortraitPhotoAcquisitionResult(presentationIsCurrent: current)
    await perform("Retaining photo…", isStillCurrent: current) {
      do {
        result.photos = try await operation(photoStore)
        if !result.photos.isEmpty { self.photoCatalogRevision &+= 1 }
      } catch {
        result.failures.append(error.localizedDescription)
        // Only classify a rejected original as pre-admission when the same
        // validation independently rejects those exact input bytes.
        if case DrawingExchangeError.malformed = error, let input,
          (try? PortraitDrawingImages.sourceAsset(input)) == nil {
          throw StudioPhotoError.invalid(error.localizedDescription)
        }
        throw error
      }
    }
    // A replay can finish the same write after this caller has returned. Only
    // the waiting caller can request presentation, never the replay itself.
    if adopting, let photo = result.photos.last {
      let selection = await adoptRetainedPhoto(photo, intent: intent)
      result.adopted = selection.adopted; result.failures += selection.failures
    }
    return result
  }

  package func adoptRetainedPhoto(_ reference: PhotoRef, intent: PhotoAcquisitionIntent) async -> PortraitPhotoAcquisitionResult {
    await present(reference, intent: intent, clearingFailedPhoto: false)
  }

  @discardableResult package func selectPhoto(_ reference: PhotoRef, preservingPreviousPhotoOnFailure: Bool = false,
    isStillCurrent: @escaping @MainActor () -> Bool = { true }) async -> String? {
    let stale = "The Photo selection changed before opening completed."
    guard !Task.isCancelled, isStillCurrent() else { return stale }
    if photoStore == nil {
      let openingIntent = beginPhotoAcquisition(isStillCurrent: isStillCurrent)
      await open(forFraming: true)
      guard !Task.isCancelled, photoAcquisitionOwnsPresentation(openingIntent) else { return stale }
    }
    guard photoStore != nil, acceptsChanges, !needsRecovery else {
      return error ?? "Recover or reopen Studio before opening this photo."
    }
    invalidateGeneration()
    let intent = beginPhotoAcquisition(isStillCurrent: isStillCurrent)
    let outcome = await present(reference, intent: intent, clearingFailedPhoto: !preservingPreviousPhotoOnFailure)
    guard !Task.isCancelled, outcome.presentationIsCurrent() else { return stale }
    guard outcome.adopted == reference, hasLoadedPhoto(reference) else {
      return outcome.failures.first ?? error ?? "The exact Photo could not be opened for authoring."
    }
    return nil
  }

  private func present(_ reference: PhotoRef, intent: PhotoAcquisitionIntent, clearingFailedPhoto: Bool) async -> PortraitPhotoAcquisitionResult {
    // The serialized operation outlives its caller on cancellation or recovery.
    // Give it a revocable lease rather than inheriting the queue's Task status.
    let cancelled = OSAllocatedUnfairLock(initialState: false)
    let current: @MainActor @Sendable () -> Bool = {
      !cancelled.withLock { $0 } && self.photoAcquisitionOwnsPresentation(intent)
    }
    var result = PortraitPhotoAcquisitionResult(presentationIsCurrent: current)
    guard acquisitionIsCurrent(intent), !Task.isCancelled, let photoStore else { return result }
    var waiting = true
    defer { waiting = false }
    await withTaskCancellationHandler {
      await perform("Opening photo…", kind: .read, isStillCurrent: current) {
        guard waiting, current(), self.acquisitionIsCurrent(intent) else { return }
        do {
          await self.publicationBarrier?(.willReadPhoto(reference))
          let photo = try await photoStore.load(reference)
          let history = await self.generationHistory(for: reference)
          let identity = try await photoStore.library.recordRevision().identity
          await self.publicationBarrier?(.photoRead(reference))
          guard waiting, current(), self.acquisitionIsCurrent(intent) else { return }
          guard !self.needsRecovery else { return }
          self.publishPhoto(reference, photo, history)
          self.rememberPhoto(reference, in: photoStore.library, identity: identity)
          result.adopted = reference
        } catch {
          if Self.isOwnershipFailure(error) { throw error }
          guard waiting, current(), self.acquisitionIsCurrent(intent) else { return }
          if clearingFailedPhoto { self.publishPhoto(reference, nil, .init()) }
          result.failures.append(error.localizedDescription)
          throw error
        }
      }
    } onCancel: { cancelled.withLock { $0 = true } }
    return result
  }

  private func publishPhoto(_ reference: PhotoRef, _ photo: StudioPhoto?, _ history: GenerationPage) {
    invalidateGeneration(includingAcquisition: false)
    photoSelectionRevision &+= 1
    regionPreviewPending = false
    loadedPhoto = photo
    currentPhotoRef = reference
    publishHistory(history)
    setupPhotoCrop()
    publicationDidPublish?(reference)
  }

  func setupPhotoCrop() {
    let saved = currentPhotoRef.flatMap { photo in population.rounds.first { $0.photo == photo } }
    population.setup(loadedPhoto?.options ?? saved?.options ?? committedAnalysisOptions)
  }

  package func renamePhoto(_ reference: PhotoRef, title: String) async {
    guard let photoStore else { return }
    let epoch = photoPresentationRevision, intent = DrawingLibraryCommitIntent()
    await perform("Renaming photo…", isStillCurrent: { self.photoPresentationRevision == epoch }) {
      try await photoStore.rename(reference, title: title, intent: intent)
      self.photoCatalogRevision &+= 1
      guard self.loadedPhoto?.reference == reference else { return }
      let updated = try await photoStore.load(reference)
      guard self.acceptsChanges, self.loadedPhoto?.reference == reference, self.photoPresentationRevision == epoch else { return }
      self.loadedPhoto = updated
    }
  }

  package func photoName(_ photo: StudioPhoto) -> String {
    PortraitPhotoDisplayName.title(photo.metadata.title, date: nil)
  }

  package func nextPhotoTitle(capturedAt date: Date) -> String {
    "Photo " + date.formatted(date: .abbreviated, time: .standard)
  }

  // A disposable local navigation preference. A copied Library, or a new
  // Library at this same path, cannot inherit an unrelated route.
  private func bookmarkURL(_ library: DrawingLibrary, identity: UUID) -> URL {
    let path = library.directoryURL.standardizedFileURL.path
    let key = DrawingArtifactCoding.sha256(Data((identity.uuidString + path).utf8))
    return library.directoryURL.appendingPathComponent(".studio-last-photo-" + key + ".json")
  }

  private func rememberPhoto(_ reference: PhotoRef, in library: DrawingLibrary, identity: UUID) {
    try? JSONEncoder().encode(reference).write(to: bookmarkURL(library, identity: identity), options: .atomic)
  }

  func restoreBookmark(identity: UUID) async throws {
    guard let photoStore, currentPhotoRef == nil, acquisitionRevision == 0 else { return }
    let epoch = acquisitionRevision
    do {
      let url = bookmarkURL(photoStore.library, identity: identity)
      let attributes = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      guard attributes.isRegularFile == true, let size = attributes.fileSize, size <= 4096 else { return }
      let reference = try JSONDecoder().decode(PhotoRef.self, from: Data(contentsOf: url))
      await publicationBarrier?(.willReadPhoto(reference))
      let photo = try await photoStore.load(reference)
      let history = await generationHistory(for: reference)
      await publicationBarrier?(.photoRead(reference))
      guard acceptsChanges, !needsRecovery, acquisitionRevision == epoch, currentPhotoRef == nil else { return }
      publishPhoto(reference, photo, history)
    } catch {
      // A broken bookmark is local. Losing the selected catalog is not.
      if Self.isOwnershipFailure(error) { throw error }
      guard try await photoStore.library.recordRevision().identity == identity else {
        throw DrawingLibraryError.ownership("Library changed while opening Studio.")
      }
    }
  }
}
