import Foundation
import DrawingLibrary
import PlotterModel
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary

/// Fresh disposable owners and explicitly synthetic artifacts; no historical format adapter.
enum StudioDrawingFixture {
  static let raster = PortraitRaster(width: 2, height: 2, luminance: [0,1,1,0], provenance: "synthetic-fixture", analysisSummary: "Synthetic geometry; no human quality evidence")
  static func program() throws -> DrawingProgram {
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let coordinates: [[(Double, Double)]] = [[(10,10),(90,10)],[(10,30),(40,35),(90,30)],[(20,60),(75,70)],[(60,80),(70,90)]]
    return try DrawingProgram(id: ProgramID(), fieldExtent: .init(width: 100, height: 100), strokes: coordinates.enumerated().map { index, points in
      LogicalStroke(id: StrokeID(), path: try Polyline(points: points.map { try Point2(x: $0.0, y: $0.1) }), style: style, ordering: UInt32(index))
    }, source: .init(kind: "portrait", sourceIdentifier: "flow-artist-validation-fixture"))
  }
  static func drawing(program: DrawingProgram) throws -> Drawing {
    let receipt = try DrawingProducerReceipt(id: "example.studio-fixture", version: "1", recordJSON: Data("{\"origin\":\"synthetic-test-geometry\"}".utf8))
    return try Drawing(program: program, input: .unavailable(reason: "Synthetic fixture has no source preparation facts", knownRef: nil), parent: .none, producer: receipt)
  }
}
