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

/// One ordered fact, never an instruction to train. A population action pins
/// the immutable search and original review. A pair also pins what was shown.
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
  package let response: PopulationDecision
  package let predecessor: UUID?
  package let rejection: UUID?
  package let order: Int
  let previous: ExchangeDigest?

  package var id: UUID { response.id }
  package var vote: PopulationVote { response.vote }
  package var targets: [UUID] { response.targets }
  package var drawing: DrawingRef? { response.drawing }
  package var round: UUID? { basis?.round }
  package var digest: ExchangeDigest { get throws { .hash(try DrawingArtifactCoding.encoder().encode(self)) } }
  package var winner: UUID? {
    guard targets.count == 2 else { return nil }
    return vote == .preferFirst ? targets[0] : vote == .preferSecond ? targets[1] : nil
  }

  var ordinary: Bool { purpose == .ordinary && origin == .operatorInput && actor == .human }
  var rosterEvent: Bool {
    guard ordinary, signal == .answer || signal == .panel || signal == .save else { return false }
    return presentation?.candidates.allSatisfy { if case .member = $0.source { true } else { false } } ?? true
  }

  /// A member can survive a birth. A fresh materialization attempt, order,
  /// round ID or side reversal does not turn it into a new opponent.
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
    let keys = zip(proof.candidates, proof.commitments).map { candidate, commitment -> String in
      switch candidate.source {
      case .member(_, let id, let pool, let marks): "member|\(pool)|\(id)|\(marks)"
      case .saved(let ref): "saved|\(ref.digest)"
      case .flow(let revision): "flow|\(revision)|\(candidate.attempt)|\(commitment.geometry)"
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

/// A single fold supplies the current relation, question history and the
/// eligibility decision shared by export and fitting. No date sorting.
package struct StudioDecisionHistory: Sendable {
  package enum Reason: String, Codable, Sendable {
    case eligible, trial, unverified, unavailable, excluded, superseded, inspection, diagnostic
    case nonOperator, notPreference, alias, timeout, view, failure, resample, skip, save, selection, clear
  }
  package private(set) var events = [StudioDecision]()
  package private(set) var seenPairs = Set<Set<UUID>>()
  package private(set) var reasons = [UUID: Reason]()
  package private(set) var digest: ExchangeDigest?
  private(set) var byteCount = 0
  private(set) var latest = [ExchangeDigest: UUID]()
  private var presentations = Set<UUID>()
  private var tickets = Set<UUID>()
  private var active = Set<UUID>()
  package var effective: [StudioDecision] { events.filter { $0.ordinary && active.contains($0.id) && $0.vote != .clear } }
  package var eligible: [StudioDecision] { events.filter { reasons[$0.id] == .eligible } }
  package var trialRows: [StudioDecision] { events.filter { reasons[$0.id] == .trial } }
  package var reasonCounts: [Reason: Int] { Dictionary(grouping: reasons.values, by: { $0 }).mapValues(\.count) }

  mutating func append(_ event: StudioDecision, digest: ExchangeDigest, bytes: Int) throws {
    byteCount += bytes
    guard event.version == 1, event.order == events.count + 1, event.previous == self.digest,
      reasons[event.id] == nil else { throw StudioDecisionError.damagedHistory }
    if let proof = event.presentation {
      guard let exposure = event.exposure, proof.context.photo == event.photo, proof.rubric == event.question,
        proof.purpose != .privateOnly, (proof.purpose == .diagnostic) == (event.purpose == .diagnostic),
        event.targets == proof.candidates.map(\.id), event.drawing == nil, event.response.undoKill != true, event.rejection == nil,
        [.preferFirst, .preferSecond, .both, .neither, .skip, .clear].contains(event.vote),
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
      try event.response.validate(offered: Set(event.targets))
    }
    if let relation = try event.relation {
      let last = latest[relation]
      guard last == event.predecessor, last != event.id,
        event.presentation == nil || event.vote != .clear || last != nil else { throw StudioDecisionError.stalePredecessor }
      if let last { active.remove(last); reasons[last] = .superseded }
      latest[relation] = event.id
      active.insert(event.id)
    } else if event.predecessor != nil { throw StudioDecisionError.stalePredecessor }
    if event.rosterEvent && event.targets.count == 2 { seenPairs.insert(Set(event.targets)) }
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
    if case .trial = event.purpose { return .unverified }
    return event.ordinary ? .unverified : .nonOperator
  }

  @discardableResult mutating func verify(in library: DrawingLibrary, excluded: Bool, trial: UUID?,
    collect context: StudioComparisonContext? = nil) async throws -> [UUID: [DrawingProgram]] {
    var programs = [UUID: [DrawingProgram]]()
    for event in events where reasons[event.id] == .unverified {
      try Task.checkCancellation()
      guard let proof = event.presentation else { continue }
      if excluded { reasons[event.id] = .excluded; continue }
      if !event.ordinary {
        guard let trial, event.purpose == .trial(trial),
          event.origin == .fixture || event.origin == .operatorInput, event.actor == .human else { continue }
      }
      do {
        if let context, context != proof.context { continue }
        let pair = try await StudioComparison.replay(in: library, presentation: proof)
        if context != nil { programs[event.id] = pair.programs }
        reasons[event.id] = event.ordinary ? .eligible : .trial
      } catch is CancellationError { throw CancellationError() }
      catch { reasons[event.id] = .unavailable }
    }
    return programs
  }
}
