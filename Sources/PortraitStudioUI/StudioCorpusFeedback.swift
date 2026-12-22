import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore
import PortraitLibrary

/// Consent is captured when the operator submits an edit or imports a result.
/// Gallery ballots live in the ordinary decision ledger.
struct StudioCorpusWriter: Sendable {
  let library: DrawingLibrary
  let consent: CorpusConsent
  let status: PortraitCorpusCaptureStatus

  @MainActor
  static func begin(_ library: DrawingLibrary, status: PortraitCorpusCaptureStatus) -> Self? {
    switch library.corpusAdmissionSnapshot() {
    case .disabled: return nil
    case .unavailable:
      status.reportConsentFailure()
      return nil
    case .enabled(let consent):
      return Self(library: library, consent: consent, status: status)
    }
  }

  @MainActor
  func recordCorrection(id: UUID, basis: Drawing, child: Drawing) async {
    guard let basisRef = basis.reference, let childRef = child.reference, basisRef != childRef,
      basis.program != child.program else { return }
    do {
      let baseID: UUID
      if let prior = try await library.corpusAttemptIDs(for: [basisRef: basis.program.id])[basisRef] {
        baseID = prior
      } else {
        baseID = PortraitVectorizer.stableID("private-corpus-edit-basis|\(basisRef.issuer)|\(basisRef.revision)|\(basisRef.digest)")
        try await library.retainHistoricalCorpusDrawing(basisRef, id: baseID, consent: consent)
      }
      let correction = CorpusAssessment(id: PortraitVectorizer.stableID("private-corpus-correction|\(id)"),
        target: .attempt(baseID), author: .human, answer: .correction(from: baseID, to: id))
      try await library.retainCorpusAttempt(.init(id: id, provenance: nil, document: nil,
        program: child.program, diagnostics: [], outcome: .corrected, drawing: childRef, parents: [baseID],
        previewRecipe: .init(child), origin: .retainedEdit), consent: consent, correction: correction)
    } catch { status.reportWrite(error) }
  }
}
