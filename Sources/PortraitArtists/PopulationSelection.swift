import Drawing
import Foundation
import PlotterModel
import PortraitCore

/// A frozen choice of marks is one artist, regardless of the mix of mark
/// sources. Build its Stroke input from the verified crop and ordered line IDs.
/// Synchronous search and publication compile exactly that input.
struct PopulationSelection: Artist {
  struct Settings: Codable, Equatable, Sendable {
    let candidateID: UUID
    let style: StrokeStyle
    let nominalPenWidthMM: Double?
    let provenance: Data
    // Search can review a proposal before a round and seed have been recorded.
    let populationSeed: UInt64?
  }

  static var identity: ArtistIdentity {
    let route = StudioArtists.population.descriptor
    return ArtistIdentity(artist: route.id, revision: route.revision)
  }

  let settings: Settings
  let document: StrokeDocument

  init(index: PopulationIndex, member: PopulationMember, style: StrokeStyle, provenance: Data,
    nominalPenWidthMM: Double? = nil, populationSeed: UInt64? = nil) throws {
    try Task.checkCancellation()
    guard !index.historical else { throw PopulationError.archived }
    guard style.nominalLineWidth == index.penWidth,
      nominalPenWidthMM == nil || nominalPenWidthMM == style.nominalLineWidth else {
      throw PopulationError.invalidHistory
    }
    settings = Settings(candidateID: member.id, style: style, nominalPenWidthMM: nominalPenWidthMM,
      provenance: provenance, populationSeed: populationSeed)
    document = try Self.build(raster: index.raster, paths: index.strokePaths(for: member),
      style: style, candidateID: member.id, provenance: provenance)
  }

  func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) async throws -> StrokeDocument {
    guard case .image = request.input, request.identity == Self.identity,
      settings == request.settings, request.seed == settings.populationSeed else {
      throw PopulationError.invalidHistory
    }
    return document
  }

  /// Old publications must reproduce their original receipt without granting
  /// permission to reuse historical marks for new work.
  static func verifyPublished(_ program: DrawingProgram, index: PopulationIndex, member: PopulationMember,
    style: StrokeStyle, provenance: Data) throws {
    try PopulationGeometry.validate(index.paths(for: member), aspect: index.aspect, width: style.nominalLineWidth)
    let expected = try build(raster: index.raster, paths: member.lines.map { index.lines[$0].fieldPoints },
      style: style, candidateID: member.id, provenance: provenance)
    guard expected.id == program.id, expected.fieldExtent == program.fieldExtent,
      expected.source == program.source, expected.strokes == program.strokes else {
      throw PopulationError.invalidHistory
    }
  }

  private static func build(raster: PortraitRaster, paths: [[Point2<FieldSpace>]], style: StrokeStyle,
    candidateID: UUID, provenance: Data) throws -> StrokeDocument {
    let receiptDigest = ExchangeDigest.hash(provenance)
    let analysisDigest = ExchangeDigest.hash(Data(raster.provenance.utf8))
    let identifier = "population-v1|candidate=\(candidateID)|analysis=\(analysisDigest)|recipe=\(receiptDigest)"
    let extent = try PopulationNativeProducer.fieldExtent(for: raster)
    let strokes = try paths.enumerated().map { index, points in
      try Task.checkCancellation()
      return try LogicalStroke(id: StrokeID(PortraitVectorizer.stableID("\(identifier)|stroke=\(index)")),
        path: Polyline(points: points), style: style, ordering: UInt32(index))
    }
    return try StrokeDocument(id: ProgramID(candidateID), fieldExtent: extent,
      strokes: strokes, source: DrawingSourceProvenance(kind: "portrait", sourceIdentifier: identifier))
  }
}

extension PopulationIndex {
  /// Before a round exists the scorer has no retention receipt. The same
  /// document builder generates the same ordered field vertices in either case.
  package func artwork(for member: PopulationMember, style: StrokeStyle? = nil,
    provenance: Data = Data()) throws -> ArtistArtwork {
    let pen = try style ?? StrokeStyle(nominalLineWidth: penWidth, penProfileID: Self.referenceProfile)
    let artist = try PopulationSelection(index: self, member: member, style: pen, provenance: provenance)
    return try ArtistArtwork(ArtistHost.compileForReview(artist.document))
  }

  package static let referenceProfile = PenProfileID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
}
