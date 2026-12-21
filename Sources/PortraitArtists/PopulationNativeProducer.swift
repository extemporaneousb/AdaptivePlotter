import Foundation
import PlotterModel
import PortraitCore

/// Verifies custody and binds a frozen selection to the original photo and
/// receipt. Neither review nor publication reruns the mark sources.
package struct PopulationNativeProducer: Sendable {
  package struct Evidence: Sendable {
    package struct Mark: Equatable, Sendable {
      package let index: Int
      package let stroke: StrokeID
    }
    package let candidateID: UUID
    package let pool: ExchangeDigest
    // Array position is the ordinal for both the reviewed and saved paths.
    package let marks: [Mark]
  }

  // Read the durable producer identity. Never accept unbound paths or a
  // separate candidate, input or seed override alongside the receipt.
  private struct Membership: Decodable {
    struct Round: Decodable { let root: UUID; let photo: PhotoRef }
    let round: Round
    let member: PopulationMember
    let pool: ExchangeDigest
    let seed: UInt64
    let style: StrokeStyle?
    let nominalPenWidthMM: Double?
  }

  private let host: ArtistHost
  init(host: ArtistHost) { self.host = host }

  package func produce(photo: FrozenPhotoRecord, source: Data, pool: PortraitLinePool,
    index: PopulationIndex, provenance: Data, budget: ArtistBudget = .standard,
    attempt: ArtistAttempt = .replay, capture: ArtistCapture? = nil)
    async throws -> StudioArtistDraft<Evidence> {
    try Task.checkCancellation()
    let selection = try JSONDecoder().decode(Membership.self, from: provenance)
    let raster = pool.raster
    try raster.validateAnalysisEvidence()
    guard selection.round.photo == photo.reference, ExchangeDigest.hash(source) == photo.record.original.object,
      raster.provenance.hasPrefix("image=\(photo.record.original.object)|"),
      raster.sourceCropExtent != nil, raster.analysisGeometry != nil else {
      throw DrawingExchangeError.digestMismatch("Population analysis and photo")
    }
    guard let style = selection.style else { throw PopulationError.invalidHistory }
    try Self.verifyPool(selection, pool: pool, index: index)
    let artist = try PopulationSelection(index: index, member: selection.member, style: style,
      provenance: provenance, nominalPenWidthMM: selection.nominalPenWidthMM, populationSeed: selection.seed)
    let route = StudioArtists.population.descriptor
    guard route.availability(.photo).ready else { throw DrawingExchangeError.invalidProducer(route.id) }
    let receipt = try DrawingProducerReceipt(id: route.id, version: route.revision, recordJSON: provenance)
    let extent = artist.document.fieldExtent
    let request = ArtistRequest(input: try PortraitDrawingImages.artistInput(data: source,
      raster: raster, fieldExtent: extent), settings: artist.settings,
      identity: PopulationSelection.identity, seed: selection.seed,
      attempt: attempt, budget: budget, capture: capture)
    if let capture, let analysis = try? PortraitCandidateCoding.encoder().encode(raster) {
      await capture.record(.artifact(.analysis, analysis))
    }
    let authored = try await host.draw(artist, request: request)
    let program = try authored.requireProgram()
    guard program.id == authored.document.id, program.fieldExtent == authored.document.fieldExtent,
      program.source == authored.document.source, program.strokes == authored.document.strokes else {
      throw PopulationError.invalidHistory
    }
    _ = try ArtistArtwork(program)
    guard let prepared = try PortraitDrawingImages.input(result: .init(raster: raster, program: program),
      data: source, photo: photo, identity: .init(issuer: photo.reference.issuer, revision: selection.round.root)) else {
      throw DrawingExchangeError.missingAsset("Population image input")
    }
    // Genetic parents are transient candidates recorded in the producer JSON.
    // A Drawing parent is reserved for a real retained revision.
    let drawing = try Drawing(program: program, input: .present(prepared.reference), parent: .none,
      producer: receipt, units: DrawingUnits(nominalPenWidthMM: selection.nominalPenWidthMM))
    let proof = Evidence(candidateID: selection.member.id, pool: selection.pool,
      marks: zip(selection.member.lines, program.strokes).map {
        .init(index: $0, stroke: $1.id)
      })
    return try .init(drawing: drawing, artifacts: proof,
      provenance: authored.provenance.bindingImageInput(prepared.reference), pendingInput: prepared, use: authored.use)
  }

  private static func verifyPool(_ selection: Membership, pool: PortraitLinePool, index: PopulationIndex) throws {
    guard index.matches(pool), try ExchangeDigest.hash(DrawingArtifactCoding.encoder().encode(pool)) == selection.pool else {
      throw PopulationError.invalidHistory
    }
  }

  /// Verify an existing publication without compiling it or running a kernel.
  /// Old receipts predate explicit style fields. The retained program supplies
  /// their uniform style and the original receipt bytes still derive every ID.
  package static func verify(_ drawing: Drawing, photo: FrozenPhotoRecord, pool: PortraitLinePool, index: PopulationIndex) throws {
    let bytes = drawing.producer.originalJSON
    let selection = try JSONDecoder().decode(Membership.self, from: bytes)
    let program = drawing.program, route = StudioArtists.population.descriptor
    guard drawing.producer.id == route.id, drawing.producer.version == route.revision, drawing.parent == .none,
      selection.round.photo == photo.reference,
      let source = photo.assets.first(where: { $0.descriptor.asset == photo.record.original })?.bytes,
      let prepared = try PortraitDrawingImages.input(raster: pool.raster, field: fieldExtent(for: pool.raster),
        data: source, photo: photo, identity: .init(issuer: photo.reference.issuer, revision: selection.round.root)),
      drawing.input == .present(prepared.reference),
      let style = selection.style ?? program.strokes.first?.style, style.nominalLineWidth == pool.fieldWidth,
      selection.style == nil || drawing.units.nominalPenWidthMM == selection.nominalPenWidthMM else {
      throw PopulationError.invalidHistory
    }
    // Preserve the original receipt's geometry contract. A historical
    // publication is evidence, never permission to issue a new plot.
    try verifyPool(selection, pool: pool, index: index)
    try PopulationSelection.verifyPublished(program, index: index, member: selection.member,
      style: style, provenance: bytes)
  }

  package static func fieldPath(_ path: [CGPoint], field: Size2<FieldSpace>) throws -> [Point2<FieldSpace>] {
    try path.map { try Point2(x: $0.x * field.width, y: (1 - $0.y) * field.height) }
  }

  package static func fieldExtent(for raster: PortraitRaster) throws -> Size2<FieldSpace> {
    let aspect = raster.sourceCropExtent?.aspectRatio ?? Double(raster.width) / Double(raster.height)
    return try Size2(width: 100 * aspect, height: 100)
  }
}
