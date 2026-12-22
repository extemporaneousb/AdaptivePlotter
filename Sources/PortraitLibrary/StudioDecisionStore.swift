import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore

/// The Library actor is the only admission point. A decision never waits for
/// a corpus mirror or requires any new Drawing or image variant.
package struct StudioDecisionStore: Sendable {
  static let kind = "studio.decision/1"
  private static let headKind = "studio.decision.head/1"
  private static let rowLimit = 128 << 10
  private static let countLimit = 32_768
  private static let byteLimit = 64 << 20
  private let library: DrawingLibrary

  package init(library: DrawingLibrary) {
    self.library = library
  }

  private struct Head: Codable {
    let id: UUID
    let order: Int
    let digest: ExchangeDigest
  }

  static func key(_ photo: PhotoRef) -> DrawingLibraryRecordKey {
    .init(kind: headKind, id: PortraitVectorizer.stableID("\(headKind)|\(photo.issuer)|\(photo.revision)|\(photo.digest)"))
  }

  private static func head(_ event: StudioDecision, digest: ExchangeDigest) throws -> DrawingLibraryRecord {
    let value = Head(id: event.id, order: event.order, digest: digest)
    return try .init(kind: headKind, id: key(event.photo).id, payload: DrawingArtifactCoding.encoder().encode(value),
      photos: [event.photo])
  }

  private static func row(_ event: StudioDecision) throws -> DrawingLibraryRecord {
    let saved: [DrawingRef] = event.presentation?.candidates.compactMap {
      if case .saved(let ref) = $0.source { return ref }; return nil
    } ?? []
    let bytes = try DrawingArtifactCoding.encoder().encode(event)
    guard bytes.count <= rowLimit / 2 else { throw StudioDecisionError.invalidProof }
    return .init(kind: kind, id: event.id, payload: bytes,
      drawings: event.drawing.map { [$0] } ?? saved, photos: [event.photo])
  }

  private static func read(_ photo: PhotoRef, library: isolated DrawingLibrary) throws -> StudioDecisionHistory {
    var cursor: DrawingLibraryRecordCursor?
    var ordered = [(StudioDecision, DrawingLibraryRecord)]()
    var bytes = 0
    repeat {
      try Task.checkCancellation()
      let page = try library.records(kind: kind, for: photo, limit: 64, after: cursor, maximumPayloadBytes: rowLimit)
      for row in page.entries {
        bytes += row.payload.count
        guard ordered.count < countLimit, bytes <= byteLimit else { throw StudioDecisionError.damagedHistory }
        let event = try JSONDecoder().decode(StudioDecision.self, from: row.payload)
        guard event.photo == photo, try Self.row(event) == row else { throw StudioDecisionError.damagedHistory }
        ordered.append((event, row))
      }
      cursor = page.next
    } while cursor != nil
    ordered.sort { $0.0.order < $1.0.order }
    var result = StudioDecisionHistory()
    var expected: DrawingLibraryRecord?
    for (event, row) in ordered {
      let digest = ExchangeDigest.hash(row.payload)
      try result.append(event, digest: digest, bytes: row.payload.count)
      if event.presentation != nil || event.id == ordered.last?.0.id {
        expected = try head(event, digest: digest)
        if event.presentation != nil, let expected,
          try !library.committedRecords([row, expected], intent: event.id) { throw StudioDecisionError.damagedHistory }
      }
    }
    guard try library.record(key(photo), maximumPayloadBytes: 4096) == expected else {
      throw StudioDecisionError.damagedHistory
    }
    return result
  }

  package func history(for photo: PhotoRef, verifying: Bool = false) async throws -> StudioDecisionHistory {
    guard verifying else { return try await Self.read(photo, library: library) }
    let revision = try await library.recordRevision()
    let curation = try await library.photoMetadataRevision()
    var result = try await Self.read(photo, library: library)
    let excluded = try await library.photoMetadata(photo).excluded
    try await result.verify(in: library, excluded: excluded)
    guard try await library.photoMetadataRevision() == curation,
      try await library.recordRevision() == revision else { throw StudioDecisionError.stalePredecessor }
    return result
  }

  private func purpose(_ proof: StudioPresentation) -> StudioDecision.Purpose {
    proof.purpose == .diagnostic ? .diagnostic : .ordinary
  }

  package func predecessor(for pair: StudioComparison) async throws -> UUID? {
    let proof = pair.presentation
    guard pair.library === library, proof.purpose != .privateOnly else { throw StudioDecisionError.invalidProof }
    guard proof.purpose != .diagnostic else { return nil }
    return try await previous(for: pair)?.id
  }

  package func previous(for pair: StudioComparison) async throws -> StudioDecision? {
    let proof = pair.presentation
    guard pair.library === library, proof.purpose == .ordinary else { throw StudioDecisionError.invalidProof }
    let key = try StudioDecision.relation(proof, actor: .human, origin: .operatorInput, purpose: purpose(proof))
    let history = try await Self.read(proof.context.photo, library: library)
    guard let id = history.latest[key] else { return nil }
    return history.events.last { $0.id == id }
  }

  package func record(pair: StudioComparison, exposure: StudioPresentation.Exposure,
    vote: StudioVote, predecessor: UUID?, id: UUID,
    admit: @Sendable () -> Bool = { true }) async throws -> StudioDecision {
    guard pair.library === library else { throw StudioDecisionError.invalidProof }
    return try await write(pair, exposure: exposure, vote: vote, predecessor: predecessor,
      id: id, admit: admit, library: library)
  }

  private func write(_ pair: StudioComparison, exposure: StudioPresentation.Exposure, vote: StudioVote,
    predecessor: UUID?, id: UUID, admit: @Sendable () -> Bool,
    library: isolated DrawingLibrary) throws -> StudioDecision {
    try library.open()
    let proof = pair.presentation
    let photo = proof.context.photo
    var history = try Self.read(photo, library: library)
    if let prior = history.events.first(where: { $0.id == id }) {
      guard prior.presentation == proof, prior.exposure == exposure, prior.vote == vote, prior.signal == .answer,
        prior.actor == .human, prior.origin == .operatorInput, prior.purpose == purpose(proof), prior.predecessor == predecessor
      else { throw StudioDecisionError.reusedID }
      return prior
    }
    guard try library.record(.init(kind: Self.kind, id: id), maximumPayloadBytes: Self.rowLimit) == nil else {
      throw StudioDecisionError.reusedID
    }
    do { try proof.validate(exposure: exposure, epoch: proof.epoch) }
    catch { throw StudioDecisionError.invalidProof }
    guard proof.rubric == StudioPresentation.questionRevision,
      [.preferFirst, .preferSecond, .tie, .neither, .skip, .clear].contains(vote)
    else { throw StudioDecisionError.invalidProof }
    try pair.validateForDecision(in: library)
    let event = StudioDecision(version: 1, photo: photo, purpose: purpose(proof), actor: .human, origin: .operatorInput,
      signal: .answer, question: proof.rubric, basis: nil, presentation: proof, exposure: exposure,
      response: .init(vote, proof.candidates.map(\.id), id: id), predecessor: predecessor, rejection: nil,
      order: history.events.count + 1, previous: history.digest)
    let row = try Self.row(event)
    guard history.events.count < Self.countLimit, row.payload.count <= Self.byteLimit - history.byteCount else {
      throw StudioDecisionError.damagedHistory
    }
    let digest = ExchangeDigest.hash(row.payload)
    try history.append(event, digest: digest, bytes: row.payload.count)
    let records = try [row, Self.head(event, digest: digest)]
    try Task.checkCancellation()
    guard admit() else { throw CancellationError() }
    try library.commitRecords(records, intent: .init(id: id), immutableKinds: [Self.kind])
    return event
  }
}
