import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore

package enum StudioCodexError: LocalizedError {
  case identityMismatch

  package var errorDescription: String? {
    "Codex returned an identity that differs from the configured model."
  }
}

/// Local approval evidence is committed in the same journal as the selected
/// Drawing. Only its digest crosses Drawing Exchange. Prompts, responses and
/// correction history belong exclusively to consented corpus captures.
package struct StudioCodexProof: Codable, Sendable {
  private struct Receipt: Codable {
    let profile: String
    let model: String
    let modelRevision: String
    let cliVersion: String?
    let reasoningEffort: String?
    let approval: ExchangeDigest?
  }

  private static let kind = "studio.codex.approval.v1"
  private static let profile = CodexStrokeProfile.producer + "/" + CodexStrokeProfile.revision
  private static var invalid: DrawingExchangeError { .invalidProducer("Unverified Studio Codex comparison") }
  let attempt: UUID
  let guideKind: CodexStrokeProfile.Guide?
  let input: ImageInputRef
  let context: StudioComparisonContext
  private let contextDigest: ExchangeDigest
  private let modelRevision: String
  private let reasoningEffort: String?
  private let programHash: String

  package init(context: StudioComparisonContext, photo: StudioPreparedPhoto, result: ArtistResult) throws {
    try context.validate(input: photo.frozen)
    let request = result.provenance
    let settings = try JSONDecoder().decode(CodexStrokeProfile.Settings.self, from: request.settingsJSON)
    guard let program = result.program, request.identity.artist == CodexStrokeProfile.producer,
      request.identity.revision == CodexStrokeProfile.revision, let model = request.identity.modelRevision,
      case .sample(let attempt) = request.attempt, request.target == nil, request.seed == nil,
      request.budget == context.budget, request.requestedSize == context.requestedSize,
      case let .image(digest, geometry, .present(reference)) = request.input,
      reference == photo.frozen.reference, digest == photo.input.digest, geometry == photo.input.geometry,
      settings.preparedPNG == context.reference, settings.targetObservation == nil,
      context.field == photo.field, settings.field == context.field, settings.style == context.style, settings.programID == program.id
    else { throw Self.invalid }
    self.attempt = attempt
    self.guideKind = settings.guideKind
    self.input = reference
    self.context = context
    self.contextDigest = try context.digest
    self.modelRevision = model
    self.reasoningEffort = settings.reasoningEffort
    self.programHash = program.contentHash.description
  }

  package static func producer(model: String, revision: String, cliVersion: String?,
    reasoningEffort: String? = nil, proof: StudioCodexProof?) throws -> DrawingProducerReceipt {
    let receipt = Receipt(profile: profile, model: model, modelRevision: revision, cliVersion: cliVersion,
      reasoningEffort: reasoningEffort ?? proof?.reasoningEffort, approval: try proof.map { .hash(try DrawingArtifactCoding.encoder().encode($0)) })
    return try .init(id: CodexStrokeProfile.producer, version: CodexStrokeProfile.revision,
      recordJSON: DrawingArtifactCoding.encoder().encode(receipt))
  }

  private static func receipt(_ drawing: Drawing) throws -> Receipt {
    guard drawing.producer.id == CodexStrokeProfile.producer,
      drawing.producer.version == CodexStrokeProfile.revision, case .present = drawing.input,
      drawing.parent == .none, drawing.requiredFeatures.isEmpty else { throw invalid }
    let receipt = try JSONDecoder().decode(Receipt.self, from: drawing.producer.originalJSON)
    guard receipt.profile == profile, receipt.approval != nil else { throw invalid }
    return receipt
  }

  /// Discovery only. A receipt alone never establishes eligibility.
  package static func hasApprovalDigest(_ drawing: Drawing) -> Bool {
    (try? receipt(drawing)) != nil
  }

  private static func key(_ ref: DrawingRef) -> DrawingLibraryRecordKey {
    .init(kind: kind, id: PortraitVectorizer.stableID(kind + "|" + ref.digest.description))
  }

  private func record(for drawing: Drawing, reference: DrawingRef) throws -> DrawingLibraryRecord {
    let receipt = try Self.receipt(drawing)
    let payload = try DrawingArtifactCoding.encoder().encode(self)
    let program = drawing.program
    let size = try context.requestedSize.map { try Size2<FieldSpace>(width: $0.width, height: $0.height) }
    guard receipt.reasoningEffort == reasoningEffort, receipt.approval == .hash(payload), receipt.model + "/" + receipt.modelRevision == modelRevision,
      contextDigest == (try context.digest), drawing.input == .present(input),
      drawing.units == (try DrawingUnits(intendedPhysicalFieldMM: size)),
      program.source == CodexStrokeProfile.source, program.contentHash.description == programHash,
      program.fieldExtent == context.field, !program.strokes.isEmpty,
      program.strokes.count <= context.budget.maximumStrokes,
      program.strokes.reduce(0, { $0 + $1.path.points.count }) <= context.budget.maximumPoints,
      program.strokes.allSatisfy({ $0.style == context.style }) else { throw Self.invalid }
    return .init(kind: Self.kind, id: Self.key(reference).id, payload: payload,
      drawings: [reference], photos: [context.photo], inputs: [input])
  }

  func retain(_ drawing: Drawing, reason: String, closure: DrawingLibraryRetainedClosure,
    intent: DrawingLibraryRetentionIntent, in library: isolated DrawingLibrary) throws -> DrawingLibraryRetention {
    try Task.checkCancellation()
    try library.open()
    try Task.checkCancellation()
    let prepared = try library.prepareRetention(drawing, reason: reason, closure: closure, intent: intent)
    let record = try record(for: prepared.drawing, reference: prepared.reference)
    if let old = try library.record(record.key, maximumPayloadBytes: 65_536), old != record { throw Self.invalid }
    return try library.commitRetention(prepared, records: [record])
  }

  static func approval(_ drawing: Drawing, reference: DrawingRef, in library: isolated DrawingLibrary) throws -> Self {
    guard drawing.reference == reference, hasApprovalDigest(drawing),
      let row = try library.record(key(reference), maximumPayloadBytes: 65_536) else { throw invalid }
    let proof = try JSONDecoder().decode(Self.self, from: row.payload)
    guard try proof.record(for: drawing, reference: reference) == row else { throw invalid }
    return proof
  }
}
