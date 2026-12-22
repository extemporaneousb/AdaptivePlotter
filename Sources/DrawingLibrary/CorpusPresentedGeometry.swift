import CoreGraphics
import Foundation
import PlotterModel
import PortraitCore

/// The exact ordered paths and appearance used by the population canvas.
/// Its portable raster is a reference viewport rather than a screen capture.
public struct CorpusPresentedGeometry: Codable, Equatable, Sendable {
  public static let renderer = PortraitDrawingPreview.comparisonRenderer
  public static let viewportInset = PortraitDrawingPreview.comparisonInset
  public static let referenceViewportSide = PortraitDrawingPreview.comparisonSide

  public let revision: String
  public let field: AxisAlignedBounds<FieldSpace>
  private let paths: [Path]

  private struct Path: Codable, Equatable, Sendable {
    let id: StrokeID
    let points: [Point2<FieldSpace>]
    let appearance: DrawingStrokeAppearance
    let width: Double?
    let isFrame: Bool
  }

  /// A reference width describes the comparison field. It is not a
  /// measurement of the pen. Preserve the archived comparison wire format.
  package init(reference program: DrawingProgram) throws {
    try self.init(artwork: ArtistArtwork(program))
  }

  package init(artwork: ArtistArtwork) throws {
    let extent = artwork.program.fieldExtent
    let field = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0, maxX: extent.width, maxY: extent.height)
    self.init(field: field, geometry: artwork.geometry)
  }

  public init(field: AxisAlignedBounds<FieldSpace>, geometry: DrawingRenderGeometry<FieldSpace>) {
    revision = Self.renderer
    self.field = field
    paths = geometry.paths.map {
      Path(id: $0.id, points: $0.points, appearance: $0.appearance, width: $0.width, isFrame: $0.isFrame)
    }
  }

  func matchesArtwork(of program: DrawingProgram) -> Bool {
    field.minX == 0 && field.minY == 0 && field.maxX == program.fieldExtent.width &&
      field.maxY == program.fieldExtent.height && paths.count == program.strokes.count &&
      zip(paths, program.strokes).allSatisfy { $0.points == $1.path.points }
  }

  // Only retained evidence verification can reconstruct these historical
  // pixels. Live comparisons render the corresponding ArtistArtwork.
  func verifyPixels(_ bytes: Data) throws -> Bool {
    guard revision == Self.renderer, paths.count <= DrawingExchangeLimits.maximumStrokes else {
      throw CorpusError.invalid("Unsupported presentation geometry.")
    }
    var pointsRemaining = DrawingExchangeLimits.maximumPoints
    var ids = Set<StrokeID>()
    for path in paths {
      guard path.points.count >= 2, path.points.count <= pointsRemaining,
        path.width.map({ $0.isFinite && $0 > 0 }) ?? true,
        ids.insert(path.id).inserted else { throw CorpusError.invalid("Invalid presented path.") }
      pointsRemaining -= path.points.count
    }
    let geometry = DrawingRenderGeometry(paths: paths.map {
      DrawingRenderPath(id: $0.id, points: $0.points, appearance: $0.appearance, width: $0.width, isFrame: $0.isFrame)
    })
    return try PortraitDrawingPreview.verifiesReference(bytes, field: field, geometry: geometry)
  }
}
