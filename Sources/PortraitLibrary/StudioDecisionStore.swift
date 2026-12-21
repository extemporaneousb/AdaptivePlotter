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
  private let actor: StudioDecision.Actor
  private let origin: StudioDecision.Origin
  private let trial: UUID?

  package init(library: DrawingLibrary, actor: StudioDecision.Actor = .human,
    origin: StudioDecision.Origin = .operatorInput, trial: UUID? = nil) {
    self.library = library
    self.actor = actor
    self.origin = origin
    self.trial = trial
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

  private static func basis(_ round: UUID, photo: PhotoRef, pool: ExchangeDigest,
    library: isolated DrawingLibrary) throws -> StudioDecision.Basis {
    guard let manifest = try library.record(.init(kind: StudioPopulationStore.populationKind, id: round),
      maximumPayloadBytes: 16 << 20), manifest.photos == [photo], manifest.assets.first == pool,
      let prefix = try library.record(.init(kind: StudioPopulationStore.reviewKind, id: round),
        maximumPayloadBytes: 16 << 20), prefix.photos == [photo], prefix.assets == [pool] else {
      throw StudioDecisionError.invalidProof
    }
    return .init(round: round, pool: pool, manifest: .hash(manifest.payload), prefix: .hash(prefix.payload))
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

  package func history(for photo: PhotoRef, verifying: Bool = false, trial: UUID? = nil) async throws -> StudioDecisionHistory {
    guard verifying else { return try await Self.read(photo, library: library) }
    let revision = try await library.recordRevision()
    let curation = try await library.photoMetadataRevision()
    var result = try await Self.read(photo, library: library)
    let excluded = try await library.photoMetadata(photo).excluded
    try await result.verify(in: library, excluded: excluded, trial: trial)
    guard try await library.photoMetadataRevision() == curation,
      try await library.recordRevision() == revision else { throw StudioDecisionError.stalePredecessor }
    return result
  }

  private func purpose(_ proof: StudioPresentation) -> StudioDecision.Purpose {
    if proof.purpose == .diagnostic { return .diagnostic }
    return trial.map(StudioDecision.Purpose.trial) ?? .ordinary
  }

  package func predecessor(for pair: StudioComparison) async throws -> UUID? {
    let proof = pair.presentation
    guard pair.library === library, proof.purpose != .privateOnly else { throw StudioDecisionError.invalidProof }
    guard proof.purpose != .diagnostic else { return nil }
    let key = try StudioDecision.relation(proof, actor: actor, origin: origin, purpose: purpose(proof))
    return try await Self.read(proof.context.photo, library: library).latest[key]
  }

  package func record(pair: StudioComparison, exposure: StudioPresentation.Exposure,
    vote: PopulationVote, predecessor: UUID?, id: UUID, signal: StudioDecision.Signal = .answer,
    admit: @Sendable () -> Bool = { true }) async throws -> StudioDecision {
    guard pair.library === library else { throw StudioDecisionError.invalidProof }
    return try await write(pair.presentation, exposure: exposure, vote: vote, predecessor: predecessor,
      id: id, signal: signal, admit: admit, library: library)
  }

  private func write(_ proof: StudioPresentation, exposure: StudioPresentation.Exposure, vote: PopulationVote,
    predecessor: UUID?, id: UUID, signal: StudioDecision.Signal, admit: @Sendable () -> Bool,
    library: isolated DrawingLibrary) throws -> StudioDecision {
    try library.open()
    let photo = proof.context.photo
    var history = try Self.read(photo, library: library)
    if let prior = history.events.first(where: { $0.id == id }) {
      guard prior.presentation == proof, prior.exposure == exposure, prior.vote == vote, prior.signal == signal,
        prior.actor == actor, prior.origin == origin, prior.purpose == purpose(proof), prior.predecessor == predecessor
      else { throw StudioDecisionError.reusedID }
      return prior
    }
    guard try library.record(.init(kind: Self.kind, id: id), maximumPayloadBytes: Self.rowLimit) == nil else {
      throw StudioDecisionError.reusedID
    }
    do { try proof.validate(exposure: exposure, epoch: proof.epoch) }
    catch { throw StudioDecisionError.invalidProof }
    var basis: StudioDecision.Basis?
    for candidate in proof.candidates {
      switch candidate.source {
      case .member(let round, _, let pool, _):
        if let basis {
          guard basis.round == round, basis.pool == pool else { throw StudioDecisionError.invalidProof }
        } else { basis = try Self.basis(round, photo: photo, pool: pool, library: library) }
      case .saved(let ref):
        do {
          let authorization = try StudioArtistProof.approval(ref, in: library)
          guard authorization.attempt == candidate.attempt, authorization.context == proof.context
          else { throw StudioDecisionError.invalidProof }
        } catch { throw StudioDecisionError.invalidProof }
      case .flow: break
      }
    }
    let event = StudioDecision(version: 1, photo: photo, purpose: purpose(proof), actor: actor, origin: origin,
      signal: signal, question: proof.rubric, basis: basis, presentation: proof, exposure: exposure,
      response: .init(vote, proof.candidates.map(\.id), id: id), predecessor: predecessor, rejection: nil,
      order: history.events.count + 1, previous: history.digest)
    if let basis, event.ordinary, event.signal == .answer, event.vote != .clear,
      let row = try library.record(.init(kind: StudioPopulationStore.reviewKind, id: basis.round),
        maximumPayloadBytes: 16 << 20) {
      let prefix = try StudioPopulationStore.decodeReview(row)
      let actions = history.events.filter { $0.basis == basis && $0.rosterEvent &&
        ($0.presentation == nil || ($0.vote != .clear && history.reasons[$0.id] != .superseded)) }
      let roster = Self.roster(actions.map(\.response), inheritedKills: Array(prefix.killed))
      guard !event.targets.contains(where: { roster.labels[$0] == .reject }) else {
        throw StudioDecisionError.stalePredecessor
      }
    }
    let records = try Self.add([event], to: &history)
    try Task.checkCancellation()
    guard admit() else { throw CancellationError() }
    try library.commitRecords(records, intent: .init(id: id), immutableKinds: [Self.kind])
    return event
  }

  private static func add(_ events: [StudioDecision], to history: inout StudioDecisionHistory) throws -> [DrawingLibraryRecord] {
    guard let last = events.last, history.events.count + events.count <= countLimit else {
      throw StudioDecisionError.damagedHistory
    }
    var rows = [DrawingLibraryRecord]()
    for event in events {
      let item = try row(event)
      guard item.payload.count <= byteLimit - history.byteCount else { throw StudioDecisionError.damagedHistory }
      try history.append(event, digest: .hash(item.payload), bytes: item.payload.count)
      rows.append(item)
    }
    rows.append(try head(last, digest: last.digest))
    return rows
  }

  /// Called in the same isolated turn as the checked Save or roster transaction.
  static func stage(_ events: [PopulationDecision], in record: PopulationRecord,
    library: isolated DrawingLibrary, panel: Bool = false) throws -> [DrawingLibraryRecord] {
    let photo = record.summary.photo
    let basis = try basis(record.summary.id, photo: photo, pool: record.poolDigest, library: library)
    var history = try read(photo, library: library)
    let existing = history.events.filter { event in events.contains { $0.id == event.id } }
    if !existing.isEmpty {
      guard existing.map(\.response) == events, existing.allSatisfy({ $0.basis == basis && $0.presentation == nil && ($0.signal == .panel) == panel })
      else { throw StudioDecisionError.reusedID }
      if panel, let first = existing.first, let last = existing.last {
        let records = try existing.map(row) + [head(last, digest: last.digest)]
        guard try library.committedRecords(records, intent: first.id) else { throw StudioDecisionError.reusedID }
      }
      return []
    }
    var staged = [StudioDecision]()
    var previous = history.digest
    for item in events {
      guard try library.record(.init(kind: kind, id: item.id), maximumPayloadBytes: rowLimit) == nil else {
        throw StudioDecisionError.reusedID
      }
      let last = history.events.last { $0.basis == basis && $0.presentation == nil &&
        $0.vote != .save && $0.vote != .skip && Set($0.targets) == Set(item.targets) }
      let predecessor = item.vote == .save || item.vote == .skip ? nil : last?.id
      if let predecessor, !record.review.events.contains(where: { $0.id == predecessor }) {
        throw StudioDecisionError.stalePredecessor
      }
      let event = StudioDecision(version: 1, photo: photo, purpose: .ordinary, actor: .human, origin: .operatorInput,
        signal: item.vote == .save ? .save : panel ? .panel : .answer,
        question: item.targets.count == 2 ? "population-unverified/1" : "population-roster/1",
        basis: basis, presentation: nil, exposure: nil, response: item, predecessor: predecessor,
        rejection: item.undoKill == true ? item.targets.first.flatMap { record.review.rejectionSource(for: $0) } : nil,
        order: history.events.count + staged.count + 1, previous: previous)
      previous = try event.digest
      staged.append(event)
    }
    return try add(staged, to: &history)
  }

  static func project(_ review: PopulationReview, in record: PopulationRecord,
    library: isolated DrawingLibrary) throws -> PopulationReview {
    let actions = try projection(review, photo: record.summary.photo, pool: record.poolDigest, library: library)
    var result = review
    for action in actions { try result.apply(action, in: record.search) }
    return result
  }

  static func birthParent(_ summary: PopulationSummary, pool: ExchangeDigest,
    library: isolated DrawingLibrary) throws -> PopulationReview {
    guard let row = try library.record(.init(kind: StudioPopulationStore.reviewKind, id: summary.id),
      maximumPayloadBytes: 16 << 20), row.photos == [summary.photo], row.assets == [pool],
      let source = try library.record(.init(kind: StudioPopulationStore.populationKind, id: summary.id),
        maximumPayloadBytes: 16 << 20) else { throw StudioDecisionError.damagedHistory }
    let manifest = try StudioPopulationStore.manifest(source)
    guard manifest.summary == summary, manifest.pool == pool,
      manifest.review == nil || manifest.review == .hash(row.payload) else { throw StudioDecisionError.damagedHistory }
    let review = try StudioPopulationStore.decodeReview(row)
    let actions = try projection(review, photo: summary.photo, pool: pool, library: library)
    return review.projectForBirth(actions)
  }

  private static func projection(_ review: PopulationReview, photo: PhotoRef, pool: ExchangeDigest,
    library: isolated DrawingLibrary) throws -> [PopulationDecision] {
    let history = try read(photo, library: library)
    let rows = history.events.filter { $0.round == review.round && $0.rosterEvent }
    guard !rows.isEmpty else { return [] }
    let basis = try basis(review.round, photo: photo, pool: pool, library: library)
    var actions = [PopulationDecision]()
    // Validate each Undo against the rejection at the instant of the action.
    // A later correction may have retracted Neither for both members.
    var rejected = review.killed
    var sources = [UUID: UUID]()
    for id in rejected { sources[id] = review.rejectionSource(for: id) }
    for event in rows {
      guard event.basis == basis else { throw StudioDecisionError.damagedHistory }
      if event.response.undoKill == true {
        guard let id = event.targets.first, rejected.contains(id), event.rejection == sources[id] else {
          throw StudioDecisionError.damagedHistory
        }
      }
      switch event.vote {
      case .reject, .neither:
        for id in event.targets { rejected.insert(id); sources[id] = event.id }
      case .clear, .parent:
        // Clearing a comparison can only cancel a rejection from that
        // comparison. A later direct Kill keeps its own Undo receipt.
        for id in event.targets where event.presentation == nil || sources[id] == event.predecessor {
          rejected.remove(id)
          sources[id] = nil
        }
      case .both, .preferFirst, .preferSecond, .skip, .save: break
      }
      if event.presentation != nil && (event.vote == .clear || history.reasons[event.id] == .superseded) { continue }
      actions.append(event.response)
    }
    return actions
  }
}

extension StudioDecisionStore {
  static func seenPairs(for photo: PhotoRef, in library: isolated DrawingLibrary) throws -> Set<Set<UUID>> {
    try read(photo, library: library).seenPairs
  }

  /// Legacy prefixes keep their stored order. Undo restores the last state
  /// before this member's rejection, without retracting unrelated judgments.
  static func roster(_ events: [PopulationDecision], inheritedKills: [UUID])
    -> (labels: [UUID: PopulationVote], judged: Set<UUID>, preferences: [(winner: UUID, loser: UUID)]) {
    var labels = [UUID: PopulationVote](), previous = [UUID: PopulationVote]()
    var relations = [Set<UUID>: (index: Int, winner: UUID, loser: UUID)]()
    for id in inheritedKills { labels[id] = .reject }
    for (index, event) in events.enumerated() {
      let ids = event.targets
      guard let first = ids.first else { continue }
      switch event.vote {
      case .save, .skip: continue
      case .clear:
        if event.undoKill == true {
          if labels[first] == .reject { labels[first] = previous.removeValue(forKey: first) }
        } else {
          labels[first] = nil
          previous[first] = nil
          relations = relations.filter { !$0.key.contains(first) }
        }
      case .reject, .neither:
        for id in ids {
          if labels[id] != .reject { previous[id] = labels[id] }
          labels[id] = .reject
        }
        if event.vote == .neither { relations[Set(ids)] = nil }
      case .parent, .both:
        for id in ids where event.vote == .parent || labels[id] != .reject { labels[id] = .parent }
        if event.vote == .both { relations[Set(ids)] = nil }
      case .preferFirst, .preferSecond:
        guard ids.count == 2 else { continue }
        let winner = ids[event.vote == .preferFirst ? 0 : 1]
        let loser = ids[event.vote == .preferFirst ? 1 : 0]
        relations[Set(ids)] = (index, winner, loser)
        if labels[winner] != .reject { labels[winner] = .parent }
        if labels[loser] != .reject { labels[loser] = nil }
      }
    }
    var judged = Set(labels.keys)
    let preferences = relations.values.sorted { $0.index < $1.index }.map { item in
      judged.insert(item.winner)
      judged.insert(item.loser)
      return (winner: item.winner, loser: item.loser)
    }
    return (labels, judged, preferences)
  }
}
