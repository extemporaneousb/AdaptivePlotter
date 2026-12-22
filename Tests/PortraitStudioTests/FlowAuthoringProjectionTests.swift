import CoreGraphics
import Foundation
import PlotterModel
import PortraitCore
import PortraitStudioUI
import Testing

@Suite("Authoring presentation projections", .serialized)
struct FlowAuthoringProjectionTests {
  @Test("Geometry bounds preserve repeated vertices and multisegment polylines")
  func geometryBounds() throws {
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let coordinates: [[(Double, Double)]] = [
      [(10, 20), (10, 20), (10, 80)],
      [(12, 20), (12, 80)],
      [(20, 20), (80, 20)],
      [(5, 95), (90, 45), (30, 5)]
    ]
    let strokes = try coordinates.enumerated().map { index, points in
      LogicalStroke(id: StrokeID(), path: try Polyline(points: points.map { try Point2(x: $0.0, y: $0.1) }), style: style, ordering: UInt32(index))
    }
    let program = try DrawingProgram(id: ProgramID(), fieldExtent: .init(width: 100, height: 100),
      strokes: strokes, source: .init(kind: "test", sourceIdentifier: "geometry-bounds"))
    let geometry = PortraitLineSelectionGeometry(artwork: try ArtistArtwork(program), size: .init(width: 600, height: 420))
    for line in geometry.lines {
      let xs = line.points.map(\.x), ys = line.points.map(\.y)
      #expect(line.bounds == CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!))
    }
    #expect(geometry.lines[0].bounds.size == geometry.lines[1].bounds.size)
    #expect(geometry.lines[0].bounds.minX < geometry.lines[1].bounds.minX)
    #expect(geometry.lines[1].bounds.width == 0)
    #expect(geometry.lines[2].bounds.height == 0)
  }
}
