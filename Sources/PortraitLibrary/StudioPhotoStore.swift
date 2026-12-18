import CryptoKit
import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore

package enum StudioPhotoError: Error, LocalizedError, Equatable {
  case invalid(String), conflictingAcquisition, needsAcquisitionIndex

  package var errorDescription: String? {
    switch self {
    case .invalid(let reason): reason
    case .conflictingAcquisition: "This acquisition identifier already refers to different bytes or acquisition facts."
    case .needsAcquisitionIndex: "Open the original Library in Studio, close it and make a copy. Run HistoricalDrawingImport --export-acquisition-index LIBRARY_COPY NEW_FILE, then --adopt-acquisition-index LIBRARY FILE before retrying this import."
    }
  }
}

package struct StudioPhoto: Sendable {
  package let reference: PhotoRef
  package let data: Data
  package let metadata: DrawingLibraryPhotoMetadata
  package let options: PortraitAnalysisOptions?
}

/// The key addresses an occurrence. The whole identity is checked on every
/// lookup, including after a retry. Image equality never identifies a capture.
enum StudioPhotoOccurrence: Codable, Equatable {
  case imported(UUID), captured(UUID), collection(String, String)

  static func entry(_ collection: String, _ id: String) -> Self {
    .collection(collection.precomposedStringWithCanonicalMapping, id.precomposedStringWithCanonicalMapping)
  }
}

struct StudioPhotoReceipt: Codable, Equatable {
  static let kind = "adaptiveplotter.studio-acquisition/1"
  let occurrence: StudioPhotoOccurrence
  let photo: PhotoRef
  let original: ExchangeDigest
  let facts: ExchangeDigest?
  let manifest: ExchangeDigest?

  static func key(_ occurrence: StudioPhotoOccurrence) throws -> DrawingLibraryRecordKey {
    .init(kind: kind, id: try StudioPhotoStore.identifier(occurrence))
  }

  func record() throws -> DrawingLibraryRecord {
    try .init(kind: Self.kind, id: Self.key(occurrence).id, payload: DrawingArtifactCoding.encoder().encode(self),
      photos: [photo], assets: [original] + (manifest.map { [$0] } ?? []))
  }
}

extension StudioPhotoCollectionEntry {
  /// Curated titles and file layout are independent of acquisition provenance.
  var facts: ExchangeDigest {
    get throws {
      struct Facts: Codable { let session: String?; let provenance: Data }
      return try .hash(DrawingArtifactCoding.encoder().encode(Facts(session: sessionID, provenance: provenanceJSON)))
    }
  }
}

extension StudioCaptureProvenance {
  func validatedBytes() throws -> Data {
    let bytes = try DrawingArtifactCoding.encoder().encode(self)
    guard label.utf8.count <= 1024, bytes.count <= 64 * 1024, capturedAt.timeIntervalSince1970.isFinite else {
      throw StudioPhotoError.invalid("Invalid camera provenance.")
    }
    if let s = selectionProvenance {
      guard s.capturedFrameCount >= 0, (0...s.capturedFrameCount).contains(s.evaluatedFrameCount),
        s.selectedSharpness.map({ $0.isFinite && $0 >= 0 }) ?? true,
        s.selectedMeanLuminance.map({ (0...1).contains($0) }) ?? true,
        s.selectedClippedFraction.map({ (0...1).contains($0) }) ?? true else {
        throw StudioPhotoError.invalid("Invalid camera selection measurements.")
      }
    }
    return bytes
  }
}

/// Stateless domain operations. The Library is the only writer and the only
/// authority for Photo bytes, occurrence receipts and live metadata.
package struct StudioPhotoStore: Sendable {
  package let library: DrawingLibrary
  package init(library: DrawingLibrary) { self.library = library }

  static func identifier(_ value: some Encodable) throws -> UUID {
    let digest = SHA256.hash(data: try DrawingArtifactCoding.encoder().encode(value))
    return digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
  }

  static func original(_ photo: FrozenPhotoRecord) throws -> Data {
    guard let asset = photo.assets.first(where: { $0.descriptor.asset == photo.record.original }) else {
      throw DrawingExchangeError.mismatchedParent
    }
    let encoded = try PortraitDrawingImages.sourceAsset(asset.bytes)
    guard encoded.asset.descriptor.asset == photo.record.original, encoded.width == photo.record.width,
      encoded.height == photo.record.height else { throw DrawingExchangeError.mismatchedParent }
    return asset.bytes
  }

  package func load(_ ref: PhotoRef) async throws -> StudioPhoto {
    let data = try await Self.original(library.photo(ref))
    let metadata = try await library.photoMetadata(ref)
    return try await .init(reference: ref, data: data, metadata: metadata, options: authoringOptions(ref))
  }

  package func rename(_ ref: PhotoRef, title: String, intent: DrawingLibraryCommitIntent = .init()) async throws {
    try await library.updatePhotoMetadata(ref, patch: .init(title: .set(Self.title(title))), intent: intent)
  }

  package func updateMetadata(_ ref: PhotoRef, patch: DrawingLibraryPhotoMetadataPatch) async throws {
    try await library.updatePhotoMetadata(ref, patch: patch)
  }

  private struct Crop: Codable, Equatable {
    let photo: PhotoRef
    let options: PortraitAnalysisOptions
    static func key(_ ref: PhotoRef) throws -> DrawingLibraryRecordKey {
      .init(kind: "adaptiveplotter.studio-photo-crop/1", id: try StudioPhotoStore.identifier(ref))
    }
    func record() throws -> DrawingLibraryRecord {
      guard options.manualRegion == options.manualRegion?.bounded, options.faceCropMargin.isFinite else {
        throw StudioPhotoError.invalid("Invalid photo crop.")
      }
      let key = try Self.key(photo)
      return try .init(kind: key.kind, id: key.id, payload: DrawingArtifactCoding.encoder().encode(self), photos: [photo])
    }
  }

  package func authoringOptions(_ ref: PhotoRef) async throws -> PortraitAnalysisOptions? {
    try await Self.readCrop(ref, in: library)
  }

  private static func readCrop(_ ref: PhotoRef, in library: isolated DrawingLibrary) throws -> PortraitAnalysisOptions? {
    guard let row = try library.record(Crop.key(ref)) else { return nil }
    let crop = try JSONDecoder().decode(Crop.self, from: row.payload)
    guard crop.photo == ref, try crop.record() == row else { throw DrawingLibraryError.invalidIdentity }
    return crop.options
  }

  package func setAuthoringOptions(_ ref: PhotoRef, options: PortraitAnalysisOptions, intent: DrawingLibraryCommitIntent = .init()) async throws {
    try await Self.writeCrop(ref, options: options, intent: intent, in: library)
  }

  private static func writeCrop(_ ref: PhotoRef, options: PortraitAnalysisOptions, intent: DrawingLibraryCommitIntent, in library: isolated DrawingLibrary) throws {
    try library.open()
    let revision = try library.recordRevision()
    guard try readCrop(ref, in: library) != options else { return }
    let row = try Crop(photo: ref, options: options).record()
    try library.commitRecords([row], intent: intent, ifUnchanged: revision)
  }

  private static func title(_ value: String) throws -> String {
    let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, title.utf8.count <= 1024 else {
      throw StudioPhotoError.invalid("A photograph needs a name of at most 1024 bytes.")
    }
    return title
  }

  @discardableResult package func addPhoto(data: Data, title: String, intent: UUID = UUID()) async throws -> PhotoRef {
    try await acquire([.init(occurrence: .imported(intent), data: data, title: title)])[0]
  }

  /// Only a newly issued live capture ID can bypass unknown historical coverage.
  @discardableResult package func addCapturedPhoto(_ photo: PortraitPhoto, title: String, fresh: Bool = false) async throws -> PhotoRef {
    let facts = try StudioCaptureProvenance(photo: photo).validatedBytes()
    let item = Item(occurrence: .captured(photo.id), data: photo.data, title: title,
      session: "capture:" + photo.captureSessionID.uuidString, facts: .hash(facts),
      capturedAt: photo.capturedAt, camera: facts)
    return try await acquire([item], requiresCoverage: !fresh)[0]
  }

  @discardableResult package func importPhotoCollection(_ collection: StudioPhotoCollection) async throws -> [PhotoRef] {
    let items = try collection.manifest.entries.map { entry -> Item in
      guard let bytes = collection.images[entry.id] else { throw DrawingLibraryError.invalidIdentity }
      return try Item(occurrence: .entry(collection.manifest.id, entry.id), data: bytes, title: entry.title,
        session: entry.sessionID, facts: entry.facts)
    }
    return try await acquire(items, requiresCoverage: true, manifest: collection.manifestData)
  }

  private struct Item {
    let occurrence: StudioPhotoOccurrence
    let data: Data
    let title: String
    var session: String? = nil
    var facts: ExchangeDigest? = nil
    var capturedAt: Date? = nil
    var camera: Data? = nil

    func photo(issuer: UUID, id: UUID) throws -> FrozenPhotoRecord {
      let image = try PortraitDrawingImages.sourceAsset(data)
      let formatter = ISO8601DateFormatter()
      let acquired: DrawingImageDatedFact = try capturedAt.map {
        .known(try ExchangeTimestamp(wallTime: formatter.string(from: $0)), provenance: "owning-camera-capture")
      } ?? .unknown(provenance: "import-has-no-acquisition-time")
      return try DrawingImageRecords.photo(identity: .init(issuer: issuer, revision: id), original: image.asset,
        width: image.width, height: image.height, acquired: acquired,
        imported: .known(ExchangeTimestamp(wallTime: formatter.string(from: Date())), provenance: "studio-source-import"),
        captureFactsJSON: camera)
    }
  }

  private func acquire(_ items: [Item], requiresCoverage: Bool = false, manifest: Data? = nil) async throws -> [PhotoRef] {
    // Recover an earlier uncertain publication before deciding an ID is unused.
    try await library.open()
    let basis = try await library.recordRevision()
    var records = [DrawingLibraryRecord](), metadata = [DrawingLibraryPhotoMetadataUpdate]()
    var photos = [DrawingLibraryRetainedClosure](), result = [PhotoRef]()
    let manifestAsset = try manifest.map { try ExchangeAsset(bytes: $0, mediaType: "application/json", encoding: "utf8-json") }
    var needsIndex = requiresCoverage && !basis.isFresh
    for item in items {
      try Task.checkCancellation()
      let key = try StudioPhotoReceipt.key(item.occurrence)
      if let existing = try await library.record(key) {
        let prior = try JSONDecoder().decode(StudioPhotoReceipt.self, from: existing.payload)
        guard prior.occurrence == item.occurrence, prior.original == .hash(item.data), prior.facts == item.facts,
          try prior.record() == existing, try await Self.original(library.photo(prior.photo)) == item.data else {
          throw StudioPhotoError.conflictingAcquisition
        }
        result.append(prior.photo)
        continue
      }
      if needsIndex {
        guard try await hasAcquisitionIndex(basis) else { throw StudioPhotoError.needsAcquisitionIndex }
        needsIndex = false
      }
      let photo = try item.photo(issuer: basis.identity, id: key.id)
      photos.append(.init(photo: photo))
      records.append(try StudioPhotoReceipt(occurrence: item.occurrence, photo: photo.reference,
        original: photo.record.original.object, facts: item.facts, manifest: manifestAsset?.object).record())
      metadata.append(try .init(reference: photo.reference, patch: .init(title: .set(Self.title(item.title)), sessionID: .set(item.session))))
      result.append(photo.reference)
    }
    if !records.isEmpty {
      var assets = photos.flatMap(\.assets)
      if let manifest, let manifestAsset { assets.append(.init(descriptor: .init(asset: manifestAsset), bytes: manifest)) }
      let closure = DrawingLibraryRetainedClosure(assets: assets, records: photos.flatMap(\.records))
      try Task.checkCancellation()
      try await library.commitRecords(records, closure: closure, photoMetadata: metadata,
        immutableKinds: [StudioPhotoReceipt.kind], ifUnchanged: basis)
    }
    return result
  }
}
