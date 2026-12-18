import Foundation
import DrawingLibrary
import PlotterModel
import PortraitArtists
import PortraitCore

/// The format has a single session. Its domain rows have no archive foreign key,
/// so a second session makes even an explicitly named candidate ambiguous.
package struct StudioFlowArchive: Sendable {
  let library: DrawingLibrary
  package init(library: DrawingLibrary) { self.library = library }

  package struct Page: Sendable {
    package let entries: [FlowPortfolioCandidate]
    package let next: DrawingLibraryRecordCursor?
  }

  package struct Selection: Sendable {
    package let archive: UUID
    package let candidate: FlowPortfolioCandidate
    package let source: FlowPortfolioSource
    package let photo: PhotoRef
    package let data: Data
    /// The immutable original. The displayed membership must apply removedIndices.
    package let drawing: Drawing
    package let head: FlowPortfolioPruneRevision?
    package let saved: DrawingRef?
    package var removedIndices: [Int] { head?.removedIndices ?? [] }
    package var canRecover: Bool { removedIndices.count < candidate.strokeCount }
    let input: FrozenImageInputRecord?
    let basis: DrawingLibraryRevision
    let fingerprint: ExchangeDigest
  }

  static func kind(_ name: String) -> String { "adaptiveplotter.flow-" + name + "/2" }

  static func decode<T: Codable & Identifiable>(_ type: T.Type, _ row: DrawingLibraryRecord) throws
    -> FlowLibraryEntity<T> where T.ID == UUID {
    try Task.checkCancellation()
    _ = try ExchangeJSON.validate(row.payload)
    let entity = try JSONDecoder().decode(FlowLibraryEntity<T>.self, from: row.payload)
    guard entity.profile == row.kind, entity.value.id == row.id, entity.ordinal >= 0, row.inputs.isEmpty else {
      throw FlowPortfolioError.invalid("Archive row identity or ordering is invalid.")
    }
    return entity
  }

  func row(_ name: String, _ id: UUID) async throws -> DrawingLibraryRecord {
    try Task.checkCancellation()
    guard let value = try await library.record(.init(kind: Self.kind(name), id: id), maximumPayloadBytes: 1 << 20)
    else { throw FlowPortfolioError.unavailable("Missing archive \(name) \(id).") }
    return value
  }

  private func session(_ id: UUID? = nil) async throws -> FlowPortfolioSession? {
    try Task.checkCancellation()
    let page = try await library.records(kind: Self.kind("session"), limit: 2)
    guard let row = page.entries.first else { return nil }
    let entity = try Self.decode(FlowPortfolioSession.self, row)
    guard page.entries.count == 1, page.next == nil, entity.ordinal == 0, entity.value.profile == row.kind,
      entity.value.revision >= 0, row.photos.isEmpty, row.drawings.isEmpty, row.assets.isEmpty,
      id == nil || id == row.id else { throw FlowPortfolioError.invalid("Missing or ambiguous Flow archive.") }
    return entity.value
  }

  package func archiveID() async throws -> UUID? { try await session()?.id }

  package func candidates(in archive: UUID, after: DrawingLibraryRecordCursor? = nil) async throws -> Page {
    let basis = try await library.recordRevision()
    guard try await session(archive) != nil else { throw FlowPortfolioError.unavailable("No Flow archive.") }
    let page = try await library.records(kind: Self.kind("candidate"), limit: 50, after: after, maximumPayloadBytes: 1 << 20)
    let entries = try page.entries.map(Self.candidate)
    guard try await library.recordRevision() == basis else { throw DrawingLibraryError.staleSelection }
    return .init(entries: entries, next: page.next)
  }

  static func candidate(_ row: DrawingLibraryRecord) throws -> FlowPortfolioCandidate {
    let value = try decode(FlowPortfolioCandidate.self, row).value
    guard row.photos.isEmpty, row.drawings == value.drawing.map({ [$0] }) ?? [],
      (1...DrawingArtifactLimits.maximumStrokes).contains(value.strokeCount), (0..<24).contains(value.slot),
      value.title.map({ !$0.isEmpty && $0.utf8.count <= 1024 }) ?? true,
      value.recipe.values.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
      throw FlowPortfolioError.invalid("Invalid candidate identity or request.")
    }
    _ = try ExchangeDigest(value.programHash)
    try validate(value.raster)
    try validate(value.preview)
    var assets: [ExchangeDigest] = []
    if let manifest = value.authoringClosure {
      try validate(manifest)
      guard manifest.mediaType == "application/json", manifest.byteCount <= 128 << 10 else {
        throw FlowPortfolioError.invalid("Invalid authoring history manifest.")
      }
    }
    if let location = value.authoringClosureLocation {
      guard let manifest = value.authoringClosure, location.storage == "library-assets/1",
        (1...32).contains(location.parts.count) else { throw FlowPortfolioError.invalid("Invalid history location.") }
      let parts = [manifest] + location.parts
      try parts.forEach(validate)
      assets = try parts.map { try ExchangeDigest($0.sha256) }
      guard Set(assets).count == assets.count,
        parts.reduce(0, { $0 + $1.byteCount }) <= FlowAuthoringHistory.maximumRehydrationBytes else {
        throw FlowPortfolioError.invalid("Duplicate or oversized history parts.")
      }
    }
    guard row.assets == assets else { throw FlowPortfolioError.invalid("Candidate storage references changed.") }
    return value
  }

  static func validate(_ blob: FlowPortfolioBlob) throws {
    guard (1...128 * 1024 * 1024).contains(blob.byteCount), !blob.mediaType.isEmpty else {
      throw FlowPortfolioError.invalid("Invalid archived content reference.")
    }
    _ = try ExchangeDigest(blob.sha256)
  }

  package func inspect(archive: UUID, candidate id: UUID) async throws -> Selection {
    let basis = try await library.recordRevision()
    guard let session = try await session(archive) else { throw FlowPortfolioError.unavailable("No Flow archive.") }
    let candidateRow = try await row("candidate", id)
    let candidate = try Self.candidate(candidateRow)
    let sourceRow = try await row("source", candidate.sourceID)
    let source = try Self.decode(FlowPortfolioSource.self, sourceRow).value
    let roundRow = try await row("round", candidate.roundID)
    let round = try Self.decode(FlowPortfolioRound.self, roundRow).value
    let blobs = [source.image] + (source.importProvenance.map { [$0.manifest] } ?? [])
    try blobs.forEach(Self.validate)
    guard !source.title.isEmpty, source.title.utf8.count <= 1024,
      source.captureProvenance.map({ $0.imageSHA256 == source.image.sha256 }) ?? true,
      let ref = source.photo, sourceRow.photos == [ref], sourceRow.drawings.isEmpty,
      sourceRow.assets == (try blobs.map { try ExchangeDigest($0.sha256) }),
      roundRow.photos.isEmpty, roundRow.assets.isEmpty, roundRow.drawings.isEmpty,
      round.sourceID == source.id, round.parentCandidateID == candidate.parentCandidateID,
      round.modelID == candidate.modelID, (1...24).contains(round.recipes.count),
      round.recipes.indices.contains(candidate.slot),
      round.recipes[candidate.slot] == candidate.recipe,
      round.candidateIDs.contains(id), Set(round.candidateIDs).count == round.candidateIDs.count else {
      throw FlowPortfolioError.invalid("Missing or inconsistent original source, round or recipe.")
    }
    if let current = session.currentRoundID, current != round.id {
      _ = try Self.decode(FlowPortfolioRound.self, await row("round", current))
    }
    if let current = session.selectedSourceID, current != source.id {
      _ = try Self.decode(FlowPortfolioSource.self, await row("source", current))
    }
    let photo = try await library.photo(ref)
    let data = try StudioPhotoStore.original(photo)
    guard photo.reference == ref, photo.record.original.object.description == source.image.sha256,
      photo.record.original.mediaType == source.image.mediaType, data.count == source.image.byteCount else {
      throw DrawingExchangeError.mismatchedParent
    }
    let material = try await original(candidate, archive: archive, source: source, round: round, photo: photo, data: data)
    let mask = try await pruning(session: session, selected: candidate, drawing: material.drawing)
    let fingerprint = try ExchangeDigest.hash(DrawingArtifactCoding.encoder().encode([
      ExchangeDigest.hash(sourceRow.payload), ExchangeDigest.hash(candidateRow.payload),
      ExchangeDigest.hash(roundRow.payload), mask.digest, material.drawing.producer.record
    ]))
    let selection = Selection(archive: archive, candidate: candidate, source: source, photo: ref, data: data,
      drawing: material.drawing, head: mask.head, saved: nil, input: material.input, basis: basis, fingerprint: fingerprint)
    let saved = try await verifiedSaved(selection)
    try Task.checkCancellation()
    guard try await library.recordRevision() == basis else { throw DrawingLibraryError.staleSelection }
    return Selection(archive: archive, candidate: candidate, source: source, photo: ref, data: data,
      drawing: material.drawing, head: mask.head, saved: saved, input: material.input, basis: basis, fingerprint: fingerprint)
  }
}
