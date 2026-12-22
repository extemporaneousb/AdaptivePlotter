import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore
import PlotterModel

package enum StudioDecisionError: LocalizedError {
  case stalePredecessor, reusedID, invalidProof, damagedHistory
  package var errorDescription: String? {
    switch self {
    case .stalePredecessor: "This answer has changed. Reopen the comparison."
    case .reusedID: "That presentation or answer was already used."
    case .invalidProof: "The exact displayed question is unavailable for local recording."
    case .damagedHistory: "The stored decision sequence is incomplete or inconsistent."
    }
  }
}

package enum StudioVote: String, Codable, Sendable {
  case preferFirst, preferSecond, tie, neither, skip, clear
  // Kept for the original decision rows.
  case parent, reject, both, save

  fileprivate var targetCount: Int {
    switch self {
    case .parent, .reject, .clear, .save: 1
    case .preferFirst, .preferSecond, .both, .neither, .tie, .skip: 2
    }
  }
}

package struct StudioResponse: Codable, Equatable, Sendable {
  package let id: UUID
  package let date: Date
  package let vote: StudioVote
  package let targets: [UUID]
  // Historical actions could refer to a retained Drawing or undo an exclusion.
  let drawing: DrawingRef?
  let undoKill: Bool?

  init(_ vote: StudioVote, _ targets: [UUID], id: UUID) {
    self.id = id
    self.date = Date()
    self.vote = vote
    self.targets = targets
    self.drawing = nil
    self.undoKill = nil
  }

  func validateHistoricalAction() throws {
    guard vote != .tie, targets.count == vote.targetCount, Set(targets).count == targets.count,
      undoKill != true || vote == .clear, (vote == .save) == (drawing != nil) else {
      throw StudioDecisionError.damagedHistory
    }
  }
}

/// One immutable ballot. The original basis and response shape are retained
/// to read the existing per-photo hash chain without converting old records.
package struct StudioDecision: Codable, Equatable, Sendable, Identifiable {
  package enum Actor: String, Codable, Sendable { case human, agent, software }
  package enum Origin: String, Codable, Sendable { case operatorInput, fixture, agent, automatic, compiler, controller, ink }
  package enum Signal: String, Codable, Sendable { case answer, query, timeout, view, failure, resample, panel, save }
  package enum Purpose: Codable, Equatable, Sendable { case ordinary, diagnostic, trial(UUID) }

  struct Basis: Codable, Equatable, Sendable {
    let round: UUID
    let pool: ExchangeDigest
    let manifest: ExchangeDigest
    let prefix: ExchangeDigest
  }

  let version: Int
  package let photo: PhotoRef
  package let purpose: Purpose
  package let actor: Actor
  package let origin: Origin
  package let signal: Signal
  package let question: String
  let basis: Basis?
  package let presentation: StudioPresentation?
  package let exposure: StudioPresentation.Exposure?
  package let response: StudioResponse
  package let predecessor: UUID?
  package let rejection: UUID?
  package let order: Int
  let previous: ExchangeDigest?

  package var id: UUID { response.id }
  package var vote: StudioVote { response.vote }
  package var targets: [UUID] { response.targets }
  package var drawing: DrawingRef? { response.drawing }
  package var round: UUID? { basis?.round }
  package var digest: ExchangeDigest { get throws { .hash(try DrawingArtifactCoding.encoder().encode(self)) } }
  package var winner: UUID? {
    guard targets.count == 2 else { return nil }
    return vote == .preferFirst ? targets[0] : vote == .preferSecond ? targets[1] : nil
  }

  var ordinary: Bool { purpose == .ordinary && origin == .operatorInput && actor == .human }

  /// Swapping A and B changes the display, but addresses the same decision.
  struct Relation: Codable {
    let actor: Actor
    let origin: Origin
    let purpose: Purpose
    let question: String
    let scope: ExchangeDigest
    let occurrences: [String]

    var digest: ExchangeDigest { get throws { .hash(try DrawingArtifactCoding.encoder().encode(self)) } }
  }

  static func relation(_ proof: StudioPresentation, actor: Actor, origin: Origin, purpose: Purpose) throws -> ExchangeDigest {
    let keys = try zip(proof.candidates, proof.commitments).map { candidate, commitment -> String in
      switch candidate.source {
      case .member(_, let id, let pool, let marks): return "member|\(pool)|\(id)|\(marks)"
      case .saved(let ref) where candidate.receipt == nil: return "saved|\(ref.digest)"
      case .draft, .saved:
        guard let receipt = candidate.receipt else { throw StudioDecisionError.invalidProof }
        return "invocation|\(candidate.attempt)|\(receipt)|\(commitment.program)"
      case .flow(let revision): return "flow|\(revision)|\(candidate.attempt)|\(commitment.geometry)"
      }
    }
    return try Relation(actor: actor, origin: origin, purpose: purpose, question: proof.rubric,
      scope: proof.context.digest, occurrences: keys.sorted()).digest
  }

  var relation: ExchangeDigest? {
    get throws {
      guard vote != .save, vote != .skip, purpose != .diagnostic else { return nil }
      if let presentation {
        return try Self.relation(presentation, actor: actor, origin: origin, purpose: purpose)
      }
      guard let basis else { throw StudioDecisionError.damagedHistory }
      return try Relation(actor: actor, origin: origin, purpose: purpose, question: question,
        scope: basis.manifest, occurrences: targets.map(\.uuidString).sorted()).digest
    }
  }
}

/// Recover the active human choices in committed order. A draft ballot
/// authenticates what was shown, without keeping a second copy of its ink.
package struct StudioBallot: Identifiable, Sendable {
  package let id: UUID
  package let date: Date
  package let crop: ExchangeDigest
  package let a: String
  package let b: String
  package let attempts: [UUID]
  package let vote: StudioVote

  package var summary: String {
    switch vote {
    case .preferFirst: "Preferred \(a) over \(b)"
    case .preferSecond: "Preferred \(b) over \(a)"
    case .tie: "Tie between \(a) and \(b)"
    case .neither: "Rejected both \(a) and \(b)"
    case .both: "Accepted both \(a) and \(b)"
    case .clear, .skip, .parent, .reject, .save: "No preference recorded"
    }
  }

  fileprivate init?(_ event: StudioDecision) {
    guard let proof = event.presentation, proof.rubric == StudioPresentation.questionRevision else { return nil }
    func label(_ candidate: StudioPresentation.Candidate) -> String {
      if let identity = candidate.artist {
        return StudioArtists.artwork.first { $0.id == identity.artist && $0.revision == identity.revision }?.title
          ?? identity.artist
      }
      if case .flow = candidate.source { return "Native Flow" }
      return "Drawing \(candidate.id.uuidString.prefix(8))"
    }
    id = event.id
    date = event.response.date
    crop = proof.context.preparation
    attempts = proof.candidates.map(\.attempt)
    let first = label(proof.candidates[0]), second = label(proof.candidates[1])
    a = first == second ? "\(first) (\(attempts[0].uuidString.prefix(8)))" : first
    b = first == second ? "\(second) (\(attempts[1].uuidString.prefix(8)))" : second
    vote = event.vote
  }
}

/// A single fold supplies the current relation and ordered history.
package struct StudioDecisionHistory: Sendable {
  package enum Reason: String, Codable, Sendable {
    case eligible, unverified, witnessed, unavailable, excluded, superseded, inspection, diagnostic
    case nonOperator, notPreference, alias, timeout, view, failure, resample, skip, save, selection, clear
  }
  package private(set) var events = [StudioDecision]()
  package private(set) var reasons = [UUID: Reason]()
  package private(set) var digest: ExchangeDigest?
  private(set) var byteCount = 0
  private(set) var latest = [ExchangeDigest: UUID]()
  private var presentations = Set<UUID>()
  private var tickets = Set<UUID>()
  private var active = Set<UUID>()
  package var effective: [StudioDecision] { events.filter { $0.ordinary && active.contains($0.id) && $0.vote != .clear } }
  package var ballots: [StudioBallot] { effective.reversed().compactMap(StudioBallot.init) }
  package var eligible: [StudioDecision] { events.filter { reasons[$0.id] == .eligible } }

  mutating func append(_ event: StudioDecision, digest: ExchangeDigest, bytes: Int) throws {
    byteCount += bytes
    guard event.version == 1, event.order == events.count + 1, event.previous == self.digest,
      reasons[event.id] == nil else { throw StudioDecisionError.damagedHistory }
    if let proof = event.presentation {
      guard let exposure = event.exposure, proof.context.photo == event.photo, proof.rubric == event.question,
        proof.purpose != .privateOnly, (proof.purpose == .diagnostic) == (event.purpose == .diagnostic),
        event.targets == proof.candidates.map(\.id), event.drawing == nil, event.response.undoKill != true, event.rejection == nil,
        [.preferFirst, .preferSecond, .both, .neither, .tie, .skip, .clear].contains(event.vote),
        event.vote != .tie || proof.rubric == StudioPresentation.questionRevision,
        event.vote == .skip || event.signal == .answer || event.signal == .query,
        event.signal != .save, event.signal != .panel,
        !proof.aliases || event.vote == .skip else { throw StudioDecisionError.invalidProof }
      if event.signal == .query {
        guard case .trial = event.purpose else { throw StudioDecisionError.invalidProof }
      }
      try proof.validate(exposure: exposure, epoch: proof.epoch)
      guard presentations.insert(proof.id).inserted, tickets.insert(exposure.id).inserted else {
        throw StudioDecisionError.reusedID
      }
    } else {
      guard event.basis != nil, event.exposure == nil, event.ordinary,
        event.rejection == nil || event.response.undoKill == true,
        event.question == (event.targets.count == 2 ? "population-unverified/1" : "population-roster/1"),
        event.signal == .answer || event.signal == .panel || event.signal == .save,
        (event.signal == .save) == (event.vote == .save), event.signal != .panel || event.vote == .parent
      else { throw StudioDecisionError.damagedHistory }
      try event.response.validateHistoricalAction()
    }
    if let relation = try event.relation {
      let last = latest[relation]
      guard last == event.predecessor, last != event.id,
        event.presentation == nil || event.vote != .clear || last != nil else { throw StudioDecisionError.stalePredecessor }
      if let last { active.remove(last); reasons[last] = .superseded }
      latest[relation] = event.id
      active.insert(event.id)
    } else if event.predecessor != nil { throw StudioDecisionError.stalePredecessor }
    reasons[event.id] = Self.reason(event)
    events.append(event)
    self.digest = digest
  }

  private static func reason(_ event: StudioDecision) -> Reason {
    if event.purpose == .diagnostic { return .diagnostic }
    switch event.signal {
    case .query: return .inspection
    case .timeout: return .timeout
    case .failure: return .failure
    case .view: return .view
    case .resample: return .resample
    case .panel: return .selection
    case .save: return .save
    case .answer: break
    }
    if event.presentation?.aliases == true { return .alias }
    if event.vote == .clear { return .clear }
    if event.vote == .skip { return .skip }
    guard event.winner != nil else { return .notPreference }
    guard event.presentation != nil else { return .inspection }
    if case .trial = event.purpose { return .inspection }
    return event.ordinary ? .unverified : .nonOperator
  }

  mutating func verify(in library: DrawingLibrary, excluded: Bool) async throws {
    for event in events where reasons[event.id] == .unverified {
      try Task.checkCancellation()
      guard let proof = event.presentation else { continue }
      if excluded { reasons[event.id] = .excluded; continue }
      do {
        if proof.candidates.contains(where: { if case .draft = $0.source { true } else { false } }) {
          // The immutable transaction and exact exposure were checked on read.
          // No saved program exists for a second pixel replay of these trials.
          reasons[event.id] = .witnessed
          continue
        }
        _ = try await StudioComparison.replay(in: library, presentation: proof)
        reasons[event.id] = .eligible
      } catch is CancellationError { throw CancellationError() }
      catch { reasons[event.id] = .unavailable }
    }
  }
}
