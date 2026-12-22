import Foundation
import AppKit
import SwiftUI
import DrawingLibrary
import PlotterModel
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Photo acquisition retention and presentation", .serialized)
@MainActor
struct AcquisitionPresentationTests {
  @Test("A delayed immutable capture is retained once while import B owns source and presentation")
  func captureThenImport() async throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let model = await opened(root)
    let gate = AcquisitionPresentationGate(), photo = capturePhoto(4)
    let delayed = Task {
      await PortraitPhotoAcquisition.capture(model: model) { await gate.holdOnce(); return photo }
    }
    await gate.entered()
    let imported = await PortraitPhotoAcquisition.importPhotos(model: model, multiple: false,
      pick: { _ in [URL(fileURLWithPath: "/fixture/B.png")] }, read: { _ in FlowAuthoringFixture.image(5) })
    let selected = try #require(imported.adopted), source = model.sourceData
    let catalog = model.photoCatalogRevision
    gate.release(); let stale = await delayed.value
    #expect(model.photoCatalogRevision > catalog)
    #expect(stale.photos.count == 1 && stale.adopted == nil && stale.failures.isEmpty)
    #expect(model.currentPhotoRef == selected && model.sourceData == source)
    let library = try #require(model.drawingLibrary)
    let retained = try #require(stale.photos.first)
    let beforeRename = model.photoCatalogRevision
    await model.renamePhoto(retained, title: "Retained later")
    #expect(model.photoCatalogRevision > beforeRename && model.loadedPhoto?.reference == selected)
    #expect(try await library.photos().entries.count == 3)
    let replay = await model.addCapturedPhoto(photo, title: "Replay", intent: model.beginPhotoAcquisition(isStillCurrent: { false }))
    #expect(replay.photos == [retained] && replay.adopted == nil)
    #expect(try await library.photos().entries.count == 3)
    #expect(model.currentPhotoRef == selected && model.sourceData == source && model.error == nil)
    #expect(await model.shutdown())
  }

  @Test("New capture, photo navigation, retained drawing, tabs and route ABA revoke capture adoption", arguments: ["capture", "photo", "drawing", "tab", "away-return", "region", "cancel-task"])
  func delayedCaptureRevocation(replacement: String) async throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let model = await opened(root), gate = AcquisitionPresentationGate()
    var routeEpoch = 0, route = "booth"
    let delayed = Task {
      await PortraitPhotoAcquisition.capture(model: model, isStillCurrent: { routeEpoch == 0 && route == "booth" }) {
        await gate.holdOnce(); return capturePhoto(6)
      }
    }
    await gate.entered()
    if replacement == "cancel-task" {
      delayed.cancel()
    } else if replacement == "capture" {
      _ = await PortraitPhotoAcquisition.capture(model: model) { capturePhoto(7) }
    } else if replacement == "photo" {
      await model.addPhoto(data: FlowAuthoringFixture.image(8), title: "New selection")
    } else if replacement == "region" {
      model.invalidateRegionPreview()
      await model.commitRegion(.init(x: 0, y: 0, width: 0.5, height: 1))
    } else {
      routeEpoch += 1; route = replacement
      if replacement == "away-return" { routeEpoch += 1; route = "booth" }
    }
    let ref = model.currentPhotoRef, pixels = model.sourceData, options = model.committedAnalysisOptions
    let error = model.error
    gate.release(); let result = await delayed.value
    #expect(result.photos.count == 1 && result.adopted == nil)
    #expect(model.currentPhotoRef == ref && model.sourceData == pixels && model.committedAnalysisOptions == options)
    #expect(model.error == error)
    let library = try #require(model.drawingLibrary)
    let retained = try #require(result.photos.first)
    #expect(try await library.photos().entries.contains(where: { $0.reference == retained }))
    #expect(await model.shutdown())
  }

  @Test("Picker, image read and collection load retain exact stale outcomes without adopting", arguments: ["picker", "image", "collection"])
  func delayedImportBoundaries(boundary: String) async throws {
    let root = temporary(), folder = temporary()
    defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: folder) }
    try writeCollection(folder)
    let model = await opened(root), gate = AcquisitionPresentationGate()
    var epoch = 0
    let collection = try StudioPhotoCollection.load(directory: folder)
    let task = Task {
      await PortraitPhotoAcquisition.importPhotos(model: model, multiple: true, isStillCurrent: { epoch == 0 },
        pick: { _ in
          if boundary == "picker" { await gate.holdOnce() }
          return [boundary == "collection" ? folder : URL(fileURLWithPath: "/fixture/A.png")]
        }, read: { _ in
          if boundary == "image" { await gate.holdOnce() }
          return FlowAuthoringFixture.image(9)
        }, loadCollection: { _ in await gate.holdOnce(); return collection }, isCollection: { _ in boundary == "collection" })
    }
    await gate.entered(); epoch += 1
    let selected = model.currentPhotoRef, pixels = model.sourceData
    gate.release(); let result = await task.value
    #expect(result.photos.count == 1 && result.adopted == nil && result.failures.isEmpty)
    let library = try #require(model.drawingLibrary)
    #expect(try await library.photos().entries.count == 2)
    #expect(model.currentPhotoRef == selected && model.sourceData == pixels && model.error == nil)
    if boundary == "collection" {
      let replay = await PortraitPhotoAcquisition.importPhotos(model: model, multiple: true,
        pick: { _ in [folder] }, loadCollection: { _ in collection })
      #expect(replay.photos == result.photos && replay.adopted == result.photos.last)
      #expect(try await library.photos().entries.count == 2)
    }
    #expect(await model.shutdown())
  }

  @Test("Revocation or shutdown after retention joins pending work without replacing the prior route",
    arguments: ["beforeRead", "afterRead", "close", "cancel"])
  func admittedSelectionRevocation(scenario: String) async throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let model = await opened(root), gate = AcquisitionPresentationGate()
    let ref = model.currentPhotoRef, pixels = model.sourceData
    let library = try #require(model.drawingLibrary)
    model.publicationBarrier = { boundary in
      switch boundary {
      case .willReadPhoto where scenario == "beforeRead": await gate.holdOnce()
      case .photoRead where scenario != "beforeRead": await gate.holdOnce()
      default: break
      }
    }
    var epoch = 0
    let task = Task {
      await PortraitPhotoAcquisition.capture(model: model, isStillCurrent: { epoch == 0 }) { capturePhoto(10) }
    }
    await gate.entered()
    #expect(try await library.photos().entries.count == 2)
    let closing: Task<Bool, Never>?
    if scenario == "close" {
      model.closeMutationAdmission()
      closing = Task { await model.shutdown() }
    } else {
      if scenario == "cancel" { task.cancel() } else { epoch += 1 }
      closing = nil
    }
    gate.release()
    let result = await task.value
    #expect(result.photos.count == 1 && result.adopted == nil)
    #expect(model.currentPhotoRef == ref && model.sourceData == pixels)
    if let closing { #expect(await closing.value) } else { #expect(await model.shutdown()) }
    let reopened = PortraitAuthoringModel(directory: root)
    await reopened.open()
    #expect(reopened.currentPhotoRef == ref && reopened.sourceData == pixels)
    #expect(await reopened.shutdown())
  }

  @Test("A same-route cancelled or failed import revokes older final errors", arguments: [false, true])
  func newerEmptyImportOwnsErrors(failing: Bool) async throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let model = await opened(root), gate = AcquisitionPresentationGate()
    let older = Task {
      await PortraitPhotoAcquisition.importPhotos(model: model, multiple: false,
        pick: { _ in [URL(fileURLWithPath: "/fixture/old.png")] }, read: { _ in
          await gate.holdOnce(); throw CocoaError(.fileReadCorruptFile)
        })
    }
    await gate.entered()
    let newer = await PortraitPhotoAcquisition.importPhotos(model: model, multiple: false,
      pick: { _ in failing ? [URL(fileURLWithPath: "/fixture/new.png")] : [] },
      read: { _ in throw CocoaError(.fileReadNoPermission) })
    #expect(newer.presentationIsCurrent() && newer.adopted == nil)
    var displayedError = newer.failures.joined(separator: "\n")
    let expected = displayedError
    gate.release(); let result = await older.value
    #expect(!result.presentationIsCurrent() && result.adopted == nil && result.failures.count == 1)
    // This is the final publication gate used by the standalone window.
    if result.presentationIsCurrent() { displayedError = result.failures.joined(separator: "\n") }
    #expect(displayedError == expected)
    #expect(await model.shutdown())
  }

  @Test("Failed capture, import and sidebar load preserve the prior route, draft and exact original", arguments: ["capture", "import", "sidebar"])
  func currentAdoptionFailurePreservesPresentation(operation: String) async throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let model = await opened(root), gate = AcquisitionPresentationGate()
    model.invalidateRegionPreview()
    let original = model.currentPhotoRef, pixels = model.sourceData
    let draftPending = model.regionPreviewPending
    let library = try #require(model.drawingLibrary)
    let sidebarPhoto = try PortraitDrawingImages.photo(data: FlowAuthoringFixture.image(15), issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: Date())
    if operation == "sidebar" { try await library.commitRecords([], closure: .init(photo: sidebarPhoto)) }
    model.publicationBarrier = { if case .willReadPhoto = $0 { await gate.holdOnce() } }
    var route = "A", callbacks = 0
    let sidebar = PortraitAuthoringSidebar(model: model, photoSelected: { _ in callbacks += 1; route = "B" })
    let task = Task { () -> PortraitPhotoAcquisitionResult in
      switch operation {
      case "capture": return await PortraitPhotoAcquisition.capture(model: model) { capturePhoto(15) }
      case "import": return await PortraitPhotoAcquisition.importPhotos(model: model, multiple: false,
        pick: { _ in [URL(fileURLWithPath: "/fixture/failed-B.png")] }, read: { _ in FlowAuthoringFixture.image(15) })
      default: await sidebar.openPhoto(sidebarPhoto.reference); return .init()
      }
    }
    await gate.entered()
    let image = FlowAuthoringFixture.image(15)
    let asset = root.appendingPathComponent("objects/sha256/" + DrawingArtifactCoding.sha256(image))
    let held = root.appendingPathComponent("held-original")
    try FileManager.default.moveItem(at: asset, to: held)
    gate.release(); let result = await task.value
    if operation != "sidebar" {
      #expect(result.photos.count == 1 && result.adopted == nil)
      #expect(result.presentationIsCurrent() && result.failures.count == 1)
    }
    #expect(route == "A" && callbacks == 0 && model.error != nil && !model.needsRecovery)
    #expect(model.currentPhotoRef == original && model.sourceData == pixels)
    #expect(model.regionPreviewPending == draftPending)
    try FileManager.default.moveItem(at: held, to: asset)
    #expect(try await library.photos().entries.count == 2)
    #expect(await model.shutdown())
  }

  @Test("A returned-empty capture may finish queued retention after recovery but cannot adopt")
  func queuedReturnedCaptureCannotPresent() async throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let model = await opened(root), library = try #require(model.drawingLibrary)
    let photo = capturePhoto(22), gate = AcquisitionPresentationGate()
    let original = try #require(model.currentPhotoRef), pixels = model.sourceData
    let task = Task { await PortraitPhotoAcquisition.capture(model: model) { await gate.holdOnce(); return photo } }
    await gate.entered()
    try await library.editFault(.beforeSQLPublication)
    await model.renamePhoto(original, title: "Pending metadata")
    #expect(model.needsRecovery)
    gate.release(); let result = await task.value
    #expect(result.photos.isEmpty && result.adopted == nil)
    try await library.editFault(nil)
    await model.recoverAutosave()
    #expect(!model.needsRecovery && model.currentPhotoRef == original && model.sourceData == pixels)
    #expect(try await library.photoMetadata(original).title == "Pending metadata")
    let retained = try await library.photos().entries.filter { $0.reference != original }
    try #require(retained.count == 1)
    #expect(try await library.photoMetadata(retained[0].reference).sessionID == "capture:" + photo.captureSessionID.uuidString)
    #expect(result.adopted == nil)
    #expect(await model.shutdown())
  }

  @Test("Ambiguous photo admission retries exactly once without adopting a returned-empty result",
    arguments: [LibraryExchangeCatalogBoundary.beforeSQLPublication, .afterSQLCommit])
  func livePendingAdoptionRecovery(boundary: LibraryExchangeCatalogBoundary) async throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let model = await opened(root), library = try #require(model.drawingLibrary)
    model.invalidateRegionPreview()
    let original = model.currentPhotoRef, pixels = model.sourceData
    try await library.editFault(boundary)
    let result = await model.addPhoto(data: FlowAuthoringFixture.image(20), title: "Retained once", intent: model.beginPhotoAcquisition())
    #expect(result.photos.isEmpty && result.adopted == nil && result.failures.count == 1)
    #expect(result.presentationIsCurrent() && model.needsRecovery && model.currentPhotoRef == original && model.sourceData == pixels)
    #expect(await model.shutdown() == false)
    try await library.editFault(nil)
    await model.recoverAutosave()
    #expect(!model.needsRecovery && model.error == nil && model.currentPhotoRef == original && model.sourceData == pixels)
    #expect(model.regionPreviewPending && result.adopted == nil)
    let entries = try await library.photos().entries
    #expect(entries.count == 2 && entries.filter { $0.metadata.title == "Retained once" }.count == 1)
    #expect(await model.shutdown())
  }

  @Test("Delayed sidebar selection cannot publish across tab, drawing or route ABA",
    arguments: ["read-tab", "read-drawing", "read-away-return", "failed-read"])
  func sidebarSelectionRevocation(scenario: String) async throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let model = await opened(root), gate = AcquisitionPresentationGate()
    let prior = model.currentPhotoRef, pixels = model.sourceData
    let library = try #require(model.drawingLibrary)
    let image = FlowAuthoringFixture.image(18)
    let target = try PortraitDrawingImages.photo(data: image, issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: Date())
    try await library.commitRecords([], closure: .init(photo: target))
    let revision = try await library.recordRevision()
    let boundary: StudioPhotoBoundary = scenario == "failed-read" ? .willReadPhoto(target.reference) : .photoRead(target.reference)
    model.publicationBarrier = { if $0 == boundary { await gate.holdOnce() } }
    var callbacks: [PhotoRef] = [], route = "drawing"
    let sidebar = PortraitAuthoringSidebar(model: model, photoSelected: { callbacks.append($0); route = "selected-photo" })
    let task = Task { await sidebar.openPhoto(target.reference) }
    await gate.entered()
    model.invalidatePhotoAcquisition(); route = scenario.contains("tab") ? "photos" : "retained-drawing"
    if scenario.contains("away-return") { model.invalidatePhotoAcquisition(); route = "drawing" }
    if scenario == "failed-read" {
      try FileManager.default.removeItem(at: root.appendingPathComponent("objects/sha256/" + DrawingArtifactCoding.sha256(image)))
    }
    let expectedRoute = route
    gate.release(); await task.value
    #expect(callbacks.isEmpty && route == expectedRoute)
    #expect(model.currentPhotoRef == prior && model.sourceData == pixels && model.error == nil && !model.needsRecovery)
    #expect(try await library.recordRevision() == revision)
    #expect(await model.shutdown())
  }

  @Test("Hosted Drawing does not echo an imported source, while explicit sidebar selection still publishes")
  func drawingRouteEcho() async throws {
    _ = NSApplication.shared
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let model = await opened(root), owner = PortraitStudioModel(library: DrawingLibrary(directoryURL: root.appendingPathComponent("camera")))
    var callbacks: [PhotoRef] = []
    let host = NSHostingController(rootView: PortraitAuthoringView(model: model,
      photoSelected: { if let reference = $0 { callbacks.append(reference) } }).frame(width: 1280, height: 850))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 850), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentViewController = host
    defer { window.contentViewController = nil; window.close() }
    host.view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(40))
    let result = await PortraitPhotoAcquisition.importPhotos(model: model, multiple: false,
      pick: { _ in [URL(fileURLWithPath: "/fixture/route.png")] }, read: { _ in FlowAuthoringFixture.image(16) })
    host.view.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(40))
    #expect(result.adopted == model.currentPhotoRef && result.presentationIsCurrent())
    #expect(callbacks.isEmpty, "Only the import operation owns its final route reveal.")
    let reference = try #require(model.currentPhotoRef)
    let sidebar = PortraitAuthoringSidebar(model: model, photoSelected: { callbacks.append($0) })
    await sidebar.openPhoto(reference)
    #expect(callbacks == [reference], "Explicit same-photo selection still publishes and revokes an older import.")
    #expect(!result.presentationIsCurrent())
    #expect(await model.shutdown()); await owner.shutdown()
  }

  @Test("Multi-file success and failure outcomes are operation local and only successes reveal", arguments: [["good", "bad", "good"], ["good", "bad"], ["bad"], []])
  func partialImport(files: [String]) async throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let model = await opened(root), previous = model.currentPhotoRef
    let urls = files.enumerated().map { URL(fileURLWithPath: "/fixture/\($0.offset)-\($0.element).png") }
    let result = await PortraitPhotoAcquisition.importPhotos(model: model, multiple: true, pick: { _ in urls }, read: { url in
      if url.lastPathComponent.contains("bad") { throw CocoaError(.fileReadCorruptFile) }
      return FlowAuthoringFixture.image(url.lastPathComponent.first == "0" ? 11 : 12)
    })
    #expect(result.photos.count == files.filter { $0 == "good" }.count)
    #expect(result.failures.count == files.filter { $0 == "bad" }.count)
    #expect(result.adopted == result.photos.last)
    #expect(model.currentPhotoRef == (result.photos.last ?? previous))
    let library = try #require(model.drawingLibrary)
    #expect(try await library.photos().entries.count == 1 + result.photos.count)
    #expect(await model.shutdown())
  }

  @Test("Invalid image and collection inputs do not block valid neighbors or discard a retained occurrence")
  func mixedCollectionAndFileFailures() async throws {
    let root = temporary(), folder = temporary(), malformed = temporary()
    defer { for url in [root, folder] { try? FileManager.default.removeItem(at: url) } }
    try writeCollection(folder)
    let model = await opened(root)
    let library = try #require(model.drawingLibrary)
    let urls = [URL(fileURLWithPath: "/fixture/good.png"), malformed, folder, URL(fileURLWithPath: "/fixture/bad.png")]
    let result = await PortraitPhotoAcquisition.importPhotos(model: model, multiple: true, pick: { _ in urls },
      read: { $0.lastPathComponent == "bad.png" ? Data("invalid".utf8) : FlowAuthoringFixture.image(9) },
      isCollection: { $0 == malformed || $0 == folder })
    #expect(result.photos.count == 2 && result.failures.count == 2)
    #expect(result.adopted == result.photos.last && model.sourceData == FlowAuthoringFixture.image(13))
    #expect(!model.needsRecovery && model.error == nil)
    #expect(try await library.photos().entries.count == 3)
    #expect(await model.shutdown())
  }

  @Test("Shutdown joins an admitted photo write without selecting it")
  func closeDuringPublication() async throws {
    let root = temporary()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = await opened(root), gate = DrawingEditCommitGate()
    let prior = try #require(model.currentPhotoRef)
    let library = try #require(model.drawingLibrary)
    try await library.editGate(gate)
    let task = Task { await model.addPhoto(data: FlowAuthoringFixture.image(9), title: "Queued", intent: model.beginPhotoAcquisition()) }
    try #require(await gate.waitUntilHeld())
    model.closeMutationAdmission()
    let closing = Task { await model.shutdown() }
    gate.release()
    let result = await task.value
    #expect(await closing.value)
    #expect(result.photos.count == 1 && result.adopted == nil)
    let reopened = PortraitAuthoringModel(directory: root)
    await reopened.open()
    #expect(reopened.currentPhotoRef == prior)
    #expect(try await reopened.drawingLibrary?.photos().entries.count == 2)
    #expect(await reopened.shutdown())
  }

  @Test("Rename and frame retries cannot replace a newer live edit after uncertain commit",
    arguments: [LibraryExchangeCatalogBoundary.beforeSQLPublication, .afterSQLCommit])
  func replayKeepsNewerEdits(boundary: LibraryExchangeCatalogBoundary) async throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let model = await opened(root)
    let store = try #require(model.photoStore), reference = try #require(model.currentPhotoRef)
    try await store.library.editFault(boundary)
    await model.renamePhoto(reference, title: "First edit")
    try #require(model.needsRecovery)
    try await store.library.editFault(nil)
    try await store.library.recover()
    try await store.rename(reference, title: "Newer edit")
    let named = try await store.library.recordRevision()
    await model.recoverAutosave()
    #expect(try await store.library.recordRevision() == named)
    #expect(!model.needsRecovery && model.loadedPhoto?.metadata.title == "Newer edit")

    try await store.library.editFault(boundary)
    await model.commitRegion(.init(x: 0, y: 0, width: 0.5, height: 1))
    try #require(model.needsRecovery)
    try await store.library.editFault(nil)
    try await store.library.recover()
    var newer = model.committedAnalysisOptions
    newer.manualRegion = .init(x: 0.1, y: 0.1, width: 0.6, height: 0.6)
    try await store.setAuthoringOptions(reference, options: newer)
    let framed = try await store.library.recordRevision()
    await model.recoverAutosave()
    #expect(try await store.library.recordRevision() == framed)
    #expect(!model.needsRecovery && model.committedAnalysisOptions == newer)
    #expect(model.gallery.options == newer)
    #expect(await model.shutdown())
  }

  private func opened(_ root: URL) async -> PortraitAuthoringModel {
    let model = PortraitAuthoringModel(directory: root)
    await model.open(); await model.addPhoto(data: FlowAuthoringFixture.image(1), title: "Initial source")
    return model
  }
  private func temporary() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
  private func capturePhoto(_ value: Int) -> PortraitPhoto {
    PortraitPhoto(id: UUID(), data: FlowAuthoringFixture.image(value), label: "Capture", capturedAt: Date(),
      frameID: FrameID(), captureNanoseconds: UInt64(value), pose: .front)
  }
  private func writeCollection(_ folder: URL) throws {
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("images"), withIntermediateDirectories: true)
    let image = FlowAuthoringFixture.image(13), hash = DrawingArtifactCoding.sha256(image)
    let filename = "images/" + hash + ".asset"
    try image.write(to: folder.appendingPathComponent(filename))
    let entry = StudioPhotoCollectionEntry(id: "photo", title: "Collection photo", filename: filename,
      sha256: hash, byteCount: image.count,
      sessionID: nil, provenanceJSON: Data("{}".utf8))
    let manifest = StudioPhotoCollectionManifest(schemaVersion: 1, id: "presentation-fixture", title: "Test collection", entries: [entry])
    try JSONEncoder().encode(manifest).write(to: folder.appendingPathComponent("photo-collection.json"))
  }
}

@MainActor private final class AcquisitionPresentationGate {
  private var didEnter = false
  private var waiting: CheckedContinuation<Void, Never>?
  private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
  func holdOnce() async {
    guard !didEnter else { return }
    didEnter = true; enteredWaiters.forEach { $0.resume() }; enteredWaiters = []
    await withCheckedContinuation { waiting = $0 }
  }
  func entered() async {
    if didEnter { return }
    await withCheckedContinuation { enteredWaiters.append($0) }
  }
  func release() { waiting?.resume(); waiting = nil }
}
