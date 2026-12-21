import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
import SwiftUI

/// Admission happens at exposure or edit submission. The same lease covers
/// the presentation and every answer to it, across ordinary journal retries.
struct StudioCorpusWriter: Sendable {
  let library: DrawingLibrary
  let consent: CorpusConsent
  let status: PortraitCorpusCaptureStatus

  @MainActor
  static func begin(_ library: DrawingLibrary, status: PortraitCorpusCaptureStatus,
    admission: CorpusAdmission? = nil) -> Self? {
    switch admission ?? library.corpusAdmissionSnapshot() {
    case .disabled: return nil
    case .unavailable:
      status.reportConsentFailure()
      return nil
    case .enabled(let consent):
      return Self(library: library, consent: consent, status: status)
    }
  }

  @MainActor
  func record(_ comparison: CorpusComparison) async -> Bool {
    do {
      try await library.retainCorpusComparison(comparison, consent: consent)
      return true
    } catch {
      status.reportWrite(error)
      return false
    }
  }

  @MainActor
  func record(id: UUID, target: CorpusAssessmentTarget, answer: CorpusAssessmentAnswer,
    superseding previous: UUID? = nil, exchangeAssessment: AssessmentRef? = nil,
    exchangeRanking: RankingCapsuleRef? = nil) async -> Bool {
    do {
      let supersedes: UUID?
      if let previous, case .assessment? = try await library.corpusRecord(previous) {
        supersedes = previous
      } else { supersedes = nil }
      try await library.retainCorpusAssessment(.init(id: id, target: target, author: .human,
        answer: answer, exchangeAssessment: exchangeAssessment, supersedes: supersedes, exchangeRanking: exchangeRanking), consent: consent)
      return true
    } catch {
      status.reportWrite(error)
      return false
    }
  }

  @MainActor
  func recordCorrection(id: UUID, basis: Drawing, child: Drawing, predecessor: UUID? = nil,
    exchangeAssessment: AssessmentRef? = nil, flowPruneBase: DrawingRef? = nil, unchangedFlowBasis: [AssessmentRef] = []) async {
    guard let basisRef = basis.reference, let childRef = child.reference, basisRef != childRef,
      basis.program != child.program else { return }
    do {
      let baseID: UUID
      if flowPruneBase != nil, let predecessor {
        // Successive masks can return to identical artwork. The ordinary DX
        // revision still identifies the exact before-state of this operation.
        baseID = predecessor
        if let record = try await library.corpusRecord(predecessor) {
          guard case .attempt(let attempt) = record, attempt.drawing == basisRef,
            attempt.program == basis.program else {
            throw CorpusError.invalid("The exact ordinary Flow predecessor has different retained evidence.")
          }
        } else {
          try await library.retainHistoricalCorpusDrawing(basisRef, id: predecessor, consent: consent)
        }
      } else if let prior = try await library.corpusAttemptIDs(for: [basisRef: basis.program.id])[basisRef] {
        baseID = prior
      } else {
        baseID = PortraitVectorizer.stableID("private-corpus-edit-basis|\(basisRef.issuer)|\(basisRef.revision)|\(basisRef.digest)")
        try await library.retainHistoricalCorpusDrawing(basisRef, id: baseID, consent: consent)
      }
      let correction = CorpusAssessment(id: PortraitVectorizer.stableID("private-corpus-correction|\(id)"),
        target: .attempt(baseID), author: .human, answer: .correction(from: baseID, to: id),
        exchangeAssessment: exchangeAssessment)
      try await library.retainCorpusAttempt(.init(id: id, provenance: nil, document: nil,
        program: child.program, diagnostics: [], outcome: .corrected, drawing: childRef, parents: [baseID],
        previewRecipe: .init(child), origin: .retainedEdit), consent: consent, correction: correction,
        flowPruneBase: flowPruneBase, unchangedFlowBasis: unchangedFlowBasis)
    } catch { status.reportWrite(error) }
  }
}

struct StudioPopulationPresentation: Sendable {
  let id: UUID
  let round: UUID
  let photo: PhotoRef
  let alternatives: [Alternative]
  let field: AxisAlignedBounds<FieldSpace>
  let appearance: DrawingStrokeAppearance
  let prompt: String
  let conditions: [String: String]

  struct Alternative: Sendable {
    let member: PopulationMember
    let drawing: DrawingRef?
    let program: DrawingProgram?
  }

  init(id: UUID = UUID(), sheet: PopulationSheet, review: PopulationReview?, members: [PopulationMember],
    prompt: String, conditions: [String: String]) {
    self.id = id
    round = sheet.record.summary.id
    photo = sheet.record.summary.photo
    field = sheet.field
    appearance = sheet.appearance
    alternatives = members.map { member in
      .init(member: member, drawing: review?.savedDrawing(for: member.id),
        program: sheet.artwork(for: member)?.program)
    }
    self.prompt = prompt
    self.conditions = conditions.merging([
      "round": round.uuidString.lowercased(),
      "study": sheet.record.search.study.title,
      "pool": sheet.record.poolDigest.description,
      "renderer": CorpusPresentedGeometry.renderer,
      "field": [field.minX, field.minY, field.maxX, field.maxY].map { String($0) }.joined(separator: ","),
      "orientation": "field-y-up",
      "appearance": appearance.source.rawValue,
      "appearanceLabel": appearance.source.label,
      "widthMM": appearance.widthMM.map { String($0) } ?? "unknown",
      "referencePenMM": String(sheet.style.nominalLineWidth),
      "previewViewport": "640 × 640 pixel reference; white paper; 8 point inset",
      "screenViewport": "Aspect-fit of reference image"
    ]) { _, exact in exact }
  }

  @MainActor
  func retain(using writer: StudioCorpusWriter) async -> Bool {
    var drawings: [DrawingRef: ProgramID] = [:]
    for alternative in alternatives {
      if let drawing = alternative.drawing { drawings[drawing] = ProgramID(alternative.member.id) }
    }
    let retained: [DrawingRef: UUID]
    do { retained = try await writer.library.corpusAttemptIDs(for: drawings) }
    catch {
      writer.status.reportWrite(error)
      return false
    }
    let captured = await Task.detached(priority: .userInitiated) {
      alternatives.map { alternative in
        let sourceAttempt = alternative.drawing.flatMap { retained[$0] }
        let geometry = alternative.program.flatMap { try? CorpusPresentedGeometry(reference: $0) }
        let preview = geometry.flatMap { try? $0.render() }
        return CorpusPresentedCandidate(id: alternative.member.id, attempt: sourceAttempt,
          drawing: alternative.drawing, program: alternative.program, previewPNG: preview,
          missing: preview == nil ? "The comparison canvas could not produce a reference bitmap." : nil,
          displayGeometry: preview == nil ? nil : geometry)
      }
    }.value
    return await writer.record(.init(id: id, candidates: captured, prompt: prompt, conditions: conditions, source: photo))
  }
}

/// The same raster supplies the resizable card, retained PNG and A/B review.
/// Render mounted cards only. A reused view must never show its prior member.
struct StudioPopulationCanvas: View {
  private let program: DrawingProgram?

  init(artwork: PopulationArtwork?) { program = artwork?.program }
  init(saved: Drawing) { program = saved.usesComparisonPreview ? saved.program : nil }

  @State private var rendered: (hash: Digest, image: CGImage?)?

  var body: some View {
    ZStack {
      Color.white
      if let program, rendered?.hash != program.contentHash {
        ProgressView().controlSize(.small)
      } else if program != nil, let image = rendered?.image {
        Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
      } else {
        Label("Preview unavailable", systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(.black)
      }
    }
    .task(id: program?.contentHash) {
      guard let program else { return }
      let image = await Task.detached(priority: .userInitiated) {
        try? PortraitDrawingPreview.referenceImage(program)
      }.value
      guard !Task.isCancelled else { return }
      rendered = (program.contentHash, image)
    }
  }
}

@MainActor
final class StudioPopulationExposure {
  let targets: [UUID]
  let photo: PhotoRef
  let round: UUID
  private let id: UUID
  private let capture: Task<StudioCorpusWriter?, Never>

  init(_ presentation: StudioPopulationPresentation, writer: StudioCorpusWriter?) {
    id = presentation.id
    targets = presentation.alternatives.map(\.member.id)
    photo = presentation.photo
    round = presentation.round
    capture = Task {
      guard let writer, await presentation.retain(using: writer) else { return nil }
      return writer
    }
  }

  /// Pair previews come from the exact displayed comparison, never a second
  /// rendering of the gallery. These ephemeral samples have no saved attempt.
  init(pair: StudioComparison, round: UUID, conditions: [String: String], writer: StudioCorpusWriter) {
    let proof = pair.presentation
    id = proof.id
    targets = proof.candidates.map(\.id)
    photo = proof.context.photo
    self.round = round
    capture = Task {
      do {
        let projection = try await Task.detached(priority: .userInitiated) {
          let programs = pair.programs
          let candidates = try proof.candidates.enumerated().map { index, candidate in
            let geometry = try StudioPresentation.geometry(programs[index], context: proof.context)
            let digest = ExchangeDigest.hash(try DrawingArtifactCoding.encoder().encode(geometry))
            guard digest == proof.commitments[index].geometry else { throw CorpusError.invalid("Changed comparison geometry.") }
            return CorpusPresentedCandidate(id: candidate.id, previewPNG: pair.images[index], source: proof.context.photo,
              displayGeometry: geometry)
          }
          var facts = conditions
          facts["round"] = round.uuidString.lowercased()
          facts["renderer"] = proof.renderer
          facts["rubric"] = proof.rubric
          facts["presentation"] = proof.digest.description
          facts["reference"] = proof.context.reference.description
          facts["screenViewport"] = "Resizable A, prepared reference, B"
          facts["appearance"] = proof.context.appearance.source.rawValue
          return CorpusComparison(id: proof.id, candidates: candidates, prompt: proof.question, conditions: facts,
            source: proof.context.photo)
        }.value
        return await writer.record(projection) ? writer : nil
      } catch {
        writer.status.reportWrite(error)
        return nil
      }
    }
  }

  func settle() async { _ = await capture.value }

  func record(_ event: PopulationDecision, superseding: UUID? = nil, restoringKill: Bool = false) async {
    guard let writer = await capture.value else { return }
    let answer: CorpusAssessmentAnswer
    switch event.vote {
    case .preferFirst, .preferSecond:
      answer = .selected(targets[event.vote == .preferFirst ? 0 : 1])
    case .both: answer = .approved(targets)
    case .skip: answer = .abstained(reason: "Skip")
    case .reject, .neither: answer = .rejected(targets)
    case .clear where restoringKill: answer = .restored(event.targets)
    case .parent: answer = .approved(event.targets)
    default: return
    }
    _ = await writer.record(id: event.id, target: .comparison(id), answer: answer, superseding: superseding)
  }
}

extension PortraitAuthoringModel {
  func populationExposure(id: UUID = UUID(), for members: [PopulationMember], sheet: PopulationSheet,
    prompt: String, conditions: [String: String], admission: CorpusAdmission? = nil) -> StudioPopulationExposure? {
    guard let store = populationStore, acceptsChanges, !members.isEmpty,
      currentPhotoRef == sheet.record.summary.photo else { return nil }
    guard let writer = StudioCorpusWriter.begin(store.library, status: corpusCaptureStatus, admission: admission) else { return nil }
    let basis = StudioPopulationPresentation(id: id, sheet: sheet,
      review: population.selectedID == sheet.record.summary.id ? population.review : sheet.record.review,
      members: members, prompt: prompt, conditions: conditions)
    return StudioPopulationExposure(basis, writer: writer)
  }
}
