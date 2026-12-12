import CoreGraphics
import Foundation
import ImageIO
import PlotterModel
import PortraitArtists
import PortraitCore

/// One off-main worker retains expensive source analysis across a round.
package actor FlowAuthoringRenderer {
  package nonisolated static let analysisOptions = PortraitAnalysisOptions(cropToFace: true, removeBackground: true, faceCropMargin: 0.18)
  let preparationCache = PortraitFlowPreparationCache()
  var lastPool: (photo: PhotoRef, key: PortraitSourcePreparation.Key, options: PortraitAnalysisOptions,
    pool: PortraitLinePool, index: PopulationIndex, digest: ExchangeDigest)?

  package init() {}

  package func render(data: Data, recipe: FlowArtistRecipe, strokeStyle: StrokeStyle) async throws -> PortraitRenderResult {
    try await produce(data: data, recipe: recipe, strokeStyle: strokeStyle, nominalPenWidthMM: nil).artifacts
  }

  package func produce(data: Data, recipe: FlowArtistRecipe, strokeStyle: StrokeStyle,
    nominalPenWidthMM: Double?, parent: SourceLink<DrawingRef> = .none, photo: FrozenPhotoRecord? = nil,
    analysisOptions: PortraitAnalysisOptions = FlowAuthoringRenderer.analysisOptions) async throws -> DrawingProduction<PortraitRenderResult> {
    try Task.checkCancellation()
    return try await PortraitFlowDrawingProducer().produce(
      input: .init(data: data, parent: parent, photo: photo),
      settings: .init(recipe: recipe, analysisOptions: analysisOptions,
        strokeStyle: strokeStyle, nominalPenWidthMM: nominalPenWidthMM),
      preparationCache: preparationCache)
  }

  struct Anchor: Sendable {
    let result: PortraitRenderResult
    let preview: Data
    let removed: Set<Int>
  }

  struct GeneratedCandidate: Sendable {
    let production: DrawingProduction<PortraitRenderResult>
    let preview: Data
    let removed: Set<Int>
    let probabilities: [Double]?
    let score: Double
  }

  package static func preview(_ program: DrawingProgram, removed: Set<Int> = []) throws -> Data {
    try PortraitDrawingPreview.png(program, removed: removed)
  }
}
