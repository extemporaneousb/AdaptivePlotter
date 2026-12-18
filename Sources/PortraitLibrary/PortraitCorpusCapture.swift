import DrawingLibrary
import Foundation
import Observation
import PlotterModel
import PortraitArtists
import PortraitCore

/// Session-local feedback for Studio's private corpus controls. The Library
/// remains the sole authority for consent and previously retained examples.
@MainActor @Observable
package final class PortraitCorpusCaptureStatus {
  package enum Issue: Equatable {
    case consentUnavailable, consentChanged, limit, writeFailed

    package var message: String {
      switch self {
      case .consentUnavailable: "Studio could not check private corpus retention."
      case .consentChanged: "A capture was discarded because private corpus permission changed."
      case .limit: "A capture exceeded the private corpus storage limit."
      case .writeFailed: "Studio could not retain a private corpus record."
      }
    }
  }

  package private(set) var issue: Issue?
  package init() {}
  package func clear() { issue = nil }

  package func reportWrite(_ error: any Error) {
    switch error as? CorpusError {
    case .disabled, .staleConsent, .erased: issue = .consentChanged
    case .limit: issue = .limit
    default: issue = .writeFailed
    }
  }

  package func reportConsentFailure() { issue = .consentUnavailable }
}

/// Bridges one opted-in Studio operation to the existing Drawing Library
/// writer. An operation and its retries keep the same revocable authorization.
package actor PortraitCorpusCapture {
  private let library: DrawingLibrary
  private let consent: CorpusConsent
  private let id: UUID
  private let status: PortraitCorpusCaptureStatus?
  private let source: PhotoRef?
  private let draftInput: FrozenImageInputRecord?
  private let createdAt: Date
  private var provenance: ArtistProvenance?
  private var inputBytes: Data?
  private var document: StrokeDocument?
  private var program: DrawingProgram?
  private var diagnostic: [CorpusDiagnostic] = []
  private var outcome: CorpusAttemptOutcome = .accepted
  private var origin: CorpusAttemptOrigin = .executed
  private var compilerDiagnostics: [CorpusDiagnostic]?
  private var artifacts: [ArtistCapture.Artifact: Data] = [:]
  private var sealed: CorpusAttemptCapture?
  private var feedbackIndex = 0
  private var feedbackIDs: [UUID] = []

  private init(library: DrawingLibrary, consent: CorpusConsent, id: UUID, source: PhotoRef?, createdAt: Date,
    status: PortraitCorpusCaptureStatus?, draftInput: FrozenImageInputRecord?) {
    self.draftInput = draftInput
    self.library = library
    self.status = status
    self.consent = consent
    self.id = id
    self.source = source
    self.createdAt = createdAt
  }

  package static func begin(_ library: DrawingLibrary, id: UUID = UUID(), source: PhotoRef? = nil,
    createdAt: Date = Date(), status: PortraitCorpusCaptureStatus? = nil, admission: CorpusAdmission? = nil,
    draftInput: FrozenImageInputRecord? = nil)
    async -> PortraitCorpusCapture? {
    switch admission ?? library.corpusAdmissionSnapshot() {
    case .disabled: return nil
    case .unavailable:
      await status?.reportConsentFailure()
      return nil
    case .enabled(let consent):
      return .init(library: library, consent: consent, id: id, source: source, createdAt: createdAt,
        status: status, draftInput: draftInput)
    }
  }

  package var started: Bool { provenance != nil }

  package nonisolated var sink: ArtistCapture { ArtistCapture { await self.record($0) } }

  private func record(_ event: ArtistCapture.Event) async {
    guard sealed == nil else { return }
    switch event {
    case .started(let provenance, let input):
      self.provenance = provenance
      if source == nil, case .image(let supplied) = input { inputBytes = supplied.bytes }
    case .candidate(let document):
      self.document = document
    case .evaluated(let result, let reuse):
      document = result.document
      program = result.program
      diagnostic = result.diagnostics.map(CorpusDiagnostic.init)
      compilerDiagnostics = diagnostic
      outcome = result.program == nil ? .rejected : .accepted
      setUse(reuse)
    case .feedback(let result):
      guard feedbackIndex < 16 else { return }
      feedbackIndex += 1
      let child = PortraitVectorizer.stableID("private-corpus-feedback|\(id)|\(feedbackIndex)")
      let diagnostics = result.diagnostics.map(CorpusDiagnostic.init)
      let attempt = CorpusAttemptCapture(id: child, provenance: result.provenance, document: result.document,
        program: result.program, diagnostics: diagnostics, outcome: result.program == nil ? .rejected : .accepted,
        inputBytes: inputBytes, missing: missing(for: result.provenance, document: result.document,
          program: result.program, drawing: nil, hasPreview: false, origin: .executed, roles: []),
        source: source, createdAt: createdAt, compilerDiagnostics: diagnostics)
      if await retain(attempt) { feedbackIDs.append(child) }
    case .prepared(let document):
      self.document = document
      if origin == .executed { origin = .preparedComposite }
    case .failed(let failure):
      if let exact = failure.diagnostic {
        diagnostic = [CorpusDiagnostic(exact)]
        outcome = .rejected
      } else {
        diagnostic = [.init(code: "artist-invocation", detail: failure.localizedDescription)]
        outcome = .failed
      }
    case .cancelled:
      outcome = .cancelled
    case .reused(let use):
      setUse(use)
    case .artifact(let role, let bytes):
      artifacts[role] = bytes
    }
  }

  private func setUse(_ use: ArtistCapture.Use) {
    switch use {
    case .executed: break
    case .compilerReplay: if origin == .executed { origin = .compilerReplay }
    case .workerReplay: origin = .workerReplay
    case .workerJoin: origin = .workerJoin
    case .retainedMarkBankReuse: origin = .retainedMarkBankReuse
    }
  }

  /// Called only after draining the save. Journal recovery can reveal an
  /// admitted Drawing even if the writer never returned its receipt.
  package func settleAbandonedSave(_ intent: DrawingLibraryRetentionIntent, drawing: Drawing,
    preview: CorpusPreviewRecipe? = nil, parents: [UUID] = [], lineageUnavailable: String? = nil) async {
    guard sealed == nil else { return }
    do {
      try await library.open()
      guard let ref = try await library.retainedDrawing(for: intent) else {
        await finish(rejecting: CancellationError(), parents: parents, lineageUnavailable: lineageUnavailable)
        return
      }
      let saved = try await library.drawing(ref)
      guard saved.program == drawing.program, saved.producer == drawing.producer,
        saved.input == drawing.input, saved.parent == drawing.parent, saved.units == drawing.units
      else { throw DrawingExchangeError.mismatchedParent }
      await finish(drawing: ref, boundInput: saved.input, previewRecipe: preview ?? .init(saved),
        parents: parents, corrected: !parents.isEmpty, lineageUnavailable: lineageUnavailable)
    } catch {
      // An unresolved commit is not evidence of cancellation.
      await status?.reportWrite(error)
    }
  }

  /// A settled snapshot is held fixed across a failed or duplicate commit.
  package func finish(drawing: DrawingRef? = nil, boundInput: SourceLink<ImageInputRef> = .none,
    boundProvenance: ArtistProvenance? = nil,
    previewPNG: Data? = nil, previewRecipe: CorpusPreviewRecipe? = nil, rejecting error: (any Error)? = nil,
    parents: [UUID] = [], corrected: Bool = false, lineageUnavailable: String? = nil) async {
    if let sealed {
      _ = await retain(sealed)
      return
    }
    if let error {
      if error is CancellationError { outcome = .cancelled }
      else if diagnostic.isEmpty {
        outcome = .failed
        diagnostic = [.init(code: "studio-operation", detail: error.localizedDescription)]
      } else if outcome == .accepted { outcome = .failed }
    }
    if corrected, drawing != nil, outcome == .accepted { outcome = .corrected }
    let provenance: ArtistProvenance?
    if let boundProvenance { provenance = boundProvenance }
    else if case .present(let input) = boundInput { provenance = self.provenance?.bindingImageInput(input) }
    else { provenance = self.provenance }
    let evidence = Self.artifactRoles.compactMap { first, second -> CorpusArtifactCapture? in
      if first == .targetObservation, provenance == nil { return nil }
      return artifacts[first].map { CorpusArtifactCapture(second, bytes: $0) }
    }
    let hasPreview = previewPNG != nil || previewRecipe != nil
    var missingFacts = missing(for: provenance, document: document, program: program, drawing: drawing,
      hasPreview: hasPreview, origin: origin, roles: Set(artifacts.keys))
    if let lineageUnavailable { missingFacts.append(.init(.lineage, reason: lineageUnavailable)) }
    var attempt = CorpusAttemptCapture(id: id, provenance: provenance, document: document, program: program,
      diagnostics: diagnostic, outcome: outcome, drawing: drawing, parents: feedbackIDs + parents, inputBytes: inputBytes,
      rawOutput: artifacts[.rawOutput], previewPNG: previewPNG, previewRecipe: previewRecipe,
      missing: missingFacts,
      source: source, origin: origin, evidence: evidence, createdAt: createdAt, compilerDiagnostics: compilerDiagnostics)
    if drawing == nil, provenance != nil { attempt.draftInput = draftInput }
    sealed = attempt
    _ = await retain(attempt)
  }

  private func retain(_ attempt: CorpusAttemptCapture) async -> Bool {
    // A settled observation can record cancellation even when its caller has
    // already been cancelled. Keep the owning operation joined to the write.
    let settlement = Task { await retainSettled(attempt) }
    return await settlement.value
  }

  private func retainSettled(_ attempt: CorpusAttemptCapture) async -> Bool {
    do {
      try await library.retainCorpusAttempt(attempt, consent: consent)
    } catch {
      await status?.reportWrite(error)
      return false
    }
    if let observations = attempt.compilerDiagnostics {
      do {
        let id = PortraitVectorizer.stableID("private-corpus-compiler|\(attempt.id)")
        try await library.retainCorpusAssessment(.init(id: id, target: .attempt(attempt.id),
          author: .compiler(revision: "adaptiveplotter.stroke-program/1"),
          answer: .diagnostics(observations)), consent: consent)
      } catch { await status?.reportWrite(error) }
    }
    return true
  }

  private static let artifactRoles: [(ArtistCapture.Artifact, CorpusArtifactRole)] = [
    (.preparedInput, .preparedInput), (.analysis, .analysis), (.workerInput, .workerInput),
    (.workerPreview, .workerPreview), (.workerProvenance, .workerProvenance),
    (.workerResponse, .workerResponse), (.modelReceipt, .modelReceipt),
    (.targetObservation, .targetObservation),
  ]

  private func missing(for provenance: ArtistProvenance?, document: StrokeDocument?, program: DrawingProgram?,
    drawing: DrawingRef?, hasPreview: Bool, origin: CorpusAttemptOrigin,
    roles: Set<ArtistCapture.Artifact>) -> [CorpusMissing] {
    var missing: [CorpusMissing] = []
    if provenance == nil { missing.append(.init(.provenance, reason: "The operation ended before the artist request was created.")) }
    if case .unavailable(let reason) = provenance?.input { missing.append(.init(.input, reason: reason)) }
    else if provenance == nil && source == nil { missing.append(.init(.input, reason: "The exact input was not bound.")) }
    if document == nil {
      missing.append(.init(.document, reason: origin == .retainedMarkBankReuse
        ? "The retained bank was reused without a new artist document." : "The artist did not return a typed candidate."))
    }
    if program == nil {
      missing.append(.init(.program, reason: origin == .preparedComposite || origin == .workerReplay || origin == .workerJoin
        ? "The model supplied component curves. Studio compiles a selected drawing separately." : "No compiled drawing was produced."))
    }
    if !hasPreview {
      missing.append(.init(.preview, reason: "No exact Studio drawing preview was captured for this invocation."))
    }
    if drawing == nil { missing.append(.init(.drawing, reason: "The operation did not retain a Drawing revision.")) }
    if provenance?.target == nil { missing.append(.init(.target, reason: "No actual device target was admitted for this authoring operation.")) }
    if !roles.contains(.rawOutput) {
      missing.append(.init(.rawOutput, reason: origin == .retainedMarkBankReuse
        ? "The selected bank reused a previous invocation without replaying its worker." : "There was no separate worker output capture."))
    }
    if provenance?.identity.artist == "adaptiveplotter.swiftsketch" {
      let expected: [(ArtistCapture.Artifact, CorpusMissing.Fact)] = [
        (.preparedInput, .preparedInput), (.analysis, .analysis), (.workerInput, .workerInput),
        (.workerPreview, .workerPreview), (.workerProvenance, .workerProvenance),
        (.workerResponse, .workerResponse), (.modelReceipt, .modelReceipt),
      ]
      let reason: String
      switch origin {
      case .workerReplay: reason = "The worker replay cache did not preserve this artifact."
      case .retainedMarkBankReuse: reason = "The retained mark bank supplied no exact bytes for this artifact."
      default: reason = "No exact bytes for this artifact were available to this request."
      }
      for (role, fact) in expected where !roles.contains(role) { missing.append(.init(fact, reason: reason)) }
    }
    return missing
  }
}
