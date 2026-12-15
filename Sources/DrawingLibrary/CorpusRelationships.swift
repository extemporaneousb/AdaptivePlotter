import Foundation
import PlotterModel
import PortraitCore

extension CorpusRecord {
  /// Local capture and the clean-directory verifier share the same attributable
  /// relationships. Inspection can retain absent dependencies with their reason.
  func verifyRelationships(requireComplete: Bool, resolve: (UUID) throws -> CorpusRecord?) throws {
    func record(_ id: UUID) throws -> CorpusRecord? {
      if let available = try resolve(id) { return available }
      if requireComplete { throw CorpusError.invalid("An exact corpus relationship is unavailable.") }
      return nil
    }
    switch self {
    case .attempt(let attempt):
      try attempt.verifyPopulationModelRoot(resolve: record)
    case .comparison(let presentation):
      for candidate in presentation.candidates {
        guard let link = candidate.attempt, let retained = try record(link) else { continue }
        guard case .attempt(let attempt) = retained else {
          throw CorpusError.invalid("A presentation candidate references a different record kind.")
        }
        try candidate.verify(attempt: attempt, source: presentation.source)
      }
    case .assessment(let assessment):
      if let previous = assessment.supersedes, let linked = try record(previous) {
        guard case .assessment(let predecessor) = linked, predecessor.author == assessment.author else {
          throw CorpusError.invalid("Superseded assessment has different attribution.")
        }
      }
      switch assessment.target {
      case .comparison(let id):
        if let linked = try record(id) {
          guard case .comparison(let presentation) = linked else {
            throw CorpusError.invalid("The assessment does not reference its exact presentation.")
          }
          try assessment.verify(presentation: presentation)
        }
      case .attempt(let id):
        let related = try record(id)
        if let related {
          guard case .attempt(let attempt) = related else { throw CorpusError.invalid("Assessment target is not an attempt.") }
          if case .diagnostics(let value) = assessment.answer, value != attempt.compilerDiagnostics {
            throw CorpusError.invalid("Compiler assessment differs from the captured attempt diagnostics.")
          }
        }
        if case .correction(let old, let next) = assessment.answer {
          guard old == id else { throw CorpusError.invalid("Correction basis differs from its assessment target.") }
          if let related, let child = try record(next) {
            guard case .attempt(let basis) = related, case .attempt(let successor) = child,
              successor.outcome == .corrected, successor.parents.contains(basis.id) else {
              throw CorpusError.invalid("The correction lacks an exact retained before and after attempt.")
            }
            if let proof = assessment.flowPruneProof, let ref = assessment.exchangeAssessment {
              try proof.verify(ref, basis: basis, successor: successor)
            } else if let drawing = basis.drawing {
              guard successor.drawing != nil, successor.drawingProof?.parent == .present(drawing) else {
                throw CorpusError.invalid("The corrected Drawing does not have the predecessor's exact Drawing parent.")
              }
            }
          }
        }
      case .drawing:
        break
      }
    }
  }

  var independentlyUnresolved: Bool {
    switch self {
    case .attempt(let attempt):
      if case .unavailable = attempt.custody { return true }
      if attempt.missing.contains(where: { $0.fact == .lineage }) { return true }
      if attempt.drawing != nil, attempt.drawingProof == nil { return true }
      if case .unavailable = attempt.drawingProof?.parent { return true }
      if case .unavailable = attempt.drawingProof?.input { return true }
      return false
    case .comparison(let comparison):
      return comparison.source == nil && comparison.candidates.contains {
        $0.attempt == nil && $0.drawing == nil && $0.source == nil
      }
    case .assessment:
      return false
    }
  }
}

private extension CorpusPresentedCandidate {
  func verify(attempt retained: CorpusAttempt, source sharedSource: PhotoRef?) throws {
    guard retained.id == attempt, let compiled = retained.program,
      id == compiled.id.rawValue || id == retained.id,
      drawing.map({ $0 == retained.drawing }) ?? true,
      program.map({ $0 == compiled }) ?? true else {
      throw CorpusError.invalid("The linked attempt does not identify this presented candidate and program.")
    }
    if let source = source ?? sharedSource {
      guard case .library(let exact, _, _) = retained.custody, source == exact else {
        throw CorpusError.invalid("The linked attempt has different presented source custody.")
      }
    }
    if let displayGeometry {
      guard displayGeometry.matchesArtwork(of: compiled) else {
        throw CorpusError.invalid("Presented paths differ from the linked attempt.")
      }
    } else if let preview, previewRecipe == nil {
      guard preview.digest == retained.preview?.digest else {
        throw CorpusError.invalid("Presented preview differs from the linked attempt.")
      }
    }
  }
}
