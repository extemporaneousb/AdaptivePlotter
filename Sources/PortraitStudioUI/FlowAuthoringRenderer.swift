import CoreGraphics
import Foundation
import ImageIO
import PlotterModel
import PortraitArtists
import PortraitCore

/// One off-main worker retains expensive source analysis across a round.
package actor FlowAuthoringRenderer {
  package nonisolated static let analysisOptions = PortraitAnalysisOptions(cropToFace: true, removeBackground: true, faceCropMargin: 0.18)
  private let preparationCache = PortraitFlowPreparationCache()

  package init() {}

  /// Recipe selection performs one cached source preparation, never a hidden
  /// drawing batch. The returned count is the complete rendering budget.
  package func proposals(data: Data, count: Int, seed: UInt64, parent: FlowArtistRecipe?,
    checkpoint: FlowArtistCheckpoint?, analysisOptions: PortraitAnalysisOptions = FlowAuthoringRenderer.analysisOptions,
    refinementRadius: Double = 0.06, photoReference: PhotoRef? = nil) async throws -> [FlowArtistRecipe] {
    try Task.checkCancellation()
    if let checkpoint { try checkpoint.validateForInference() }
    let raster = try await preparationCache.analyzedRaster(data: data, options: analysisOptions, photoReference: photoReference)
    return try FlowArtistProposals.propose(count: count, seed: seed, parent: parent,
      raster: raster, checkpoint: checkpoint, refinementRadius: refinementRadius)
  }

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

  func generate(input: PortraitFlowDrawingProducer.Input, settings: PortraitFlowDrawingProducer.Settings,
    anchor: Anchor?, checkpoint: FlowArtistCheckpoint?,
    override: (@Sendable (Data, FlowArtistRecipe, StrokeStyle) async throws -> PortraitRenderResult)?) async throws -> GeneratedCandidate {
    try Task.checkCancellation()
    let production: DrawingProduction<PortraitRenderResult>
    if let anchor {
      production = try PortraitFlowDrawingProducer.admit(result: anchor.result, input: input,
        settings: settings, origin: .reusedArtifacts)
    } else if let override {
      let result = try await override(input.data, settings.recipe, settings.strokeStyle)
      production = try PortraitFlowDrawingProducer.admit(result: result, input: input, settings: settings, origin: .providedArtifacts)
    } else {
      production = try await PortraitFlowDrawingProducer().produce(input: input, settings: settings, preparationCache: preparationCache)
    }
    try Task.checkCancellation()
    let program = production.drawing.program
    let raster = production.artifacts.raster
    let preview = try anchor?.preview ?? Self.preview(program)
    try Task.checkCancellation()
    let removed: Set<Int>, probabilities: [Double]?
    if let anchor { removed = anchor.removed; probabilities = nil }
    else if let checkpoint {
      let features = FlowArtistFeatures.strokes(recipe: settings.recipe, program: program, raster: raster)
      try Task.checkCancellation()
      let values = try checkpoint.deletionProbabilities(strokeFeatures: features)
      probabilities = values; removed = try checkpoint.removedIndices(probabilities: values)
    } else { removed = []; probabilities = nil }
    try Task.checkCancellation()
    let score = try checkpoint?.score(features: FlowArtistFeatures.drawing(recipe: settings.recipe,
      program: program, raster: raster, removedIndices: removed)) ?? 0
    try Task.checkCancellation()
    return .init(production: production, preview: preview, removed: removed, probabilities: probabilities, score: score)
  }

  package static func preview(_ program: DrawingProgram, removed: Set<Int> = []) throws -> Data {
    try PortraitDrawingPreview.png(program, removed: removed)
  }
}
