import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore

/// A local comparison is a claim about a particular invocation. A portable
/// producer receipt alone cannot authorize a vote, even for a known artist.
package struct StudioArtistProof: Codable, Sendable {
  package struct Verified: Sendable {
    package let drawing: Drawing
    package let attempt: UUID
    package let guideKind: CodexStrokeProfile.Guide?
    package let context: StudioComparisonContext
    package let input: FrozenImageInputRecord
    package let raster: PortraitRaster
    package let png: Data
  }

  struct Approval {
    let drawing: Drawing
    let attempt: UUID
    let context: StudioComparisonContext
    let input: ImageInputRef
    let guideKind: CodexStrokeProfile.Guide?
  }

  private static let kind = "studio.artist.invocation.v1"
  private static var invalid: DrawingExchangeError { .invalidProducer("Unverified artist invocation") }
  let attempt: UUID
  let context: StudioComparisonContext
  private let input: ImageInputRef
  private let receipt: ExchangeDigest
  private let program: ExchangeDigest

  package static func canRequestComparison(_ drawing: Drawing) -> Bool {
    StudioCodexProof.hasApprovalDigest(drawing) || StudioArtists.carriesInvocation(drawing)
  }

  private static func key(_ ref: DrawingRef) -> DrawingLibraryRecordKey {
    .init(kind: kind, id: PortraitVectorizer.stableID(kind + "|" + ref.digest.description))
  }

  /// No prompt, artist settings, original image or device configuration belongs in this row.
  private func record(_ drawing: Drawing, reference: DrawingRef) throws -> DrawingLibraryRecord {
    guard drawing.reference == reference, drawing.parent == .none, drawing.requiredFeatures.isEmpty,
      drawing.producer.record == receipt, drawing.input == .present(input),
      drawing.units == (try context.units),
      ExchangeDigest(drawing.programDigest) == program, drawing.program.fieldExtent == context.field,
      drawing.program.strokes.allSatisfy({ $0.style == context.style && $0.semanticRole == .drawing })
    else { throw Self.invalid }
    try StudioArtists.validateInvocation(drawing, input: input, attempt: attempt,
      budget: context.budget, size: context.requestedSize)
    try ArtistHost.validateBudget(StrokeCompiler.decompile(drawing.program), budget: context.budget, target: nil)
    return try .init(kind: Self.kind, id: Self.key(reference).id, payload: DrawingArtifactCoding.encoder().encode(self),
      drawings: [reference], photos: [context.photo], inputs: [input])
  }

  /// Use the same receipt and sample policy for an in-memory comparison and
  /// an explicit save. Only the save writes an invocation row to the Library.
  private static func invocation(_ draft: StudioArtistDraft<ArtistArtwork>) throws -> Self? {
    let drawing = draft.drawing
    let request = draft.provenance
    guard draft.artifacts.program == drawing.program, drawing.reference == nil,
      try StudioArtists.artistReceipt(request, program: drawing.program) == drawing.producer else { throw invalid }
    guard let frozen = draft.pendingInput, case .sample(let attempt) = request.attempt,
      request.budget == StudioComparisonContext.limits, request.target == nil else { return nil }
    let context = try StudioComparisonContext(input: frozen, field: drawing.program.fieldExtent,
      style: drawing.program.strokes[0].style, requestedSize: request.requestedSize)
    return Self(attempt: attempt, context: context, input: frozen.reference, receipt: drawing.producer.record,
      program: ExchangeDigest(drawing.programDigest))
  }

  static func resolve(in library: DrawingLibrary, draft: StudioArtistDraft<ArtistArtwork>) async throws -> Verified {
    guard let proof = try invocation(draft), let frozen = draft.pendingInput,
      case let .image(digest, geometry, .present(reference)) = draft.provenance.input,
      reference == proof.input, draft.drawing.input == .present(reference) else { throw invalid }
    let original = try await library.photo(proof.context.photo)
    guard original.reference == frozen.photo.reference, original.record.original.object == digest else { throw invalid }
    let crop = try await StudioPreparedPhoto.verify(frozen, photo: original.reference)
    guard crop.input.geometry == geometry, crop.field == proof.context.field, .hash(crop.png) == proof.context.reference
    else { throw invalid }
    return .init(drawing: draft.drawing, attempt: proof.attempt, guideKind: nil, context: proof.context,
      input: frozen, raster: crop.raster, png: crop.png)
  }

  /// Save is explicit. Only a matched photo trial earns a comparison record.
  /// The record and Drawing are published in one existing Library transaction.
  package static func retain(_ draft: StudioArtistDraft<ArtistArtwork>, in library: isolated DrawingLibrary,
    title: String, intent: DrawingLibraryRetentionIntent) throws -> DrawingRef {
    try Task.checkCancellation()
    try library.open()
    let drawing = draft.drawing
    let proof = try invocation(draft)
    let closure = draft.pendingInput.map { DrawingLibraryRetainedClosure(input: $0) } ?? .empty
    let prepared = try library.prepareRetention(drawing, title: title, reason: "artist",
      closure: closure, intent: intent)
    var records = [DrawingLibraryRecord]()
    do {
      if let proof {
        let row = try proof.record(prepared.drawing, reference: prepared.reference)
        if let old = try library.record(row.key, maximumPayloadBytes: 65_536), old != row { throw invalid }
        records.append(row)
      }
      try Task.checkCancellation()
    } catch {
      library.discardPending(intent.id)
      throw error
    }
    return try library.commitRetention(prepared, records: records).reference
  }

  /// Hosted drawings must retain their separate operator approval. Imported
  /// receipts cannot acquire that approval through the local artist path.
  static func approval(_ reference: DrawingRef, in library: isolated DrawingLibrary) throws -> Approval {
    let drawing = try library.drawing(reference)
    guard drawing.reference == reference else { throw invalid }
    if drawing.producer.id == CodexStrokeProfile.producer {
      let proof = try StudioCodexProof.approval(drawing, reference: reference, in: library)
      return Approval(drawing: drawing, attempt: proof.attempt, context: proof.context,
        input: proof.input, guideKind: proof.guideKind)
    }
    guard let row = try library.record(key(reference), maximumPayloadBytes: 65_536) else { throw invalid }
    let proof = try JSONDecoder().decode(Self.self, from: row.payload)
    guard try proof.record(drawing, reference: reference) == row else { throw invalid }
    return Approval(drawing: drawing, attempt: proof.attempt, context: proof.context, input: proof.input, guideKind: nil)
  }

  package static func resolve(in library: DrawingLibrary, drawing reference: DrawingRef) async throws -> Verified {
    try Task.checkCancellation()
    let proof = try await approval(reference, in: library)
    let photo = try await StudioPreparedPhoto.load(proof.input, photo: proof.context.photo, from: library)
    try proof.context.validate(input: photo.frozen)
    guard photo.field == proof.context.field, .hash(photo.png) == proof.context.reference else { throw invalid }
    try Task.checkCancellation()
    return .init(drawing: proof.drawing, attempt: proof.attempt, guideKind: proof.guideKind, context: proof.context,
      input: photo.frozen, raster: photo.raster, png: photo.png)
  }
}

extension StudioPreparedPhoto {
  package static func load(_ reference: ImageInputRef, photo: PhotoRef?, from library: DrawingLibrary) async throws -> Self {
    let frozen = try await library.input(reference)
    guard frozen.record.supportsSourceProjection else { throw StudioCropError.cropUnavailable }
    return try await verify(frozen, photo: photo)
  }
}
