import Foundation
import PlotterModel
import PortraitCore

/// Freezes a selected population member. Its reviewed paths are authoritative.
/// Saving never runs the artist again, including after an algorithm update.
package struct PopulationNativeProducer: Sendable {
  package struct Evidence: Sendable {
    package struct Mark: Equatable, Sendable {
      package let index: Int
      package let displayed: StrokeID
      package let stroke: StrokeID
    }
    package static func displayedID(pool: ExchangeDigest, index: Int) -> StrokeID {
      StrokeID(PortraitVectorizer.stableID("population|\(pool)|mark=\(index)"))
    }
    package let candidateID: UUID
    package let pool: ExchangeDigest
    // Array position is the ordinal for both the reviewed and saved paths.
    package let marks: [Mark]
  }

  private struct Settings: Codable, Sendable {
    let candidateID: UUID
    let style: StrokeStyle
    let nominalPenWidthMM: Double?
    let provenance: Data
    let populationSeed: UInt64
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
    guard let style = selection.style, style.nominalLineWidth == pool.fieldWidth else {
      throw PopulationError.invalidHistory
    }
    let paths = try Self.reviewedPaths(selection, pool: pool, index: index)
    let settings = Settings(candidateID: selection.member.id, style: style, nominalPenWidthMM: selection.nominalPenWidthMM,
      provenance: provenance, populationSeed: selection.seed)
    let route = StudioArtists.population.descriptor
    guard route.availability(.photo).ready else { throw DrawingExchangeError.invalidProducer(route.id) }
    let receipt = try DrawingProducerReceipt(id: route.id, version: route.revision, recordJSON: provenance)
    let extent = try Self.fieldExtent(for: raster)
    let request = ArtistRequest(input: try PortraitDrawingImages.artistInput(data: source,
      raster: raster, fieldExtent: extent), settings: settings,
      identity: ArtistIdentity(artist: route.id, revision: route.revision), seed: selection.seed,
      attempt: attempt, budget: budget, capture: capture)
    if let capture, let analysis = try? PortraitCandidateCoding.encoder().encode(raster) {
      await capture.record(.artifact(.analysis, analysis))
    }
    let authored = try await host.draw(Selection(raster: raster, paths: paths), request: request)
    let program = try authored.requireProgram()
    guard program.id == authored.document.id, program.fieldExtent == authored.document.fieldExtent,
      program.source == authored.document.source, program.strokes == authored.document.strokes else {
      throw PopulationError.invalidHistory
    }
    guard let prepared = try PortraitDrawingImages.input(result: .init(raster: raster, program: program),
      data: source, photo: photo, identity: .init(issuer: photo.reference.issuer, revision: selection.round.root)) else {
      throw DrawingExchangeError.missingAsset("Population image input")
    }
    // Genetic parents are transient candidates recorded in the producer JSON.
    // A Drawing parent is reserved for a real retained revision.
    let drawing = try Drawing(program: program, input: .present(prepared.reference), parent: .none,
      producer: receipt, units: DrawingUnits(nominalPenWidthMM: settings.nominalPenWidthMM))
    let proof = Evidence(candidateID: selection.member.id, pool: selection.pool,
      marks: zip(selection.member.lines, program.strokes).map {
        .init(index: $0, displayed: Evidence.displayedID(pool: selection.pool, index: $0), stroke: $1.id)
      })
    return try .init(drawing: drawing, artifacts: proof,
      provenance: authored.provenance.bindingImageInput(prepared.reference), pendingInput: prepared, use: authored.use)
  }

  private static func reviewedPaths(_ selection: Membership, pool: PortraitLinePool, index: PopulationIndex)
    throws -> [[CGPoint]] {
    guard try ExchangeDigest.hash(DrawingArtifactCoding.encoder().encode(pool)) == selection.pool else {
      throw PopulationError.invalidHistory
    }
    let paths = try index.checkedPaths(for: selection.member)
    let marks = pool.order.flatMap { pool.bank.layers[$0] ?? [] }
    for (line, path) in zip(selection.member.lines, paths) {
      guard marks.indices.contains(line), marks[line].points == path else { throw PopulationError.invalidHistory }
    }
    return paths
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
    let expected = try document(raster: pool.raster, paths: reviewedPaths(selection, pool: pool, index: index),
      style: style, candidateID: selection.member.id, provenance: bytes)
    guard expected.id == program.id, expected.fieldExtent == program.fieldExtent,
      expected.source == program.source, expected.strokes == program.strokes else {
      throw PopulationError.invalidHistory
    }
  }

  package static func fieldPath(_ path: [CGPoint], field: Size2<FieldSpace>) throws -> [Point2<FieldSpace>] {
    try path.map { try Point2(x: $0.x * field.width, y: (1 - $0.y) * field.height) }
  }

  package static func fieldExtent(for raster: PortraitRaster) throws -> Size2<FieldSpace> {
    let aspect = raster.sourceCropExtent?.aspectRatio ?? Double(raster.width) / Double(raster.height)
    return try Size2(width: 100 * aspect, height: 100)
  }

  private struct Selection: Artist {
    let raster: PortraitRaster
    let paths: [[CGPoint]]

    func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) async throws -> StrokeDocument {
      let settings = request.settings
      return try document(raster: raster, paths: paths, style: settings.style,
        candidateID: settings.candidateID, provenance: settings.provenance)
    }
  }

  private static func document(raster: PortraitRaster, paths: [[CGPoint]], style: StrokeStyle,
    candidateID: UUID, provenance: Data) throws -> StrokeDocument {
    let receiptDigest = ExchangeDigest.hash(provenance)
    let analysisDigest = ExchangeDigest.hash(Data(raster.provenance.utf8))
    let identifier = "population-v1|candidate=\(candidateID)|analysis=\(analysisDigest)|recipe=\(receiptDigest)"
    let aspect = raster.sourceCropExtent?.aspectRatio ?? Double(raster.width) / Double(raster.height)
    try PopulationGeometry.validate(paths, aspect: aspect, width: style.nominalLineWidth)
    let extent = try Size2<FieldSpace>(width: 100 * aspect, height: 100)
    guard paths.count <= DrawingExchangeLimits.maximumStrokes else {
      throw DrawingExchangeError.limit("Population strokes")
    }
    var remainingPoints = DrawingExchangeLimits.maximumPoints
    let strokes = try paths.enumerated().map { index, path in
      try Task.checkCancellation()
      guard path.count <= remainingPoints else { throw DrawingExchangeError.limit("Population points") }
      remainingPoints -= path.count
      // Population marks already span normalized pixel edges with Y down.
      // The field uses Y up, with the same aspect as the full-resolution crop.
      let points = try fieldPath(path, field: extent)
      return try LogicalStroke(id: StrokeID(PortraitVectorizer.stableID("\(identifier)|stroke=\(index)")),
        path: Polyline(points: points), style: style, ordering: UInt32(index))
    }
    return try StrokeDocument(id: ProgramID(candidateID), fieldExtent: extent,
      strokes: strokes, source: DrawingSourceProvenance(kind: "portrait", sourceIdentifier: identifier))
  }
}
