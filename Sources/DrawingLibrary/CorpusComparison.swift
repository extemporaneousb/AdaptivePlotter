import Foundation
import PlotterModel
import PortraitCore

/// Candidates appear in this array order. A bank entry or screen-only preview
/// can be pinned here without creating an ordinary Drawing revision.
public struct CorpusPresentedCandidate: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public let attempt: UUID?
  public let attemptUnavailable: String?
  public let drawing: DrawingRef?
  public let source: PhotoRef?
  public let program: DrawingProgram?
  public let preview: CorpusBlob?
  public let previewRecipe: CorpusPreviewRecipe?
  public let displayGeometry: CorpusPresentedGeometry?
  public let missing: String?

  public init(id: UUID, attempt: UUID? = nil, drawing: DrawingRef? = nil,
    program: DrawingProgram? = nil, previewPNG: Data? = nil, previewRecipe: CorpusPreviewRecipe? = nil, missing: String? = nil, source: PhotoRef? = nil,
    displayGeometry: CorpusPresentedGeometry? = nil, attemptUnavailable: String? = nil) {
    self.id = id; self.attempt = attempt; self.attemptUnavailable = attemptUnavailable
    self.drawing = drawing; self.program = program; self.source = source
    preview = previewPNG.map(CorpusBlob.init); self.previewRecipe = previewRecipe; self.missing = missing; self.displayGeometry = displayGeometry
  }

  func verify(target: DrawingTarget? = nil) throws {
    if let attemptUnavailable, (attempt != nil || !CorpusLimits.text(attemptUnavailable)) {
      throw CorpusError.invalid("A linked attempt cannot also claim explicitly missing evidence.")
    }
    if let preview { try preview.verifyPNG() }
    if let previewRecipe {
      guard let program, let preview, try previewRecipe.verifyPixels(program, bytes: preview.bytes, target: target) else {
        throw CorpusError.invalid("Presented preview does not replay from its recorded recipe.")
      }
    }
    if let displayGeometry {
      guard previewRecipe == nil, let preview, program.map({ displayGeometry.matchesArtwork(of: $0) }) ?? true,
        try displayGeometry.verifyPixels(preview.bytes) else {
        throw CorpusError.invalid("Presented preview differs from the exact display geometry.")
      }
    }
    guard preview != nil || missing.map(CorpusLimits.text) == true else {
      throw CorpusError.invalid("The unpinned presentation pixels need an explicit reason.")
    }
  }
}

/// The shared input and rendering basis of a matched Studio pair.
public struct CorpusMatchedDrawingComparison: Codable, Equatable, Sendable {
  public enum Producer: String, Codable, Sendable {
    case nativeFlow = "adaptiveplotter.flow-native"
    case codexStroke = "adaptiveplotter.codex-stroke"
  }
  public let producers: [Producer]
  public let input: ImageInputRef
  public let reference: CorpusBlob
  public let field: Size2<FieldSpace>
  public let requestedSize: Size2<MachineSpace>?
  public let target: DrawingTarget?
  public let budget: ArtistBudget
  public let appearance: DrawingStrokeAppearance

  public init(input: ImageInputRef, referencePNG: Data, field: Size2<FieldSpace>, requestedSize: Size2<MachineSpace>?,
    target: DrawingTarget?, budget: ArtistBudget, appearance: DrawingStrokeAppearance, producers: [Producer]) {
    self.input = input; reference = .init(referencePNG); self.field = field
    self.requestedSize = requestedSize; self.target = target; self.budget = budget; self.appearance = appearance
    self.producers = producers
  }

  func verify(_ candidates: [CorpusPresentedCandidate]) throws {
    try reference.verifyPNG()
    guard target.map({ $0.field == field && $0.intendedSize == requestedSize }) ?? true,
      budget.maximumStrokes > 0, budget.maximumPoints > 0, budget.maximumFeedbackCalls == 0,
      candidates.count == 2, producers.count == 2, Set(producers) == [.nativeFlow, .codexStroke],
      Set(candidates.compactMap(\.drawing)).count == 2,
      Set(candidates.compactMap(\.attempt)).count == candidates.compactMap(\.attempt).count,
      candidates.allSatisfy({ $0.attempt != nil || $0.attemptUnavailable != nil }) else {
      throw CorpusError.invalid("Matched pair requires distinct native and Codex Drawings, with exact attempt links or missing reasons.")
    }
    for item in candidates {
      guard item.drawing != nil, let program = item.program, program.fieldExtent == field, let geometry = item.displayGeometry,
        geometry == CorpusPresentedGeometry(field: geometry.field, geometry: .authored(program,
          physicalHeightMM: requestedSize?.height ?? 100, appearance: appearance)), geometry.matchesArtwork(of: program),
        program.strokes.count <= min(budget.maximumStrokes, target?.budget.maximumStrokes ?? .max),
        program.strokes.reduce(0, { $0 + $1.path.points.count }) <= min(budget.maximumPoints, target?.budget.maximumPoints ?? .max)
      else { throw CorpusError.invalid("A matched pair candidate differs from the pinned field, budget or appearance.") }
    }
  }

  func verify(_ attempt: CorpusAttempt, producer: Producer) throws {
    let recordedProducer = try attempt.drawingProof?.producerIdentifier()
    guard attempt.outcome == .accepted || attempt.outcome == .corrected,
      recordedProducer == producer.rawValue, attempt.provenance?.identity.artist == producer.rawValue else {
      throw CorpusError.invalid("Matched attempt does not identify the pinned native or Codex producer.")
    }
    guard let provenance = attempt.provenance, case .image(_, _, .present(let source)) = provenance.input,
      source == input, provenance.requestedSize == requestedSize, provenance.target == target,
      provenance.budget == budget, attempt.evidence.contains(where: { $0.role == .preparedInput && $0.blob == reference }) else {
      throw CorpusError.invalid("A matched attempt has different input pixels, target, size or budget.")
    }
  }
}

public struct CorpusComparison: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public let candidates: [CorpusPresentedCandidate]
  public let prompt: String
  public let conditions: [String: String]
  public let blind: Bool
  public let source: PhotoRef?
  public let presentation: RankingCapsuleRef?
  public let matched: CorpusMatchedDrawingComparison?

  public init(id: UUID, candidates: [CorpusPresentedCandidate], prompt: String, conditions: [String: String],
    blind: Bool = false, source: PhotoRef? = nil, presentation: RankingCapsuleRef? = nil, matched: CorpusMatchedDrawingComparison? = nil) {
    self.id = id; self.candidates = candidates; self.prompt = prompt; self.conditions = conditions
    self.blind = blind; self.source = source; self.presentation = presentation; self.matched = matched
  }

  func verify() throws {
    guard (1...CorpusLimits.links).contains(candidates.count), Set(candidates.map(\.id)).count == candidates.count,
      CorpusLimits.text(prompt), conditions.count <= CorpusLimits.links,
      conditions.allSatisfy({ CorpusLimits.text($0.key) && CorpusLimits.text($0.value) }) else {
      throw CorpusError.invalid("Invalid recorded presentation.")
    }
    for candidate in candidates { try candidate.verify(target: matched?.target) }
    try matched?.verify(candidates)
  }
}

public enum CorpusAssessmentTarget: Codable, Equatable, Sendable {
  case comparison(UUID)
  case attempt(UUID)
  case drawing(DrawingRef)
}

public enum CorpusAssessmentAuthor: Codable, Equatable, Sendable {
  case human
  case agent(model: String, revision: String, rubric: String)
  case compiler(revision: String)
  case controller(snapshot: SnapshotRef, environment: String)
  case inkObserver(method: String, environment: String, snapshot: SnapshotRef)
}

public enum CorpusAssessmentAnswer: Codable, Equatable, Sendable {
  case ranking(groups: [[UUID]], unranked: [UUID])
  case selected(UUID)
  case correction(from: UUID, to: UUID)
  case approved([UUID])
  case rejected([UUID])
  case restored([UUID])
  case abstained(reason: String)
  case agentFailure(code: String)
  case diagnostics([CorpusDiagnostic])
  case controllerCompletion(state: String, dispatch: String)
  case inkObservation(state: String, evidence: ExchangeDigest)
}

public struct CorpusAssessment: Codable, Equatable, Sendable, Identifiable {
  public let id: UUID
  public let target: CorpusAssessmentTarget
  public let author: CorpusAssessmentAuthor
  public let answer: CorpusAssessmentAnswer
  public let exchangeAssessment: AssessmentRef?
  public let exchangeRanking: RankingCapsuleRef?
  public let supersedes: UUID?
  public let resultProof: CorpusResultProof?
  public let rankingProof: CorpusBlob?
  public let flowPruneProof: CorpusFlowPruneProof?
  public let agentRationale: String?

  public init(id: UUID, target: CorpusAssessmentTarget, author: CorpusAssessmentAuthor,
    answer: CorpusAssessmentAnswer, exchangeAssessment: AssessmentRef? = nil, supersedes: UUID? = nil,
    exchangeRanking: RankingCapsuleRef? = nil, agentRationale: String? = nil) {
    self.init(id: id, target: target, author: author, answer: answer, exchangeAssessment: exchangeAssessment,
      supersedes: supersedes, exchangeRanking: exchangeRanking, resultProof: nil, agentRationale: agentRationale)
  }

  init(id: UUID, target: CorpusAssessmentTarget, author: CorpusAssessmentAuthor,
    answer: CorpusAssessmentAnswer, exchangeAssessment: AssessmentRef? = nil,
    supersedes: UUID? = nil, exchangeRanking: RankingCapsuleRef? = nil, resultProof: CorpusResultProof?,
    rankingProof: CorpusBlob? = nil, flowPruneProof: CorpusFlowPruneProof? = nil, agentRationale: String? = nil) {
    self.id = id; self.target = target; self.author = author; self.answer = answer
    self.exchangeAssessment = exchangeAssessment; self.supersedes = supersedes
    self.exchangeRanking = exchangeRanking; self.resultProof = resultProof; self.rankingProof = rankingProof
    self.flowPruneProof = flowPruneProof; self.agentRationale = agentRationale
  }

  func verify() throws {
    let text = CorpusLimits.text
    if let agentRationale {
      guard case .agent = author, case .selected = answer, text(agentRationale) else {
        throw CorpusError.invalid("Only a completed agent selection can carry an agent rationale.")
      }
    }
    switch author {
    case .controller, .inkObserver: break
    default:
      guard resultProof == nil else { throw CorpusError.invalid("Only a result observation can carry result proof.") }
    }
    guard supersedes != id else { throw CorpusError.invalid("An assessment cannot supersede itself.") }
    if exchangeRanking != nil {
      guard author == .human, case .comparison = target, let exchangeRanking, let rankingProof else {
        throw CorpusError.invalid("An exact ranking capsule requires human presentation evidence.")
      }
      try rankingProof.verify()
      guard rankingProof.digest == exchangeRanking.digest else { throw CorpusError.invalid("Ranking capsule differs from its pin.") }
    } else if rankingProof != nil { throw CorpusError.invalid("Ranking capsule has no exact reference.") }
    if let flowPruneProof {
      guard author == .human, case .correction = answer, case .attempt = target, let exchangeAssessment else {
        throw CorpusError.invalid("A Flow mask operation requires an exact human correction.")
      }
      try flowPruneProof.verifyEvent(exchangeAssessment)
    } else if case .correction = answer, exchangeAssessment != nil {
      throw CorpusError.invalid("Flow correction is missing exact operation proof.")
    }
    switch (author, answer, target) {
    case (.human, .ranking, .comparison), (.human, .selected, .comparison),
        (.human, .correction, .attempt), (.human, .approved, .comparison), (.human, .rejected, .comparison), (.human, .restored, .comparison),
        (.human, .rejected, .attempt), (.human, .restored, .attempt): break
    case (.human, .abstained(let reason), .comparison) where text(reason): break
    case let (.agent(model, revision, rubric), answer, .comparison) where text(model) && text(revision) && text(rubric):
      switch answer {
      case .ranking, .selected: break
      case .abstained(let reason) where text(reason): break
      case .agentFailure(let code) where text(code): break
      default: throw CorpusError.invalid("Agent judgment has an unsupported answer.")
      }
    case let (.compiler(revision), .diagnostics(diagnostics), .attempt)
      where text(revision) && diagnostics.count <= CorpusLimits.links &&
        diagnostics.allSatisfy({ text($0.code) && text($0.detail) }): break
    case let (.controller(snapshot, environment), .controllerCompletion(state, dispatch), .drawing(drawing))
      where text(environment) && text(state) && text(dispatch):
      guard let resultProof else { throw CorpusError.invalid("Controller testimony lacks a pinned result.") }
      let proof = try resultProof.verify(drawing: drawing, reference: snapshot)
      guard proof.environment == environment, proof.state == state, proof.dispatch == dispatch else {
        throw CorpusError.invalid("Controller assessment differs from its result envelope.")
      }
    case let (.inkObserver(method, environment, snapshot), .inkObservation(state, evidence), .drawing(drawing))
      where text(method) && text(environment) && text(state):
      guard let resultProof else { throw CorpusError.invalid("Ink observation lacks a pinned result.") }
      let proof = try resultProof.verify(drawing: drawing, reference: snapshot)
      guard proof.environment == environment, proof.observation == state, proof.coverage == evidence,
        try resultProof.hasObservedInk(proof) else { throw CorpusError.invalid("Ink assessment has no positive verified frontier.") }
    default: throw CorpusError.invalid("Assessment attribution, answer or target do not agree.")
    }
    switch answer {
    case .ranking(let groups, let unranked):
      guard groups.count <= CorpusLimits.links, unranked.count <= CorpusLimits.links,
        groups.allSatisfy({ !$0.isEmpty && $0.count <= CorpusLimits.links }) else {
        throw CorpusError.invalid("Invalid ranking partition.")
      }
      let ids = groups.flatMap { $0 } + unranked
      guard (2...CorpusLimits.links).contains(ids.count), Set(ids).count == ids.count else {
        throw CorpusError.invalid("Invalid ranking partition.")
      }
    case .approved(let ids), .rejected(let ids), .restored(let ids):
      guard (1...CorpusLimits.links).contains(ids.count), Set(ids).count == ids.count else {
        throw CorpusError.invalid("Invalid rejected or restored candidate set.")
      }
    case .correction(let from, let to):
      guard from != to else { throw CorpusError.invalid("A correction needs a different successor.") }
    default: break
    }
  }

  func verify(presentation: CorpusComparison) throws {
    if let rankingProof, let exchangeRanking {
      let capsule = try ExchangeRankingCapsule(originalJSON: rankingProof.bytes)
      let wire = try ExchangeJSON.validate(rankingProof.bytes)
      guard capsule.identity == exchangeRanking.identity, capsule.unsupportedReasons.isEmpty,
        capsule.presentationIDs == presentation.candidates.map(\.id),
        let reviewer = wire["reviewer"] as? [String: Any], reviewer["kind"] as? String == "human",
        let response = wire["response"] as? [String: Any] else {
        throw CorpusError.invalid("Ranking capsule differs in order, identity or attribution.")
      }
      switch (capsule.responseKind, answer) {
      case ("ranking", .ranking(let groups, let unranked)) where unranked.isEmpty &&
        response["groups"] as? [[String]] == groups.map({ $0.map(\.corpusKey) }): break
      case ("partial-ranking", .ranking(let groups, let unranked)) where
        response["groups"] as? [[String]] == groups.map({ $0.map(\.corpusKey) }) &&
        response["unranked"] as? [String] == unranked.map(\.corpusKey): break
      case ("skip", .abstained), ("neither", .rejected): break
      default: throw CorpusError.invalid("Corpus answer differs from the original ranking capsule.")
      }
    }
    let offered = Set(presentation.candidates.map(\.id))
    switch answer {
    case .ranking(let groups, let unranked):
      guard offered == Set(groups.flatMap { $0 } + unranked) else {
        throw CorpusError.invalid("Ranking does not partition the presented candidates.")
      }
    case .approved(let ids), .rejected(let ids), .restored(let ids):
      guard Set(ids).isSubset(of: offered) else { throw CorpusError.invalid("Disposition names a candidate outside the presentation.") }
    case .selected(let choice):
      guard offered.contains(choice) else { throw CorpusError.invalid("Choice was not presented.") }
    default: break
    }
  }
}

public enum CorpusRecord: Codable, Equatable, Sendable, Identifiable {
  case attempt(CorpusAttempt)
  case comparison(CorpusComparison)
  case assessment(CorpusAssessment)

  public var id: UUID {
    switch self {
    case .attempt(let value): value.id
    case .comparison(let value): value.id
    case .assessment(let value): value.id
    }
  }

  var corpusDrawing: DrawingRef? {
    if case .attempt(let attempt) = self { return attempt.drawing }
    return nil
  }

  func verify() throws {
    switch self {
    case .attempt(let value): try value.verify()
    case .comparison(let value): try value.verify()
    case .assessment(let value): try value.verify()
    }
  }
}
