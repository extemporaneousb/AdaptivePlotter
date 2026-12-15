import Foundation

public struct CorpusRecordSummary: Equatable, Sendable, Identifiable {
  public let id: UUID
  public let retainedAt: Date
  let kind: CorpusSummaryKind
  public let candidateIDs: [UUID]

  public var title: String {
    switch kind {
    case .attempt(let outcome): "Drawing attempt · " + outcome.rawValue.capitalized
    case .presentation: "Presentation · \(candidateIDs.count) alternatives"
    case .assessment(let author, let answer): author.label + " · " + answer.rawValue.capitalized
    }
  }
}

/// Stable inventory fields exclude UI wording and private assessment contents.
enum CorpusSummaryKind: Codable, Equatable, Sendable {
  enum Author: String, Codable, Sendable {
    case human, agent, compiler, controller, inkObserver
    var label: String { self == .inkObserver ? "Ink observation" : rawValue.capitalized }

    init(_ author: CorpusAssessmentAuthor) {
      switch author {
      case .human: self = .human
      case .agent: self = .agent
      case .compiler: self = .compiler
      case .controller: self = .controller
      case .inkObserver: self = .inkObserver
      }
    }
  }

  enum Answer: String, Codable, Sendable {
    case ranking, selection, correction, abstention, rejection, restoration, approval, diagnostics, completion, evidence, failure

    init(_ answer: CorpusAssessmentAnswer) {
      switch answer {
      case .ranking: self = .ranking
      case .selected: self = .selection
      case .correction: self = .correction
      case .abstained: self = .abstention
      case .agentFailure: self = .failure
      case .rejected: self = .rejection
      case .restored: self = .restoration
      case .approved: self = .approval
      case .diagnostics: self = .diagnostics
      case .controllerCompletion: self = .completion
      case .inkObservation: self = .evidence
      }
    }
  }

  case attempt(CorpusAttemptOutcome)
  case presentation
  case assessment(Author, Answer)
}

extension CorpusRecord {
  var corpusCandidateIDs: [UUID] {
    if case .comparison(let comparison) = self { return comparison.candidates.map(\.id) }
    return []
  }

  var corpusSummaryKind: CorpusSummaryKind {
    switch self {
    case .attempt(let value): .attempt(value.outcome)
    case .comparison: .presentation
    case .assessment(let value): .assessment(.init(value.author), .init(value.answer))
    }
  }
}
