import DrawingLibrary
import Foundation
import PortraitCore

/// Only the explicit upgrade command can walk retired source records. No
/// session, selection, drawing, ranking, checkpoint or model is needed.
private struct LegacyPhotoSource: Decodable {
  static let kind = "adaptiveplotter.flow-source/2"
  struct Blob: Decodable {
    let sha256: ExchangeDigest
    let byteCount: Int
    let mediaType: String
  }
  struct Import: Decodable {
    let collectionID: String
    let entryID: String
    let manifest: Blob
  }
  struct Source: Decodable {
    let id: UUID
    let photo: PhotoRef
    let image: Blob
    let captureProvenance: StudioCaptureProvenance?
    let importProvenance: Import?
  }
  let profile: String
  let ordinal: Int
  let value: Source

  func verify(_ row: DrawingLibraryRecord, in library: DrawingLibrary) async throws -> StudioPhotoReceipt? {
    let image = value.image, ref = value.photo
    let attachments = [image.sha256] + (value.importProvenance.map { [$0.manifest.sha256] } ?? [])
    guard profile == Self.kind, ordinal >= 0, value.id == row.id, row.photos == [ref], row.assets == attachments,
      row.drawings.isEmpty, row.inputs.isEmpty, value.captureProvenance == nil || value.importProvenance == nil else {
      throw DrawingLibraryError.invalidIdentity
    }
    let photo = try await library.photo(ref)
    let data = try StudioPhotoStore.original(photo)
    guard photo.record.original.object == image.sha256, image.byteCount == data.count,
      image.mediaType == photo.record.original.mediaType else { throw DrawingExchangeError.mismatchedParent }
    if let capture = value.captureProvenance {
      // Recovered Photos may have the old enclosing source in captureFacts.
      struct Recovered: Decodable { let captureProvenance: StudioCaptureProvenance }
      guard capture.imageSHA256 == image.sha256.description,
        let facts = photo.assets.first(where: { $0.descriptor.asset != photo.record.original })?.bytes,
        (try? JSONDecoder().decode(StudioCaptureProvenance.self, from: facts)) == capture ||
          (try? JSONDecoder().decode(Recovered.self, from: facts).captureProvenance) == capture else {
        throw StudioPhotoError.conflictingAcquisition
      }
      return try .init(occurrence: .captured(capture.photoID), photo: ref, original: image.sha256,
        facts: .hash(capture.validatedBytes()), manifest: nil)
    }
    if let source = value.importProvenance {
      let bytes = try await library.asset(source.manifest.sha256, maximumBytes: 4_000_000)
      let manifest = try StudioPhotoCollection.validatedManifest(bytes)
      guard source.manifest.mediaType == "application/json", source.manifest.byteCount == bytes.count,
        manifest.id == source.collectionID, let entry = manifest.entries.first(where: { $0.id == source.entryID }),
        entry.sha256 == image.sha256.description, entry.byteCount == image.byteCount else {
        throw StudioPhotoError.conflictingAcquisition
      }
      return try .init(occurrence: .entry(source.collectionID, source.entryID), photo: ref,
        original: image.sha256, facts: entry.facts, manifest: source.manifest.sha256)
    }
    return nil
  }
}

private struct PhotoInventory: Codable {
  struct Entry: Codable {
    let source: UUID
    let ordinal: Int
    let payload: ExchangeDigest
    let photo: PhotoRef
    let receipt: StudioPhotoReceipt?
  }
  let basis: DrawingLibraryRevision
  var sources = [Entry]()
  var after: DrawingLibraryRecordCursor?
  var complete = false

  mutating func readPage(_ library: DrawingLibrary, limit: Int) async throws {
    let page = try await library.records(kind: LegacyPhotoSource.kind, limit: limit, after: after,
      maximumPayloadBytes: 256 * 1024)
    for row in page.entries {
      try Task.checkCancellation()
      _ = try ExchangeJSON.validate(row.payload)
      let source = try JSONDecoder().decode(LegacyPhotoSource.self, from: row.payload)
      let receipt = try await source.verify(row, in: library)
      sources.append(.init(source: row.id, ordinal: source.ordinal, payload: .hash(row.payload),
        photo: source.value.photo, receipt: receipt))
    }
    guard try await library.recordRevision() == basis else { throw DrawingLibraryError.staleSelection }
    after = page.next
    complete = after == nil
    if complete {
      guard Set(sources.map(\.ordinal)) == Set(sources.indices) else { throw DrawingLibraryError.invalidIdentity }
      let receipts = sources.compactMap(\.receipt)
      guard Set(try receipts.map { try StudioPhotoReceipt.key($0.occurrence) }).count == receipts.count,
        Set(receipts.map(\.photo)).count == receipts.count else { throw StudioPhotoError.conflictingAcquisition }
      // The completion marker must be published with every receipt.
      guard receipts.count < 10_000 else { throw DrawingExchangeError.limit("Acquisition journal record count") }
    }
  }
}

private struct PhotoIndexFile: Codable {
  let profile: String
  let inventory: PhotoInventory
  let digest: ExchangeDigest

  init(_ inventory: PhotoInventory) throws {
    self.inventory = inventory
    profile = "adaptiveplotter.studio-acquisition-index/1"
    digest = try .hash(DrawingArtifactCoding.encoder().encode(inventory))
  }

  static func read(_ url: URL) throws -> Self {
    let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? .max) <= 32 * 1024 * 1024 else {
      throw DrawingLibraryError.invalidQuery
    }
    let bytes = try Data(contentsOf: url)
    let file = try JSONDecoder().decode(Self.self, from: bytes)
    let canonical = try Self(file.inventory)
    guard try DrawingArtifactCoding.encoder().encode(canonical) == bytes else {
      throw DrawingExchangeError.digestMismatch("Photo acquisition inventory")
    }
    return canonical
  }

  func bytes() throws -> Data {
    let bytes = try DrawingArtifactCoding.encoder().encode(self)
    guard bytes.count <= 32 * 1024 * 1024 else { throw DrawingExchangeError.limit("Photo acquisition inventory") }
    return bytes
  }
}

private struct PhotoIndexMarker: Codable {
  static let kind = "adaptiveplotter.studio-acquisition-coverage/1"
  let basis: DrawingLibraryRevision
  let digest: ExchangeDigest

  func record() throws -> DrawingLibraryRecord {
    try .init(kind: Self.kind, id: basis.identity, payload: DrawingArtifactCoding.encoder().encode(self))
  }
}

extension StudioPhotoStore {
  func hasAcquisitionIndex(_ basis: DrawingLibraryRevision) async throws -> Bool {
    guard let row = try await library.record(.init(kind: PhotoIndexMarker.kind, id: basis.identity)) else { return false }
    let marker = try JSONDecoder().decode(PhotoIndexMarker.self, from: row.payload)
    guard try marker.record() == row, marker.basis.identity == basis.identity,
      marker.basis.revision < basis.revision else { throw DrawingLibraryError.invalidIdentity }
    return true
  }

  /// Each complete page is resumable. No completion marker or receipt is written
  /// to the copy. Partial output is never accepted by the adoption command.
  package func exportAcquisitionIndex(to url: URL) async throws {
    try await exportAcquisitionIndex(to: url, pageSize: 64, didCheckpoint: {})
  }

  func exportAcquisitionIndex(to url: URL, pageSize: Int, didCheckpoint: @Sendable () throws -> Void) async throws {
    let files = FileManager.default
    let root = library.directoryURL.resolvingSymlinksInPath().standardizedFileURL.path
    guard url.isFileURL, !url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root + "/"),
      !files.fileExists(atPath: url.path) else { throw DrawingLibraryError.invalidQuery }
    let basis = try await library.recordRevision()
    let partial = url.appendingPathExtension("partial")
    var inventory = try files.fileExists(atPath: partial.path)
      ? PhotoIndexFile.read(partial).inventory : PhotoInventory(basis: basis)
    guard inventory.basis == basis else { throw DrawingLibraryError.staleSelection }
    while !inventory.complete {
      try await inventory.readPage(library, limit: pageSize)
      try PhotoIndexFile(inventory).bytes().write(to: partial, options: .atomic)
      try didCheckpoint()
      try Task.checkCancellation()
    }
    try files.moveItem(at: partial, to: url)
  }

  /// The digest protects file integrity. Only independently verifying the
  /// inventory against this Library authorizes the proposed occurrence links.
  package func adoptAcquisitionIndex(from url: URL) async throws {
    let file = try PhotoIndexFile.read(url)
    guard file.inventory.complete, file.inventory.after == nil else { throw DrawingLibraryError.invalidQuery }
    try await library.open()
    let basis = try await library.recordRevision()
    let marker = try PhotoIndexMarker(basis: file.inventory.basis, digest: file.digest).record()
    guard basis.identity == file.inventory.basis.identity else { throw DrawingLibraryError.invalidIdentity }
    if let applied = try await library.record(marker.key) {
      guard applied == marker else { throw DrawingLibraryError.staleSelection }
      return
    }
    guard file.inventory.basis == basis else { throw DrawingLibraryError.staleSelection }
    var current = PhotoInventory(basis: basis)
    while !current.complete { try await current.readPage(library, limit: 64) }
    guard try PhotoIndexFile(current).digest == file.digest else { throw DrawingLibraryError.staleSelection }
    var records = [marker]
    for receipt in current.sources.compactMap(\.receipt) {
      let row = try receipt.record()
      if let prior = try await library.record(row.key) {
        guard row == prior else { throw StudioPhotoError.conflictingAcquisition }
      } else { records.append(row) }
    }
    try Task.checkCancellation()
    try await library.commitRecords(records, immutableKinds: [StudioPhotoReceipt.kind, PhotoIndexMarker.kind], ifUnchanged: basis)
  }
}
