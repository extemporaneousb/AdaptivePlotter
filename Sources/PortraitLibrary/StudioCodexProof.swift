import DrawingLibrary
import Foundation
import ImageIO
import PlotterModel
import PortraitArtists
import PortraitCore

/// Holds the verified source locally. Only the PNG derived from the retained
/// raster crosses the model boundary; the original is for local provenance.
package struct StudioCodexPhoto: Sendable {
  package let frozen: FrozenImageInputRecord
  package let input: ArtistImageInput
  package let raster: PortraitRaster
  package let luminance: Data
  package let field: Size2<FieldSpace>
  package let png: Data

  package static func load(_ reference: ImageInputRef, photo: PhotoRef?, from library: DrawingLibrary) async throws -> Self {
    let frozen = try await library.input(reference)
    guard frozen.record.supportsSourceProjection else { throw StudioCodexError.cropUnavailable }
    return try await verify(frozen, photo: photo)
  }

  /// Use the same verified grayscale projection for a draft crop and for a
  /// saved variant. A draft has no Library input link until Save succeeds.
  package static func verify(_ frozen: FrozenImageInputRecord, photo: PhotoRef?) async throws -> Self {
    try Task.checkCancellation()
    let work = Task.detached(priority: .userInitiated) {
      try Task.checkCancellation()
      guard photo == nil || photo == frozen.photo.reference,
        // A fresh transform comes from the native factory. Its in-memory
        // input has no carrier admission yet. Both paths require the original
        // Photo's carrier proof and independently reproduce both matrices.
        frozen.photo.record.supportsSourceProjection,
        let original = frozen.photo.assets.first(where: { $0.descriptor.asset == frozen.photo.record.original }),
        let asset = frozen.assets.first(where: { $0.descriptor.asset == frozen.record.raster }),
        asset.descriptor.asset.encoding == "array-float64",
        let preparation = try ExchangeJSON.validate(frozen.record.originalJSON)["preparation"] as? [String: Any],
        preparation["id"] as? String == "adaptiveplotter.portrait-preparation",
        let revision = preparation["version"] as? String,
        ["portrait-analysis-v1", "portrait-analysis-v2"].contains(revision),
        let object = preparation["record"] as? String,
        let evidence = frozen.assets.first(where: { $0.descriptor.asset.object.description == object }) else {
        throw StudioCodexError.cropUnavailable
      }
      let raster = try JSONDecoder().decode(PortraitRaster.self, from: evidence.bytes)
      let field = try PortraitVectorizer.fieldExtent(for: raster)
      guard raster.analysisGeometry?.preprocessingRevision == revision,
        case .image(let input) = try PortraitDrawingImages.artistInput(data: original.bytes,
        raster: raster, fieldExtent: field, reference: .present(frozen.reference)) else { throw StudioCodexError.cropUnavailable }
      guard input.geometry.encodedSourceToInput == frozen.record.sourceToInput,
        input.geometry.inputToField == frozen.record.inputToField,
        raster.width == frozen.record.preparedSize.width, raster.height == frozen.record.preparedSize.height,
        raster.luminance.count * 8 == asset.bytes.count else { throw StudioCodexError.cropGeometry }
      let matches = asset.bytes.withUnsafeBytes { bytes in
        raster.luminance.enumerated().allSatisfy { index, value in
          UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self)) == value.bitPattern
        }
      }
      guard matches else { throw StudioCodexError.cropPixels }
      // The prepared pixels alone cannot prove the mask, EXIF orientation or
      // ordered operations. Reproduce the complete input commitment locally.
      let identity = ExchangeIdentity(issuer: frozen.reference.issuer, revision: frozen.reference.revision)
      guard try PortraitDrawingImages.input(raster: raster, field: field, data: original.bytes,
        photo: frozen.photo, identity: identity)?.reference == frozen.reference else { throw StudioCodexError.cropPixels }
      let png = try DrawingPreparedRaster.pngOrEncodedOriginal(asset)
      guard let image = CGImageSourceCreateWithData(png as CFData, nil),
        CGImageSourceGetType(image) as String? == "public.png" else { throw StudioCodexError.cropUnavailable }
      try Task.checkCancellation()
      return Self(frozen: frozen, input: input, raster: raster, luminance: asset.bytes, field: field, png: png)
    }
    return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
  }
}

package enum StudioCodexError: LocalizedError {
  case cropUnavailable, cropGeometry, cropPixels, identityMismatch, fieldMismatch

  package var errorDescription: String? {
    switch self {
    case .cropUnavailable: "The selected photo variant does not have a supported, verifiable prepared crop."
    case .cropGeometry: "The crop dimensions or transforms differ from the photo preparation."
    case .cropPixels: "The pixels differ from the prepared crop."
    case .identityMismatch: "Codex returned an identity that differs from the configured model."
    case .fieldMismatch: "The previously prepared field does not match this authoring field."
    }
  }
}

/// Local approval evidence is committed in the same journal as the selected
/// Drawing. Only its digest crosses Drawing Exchange. Prompts, responses and
/// correction history belong exclusively to consented corpus captures.
package struct StudioCodexProof: Codable, Sendable {
  package struct Verified: Sendable {
    package let drawing: Drawing
    package let attempt: UUID
    package let guideKind: CodexStrokeProfile.Guide?
    package let context: StudioComparisonContext
    package let input: FrozenImageInputRecord
    package let raster: PortraitRaster
    package let png: Data
  }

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
  private let attempt: UUID
  private let guideKind: CodexStrokeProfile.Guide?
  private let input: ImageInputRef
  private let context: StudioComparisonContext
  private let contextDigest: ExchangeDigest
  private let modelRevision: String
  private let reasoningEffort: String?
  private let programHash: String

  package init(context: StudioComparisonContext, photo: StudioCodexPhoto, result: ArtistResult) throws {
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

  static func approval(_ reference: DrawingRef, in library: isolated DrawingLibrary) throws -> (Drawing, Self) {
    let drawing = try library.drawing(reference)
    guard drawing.reference == reference, hasApprovalDigest(drawing),
      let row = try library.record(key(reference), maximumPayloadBytes: 65_536) else { throw invalid }
    let proof = try JSONDecoder().decode(Self.self, from: row.payload)
    guard try proof.record(for: drawing, reference: reference) == row else { throw invalid }
    return (drawing, proof)
  }

  package static func resolve(in library: DrawingLibrary, drawing reference: DrawingRef) async throws -> Verified {
    try Task.checkCancellation()
    let (drawing, proof) = try await approval(reference, in: library)
    let photo = try await StudioCodexPhoto.load(proof.input, photo: proof.context.photo, from: library)
    try proof.context.validate(input: photo.frozen)
    guard photo.field == proof.context.field, .hash(photo.png) == proof.context.reference else { throw invalid }
    try Task.checkCancellation()
    return .init(drawing: drawing, attempt: proof.attempt, guideKind: proof.guideKind, context: proof.context,
      input: photo.frozen, raster: photo.raster, png: photo.png)
  }
}
