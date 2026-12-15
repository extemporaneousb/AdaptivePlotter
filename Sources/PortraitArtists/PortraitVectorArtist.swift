import PlotterModel
import PortraitCore

/// Native image and raster preparations feed the typed vectorizer directly.
struct PortraitVectorArtist: Artist {
  struct Settings: Codable, Sendable {
    let pose: PortraitPose
    let style: PortraitStyle
    let analysis: PortraitAnalysisOptions
    let stroke: StrokeStyle
    let vectors: PortraitVectorOptions
    let nominalPenWidthMM: Double?
  }

  let raster: PortraitRaster
  let layers: PortraitFlowRenderer.Layers?

  func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) async throws -> StrokeDocument {
    let settings = request.settings
    return try PortraitVectorizer.document(from: raster, pose: settings.pose, style: settings.style,
      strokeStyle: settings.stroke, vectorOptions: settings.vectors, flowLayers: layers,
      requestedSize: request.requestedSize, target: request.target, nominalPenWidthMM: settings.nominalPenWidthMM)
  }
}
