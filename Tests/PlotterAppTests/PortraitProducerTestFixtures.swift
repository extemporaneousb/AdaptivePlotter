import Foundation
import PortraitArtists
import PlotterModel

func portraitPersistenceRaster() throws -> PortraitRaster {
  let extent = try PortraitSourceCropExtent(widthPixels: 40, heightPixels: 40)
  return PortraitRaster(width: 40, height: 40,
    luminance: Array(repeating: 0.1, count: 1600), provenance: "exact-owned-fixture",
    analysisSummary: "retained analysis", sourceCropExtent: extent)
}

func portraitPersistenceProgram() throws -> DrawingProgram {
  let stroke = try StrokeStyle(nominalLineWidth: 0.8,
    penProfileID: PenProfileID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!))
  return try PortraitVectorizer.program(from: portraitPersistenceRaster(), pose: .front,
    style: .hatch, strokeStyle: stroke, vectorOptions: .init(hatchSpacing: 8))
}
