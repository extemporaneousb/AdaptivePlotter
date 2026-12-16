import DrawingLibrary
import Foundation
import Observation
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
    let model = PortraitAuthoringModel(library: library, purpose: .validationFixture)
    #expect(await model.selectPhoto(photo.reference) == nil)
    #expect(model.hasLoadedPhoto(photo.reference) && model.sourceData == bytes)
    #expect(model.population.rounds.isEmpty && model.stage == .explore)
    #expect(try await library.drawings(in: .photo(photo.reference)).entries.isEmpty)
    #expect(await model.shutdown())
    await library.closeLibrary()
  }

  @Test("An import begun on launch retains and opens the picked photo")
  func coldImport() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture)
    let bytes = FlowAuthoringFixture.image(7)
    let result = await PortraitPhotoAcquisition.importPhotos(model: model, multiple: false,
      pick: { _ in [URL(fileURLWithPath: "/fixture/photo.png")] }, read: { _ in bytes })
    let ref = try #require(result.adopted)
    #expect(result.failures.isEmpty && result.photos == [ref])
    #expect(model.currentPhotoRef == ref && model.sourceData == bytes)
    #expect(await model.shutdown())
  }

  @Test("While restoring a selected drawing, the photo identity never appears ahead of its pixels")
  func atomicInitialPresentation() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let prior = PortraitAuthoringModel(directory: root, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    let bytes = FlowAuthoringFixture.image(2)
    await prior.open()
    await prior.addPhoto(data: bytes, title: "Original")
    let photo = try #require(prior.currentPhotoRef)
    prior.count = 2
    await prior.generate(refining: false)
    let id = try #require(prior.roundCandidates.first?.id)
    await prior.selectCandidate(id)
    #expect(await prior.shutdown())
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture)
    var readDrawing = false
    model.publicationBarrier = { [weak model] boundary in
      guard boundary == .candidateRead(id), let model else { return }
      readDrawing = true
      #expect(model.currentPhotoRef == nil || model.sourceData == bytes)
    }
    await model.open()
    #expect(readDrawing)
    #expect(model.currentPhotoRef == photo && model.sourceData == bytes)
    #expect(model.candidate?.id == id && model.program != nil && model.previews[id] != nil)
    #expect(await model.shutdown())

    let framing = PortraitAuthoringModel(directory: root, purpose: .validationFixture)
    await framing.open(forFraming: true)
    #expect(framing.currentPhotoRef == photo && framing.sourceData == bytes)
    #expect(framing.previews.isEmpty)
    let historicalSet = try #require(framing.round?.id)
    await framing.selectRound(historicalSet)
    #expect(framing.previews[id] != nil)
    #expect(await framing.shutdown())
  }

  @Test("Queued work turns into replaceable generation without leaving photo navigation disabled")
  func navigationReactsWhenWorkBecomesCancellable() async {
    let model = PortraitAuthoringModel(directory: DrawingEditFixture.root(), purpose: .validationFixture)
    await model.perform("Preparing generation…", autosave: false) {
      let invalidated = OSAllocatedUnfairLock(initialState: false)
      let before = withObservationTracking {
        model.canNavigateExploration
      } onChange: {
        invalidated.withLock { $0 = true }
      }
      #expect(!before)
      model.generationActive = true
      #expect(model.canNavigateExploration)
      #expect(invalidated.withLock { $0 }, "SwiftUI must reevaluate disabled photo buttons before work finishes.")
      model.generationActive = false
    }
    #expect(await model.shutdown())
  }

  @Test("An obsolete route cannot interrupt the newer photo acquisition or discard the region")
  func supersededSelectionIsInert() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture)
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

  @Test("Cancelling a sidebar open after selection persists restores the previous original")
  func cancelledSidebarOpenRestoresSelection() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(1), title: "Target")
    let target = try #require(model.currentPhotoRef)
    let original = FlowAuthoringFixture.image(2)
    await model.addPhoto(data: original, title: "Original")
    let store = try #require(model.store), previous = try #require(model.selectedSource)
    let opening = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    await store.setSourceAdoptionDidPersistHook { opening.withLock { $0?.cancel() } }
    var callbacks = [PhotoRef]()
    let sidebar = PortraitAuthoringSidebar(model: model, photoSelected: { callbacks.append($0) })
    let task = Task { @MainActor in await sidebar.openPhoto(target) }
    opening.withLock { $0 = task }
    await task.value
    await store.setSourceAdoptionDidPersistHook(nil)
    #expect(task.isCancelled && callbacks.isEmpty)
    #expect(model.selectedSource == previous && model.sourceData == original)
    #expect(await store.snapshot().selectedSourceID == previous.id)
    #expect(!model.needsRecovery && model.error == nil)
    #expect(await model.shutdown())
  }

  @Test("Stale and mismatched bookmarks fail before autosave admission and leave other photos usable",
    arguments: [false, true])
  func missingPhotoDoesNotBlockStudio(wrongDigest: Bool) async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(4), title: "Available")
    let ref = try #require(model.currentPhotoRef)
    let original = model.document
    let invalid = PhotoRef(issuer: ref.issuer, revision: wrongDigest ? ref.revision : UUID(),
      digest: .hash(Data("unavailable".utf8)))
    #expect(await model.selectPhoto(invalid) != nil)
    #expect(!model.needsRecovery && model.error != nil && model.document == original)
    #expect(await model.selectPhoto(ref) == nil)
    #expect(model.hasLoadedPhoto(ref) && model.error == nil)
    #expect(await model.shutdown())
  }

  @Test("Restoring the saved crop and reopening a generation publishes exactly one photo route")
  func savedCropAndSingleSelection() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let prior = PortraitAuthoringModel(directory: root, purpose: .validationFixture)
    await prior.open()
    await prior.addPhoto(data: FlowAuthoringFixture.image(3), title: "Saved crop")
    let options = PortraitAnalysisOptions(cropToFace: false, removeBackground: false,
      manualRegion: .init(x: 0.02, y: 0.03, width: 0.89, height: 0.94))
    prior.population.options = options
    await prior.generatePopulation(seed: 47)
    let generation = try #require(prior.population.current?.summary)
    #expect(await prior.shutdown())

    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture)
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
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture)
    await model.open()
    let bytes = FlowAuthoringFixture.image(6)
    await model.addPhoto(data: bytes, title: "Temporarily unavailable")
    let target = try #require(model.currentPhotoRef)
    let hash = try #require(model.selectedSource?.image.sha256)
    let object = root.appendingPathComponent("objects/sha256/" + hash)
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "First population")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    try #require(model.population.selectedID != nil)
    let store = try #require(model.store)
    await store.setSourceAdoptionDidPersistHook { try? FileManager.default.removeItem(at: object) }
    let failure = await model.selectPhoto(target)
    await store.setSourceAdoptionDidPersistHook(nil)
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
