import DrawingLibrary
import Foundation
import Observation
import PlotterModel
import os
import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Photo opening and navigation", .serialized)
@MainActor
struct PhotoOpeningRegressionTests {
  @Test("Selecting a library-only original before the window opens needs no drawing or generation")
  func coldPhotoSelection() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let bytes = FlowAuthoringFixture.image(2)
    let photo = try PortraitDrawingImages.photo(data: bytes, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: Date())
    try await library.commitRecords([], closure: .init(photo: photo))
    let model = PortraitAuthoringModel(library: library)
    #expect(await model.selectPhoto(photo.reference) == nil)
    #expect(model.hasLoadedPhoto(photo.reference) && model.sourceData == bytes)
    #expect(model.population.rounds.isEmpty)
    #expect(try await library.drawings(in: .photo(photo.reference)).entries.isEmpty)
    #expect(await model.shutdown())
    await library.closeLibrary()
  }

  @Test("An import begun on launch retains and opens the picked photo")
  func coldImport() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root)
    let bytes = FlowAuthoringFixture.image(7)
    let result = await PortraitPhotoAcquisition.importPhotos(model: model, multiple: false,
      pick: { _ in [URL(fileURLWithPath: "/fixture/photo.png")] }, read: { _ in bytes })
    let ref = try #require(result.adopted)
    #expect(result.failures.isEmpty && result.photos == [ref])
    #expect(model.currentPhotoRef == ref && model.sourceData == bytes)
    #expect(await model.shutdown())
  }

  @Test("An ordinary bookmark publishes exact pixels and history together, without touching a selected historical candidate")
  func atomicInitialPresentation() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let bytes = FlowAuthoringFixture.image(5)
    let library = DrawingLibrary(directoryURL: root)
    let photo = try await StudioPhotoStore(library: library).addPhoto(data: bytes, title: "Prior")
    let kind = "adaptiveplotter.flow-session/2", id = UUID()
    let body: [String: Any] = ["profile": kind, "purpose": "artist", "id": id.uuidString, "revision": 2, "createdAt": 0,
      "currentCandidateID": UUID().uuidString]
    try await library.commitRecords([.init(kind: kind, id: id, payload: DrawingExchangeFeedbackFixture.json([
      "profile": kind, "ordinal": 0, "value": body]))])
    await library.closeLibrary()

    let probe = StudioArchiveProbe()
    let prior = PortraitAuthoringModel(directory: root)
    await prior.open()
    #expect(prior.currentPhotoRef == nil && prior.error == nil)
    let before = try await prior.drawingLibrary?.recordRevision()
    #expect(await prior.selectPhoto(photo) == nil)
    #expect(try await prior.drawingLibrary?.recordRevision() == before)
    #expect(await prior.shutdown())

    let model = PortraitAuthoringModel(directory: root)
    var loaded = false, published: [PhotoRef] = []
    model.publicationBarrier = { [weak model] boundary in
      guard boundary == .photoRead(photo), let model else { return }
      loaded = true
      #expect(model.currentPhotoRef == nil && model.sourceData == nil)
    }
    model.publicationDidPublish = { [weak model] ref in
      guard let ref, let model else { return }
      published.append(ref)
      #expect(model.hasLoadedPhoto(ref) && model.sourceData == bytes)
    }
    await model.open()
    #expect(loaded && published == [photo])
    #expect(model.hasLoadedPhoto(photo) && model.sourceData == bytes)
    #expect(await model.shutdown())

    let framing = PortraitAuthoringModel(directory: root)
    await framing.open(forFraming: true)
    #expect(framing.currentPhotoRef == photo && framing.sourceData == bytes)
    #expect(await framing.shutdown())
    probe.expectIdle()
  }

  @Test("A copied Library ignores the original local route, and an unreadable bookmark cannot block other photos")
  func staleBookmark() async throws {
    let root = DrawingEditFixture.root(), copy = DrawingEditFixture.root()
    defer { for url in [root, copy] { try? FileManager.default.removeItem(at: url) } }
    let prior = PortraitAuthoringModel(directory: root)
    await prior.open()
    await prior.addPhoto(data: FlowAuthoringFixture.image(3), title: "Available")
    let available = try #require(prior.currentPhotoRef)
    let image = FlowAuthoringFixture.image(4)
    await prior.addPhoto(data: image, title: "Becomes unreadable")
    #expect(await prior.shutdown())
    try FileManager.default.copyItem(at: root, to: copy)
    let copied = PortraitAuthoringModel(directory: copy)
    await copied.open()
    #expect(copied.currentPhotoRef == nil && copied.error == nil)
    #expect(await copied.shutdown())
    try FileManager.default.removeItem(at: root.appendingPathComponent("objects/sha256/" + DrawingArtifactCoding.sha256(image)))
    let reopened = PortraitAuthoringModel(directory: root)
    await reopened.open()
    #expect(reopened.currentPhotoRef == nil && reopened.error == nil && !reopened.needsRecovery)
    #expect(await reopened.selectPhoto(available) == nil)
    #expect(await reopened.shutdown())
  }

  @Test("The entire Studio photo lifecycle is independent of historical work on an empty Library")
  func neutralLifecycle() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    try await checkLifecycle(root, includesLegacyPhoto: false)
  }

  @Test("Normal navigation and writes never visit a large unreadable candidate history",
    .enabled(if: ProcessInfo.processInfo.environment["STUDIO_BASELINE_ROOT"] != nil))
  func largeUnrelatedHistory() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    try await library.open()
    let photo = try await StudioPhotoStore(library: library).addPhoto(data: FlowAuthoringFixture.image(4), title: "Prior")
    let kind = "adaptiveplotter.flow-candidate/2"
    for _ in 0..<10 {
      let records = (0..<1000).map { _ in
        DrawingLibraryRecord(kind: kind, id: UUID(), payload: Data("{}".utf8), photos: [photo])
      }
      try await library.commitRecords(records)
    }
    await library.closeLibrary()
    try await checkLifecycle(root, includesLegacyPhoto: true)
  }

  @Test("Ordinary Studio operations ignore pinned clean, ambiguous, stale and damaged archives",
    .enabled(if: ProcessInfo.processInfo.environment["STUDIO_ARCHIVE_PIN"] != nil),
    arguments: ["clean", "duplicateSession", "staleSelection", "badPrune", "missingCandidate", "missingFit"])
  func pinnedLifecycle(variant: String) async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    try ArchiveControl.copy(variant, to: root)
    try await checkLifecycle(root, includesLegacyPhoto: true)
  }

  private func checkLifecycle(_ root: URL, includesLegacyPhoto: Bool) async throws {
    let probe = StudioArchiveProbe()
    let model = PortraitAuthoringModel(directory: root)
    await model.open()
    try #require(model.currentPhotoRef == nil && model.error == nil)
    let library = try #require(model.drawingLibrary)
    if includesLegacyPhoto {
      let existing = try #require(try await library.photos().entries.first?.reference)
      try #require(await model.selectPhoto(existing) == nil)
      #expect(model.hasLoadedPhoto(existing))
    }
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "New original")
    let photo = try #require(model.currentPhotoRef)
    try #require(model.sourceData == FlowAuthoringFixture.image(3))
    await model.commitRegion(.init(x: 0.02, y: 0.03, width: 0.89, height: 0.94))
    let region = try #require(model.committedAnalysisOptions.manualRegion)
    try await library.editFault(.afterSQLCommit)
    await model.renamePhoto(photo, title: "Rename after interruption")
    try #require(model.needsRecovery)
    try await library.editFault(nil)
    let committed = try await library.recordRevision()
    await model.recoverAutosave()
    #expect(try await library.recordRevision() == committed)
    try #require(!model.needsRecovery && model.loadedPhoto?.metadata.title == "Rename after interruption")
    model.population.options = .init(cropToFace: false, removeBackground: false, manualRegion: region)
    await model.generatePopulation(seed: 47)
    let member = try #require(model.population.members.first?.id)
    await model.judgePopulation(.parent, targets: [member])
    try #require(model.population.review?.events.last?.vote == .parent)
    let saved = try #require(await model.savePopulationMember(member))
    #expect(try await library.drawing(saved).reference == saved)
    #expect(await model.shutdown())
    let reopened = PortraitAuthoringModel(directory: root)
    await reopened.open()
    #expect(reopened.hasLoadedPhoto(photo) && reopened.population.options.manualRegion == region)
    #expect(await reopened.shutdown())
    probe.expectIdle()
  }

  @Test("An invalid catalog origin is an opening failure, distinct from an unreadable local bookmark")
  func invalidCatalogOrigin() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    try await library.open()
    try await library.setOriginForOpeningTest("corrupt-test-origin")
    let model = PortraitAuthoringModel(library: library)
    await model.open()
    #expect(model.needsRecovery && model.error != nil && model.photoStore == nil)
    #expect(!model.hasPendingWrites)
    try await library.setOriginForOpeningTest("empty/1")
    await model.recoverAutosave()
    #expect(!model.needsRecovery && model.error == nil && model.photoStore != nil)
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Recovered")
    #expect(model.currentPhotoRef != nil)
    #expect(await model.shutdown())
    await library.closeLibrary()
  }

  @Test("A moved catalog during bookmark restore invalidates both stores before any photo is shown")
  func movedCatalogDuringRestore() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = PortraitAuthoringModel(directory: root)
    await original.open()
    await original.addPhoto(data: FlowAuthoringFixture.image(3), title: "Original")
    let photo = try #require(original.currentPhotoRef)
    #expect(await original.shutdown())
    let catalog = root.appendingPathComponent("drawing-library.sqlite")
    let moved = root.appendingPathComponent("moved.sqlite")
    let model = PortraitAuthoringModel(directory: root)
    model.publicationBarrier = { if $0 == .willReadPhoto(photo) { try? FileManager.default.moveItem(at: catalog, to: moved) } }
    await model.open()
    try #require(FileManager.default.fileExists(atPath: moved.path))
    #expect(model.needsRecovery && model.photoStore == nil && model.populationStore == nil && model.currentPhotoRef == nil)
    try FileManager.default.moveItem(at: moved, to: catalog)
    model.publicationBarrier = nil
    await model.recoverAutosave()
    // Restoring the same file after a rename changes its status timestamp.
    // Do not trust the old writer or strand the user behind an empty retry.
    #expect(model.needsRecovery && !model.hasPendingWrites && model.currentPhotoRef == nil)
    #expect(await model.shutdown())
    let reopened = PortraitAuthoringModel(directory: root)
    await reopened.open()
    #expect(reopened.hasLoadedPhoto(photo) && reopened.sourceData == FlowAuthoringFixture.image(3))
    #expect(!reopened.needsRecovery && !reopened.hasPendingWrites)
    #expect(await reopened.shutdown())
  }

  @Test("Queued work turns into replaceable generation without leaving photo navigation disabled")
  func navigationReactsWhenWorkBecomesCancellable() async {
    let model = PortraitAuthoringModel(directory: DrawingEditFixture.root())
    await model.perform("Preparing generation…", kind: .read) {
      let invalidated = OSAllocatedUnfairLock(initialState: false)
      let before = withObservationTracking {
        model.canNavigatePhotos
      } onChange: {
        invalidated.withLock { $0 = true }
      }
      #expect(!before)
      model.generationActive = true
      #expect(model.canNavigatePhotos)
      #expect(invalidated.withLock { $0 }, "SwiftUI must reevaluate disabled photo buttons before work finishes.")
      model.generationActive = false
    }
    #expect(await model.shutdown())
  }

  @Test("An obsolete route cannot interrupt the newer photo acquisition or discard the region")
  func supersededSelectionIsInert() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Current")
    let ref = try #require(model.currentPhotoRef)
    model.invalidateRegionPreview()
    let intent = model.beginPhotoAcquisition()
    let generation = model.generationIntentRevision
    let failure = await model.selectPhoto(ref, isStillCurrent: { false })
    #expect(failure != nil && model.acquisitionIsCurrent(intent))
    #expect(model.regionPreviewPending && model.generationIntentRevision == generation)
    #expect(await model.shutdown())
  }

  @Test("Cancelling a sidebar open after reading keeps the previous original and bookmark")
  func cancelledSidebarOpenRestoresSelection() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(1), title: "Target")
    let target = try #require(model.currentPhotoRef)
    let original = FlowAuthoringFixture.image(2)
    await model.addPhoto(data: original, title: "Original")
    let previous = try #require(model.currentPhotoRef)
    let opening = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    model.publicationBarrier = { if $0 == .photoRead(target) { opening.withLock { $0?.cancel() } } }
    var callbacks = [PhotoRef]()
    let sidebar = PortraitAuthoringSidebar(model: model, photoSelected: { callbacks.append($0) })
    let task = Task { @MainActor in await sidebar.openPhoto(target) }
    opening.withLock { $0 = task }
    await task.value
    #expect(task.isCancelled && callbacks.isEmpty)
    #expect(model.currentPhotoRef == previous && model.sourceData == original)
    #expect(!model.needsRecovery && model.error == nil)
    #expect(await model.shutdown())
    let reopened = PortraitAuthoringModel(directory: root)
    await reopened.open()
    #expect(reopened.currentPhotoRef == previous && reopened.sourceData == original)
    #expect(await reopened.shutdown())
  }

  @Test("Stale and mismatched bookmarks fail before autosave admission and leave other photos usable",
    arguments: [false, true])
  func missingPhotoDoesNotBlockStudio(wrongDigest: Bool) async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(4), title: "Available")
    let ref = try #require(model.currentPhotoRef)
    let original = try await model.drawingLibrary?.recordRevision()
    let invalid = PhotoRef(issuer: ref.issuer, revision: wrongDigest ? ref.revision : UUID(),
      digest: .hash(Data("unavailable".utf8)))
    #expect(await model.selectPhoto(invalid) != nil)
    #expect(!model.needsRecovery && model.error != nil)
    #expect(try await model.drawingLibrary?.recordRevision() == original)
    #expect(await model.selectPhoto(ref) == nil)
    #expect(model.hasLoadedPhoto(ref) && model.error == nil)
    #expect(await model.shutdown())
  }

  @Test("Restoring the saved crop and reopening a generation publishes exactly one photo route")
  func savedCropAndSingleSelection() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let prior = PortraitAuthoringModel(directory: root)
    await prior.open()
    await prior.addPhoto(data: FlowAuthoringFixture.image(3), title: "Saved crop")
    let options = PortraitAnalysisOptions(cropToFace: false, removeBackground: false,
      manualRegion: .init(x: 0.02, y: 0.03, width: 0.89, height: 0.94))
    prior.population.options = options
    await prior.generatePopulation(seed: 47)
    let generation = try #require(prior.population.current?.summary)
    #expect(await prior.shutdown())

    let model = PortraitAuthoringModel(directory: root)
    await model.open()
    #expect(model.hasLoadedPhoto(generation.photo) && model.population.options == options)
    await model.addPhoto(data: FlowAuthoringFixture.image(5), title: "Different original")
    #expect(model.population.options != options)
    var selected = [PhotoRef]()
    let sidebar = PortraitAuthoringSidebar(model: model, photoSelected: { selected.append($0) })
    await sidebar.openPhoto(generation.photo)
    #expect(model.population.selectedID == nil && model.population.options == options)
    try #require(await model.openPopulation(generation.id, photo: generation.photo))
    #expect(selected == [generation.photo])
    #expect(model.population.selectedID == generation.id && model.population.options == options)
    #expect(await model.shutdown())
  }

  @Test("An unavailable adopted original drops the preceding population and retries the exact photo")
  func unavailablePhotoDropsPreviousPopulation() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root)
    await model.open()
    let bytes = FlowAuthoringFixture.image(6)
    await model.addPhoto(data: bytes, title: "Temporarily unavailable")
    let target = try #require(model.currentPhotoRef)
    let hash = DrawingArtifactCoding.sha256(bytes)
    let object = root.appendingPathComponent("objects/sha256/" + hash)
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "First population")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    try #require(model.population.selectedID != nil)
    try FileManager.default.removeItem(at: object)
    let failure = await model.selectPhoto(target)
    #expect(failure != nil && !model.needsRecovery)
    #expect(model.currentPhotoRef == target && !model.hasLoadedPhoto(target))
    #expect(model.population.selectedID == nil && model.population.review == nil && model.population.members.isEmpty)
    try bytes.write(to: object)
    #expect(await model.selectPhoto(target) == nil)
    #expect(model.hasLoadedPhoto(target) && model.sourceData == bytes)
    #expect(await model.shutdown())
  }

  @Test("Booth restores the original behind a drawing, and explicit framing leaves variant filters behind")
  func destinationRouting() {
    let issuer = UUID()
    let photo = PhotoRef(issuer: issuer, revision: UUID(), digest: .hash(Data("photo".utf8)))
    let drawing = DrawingRef(issuer: issuer, revision: UUID(), digest: .hash(Data("drawing".utf8)))
    var route = DrawingLibraryRoute()
    route.showDrawing(drawing, forPhoto: photo)
    route.input = ImageInputRef(issuer: issuer, revision: UUID(), digest: .hash(Data("input".utf8)))
    route.branchParent = drawing
    #expect(route.photoForAuthoring(in: .booth) == photo)
    #expect(route.photoForAuthoring(in: .photos) == nil && route.photoForAuthoring(in: .drawing) == nil)
    route.focusPhoto(photo)
    #expect(route.photoForAuthoring(in: .drawing) == photo && route.activeCollection == .photos)
    #expect(route.input == nil && route.branchParent == nil && route.drawing == nil)
  }
}

private extension DrawingLibrary {
  func setOriginForOpeningTest(_ origin: String) throws {
    let db = try libraryDatabase()
    try db.transaction { try db.setState("record_catalog_origin", origin) }
    refreshOwnership()
  }
}
