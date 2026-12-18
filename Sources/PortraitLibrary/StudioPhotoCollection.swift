import Foundation
import PlotterModel
import PlotterRuntime
import PortraitArtists
import PortraitCore
import DrawingLibrary

/// Exact acquisition facts accompany the content-addressed image. A declared
/// capture session is neither an inferred subject nor an artistic preference.
package struct StudioCaptureProvenance: Codable, Equatable, Sendable {
  package let photoID: UUID
  package let label: String
  package let capturedAt: Date
  package let frameID: FrameID?
  package let captureNanoseconds: UInt64?
  package let pose: PortraitPose
  package let sourcePixelExtent: PortraitSourceCropExtent?
  package let captureSessionID: UUID
  package let selectionProvenance: PortraitCaptureSelectionProvenance?
  package let imageSHA256: String

  package init(photo: PortraitPhoto) {
    photoID = photo.id; label = photo.label; capturedAt = photo.capturedAt
    frameID = photo.frameID; captureNanoseconds = photo.captureNanoseconds; pose = photo.pose
    sourcePixelExtent = photo.sourcePixelExtent; captureSessionID = photo.captureSessionID
    selectionProvenance = photo.selectionProvenance
    imageSHA256 = DrawingArtifactCoding.sha256(photo.data)
  }
}

package struct StudioPhotoCollectionManifest: Codable, Equatable, Sendable {
  package let schemaVersion: Int
  package let id: String
  package let title: String
  package let entries: [StudioPhotoCollectionEntry]
}
package struct StudioPhotoCollectionEntry: Codable, Equatable, Sendable {
  package let id: String
  package let title: String
  package let filename: String
  package let sha256: String
  package let byteCount: Int
  /// A declared original acquisition session only; never inferred from pixels.
  package let sessionID: String?
  package let provenanceJSON: Data
}

/// A small self-contained source-only exchange. Loading performs no Library writes.
package struct StudioPhotoCollection: Sendable {
  package let manifest: StudioPhotoCollectionManifest
  package let manifestData: Data
  let images: [String: Data]

  private init(manifest: StudioPhotoCollectionManifest, manifestData: Data, images: [String: Data]) {
    self.manifest = manifest; self.manifestData = manifestData; self.images = images
  }

  package static func load(directory: URL) throws -> Self {
    let root = directory.resolvingSymlinksInPath().standardizedFileURL
    let manifestURL = root.appendingPathComponent("photo-collection.json").resolvingSymlinksInPath()
    guard manifestURL.deletingLastPathComponent().standardizedFileURL.path == root.path else {
      throw StudioPhotoError.invalid("Photo collection manifest escapes its directory.")
    }
    let metadata = try manifestURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    guard metadata.isRegularFile == true, (metadata.fileSize ?? 0) <= 4_000_000 else {
      throw StudioPhotoError.invalid("Photo collection manifest is missing or too large.")
    }
    let data = try Data(contentsOf: manifestURL)
    let manifest = try Self.validatedManifest(data)
    var images: [String: Data] = [:]
    for entry in manifest.entries {
      let url = root.appendingPathComponent(entry.filename).resolvingSymlinksInPath().standardizedFileURL
      guard url.path.hasPrefix(root.path + "/") else { throw StudioPhotoError.invalid("Photo collection asset escapes its directory.") }
      let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      guard info.isRegularFile == true, info.fileSize == entry.byteCount else { throw StudioPhotoError.invalid("Photo collection asset size differs from its manifest.") }
      let bytes = try Data(contentsOf: url)
      guard DrawingArtifactCoding.sha256(bytes) == entry.sha256 else { throw StudioPhotoError.invalid("Photo collection image hash differs from its manifest.") }
      _ = try PortraitDrawingImages.sourceAsset(bytes)
      images[entry.id] = bytes
    }
    return Self(manifest: manifest, manifestData: data, images: images)
  }

  static func validatedManifest(_ data: Data) throws -> StudioPhotoCollectionManifest {
    _ = try ExchangeJSON.validate(data, maximumBytes: 4_000_000)
    let manifest = try JSONDecoder().decode(StudioPhotoCollectionManifest.self, from: data)
    guard manifest.schemaVersion == 1, !manifest.id.isEmpty, manifest.id.utf8.count <= 256,
      !manifest.title.isEmpty, manifest.title.utf8.count <= 1024,
      (1...100).contains(manifest.entries.count),
      Set(manifest.entries.map(\.id)).count == manifest.entries.count else {
      throw StudioPhotoError.invalid("Photo collection identity or entries are invalid.")
    }
    var total = 0
    for entry in manifest.entries {
      guard !entry.id.isEmpty, entry.id.utf8.count <= 256, !entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        entry.title.utf8.count <= 1024, (try? ExchangeDigest(entry.sha256)) != nil,
        entry.filename == "images/" + entry.sha256 + ".asset", (1...64_000_000).contains(entry.byteCount),
        (entry.sessionID?.utf8.count ?? 0) <= 256, entry.provenanceJSON.count <= 256_000,
        (try? JSONSerialization.jsonObject(with: entry.provenanceJSON)) != nil else {
        throw StudioPhotoError.invalid("Photo collection entry has invalid provenance, identity or path.")
      }
      total += entry.byteCount
      guard total <= 256_000_000 else { throw StudioPhotoError.invalid("Photo collection exceeds 256 MB.") }
    }
    return manifest
  }
}
