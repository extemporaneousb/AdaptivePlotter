import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
import Testing

@Suite("Neutral Photo acquisition and old receipt indexing", .serialized)
struct StudioPhotoStoreTests {
  private let files = FileManager.default
  private let pixels = FlowAuthoringFixture.image(1)

  private func collection(_ root: URL, session: String = "session", provenance: String = "{}") throws -> StudioPhotoCollection {
    let digest = DrawingArtifactCoding.sha256(pixels)
    let file = "images/" + digest + ".asset"
    try files.createDirectory(at: root.appendingPathComponent("images"), withIntermediateDirectories: true)
    try pixels.write(to: root.appendingPathComponent(file))
    let entries = ["a", "b"].map {
      StudioPhotoCollectionEntry(id: $0, title: "Photo " + $0, filename: file, sha256: digest,
        byteCount: pixels.count, sessionID: session, provenanceJSON: Data(provenance.utf8))
    }
    let value = StudioPhotoCollectionManifest(schemaVersion: 1, id: "collection", title: "Source", entries: entries)
    try DrawingArtifactCoding.encoder().encode(value).write(to: root.appendingPathComponent("photo-collection.json"))
    return try StudioPhotoCollection.load(directory: root)
  }

  private func capture(_ session: UUID, id: UUID = UUID()) -> PortraitPhoto {
    .init(id: id, data: pixels, label: "Synthetic capture", capturedAt: Date(timeIntervalSince1970: 123456),
      pose: .front, captureSessionID: session)
  }

  @Test("Imported, captured and collected equal originals have independent identities and live metadata")
  func occurrences() async throws {
    let root = DrawingEditFixture.root()
    defer { try? files.removeItem(at: root) }
    let folder = root.appendingPathComponent("photos")
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("Library"))
    let store = StudioPhotoStore(library: library)
    let intent = UUID(), session = UUID(), input = try collection(folder)
    let imported = try await store.addPhoto(data: pixels, title: "Original", intent: intent)
    #expect(try await store.addPhoto(data: pixels, title: "Retry", intent: intent) == imported)
    await #expect(throws: StudioPhotoError.conflictingAcquisition) {
      try await store.addPhoto(data: FlowAuthoringFixture.image(2), title: "Changed", intent: intent)
    }
    let a = capture(session), b = capture(session)
    let first = try await store.addCapturedPhoto(a, title: "First")
    let second = try await store.addCapturedPhoto(b, title: "Second")
    let pair = try await store.importPhotoCollection(input)
    try #require(Set([first, second, imported] + pair).count == 5)
    let proof = try await library.photo(first)
    let facts = try #require(proof.assets.first { $0.descriptor.asset != proof.record.original })
    #expect(try JSONDecoder().decode(StudioCaptureProvenance.self, from: facts.bytes) == StudioCaptureProvenance(photo: a))
    #expect(try await library.photoMetadata(second).sessionID == "capture:" + session.uuidString)
    await #expect(throws: StudioPhotoError.conflictingAcquisition) {
      try await store.addCapturedPhoto(capture(UUID(), id: a.id), title: "Changed")
    }
    let options = PortraitAnalysisOptions(manualRegion: .init(x: 0.1, y: 0.2, width: 0.5, height: 0.6))
    try await store.setAuthoringOptions(pair[0], options: options)
    try await store.rename(pair[0], title: "Curated")
    try await store.updateMetadata(pair[0], patch: .init(subjectID: .set("person"), sessionID: .set(nil), excluded: true))
    let before = try await library.recordRevision()
    try #require(before.isFresh)
    #expect(try await store.importPhotoCollection(input) == pair)
    #expect(try await store.addCapturedPhoto(a, title: "Retry") == first)
    await #expect(throws: StudioPhotoError.conflictingAcquisition) {
      try await store.importPhotoCollection(collection(folder, session: "changed"))
    }
    await #expect(throws: StudioPhotoError.conflictingAcquisition) {
      try await store.importPhotoCollection(collection(folder, provenance: #"{"changed":true}"#))
    }
    #expect(try await library.recordRevision() == before)
    #expect(try await library.records(kind: "adaptiveplotter.flow-source/2").isEmpty)
    #expect(try await library.records(kind: "adaptiveplotter.flow-session/2").isEmpty)
    await library.closeLibrary()
    let reopened = StudioPhotoStore(library: .init(directoryURL: library.directoryURL))
    try await reopened.library.open()
    let live = try await reopened.load(pair[0])
    #expect(live.reference == pair[0] && live.data == pixels && live.options == options)
    #expect(live.metadata == .init(title: "Curated", subjectID: "person", excluded: true))
    #expect(try await reopened.load(pair[1]).options == nil)
    #expect(try await reopened.importPhotoCollection(input) == pair)
    #expect(try await reopened.library.photos().entries.count == 5)
    await reopened.library.closeLibrary()
  }

  @Test("Cold restart commits both collection occurrences with their exact metadata once",
    arguments: [LibraryExchangeCatalogBoundary.beforeSQLPublication, .afterSQLCommit])
  func uncertainImport(_ boundary: LibraryExchangeCatalogBoundary) async throws {
    let root = DrawingEditFixture.root()
    defer { try? files.removeItem(at: root) }
    let input = try collection(root.appendingPathComponent("photos"))
    let directory = root.appendingPathComponent("Library")
    let old = StudioPhotoStore(library: .init(directoryURL: directory))
    try await old.library.open()
    try await old.library.feedbackFault(boundary)
    await #expect(throws: DrawingExchangeFeedbackFailure.self) { try await old.importPhotoCollection(input) }
    await old.library.closeLibrary()
    let fresh = StudioPhotoStore(library: .init(directoryURL: directory))
    try await fresh.library.open()
    let before = try await fresh.library.recordRevision()
    let photos = try await fresh.importPhotoCollection(input)
    #expect(try await fresh.library.recordRevision() == before)
    #expect(try await fresh.library.records(kind: StudioPhotoReceipt.kind).count == 2)
    #expect(try await fresh.library.photos().entries.count == 2)
    #expect(try await fresh.library.photoMetadata(photos[0]).title == "Photo a")
    #expect(try await fresh.library.photoMetadata(photos[1]).sessionID == "session")
    await fresh.library.closeLibrary()
  }

  @Test("A pending crop cannot supersede a later request for the previous crop")
  func pendingCrop() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? files.removeItem(at: directory) }
    let store = StudioPhotoStore(library: .init(directoryURL: directory))
    let ref = try await store.addPhoto(data: pixels, title: "Original")
    let initial = PortraitAnalysisOptions(cropToFace: false)
    try await store.setAuthoringOptions(ref, options: initial)
    try await store.library.feedbackFault(.beforeSQLPublication)
    await #expect(throws: DrawingExchangeFeedbackFailure.self) {
      try await store.setAuthoringOptions(ref, options: .init(cropToFace: true))
    }
    try await store.library.feedbackFault(nil)
    try await store.setAuthoringOptions(ref, options: initial)
    await store.library.closeLibrary()
    let reopened = StudioPhotoStore(library: .init(directoryURL: directory))
    try await reopened.library.open()
    #expect(try await reopened.load(ref).options == initial)
    await reopened.library.closeLibrary()
  }

  private enum Interrupt: Error { case page }

  @Test("A resumable copy index is bound to the exact inventory, writer identity and revision",
    .enabled(if: ProcessInfo.processInfo.environment["STUDIO_BASELINE_ROOT"] != nil))
  func indexBinding() async throws {
    let root = DrawingEditFixture.root()
    defer { try? files.removeItem(at: root) }
    let directory = root.appendingPathComponent("original")
    struct Pins: Decodable { let imported: [PhotoRef] }
    let output = try #require(ProcessInfo.processInfo.environment["STUDIO_BASELINE_ROOT"])
    let base = URL(fileURLWithPath: output).appendingPathComponent("population")
    let refs = try JSONDecoder().decode(Pins.self, from: Data(contentsOf: base.appendingPathComponent("expected.json"))).imported
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    try files.copyItem(at: base.appendingPathComponent("Library"), to: directory)
    let copy = root.appendingPathComponent("copy")
    try files.copyItem(at: directory, to: copy)
    let index = root.appendingPathComponent("index.json")
    let reader = StudioPhotoStore(library: .init(directoryURL: copy))
    await #expect(throws: Interrupt.self) {
      try await reader.exportAcquisitionIndex(to: index, pageSize: 1) { throw Interrupt.page }
    }
    #expect(!files.fileExists(atPath: index.path))
    let store = StudioPhotoStore(library: .init(directoryURL: directory))
    await #expect(throws: DrawingLibraryError.self) {
      try await store.adoptAcquisitionIndex(from: index.appendingPathExtension("partial"))
    }
    try await reader.exportAcquisitionIndex(to: index)
    await reader.library.closeLibrary()
    let other = StudioPhotoStore(library: .init(directoryURL: root.appendingPathComponent("other")))
    await #expect(throws: DrawingLibraryError.self) { try await other.adoptAcquisitionIndex(from: index) }
    await other.library.closeLibrary()
    // A recomputed digest cannot authorize a fabricated receipt or dropped source.
    let forged = root.appendingPathComponent("forged.json")
    var value = try ExchangeJSON.validate(Data(contentsOf: index))
    var inventory = try #require(value["inventory"] as? [String: Any])
    var sources = try #require(inventory["sources"] as? [[String: Any]])
    sources.removeLast()
    inventory["sources"] = sources
    value["inventory"] = inventory
    value["digest"] = try DrawingArtifactCoding.sha256(DrawingExchangeFeedbackFixture.json(inventory))
    try DrawingExchangeFeedbackFixture.json(value).write(to: forged)
    await #expect(throws: DrawingLibraryError.self) { try await store.adoptAcquisitionIndex(from: forged) }
    try await store.rename(refs[0], title: "Newer")
    await #expect(throws: DrawingLibraryError.self) { try await store.adoptAcquisitionIndex(from: index) }
    #expect(try await store.library.records(kind: StudioPhotoReceipt.kind).isEmpty)
    #expect(try await store.library.photoMetadata(refs[0]).title == "Newer")
    await store.library.closeLibrary()
  }

  @Test("An upgraded A0 Library requires indexing only for repeat-capable requests",
    .enabled(if: ProcessInfo.processInfo.environment["STUDIO_BASELINE_ROOT"] != nil))
  func upgradeFromPinnedCatalog() async throws {
    struct Pins: Decodable {
      let captures: [PhotoRef]
      let captured: PortraitPhoto
      let imported: [PhotoRef]
      let libraryOnly: PhotoRef
    }
    let output = try #require(ProcessInfo.processInfo.environment["STUDIO_BASELINE_ROOT"])
    let base = URL(fileURLWithPath: output).appendingPathComponent("population")
    let pins = try JSONDecoder().decode(Pins.self, from: Data(contentsOf: base.appendingPathComponent("expected.json")))
    let collection = try StudioPhotoCollection.load(directory: base.appendingPathComponent("Source.flowphotos"))
    let root = DrawingEditFixture.root()
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    let directory = root.appendingPathComponent("original")
    try files.copyItem(at: base.appendingPathComponent("Library"), to: directory)
    let store = StudioPhotoStore(library: .init(directoryURL: directory))
    try await store.library.open()
    #expect(try await !store.library.recordRevision().isFresh)
    _ = try await store.load(pins.libraryOnly)
    await #expect(throws: StudioPhotoError.needsAcquisitionIndex) { try await store.importPhotoCollection(collection) }
    await #expect(throws: StudioPhotoError.needsAcquisitionIndex) {
      try await store.addCapturedPhoto(pins.captured, title: "Old")
    }
    let live = try await store.addCapturedPhoto(capture(UUID()), title: "New", fresh: true)
    _ = try await store.addPhoto(data: pixels, title: "Single")
    await store.library.closeLibrary()
    let copy = root.appendingPathComponent("copy")
    try files.copyItem(at: directory, to: copy)
    let index = root.appendingPathComponent("receipts.json")
    let reader = StudioPhotoStore(library: .init(directoryURL: copy))
    try await reader.exportAcquisitionIndex(to: index)
    await reader.library.closeLibrary()
    let owner = StudioPhotoStore(library: .init(directoryURL: directory))
    try await owner.library.feedbackFault(.beforeSQLPublication)
    await #expect(throws: DrawingExchangeFeedbackFailure.self) { try await owner.adoptAcquisitionIndex(from: index) }
    await owner.library.closeLibrary()
    let final = StudioPhotoStore(library: .init(directoryURL: directory))
    try await final.adoptAcquisitionIndex(from: index)
    let before = try await final.library.recordRevision()
    try await final.adoptAcquisitionIndex(from: index)
    #expect(try await final.importPhotoCollection(collection) == pins.imported)
    #expect(try await final.addCapturedPhoto(pins.captured, title: "Old") == pins.captures.first)
    #expect(try await final.load(pins.imported[0]).metadata.title == "Curated")
    #expect(try await final.load(live).data == pixels)
    #expect(try await final.library.recordRevision() == before)
    #expect(try await final.importPhotoCollection(self.collection(root.appendingPathComponent("new"))).count == 2)
    await final.library.closeLibrary()
  }
}
