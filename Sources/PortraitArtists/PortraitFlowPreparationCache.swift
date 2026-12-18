import CoreGraphics
import Foundation
import PlotterModel
import PortraitCore

/// Bounded cache of producer-owned analysis. Callers cannot install rasters.
package actor PortraitFlowPreparationCache {
  private struct Key: Equatable {
    let source: PortraitSourcePreparation.Key
    let options: PortraitAnalysisOptions
    let maximumDimension: Int
    let analysisRevision = "portrait-analysis-v2"
  }
  package struct Statistics: Sendable {
    package let sourceBytes: Int
    package let workspaceBytes: Int
    package let rasterPixelBytes: Int
    package let inputBytes: Int
  }
  private let sourceByteLimit: Int
  private let workspaceByteLimit: Int
  private var source: PortraitSourcePreparation?
  private var key: Key?
  private var raster: PortraitRaster?
  private var rasterSHA256: String?
  private struct InputBinding {
    let photo: PhotoRef
    let field: Size2<FieldSpace>
    let input: FrozenImageInputRecord
    var retainedByteCount: Int {
      input.assets.reduce(0) { $0 + $1.bytes.count } + input.photo.assets.reduce(0) { $0 + $1.bytes.count }
        + input.record.originalJSON.count + input.photo.record.originalJSON.count
    }
  }
  private var inputBinding: InputBinding?
  private var workspace: PortraitFlowRenderer.Workspace?

  package init(sourceByteLimit: Int = 48 * 1_024 * 1_024,
    workspaceByteLimit: Int = 64 * 1_024 * 1_024) {
    self.sourceByteLimit = max(0, sourceByteLimit)
    self.workspaceByteLimit = max(0, workspaceByteLimit)
  }

  package func statistics() -> Statistics {
    .init(sourceBytes: source?.retainedByteCount ?? 0,
      workspaceBytes: workspace?.retainedByteCount ?? 0,
      rasterPixelBytes: raster.map { ($0.luminance.count + ($0.personMask?.alpha?.count ?? 0)) * 8 } ?? 0,
      inputBytes: inputBinding?.retainedByteCount ?? 0)
  }

  /// Crop preview uses the identical orientation, face evidence and person mask
  /// as generation. Do not precompute a raster during a crop gesture.
  package func preparedSource(data: Data, extent: PortraitSourceCropExtent? = nil,
    didDecode: @Sendable (CGImage) -> Void = { _ in }) throws -> PortraitSourcePreparation {
    try Task.checkCancellation()
    let key = PortraitSourcePreparation.Key(data: data, sourcePixelExtent: extent)
    if let source, source.key == key { return source }
    let prepared = try PortraitImageAnalyzer.prepareSource(data: data, sourcePixelExtent: extent, didDecode: didDecode)
    try Task.checkCancellation()
    source = prepared.retainedByteCount <= sourceByteLimit ? prepared : nil
    return prepared
  }

  private func prepare(data: Data, extent: PortraitSourceCropExtent?, options: PortraitAnalysisOptions)
    throws -> (PortraitSourcePreparation, PortraitRaster, Key, PortraitRenderTimings, String) {
    try Task.checkCancellation()
    let clock = ContinuousClock(), began = clock.now
    let sourceKey = PortraitSourcePreparation.Key(data: data, sourcePixelExtent: extent)
    var timings = PortraitRenderTimings()
    timings.sourceCacheHit = source?.key == sourceKey
    let prepared = try preparedSource(data: data, extent: extent)
    timings.sourceMS = Self.ms(began.duration(to: clock.now))
    let nextKey = Key(source: sourceKey, options: options, maximumDimension: 320)
    let analyzed: PortraitRaster
    if key == nextKey, let raster {
      analyzed = raster; timings.rasterCacheHit = true
    } else {
      let started = clock.now
      analyzed = try PortraitImageAnalyzer.analyze(preparedSource: prepared, options: options, maximumDimension: 320)
      timings.cropMS = Self.ms(started.duration(to: clock.now))
      try Task.checkCancellation()
      // Cache a digest only for this analyzer's own output.
      let digest = PortraitCandidateCoding.digest(try PortraitCandidateCoding.encoder().encode(analyzed))
      try Task.checkCancellation()
      key = nextKey; raster = analyzed; rasterSHA256 = digest
      workspace = nil; inputBinding = nil
    }
    return (prepared, analyzed, nextKey, timings, rasterSHA256!)
  }

  package func analyzedRaster(data: Data, options: PortraitAnalysisOptions,
    sourcePixelExtent: PortraitSourceCropExtent? = nil) throws -> PortraitRaster {
    try prepare(data: data, extent: sourcePixelExtent, options: options).1
  }

  func render(input: PortraitFlowDrawingProducer.Input,
    settings: PortraitFlowDrawingProducer.Settings, host: ArtistHost, attempt: ArtistAttempt) async throws -> (PortraitRenderResult, String) {
    let (prepared, analyzed, requestKey, preparationTimings, rasterDigest) = try prepare(data: input.data,
      extent: input.sourcePixelExtent, options: settings.analysisOptions)
    // Await may reenter the actor; only the matching key may publish.
    var result = try await PortraitImageAnalyzer(artistHost: host).render(.init(data: input.data,
      pose: .front, style: .flowEdges, options: settings.analysisOptions, cachedRaster: analyzed,
      strokeStyle: settings.strokeStyle, vectorOptions: settings.vectorOptions,
      sourcePixelExtent: input.sourcePixelExtent, flowWorkspace: workspace, preparedSource: prepared,
      inputReference: input.input, nominalPenWidthMM: settings.nominalPenWidthMM, attempt: attempt))
    try Task.checkCancellation()
    if key == requestKey, let completed = result.flowWorkspace {
      workspace = completed.retainedByteCount <= workspaceByteLimit ? completed : nil
    }
    result.timings?.sourceCacheHit = preparationTimings.sourceCacheHit
    result.timings?.rasterCacheHit = preparationTimings.rasterCacheHit
    result.timings?.sourceMS = preparationTimings.sourceMS
    result.timings?.cropMS = preparationTimings.cropMS
    return (result, rasterDigest)
  }

  /// Drawings on the same prepared Photo field can share an ImageInput.
  func imageInput(result: PortraitRenderResult, input: PortraitFlowDrawingProducer.Input,
    settings: PortraitFlowDrawingProducer.Settings) throws -> FrozenImageInputRecord? {
    try Task.checkCancellation()
    guard let photo = input.photo else { return nil }
    let requestKey = Key(source: .init(data: input.data, sourcePixelExtent: input.sourcePixelExtent),
      options: settings.analysisOptions, maximumDimension: 320)
    let matches = key == requestKey && raster == result.raster
    if matches, let binding = inputBinding, binding.photo == photo.reference,
      binding.field == result.program.fieldExtent {
      return binding.input
    }
    let frozen = try PortraitDrawingImages.input(result: result, data: input.data, photo: photo,
      identity: .init(issuer: photo.reference.issuer))
    try Task.checkCancellation()
    if matches, let frozen {
      let binding = InputBinding(photo: photo.reference, field: result.program.fieldExtent, input: frozen)
      // Count shared assets conservatively and rematerialize oversize inputs.
      inputBinding = binding.retainedByteCount <= 16 * 1_024 * 1_024 ? binding : nil
    }
    return frozen
  }

  private static func ms(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
  }
}
