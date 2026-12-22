import CryptoKit
import Foundation
import ImageIO
import PlotterModel
import PortraitCore

/// One prepared crop, independent of the UUID assigned to its ImageInput.
/// Only the proof travels with a decision. The Photo and original preparation
/// stay with their ordinary owner, and no prompt or pixel bytes are encoded.
package struct StudioComparisonContext: Codable, Equatable, Sendable {
  package static let limits = ArtistBudget.comparison
  package let photo: PhotoRef
  package let original: ExchangeDigest
  package let raster: ExchangeDigest
  package let mask: ExchangeDigest?
  package let dimensions: ExchangeDimensions
  package let sourceToInput: ExchangeTransform
  package let inputToField: ExchangeTransform
  package let preparation: ExchangeDigest
  package let reference: ExchangeDigest
  package let field: Size2<FieldSpace>
  package let style: StrokeStyle
  package let requestedSize: Size2<MachineSpace>?
  package let budget: ArtistBudget
  package let appearance: DrawingStrokeAppearance
  package let target: DrawingTarget?
  package var digest: ExchangeDigest { get throws { .hash(try DrawingArtifactCoding.encoder().encode(self)) } }

  package init(input: FrozenImageInputRecord, field: Size2<FieldSpace>, style: StrokeStyle,
    requestedSize: Size2<MachineSpace>?) throws {
    let record = input.record
    var facts = try ExchangeJSON.validate(record.originalJSON)
    guard record.photo == input.photo.reference,
      let basis = facts["pixelBasis"] as? [String: Any], basis["orientation"] as? String == "up",
      (facts["requiredFeatures"] as? [String])?.isEmpty == true,
      facts.removeValue(forKey: "ref") != nil else { throw CorpusError.invalid("Unavailable prepared input.") }
    // Keep every operation, descriptor, mask and preparation receipt in the
    // commitment. Only the ImageInput's own occurrence can differ.
    preparation = .hash(try JSONSerialization.data(withJSONObject: facts, options: [.sortedKeys, .withoutEscapingSlashes]))
    photo = record.photo
    original = input.photo.record.original.object
    raster = record.raster.object
    mask = record.mask?.object
    dimensions = record.preparedSize
    sourceToInput = record.sourceToInput
    inputToField = record.inputToField
    reference = .hash(try Self.png(input))
    self.field = field
    self.style = style
    self.requestedSize = requestedSize
    budget = Self.limits
    appearance = .unknown
    target = nil
    try validatePolicy()
  }

  fileprivate static func png(_ input: FrozenImageInputRecord) throws -> Data {
    let record = input.record
    guard let asset = input.assets.first(where: { $0.descriptor.asset == record.raster }),
      ["array-float64", "raw-gray8"].contains(record.raster.encoding),
      asset.descriptor.dimensions == record.preparedSize,
      record.mask.map({ mask in input.assets.contains { $0.descriptor.asset == mask &&
        $0.descriptor.dimensions == record.preparedSize } }) ?? true else {
      throw CorpusError.invalid("Missing comparison pixels or mask.")
    }
    return try DrawingPreparedRaster.pngOrEncodedOriginal(asset)
  }

  fileprivate func validatePolicy() throws {
    let width = Double(dimensions.width), height = Double(dimensions.height)
    guard budget == Self.limits, appearance == .unknown, target == nil, width > 0, height > 0,
      inputToField.values == [field.width / width, 0, 0, 0, -field.height / height, field.height, 0, 0, 1],
      requestedSize.map({ field.preservesAspect(at: $0) }) ?? true
    else { throw CorpusError.invalid("The comparison crop, field, appearance or limits differ.") }
  }

  package func validate(input: FrozenImageInputRecord) throws {
    guard try Self(input: input, field: field, style: style, requestedSize: requestedSize) == self else {
      throw CorpusError.invalid("The prepared image does not match this comparison.")
    }
  }

  package var units: DrawingUnits {
    get throws {
      let size = try requestedSize.map { try Size2<FieldSpace>(width: $0.width, height: $0.height) }
      return try DrawingUnits(intendedPhysicalFieldMM: size)
    }
  }

  /// Both sides of a comparison have exactly the same pen, scale and limits.
  /// The context can come from a decoded task, so verify its policy on every entry.
  package func artwork(_ program: DrawingProgram) throws -> ArtistArtwork {
    try validatePolicy()
    guard program.fieldExtent == field, program.strokes.allSatisfy({ $0.style == style }) else {
      throw CorpusError.invalid("Mismatched field or pen.")
    }
    do {
      try ArtistHost.validateBudget(StrokeCompiler.decompile(program), budget: budget, target: target)
    } catch is ArtistDiagnostic {
      throw CorpusError.invalid("Candidate exceeds the comparison budget.")
    }
    return try ArtistArtwork(program, units: units, target: target)
  }
}

/// Commitments to an ordered, versioned Studio presentation. A decoded digest
/// detects changed order and stale exposures. Its owner must also independently
/// replay the sources and compare the entire result before accepting a decision.
package struct StudioPresentation: Codable, Equatable, Identifiable, Sendable {
  package enum Purpose: String, Codable, Sendable { case ordinary, diagnostic, privateOnly }
  package enum Source: Codable, Equatable, Sendable {
    /// Historical ballots only. New comparisons never depend on a population.
    case member(round: UUID, member: UUID, pool: ExchangeDigest, indices: [Int])
    case flow(revision: String)
    case saved(DrawingRef)
    /// A local trial records its invocation and displayed commitments. The
    /// program, source pixels and private instructions remain transient.
    case draft
  }

  package struct Candidate: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let attempt: UUID
    package let source: Source
    package let priorPreview: Bool
    package let artist: ArtistIdentity?
    // The same invocation survives an explicit Save. Historical presentations
    // predate the shared receipt and keep their original encoded bytes.
    package let receipt: ExchangeDigest?

    package init(id: UUID, attempt: UUID, source: Source, priorPreview: Bool, artist: ArtistIdentity? = nil,
      receipt: ExchangeDigest? = nil) {
      self.id = id
      self.attempt = attempt
      self.source = source
      self.priorPreview = priorPreview
      self.artist = artist
      self.receipt = receipt
    }
  }

  package struct Commitment: Codable, Equatable, Sendable {
    package let input: ImageInputRef
    package let program: ExchangeDigest
    package let geometry: ExchangeDigest
    package let preview: ExchangeDigest
    package let strokes: Int
    package let points: Int

    /// Replay uses this same projection to bind the ballot to what
    /// was displayed. Serialized geometry never supplies the pixels.
    package static func render(_ artwork: ArtistArtwork, input: ImageInputRef) throws -> (proof: Self, image: Data) {
      let program = artwork.program
      let geometry = try CorpusPresentedGeometry(artwork: artwork)
      let image = try artwork.referencePNG()
      let proof = try Self(input: input, program: ExchangeDigest(program.contentHash),
        geometry: .hash(DrawingArtifactCoding.encoder().encode(geometry)), preview: .hash(image),
        strokes: program.strokes.count, points: program.strokes.reduce(0) { $0 + $1.path.points.count })
      return (proof, image)
    }
  }

  package struct Exposure: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let presentation: UUID
    package let epoch: UUID
    package let digest: ExchangeDigest
  }

  private struct Facts: Codable, Equatable, Sendable {
    let version: Int
    let id: UUID
    let epoch: UUID
    let purpose: Purpose
    let rubric: String
    let question: String
    let renderer: String
    let context: StudioComparisonContext
    let candidates: [Candidate]
    let commitments: [Commitment]
    var digest: ExchangeDigest { get throws { .hash(try DrawingArtifactCoding.encoder().encode(self)) } }
  }

  package static let questionRevision = "studio-crop-preference/1"
  private static let wording = "Which drawing do you prefer for this crop?"
  private static let legacyRevision = "studio-crop-likeness/1"
  private static let legacyWording = "Which drawing better captures the prepared photo?"
  private let facts: Facts
  package let digest: ExchangeDigest
  package var id: UUID { facts.id }
  package var epoch: UUID { facts.epoch }
  package var purpose: Purpose { facts.purpose }
  package var rubric: String { facts.rubric }
  package var question: String { facts.question }
  package var renderer: String { facts.renderer }
  package var context: StudioComparisonContext { facts.context }
  package var candidates: [Candidate] { facts.candidates }
  package var commitments: [Commitment] { facts.commitments }
  package var aliases: Bool { commitments.count == 2 && commitments[0].preview == commitments[1].preview }

  package static func geometry(_ program: DrawingProgram, context: StudioComparisonContext) throws -> CorpusPresentedGeometry {
    try CorpusPresentedGeometry(artwork: context.artwork(program))
  }

  package static func make(context: StudioComparisonContext, epoch: UUID, candidates: [Candidate],
    programs: [DrawingProgram], inputs: [FrozenImageInputRecord], id: UUID = UUID(), purpose: Purpose = .ordinary, replaying previous: StudioPresentation? = nil)
    throws -> (presentation: Self, images: [Data], reference: Data) {
    guard candidates.count == 2, programs.count == 2, inputs.count == 2 else {
      throw CorpusError.invalid("A comparison needs exactly two alternatives.")
    }
    // Admit both sides before rasterizing either side. This also covers a fresh
    // matched baseline and a reversed or renewed pair.
    let artworks = try candidates.indices.map { index in
      try Task.checkCancellation()
      try context.validate(input: inputs[index])
      let program = programs[index]
      if case .member(_, let member, _, _) = candidates[index].source, program.id.rawValue != member {
        throw CorpusError.invalid("Wrong population occurrence.")
      }
      return try context.artwork(program)
    }
    var commitments: [Commitment] = [], images: [Data] = []
    for (index, artwork) in artworks.enumerated() {
      try Task.checkCancellation()
      let rendered = try Commitment.render(artwork, input: inputs[index].reference)
      images.append(rendered.image)
      commitments.append(rendered.proof)
    }
    let facts = Facts(version: 2, id: id, epoch: epoch, purpose: purpose,
      rubric: previous?.rubric ?? questionRevision, question: previous?.question ?? wording,
      renderer: CorpusPresentedGeometry.renderer, context: context, candidates: candidates, commitments: commitments)
    let result = try Self(facts: facts, digest: facts.digest)
    try result.validate()
    return (result, images, try StudioComparisonContext.png(inputs[0]))
  }

  package func validate() throws {
    try context.validatePolicy()
    let current = rubric == Self.questionRevision && question == Self.wording
    let historical = rubric == Self.legacyRevision && question == Self.legacyWording
    guard facts.version == 2, current || historical, renderer == CorpusPresentedGeometry.renderer,
      candidates.count == 2, commitments.count == 2, candidates[0].id != candidates[1].id,
      candidates[0].attempt != candidates[1].attempt else { throw CorpusError.invalid("Invalid Studio comparison.") }
    var flows = 0
    for (candidate, proof) in zip(candidates, commitments) {
      guard (1...context.budget.maximumStrokes).contains(proof.strokes),
        (2 * proof.strokes...context.budget.maximumPoints).contains(proof.points)
      else { throw CorpusError.invalid("The presentation exceeds its limits.") }
      if let artist = candidate.artist {
        guard current, candidate.receipt != nil, !artist.artist.isEmpty, !artist.revision.isEmpty,
          artist.artist.utf8.count <= 512, artist.revision.utf8.count <= 512,
          (artist.modelRevision?.utf8.count ?? 0) <= 1024 else {
          throw CorpusError.invalid("Invalid comparison artist identity.")
        }
      }
      switch candidate.source {
      case .draft:
        guard current, candidate.artist != nil, candidate.id == candidate.attempt, candidate.priorPreview else {
          throw CorpusError.invalid("The draft occurrence is not identified.")
        }
      case .member(_, let member, _, let indices):
        guard candidate.artist == nil, candidate.receipt == nil, member == candidate.id, candidate.priorPreview,
          indices.count == proof.strokes,
          indices.first.map({ $0 >= 0 }) == true, zip(indices, indices.dropFirst()).allSatisfy({ $0 < $1 })
        else { throw CorpusError.invalid("Invalid ordered population marks.") }
      case .saved(let ref):
        guard (candidate.artist != nil) == current, (candidate.receipt != nil) == current,
          candidate.id == ref.revision, candidate.priorPreview else {
          throw CorpusError.invalid("The saved occurrence is not identified.")
        }
      case .flow(let revision):
        flows += 1
        guard candidate.artist == nil, candidate.receipt == nil, flows <= 1, candidate.id == candidate.attempt,
          !revision.isEmpty, revision.utf8.count <= 128 else {
          throw CorpusError.invalid("Invalid native attempt.")
        }
      }
    }
    guard try digest == facts.digest else { throw CorpusError.invalid("The ordered presentation has changed.") }
  }

  // A presentation has one idempotent ticket. The digest already includes
  // the random occurrence and epoch as well as the ordered display proofs.
  private var exposureID: UUID {
    var bytes = Array(SHA256.hash(data: Data("studio-display/2|\(digest)".utf8)).prefix(16))
    bytes[6] = bytes[6] & 0x0f | 0x80
    bytes[8] = bytes[8] & 0x3f | 0x80
    return UUID(uuid: bytes.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) })
  }

  /// Call from the displayed view, never from preparation. The live session
  /// owns the returned token and consumes it once for every terminal action.
  package func displayed(images: [Data], reference: Data, epoch: UUID) throws -> Exposure {
    try validate()
    let side = CorpusPresentedGeometry.referenceViewportSide
    guard epoch == self.epoch, images.count == 2, ExchangeDigest.hash(reference) == context.reference else {
      throw CorpusError.invalid("Stale or incomplete comparison.")
    }
    func decode(_ bytes: Data, width: Int, height: Int) throws {
      guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
        CGImageSourceGetType(source) as String? == "public.png", CGImageSourceGetCount(source) == 1,
        let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
        image.width == width, image.height == height else { throw CorpusError.invalid("Undecodable comparison.") }
    }
    try decode(reference, width: context.dimensions.width, height: context.dimensions.height)
    for (image, proof) in zip(images, commitments) {
      guard ExchangeDigest.hash(image) == proof.preview else { throw CorpusError.invalid("Displayed side changed.") }
      try decode(image, width: side, height: side)
    }
    return .init(id: exposureID, presentation: id, epoch: epoch, digest: digest)
  }

  package func validate(exposure: Exposure, epoch: UUID) throws {
    try validate()
    guard self.epoch == epoch, exposure.presentation == id, exposure.epoch == epoch,
      exposure.digest == digest, exposure.id == exposureID else {
      throw CorpusError.invalid("The choice belongs to a different presentation.")
    }
  }
}
