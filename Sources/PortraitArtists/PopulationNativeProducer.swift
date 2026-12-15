import Foundation
import PlotterModel
import PortraitCore

/// Freezes a selected population member. Its reviewed paths are authoritative.
/// Saving never runs the artist again, including after an algorithm update.
package struct PopulationNativeProducer: DrawingProducing {
  package struct Input: Sendable {
    let inputID: UUID?
    let photo: FrozenPhotoRecord
    let source: Data
    let raster: PortraitRaster
    let paths: [[CGPoint]]

    package init(photo: FrozenPhotoRecord, source: Data, raster: PortraitRaster, paths: [[CGPoint]],
      inputID: UUID? = nil) {
      self.inputID = inputID
      self.photo = photo
      self.source = source
      self.raster = raster
      self.paths = paths
    }
  }

  package struct Settings: Codable, Sendable {
    let candidateID: UUID
    let style: StrokeStyle
    let nominalPenWidthMM: Double?
    let provenance: Data
    let populationSeed: UInt64?

    package init(candidateID: UUID, style: StrokeStyle, nominalPenWidthMM: Double?, provenance: Data,
      populationSeed: UInt64? = nil) {
      self.candidateID = candidateID
      self.style = style
      self.nominalPenWidthMM = nominalPenWidthMM
      self.provenance = provenance
      self.populationSeed = populationSeed
    }
  }

  private let host: ArtistHost

  package init(host: ArtistHost = .shared) { self.host = host }

  package func produce(input: Input, settings: Settings) async throws -> DrawingProduction<FrozenImageInputRecord> {
    try await produce(input: input, settings: settings, capture: nil)
  }

  package func produce(input: Input, settings: Settings, capture: ArtistCapture?) async throws
    -> DrawingProduction<FrozenImageInputRecord> {
    try Task.checkCancellation()
    try input.raster.validateAnalysisEvidence()
    // The image factory below also checks the supplied bytes against the exact
    // retained Photo. Reject a stale analysis from another source before use.
    guard input.raster.provenance.hasPrefix("image=\(input.photo.record.original.object)|"),
      input.raster.sourceCropExtent != nil, input.raster.analysisGeometry != nil else {
      throw DrawingExchangeError.digestMismatch("Population analysis and photo")
    }
    let receipt = try DrawingProducerReceipt(id: "adaptiveplotter.population", version: "1",
      recordJSON: settings.provenance)
    let extent = try Self.fieldExtent(for: input.raster)
    let request = ArtistRequest(input: try PortraitDrawingImages.artistInput(data: input.source,
      raster: input.raster, fieldExtent: extent), settings: settings,
      identity: ArtistIdentity(artist: "adaptiveplotter.population", revision: "1"), seed: settings.populationSeed,
      capture: capture)
    if let capture, let analysis = try? PortraitCandidateCoding.encoder().encode(input.raster) {
      await capture.record(.artifact(.analysis, analysis))
    }
    let authored = try await host.draw(Selection(raster: input.raster, paths: input.paths), request: request)
    let program = try authored.requireProgram()
    guard let prepared = try PortraitDrawingImages.input(result: .init(raster: input.raster, program: program),
      data: input.source, photo: input.photo,
      identity: .init(issuer: input.photo.reference.issuer, revision: input.inputID ?? settings.candidateID)) else {
      throw DrawingExchangeError.missingAsset("Population image input")
    }
    // Genetic parents are transient candidates recorded in the producer JSON.
    // A Drawing parent is reserved for a real retained revision.
    let drawing = try Drawing(program: program, input: .present(prepared.reference), parent: .none,
      producer: receipt, units: DrawingUnits(nominalPenWidthMM: settings.nominalPenWidthMM))
    return .init(drawing: drawing, artifacts: prepared)
  }

  /// The editor, preview and retained output share one coordinate conversion.
  package static func program(raster: PortraitRaster, paths: [[CGPoint]], style: StrokeStyle,
    candidateID: UUID, provenance: Data) throws -> DrawingProgram {
    try StrokeCompiler.compile(document(raster: raster, paths: paths, style: style,
      candidateID: candidateID, provenance: provenance))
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
      let points = try path.map {
        try Point2<FieldSpace>(x: $0.x * extent.width, y: (1 - $0.y) * extent.height)
      }
      return try LogicalStroke(id: StrokeID(PortraitVectorizer.stableID("\(identifier)|stroke=\(index)")),
        path: Polyline(points: points), style: style, ordering: UInt32(index))
    }
    return try StrokeDocument(id: ProgramID(candidateID), fieldExtent: extent,
      strokes: strokes, source: DrawingSourceProvenance(kind: "portrait", sourceIdentifier: identifier))
  }
}
