import Foundation
import DrawingLibrary
import PlotterModel
import PlotterRuntime
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
import Testing

@Suite("Curated source photo exchange", .serialized)
struct StudioPhotoCollectionTests {
  @Test("Source-only import retains provenance, preserves originals and is atomic and idempotent")
  func portableImport() async throws {
    let folder = temporary(), root = temporary(), copy = temporary()
    defer { for p in [folder, root, copy] { try? FileManager.default.removeItem(at: p) } }
    let images = [FlowAuthoringFixture.image(1), FlowAuthoringFixture.image(2)]
    try writeCollection(folder, images: images)
    let collection = try StudioPhotoCollection.load(directory: folder)
    let store = StudioPhotoStore(library: DrawingLibrary(directoryURL: root))
    let original = try await store.addPhoto(data: images[0], title: "Original name")
    let before = try await store.library.recordRevision()
    let result = try await store.importPhotoCollection(collection)
    let after = try await store.library.recordRevision()
    #expect(result.count == 2 && after.revision == before.revision + 1)
    #expect(result[0] != original)
    #expect(try await store.load(result[0]).data == images[0])
    #expect(try await store.load(result[0]).metadata.sessionID == "capture:fixture-session")
    #expect(try await store.importPhotoCollection(collection) == result)
    #expect(try await store.library.recordRevision() == after)
    await store.library.closeLibrary()
    try FileManager.default.copyItem(at: root, to: copy)
    let reopened = StudioPhotoStore(library: DrawingLibrary(directoryURL: copy))
    #expect(try await reopened.importPhotoCollection(collection) == result)
    #expect(try await reopened.load(result[1]).data == images[1])
    await reopened.library.closeLibrary()
  }

  @Test("Occurrence retry compares immutable acquisition session and provenance, not live curation", arguments: ["session", "provenance"])
  func originalImportFacts(kind: String) async throws {
    let folder = temporary(), root = temporary()
    defer { for p in [folder, root] { try? FileManager.default.removeItem(at: p) } }
    try writeCollection(folder, images: [FlowAuthoringFixture.image(1)])
    let collection = try StudioPhotoCollection.load(directory: folder)
    let store = StudioPhotoStore(library: DrawingLibrary(directoryURL: root))
    try await store.library.open()
    let first = try #require(try await store.importPhotoCollection(collection).first)
    try await store.rename(first, title: "Curated title")
    try await store.updateMetadata(first, patch: .init(sessionID: .set("curated-session")))
    let expected = try await store.library.recordRevision()
    _ = try await store.importPhotoCollection(collection)
    #expect(try await store.library.recordRevision() == expected)
    let original = collection.manifest.entries[0]
    let changed = StudioPhotoCollectionEntry(id: original.id, title: original.title, filename: original.filename,
      sha256: original.sha256, byteCount: original.byteCount,
      sessionID: kind == "session" ? "different-original-session" : original.sessionID,
      provenanceJSON: kind == "provenance" ? Data("{\"fixture\":\"different acquisition testimony\"}".utf8) : original.provenanceJSON)
    let manifest = StudioPhotoCollectionManifest(schemaVersion: 1, id: collection.manifest.id, title: collection.manifest.title, entries: [changed])
    try DrawingArtifactCoding.encoder().encode(manifest).write(to: folder.appendingPathComponent("photo-collection.json"))
    let conflicting = try StudioPhotoCollection.load(directory: folder)
    await #expect(throws: (any Error).self) { try await store.importPhotoCollection(conflicting) }
    #expect(try await store.library.recordRevision() == expected)
    await store.library.closeLibrary()
  }

  @Test("Preparation refuses image bytes or dimensions that do not match its exact Photo")
  func exactPreparationSource() async throws {
    let root = temporary(); defer { try? FileManager.default.removeItem(at: root) }
    let store = StudioPhotoStore(library: DrawingLibrary(directoryURL: root))
    try await store.library.open()
    let data = FlowAuthoringFixture.image(1)
    let source = try await store.addPhoto(data: data, title: "Exact source")
    let photo = try await store.library.photo(source)
    let result = try PortraitRenderResult(raster: StudioDrawingFixture.raster, program: StudioDrawingFixture.program())
    #expect(throws: (any Error).self) {
      try PortraitDrawingImages.input(result: result, data: FlowAuthoringFixture.image(2), photo: photo, identity: .init(issuer: UUID()))
    }
    let encoded = try PortraitDrawingImages.sourceAsset(data)
    let minimal = try DrawingImageAsset(descriptor: .init(asset: encoded.asset.descriptor.asset), bytes: data)
    let wrongDimensions = try DrawingImageRecords.photo(identity: .init(issuer: UUID()), original: minimal,
      width: encoded.width + 1, height: encoded.height,
      acquired: .unknown(provenance: "Deliberately contradictory synthetic dimensions"),
      imported: .unknown(provenance: "Synthetic fixture"))
    #expect(throws: (any Error).self) {
      try PortraitDrawingImages.input(result: result, data: data, photo: wrongDimensions, identity: .init(issuer: UUID()))
    }
    await store.library.closeLibrary()
  }

  @Test("Bad hashes and escaping source paths fail before any Library mutation")
  func invalidCollection() async throws {
    let folder = temporary(), root = temporary()
    defer { for p in [folder, root] { try? FileManager.default.removeItem(at: p) } }
    try writeCollection(folder, images: [FlowAuthoringFixture.image(1)])
    let store = StudioPhotoStore(library: DrawingLibrary(directoryURL: root))
    try await store.library.open()
    let before = try await store.library.recordRevision()
    let manifestURL = folder.appendingPathComponent("photo-collection.json")
    let bytes = try Data(contentsOf: manifestURL)
    let manifest = try JSONDecoder().decode(StudioPhotoCollectionManifest.self, from: bytes)
    try Data("wrong".utf8).write(to: folder.appendingPathComponent(manifest.entries[0].filename))
    #expect(throws: (any Error).self) { try StudioPhotoCollection.load(directory: folder) }
    var json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    var entries = try #require(json["entries"] as? [[String: Any]])
    entries[0]["filename"] = "../outside.png"; json["entries"] = entries
    try JSONSerialization.data(withJSONObject: json).write(to: manifestURL)
    #expect(throws: (any Error).self) { try StudioPhotoCollection.load(directory: folder) }
    #expect(try await store.library.recordRevision() == before)
    await store.library.closeLibrary()
  }

  private func temporary() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("flow-photos-" + UUID().uuidString) }
  private func writeCollection(_ folder: URL, images: [Data]) throws {
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("images"), withIntermediateDirectories: true)
    let entries = try images.enumerated().map { index, data -> StudioPhotoCollectionEntry in
      let hash = DrawingArtifactCoding.sha256(data), filename = "images/" + hash + ".asset"
      try data.write(to: folder.appendingPathComponent(filename))
      return .init(id: "entry-\(index)", title: "Fixture photo \(index)", filename: filename, sha256: hash, byteCount: data.count,
        sessionID: "capture:fixture-session", provenanceJSON: Data("{\"fixture\":true}".utf8))
    }
    let manifest = StudioPhotoCollectionManifest(schemaVersion: 1, id: "test-fixture-collection", title: "Explicit test fixtures", entries: entries)
    try DrawingArtifactCoding.encoder().encode(manifest).write(to: folder.appendingPathComponent("photo-collection.json"))
  }
}
