import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
import DrawingLibrary

extension FlowPortfolioStore {
  static func validatedSourceAsset(_ bytes: Data) throws -> PortraitDrawingImages.Encoded {
    do { return try PortraitDrawingImages.sourceAsset(bytes) }
    catch let error as DrawingExchangeError {
      switch error {
      case .malformed(let reason), .limit(let reason): throw FlowPortfolioError.invalid(reason)
      default: throw FlowPortfolioError.invalid("The PNG or JPEG source metadata is invalid.")
      }
    }
  }

  @discardableResult package func addSource(data: Data, title: String, mediaType: String = "image/png", selecting: Bool = true) async throws -> FlowPortfolioSource {
    try requireArtifactMutationAdmission()
    defer { trimTransientCaches() }
    let asset = try Self.validatedSourceAsset(data)
    guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 1024 else {
      throw FlowPortfolioError.invalid("Name the imported photograph.")
    }
    let blob = try storage.retain(data, mediaType: asset.mediaType)
    var source = FlowPortfolioSource(id: UUID(), createdAt: Date(), title: title,
      image: blob, subjectID: nil, sessionID: nil)
    try attachPhoto(to: &source, data: data)
    var next = state; next.sources.append(source)
    if selecting { next.selectedSourceID = source.id
      next.currentRoundID = nil; next.currentCandidateID = nil; next.currentPruneRevisionID = nil
    }
    try await commit(next)
    return source
  }

  /// Adopt the existing Photo occurrence and its neutral metadata.
  @discardableResult package func adoptExistingPhoto(_ reference: PhotoRef, selecting: Bool = true) async throws -> FlowPortfolioSource {
    if selecting { selectionOwner = UUID() }
    try requireArtifactMutationAdmission()
    if let existing = state.sources.first(where: { $0.photo == reference }) {
      if selecting { try await selectSource(existing.id) }
      return existing
    }
    // A stale bookmark is a failed read, before any source has been admitted.
    // Only failures of the subsequent mutation can require autosave replay.
    let photo: FrozenPhotoRecord
    do { photo = try await storage.library.photo(reference) }
    catch DrawingLibraryError.unavailable(let reason), DrawingLibraryError.unsupportedFeature(let reason) {
      throw FlowPortfolioError.invalid("This photo cannot be opened. " + reason)
    } catch DrawingExchangeError.digestMismatch {
      throw FlowPortfolioError.invalid("This photo no longer matches the saved reference.")
    }
    guard ["image/png", "image/jpeg"].contains(photo.record.original.mediaType),
      let original = photo.assets.first(where: { $0.descriptor.asset == photo.record.original }) else {
      throw FlowPortfolioError.invalid("This source can be inspected and exported, but authoring requires a supported PNG or JPEG photograph.")
    }
    let encoded = try Self.validatedSourceAsset(original.bytes)
    guard encoded.asset.descriptor.asset == photo.record.original,
      encoded.width == photo.record.width,
      encoded.height == photo.record.height else { throw DrawingExchangeError.mismatchedParent }
    let metadata = try await storage.library.photoMetadata(reference)
    // Actor reentrancy during exact loading must not create a second navigation
    // occurrence for an already-adopted Photo.
    if let existing = state.sources.first(where: { $0.photo == reference }) {
      if selecting { try await selectSource(existing.id) }
      return existing
    }
    let blob = FlowPortfolioBlob(sha256: photo.record.original.object.description,
      byteCount: original.bytes.count, mediaType: photo.record.original.mediaType)
    let createdAt: Date
    switch photo.acquired ?? photo.imported {
    case .known(let timestamp, _):
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      let fractional = timestamp.wallTime.flatMap { formatter.date(from: $0) }
      formatter.formatOptions = [.withInternetDateTime]
      createdAt = fractional ?? timestamp.wallTime.flatMap { formatter.date(from: $0) } ?? Date()
    default: createdAt = Date()
    }
    var source = FlowPortfolioSource(id: UUID(), createdAt: createdAt, title: metadata.title ?? "Photo",
      image: blob, subjectID: metadata.subjectID, sessionID: metadata.sessionID)
    source.photo = reference; source.excluded = metadata.excluded
    sourcePhotoRecords[source.id] = photo; publishedPhotoIDs.insert(source.id)
    storage.markPublished([blob])
    var next = state; next.sources.append(source)
    if selecting { next.selectedSourceID = source.id
      next.currentRoundID = nil; next.currentCandidateID = nil; next.currentPruneRevisionID = nil
    }
    try await commit(next)
    return source
  }

  package func selectSource(_ id: UUID) async throws {
    selectionOwner = UUID()
    _ = try source(id)
    var next = state; next.selectedSourceID = id
    let options = next.sources.first(where: { $0.id == id })?.authoringOptions
    next.currentRoundID = next.rounds.last(where: { $0.sourceID == id && (options == nil || $0.analysisOptions == options) })?.id
    next.currentCandidateID = next.choices.last(where: { $0.roundID == next.currentRoundID })?.candidateID
    next.currentPruneRevisionID = next.currentCandidateID.flatMap { next.latestPrune(candidateID: $0)?.id }
    try await commit(next)
  }

  package func setSourceGroups(sourceID: UUID, subjectID: String?, sessionID: String?, excluded: Bool? = nil) async throws {
    _ = try source(sourceID)
    func normalized(_ value: String?) throws -> String? {
      guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
      guard value.utf8.count <= 256 else { throw FlowPortfolioError.invalid("Group identity is too long.") }
      return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let subject = try normalized(subjectID), session = try normalized(sessionID)
    var next = state
    let index = next.sources.firstIndex { $0.id == sourceID }!
    next.sources[index].subjectID = subject; next.sources[index].sessionID = session
    if let excluded { next.sources[index].excluded = excluded }
    guard let ref = next.sources[index].photo else { throw FlowPortfolioError.unavailable("Photo reference is unavailable.") }
    try await commit(next, photoMetadata: [.init(reference: ref, patch: .init(subjectID: .set(subject), sessionID: .set(session), excluded: excluded))])
  }

  package func setSourceExcluded(sourceID: UUID, excluded: Bool) async throws {
    _ = try source(sourceID); var next = state
    next.sources[next.sources.firstIndex { $0.id == sourceID }!].excluded = excluded
    guard let ref = next.sources.first(where: { $0.id == sourceID })?.photo else { throw FlowPortfolioError.unavailable("Photo reference is unavailable.") }
    try await commit(next, photoMetadata: [.init(reference: ref, patch: .init(excluded: excluded))])
  }

  package func setAuthoringOptions(sourceID: UUID, options: PortraitAnalysisOptions) async throws {
    selectionOwner = UUID()
    _ = try source(sourceID)
    var next = state
    next.sources[next.sources.firstIndex { $0.id == sourceID }!].authoringOptions = options
    // A changed region is a new input, never an implicit refinement of old pixels.
    next.currentRoundID = nil; next.currentCandidateID = nil; next.currentPruneRevisionID = nil
    try await commit(next)
  }
}
