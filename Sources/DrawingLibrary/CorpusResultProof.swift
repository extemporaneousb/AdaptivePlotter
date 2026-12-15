import Foundation
import PlotterModel
import PortraitCore

public enum CorpusResultProvenance: String, Codable, Sendable {
  case admittedExchange, softwareFixture
}

/// It pins the exact terminal envelope and coverage. The full already admitted
/// result remains the owner of raw run artifacts and physical interpretation.
public struct CorpusResultProof: Codable, Equatable, Sendable {
  public let snapshot: CorpusBlob
  public let provenance: CorpusResultProvenance
  public let coverage: CorpusBlob

  func verify(drawing: DrawingRef, reference: SnapshotRef) throws -> ExchangeAttemptSnapshot {
    try snapshot.verify(); try coverage.verify()
    let attempt = try ExchangeAttemptSnapshot(originalJSON: snapshot.bytes)
    guard attempt.sealed, attempt.terminalRecord != nil, attempt.requiredFeatures.isEmpty,
      snapshot.digest == reference.digest, attempt.issuerArchive == reference.archive,
      attempt.run == reference.run, attempt.sequence == reference.sequence,
      attempt.drawing == drawing, attempt.coverage == coverage.digest else {
      throw CorpusError.invalid("Result proof does not bind the exact terminal snapshot and Drawing.")
    }
    return attempt
  }

  func hasObservedInk(_ attempt: ExchangeAttemptSnapshot) throws -> Bool {
    let object = try ExchangeJSON.validate(coverage.bytes)
    guard object["profile"] as? String == "adaptiveplotter.coverage/1",
      let frontiers = object["frontiers"] as? [String: Any],
      let ink = frontiers["inkVerified"] as? [String: Any] else { throw CorpusError.invalid("Unknown ink frontier profile.") }
    return attempt.observation == "accepted" && ink["status"] as? String == "present" &&
      (ink["count"] as? UInt64 ?? 0) > 0
  }
}

extension DrawingLibrary {
  /// Imports observations from an already semantically admitted DX result. A
  /// controller terminal receipt cannot create an ink observation by itself.
  public func retainCorpusResult(_ result: ValidatedExchangePackage, consent: CorpusConsent) throws {
    guard result.integrityVerified, let index = result.index.known, index.kind == "result" else {
      throw CorpusError.invalid("Result evidence requires an admitted Drawing Exchange result.")
    }
    for reference in index.attempts where result.interpretableAttempts.contains(reference) {
      guard let snapshot = result.attempts[reference], snapshot.sealed, snapshot.terminalRecord != nil else { continue }
      let coverage = try result.files.record(snapshot.coverage)
      let proof = CorpusResultProof(snapshot: .init(snapshot.originalJSON), provenance: corpusResultProvenance, coverage: .init(coverage))
      let terminal = try proof.verify(drawing: snapshot.drawing, reference: reference)
      let target = CorpusAssessmentTarget.drawing(snapshot.drawing)
      let controller = CorpusAssessment(id: Self.corpusResultID(reference, observation: "controller"), target: target,
        author: .controller(snapshot: reference, environment: snapshot.environment),
        answer: .controllerCompletion(state: snapshot.state, dispatch: snapshot.dispatch), resultProof: proof)
      try retainCorpusAssessment(controller, consent: consent)
      if try proof.hasObservedInk(terminal) {
        let observed = CorpusAssessment(id: Self.corpusResultID(reference, observation: "ink"), target: target,
          author: .inkObserver(method: "Admitted Drawing Exchange ink-verified frontier", environment: snapshot.environment, snapshot: reference),
          answer: .inkObservation(state: snapshot.observation, evidence: snapshot.coverage), resultProof: proof)
        try retainCorpusAssessment(observed, consent: consent)
      }
    }
  }

  private static func corpusResultID(_ reference: SnapshotRef, observation: String) -> UUID {
    stableModelUUID(seed: "stroke-corpus/1/" + observation + "/" + reference.digest.description)
  }
}
