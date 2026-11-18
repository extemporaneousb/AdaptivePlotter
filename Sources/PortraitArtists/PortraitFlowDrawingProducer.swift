import CoreGraphics
import Foundation
import ImageIO
import PlotterModel
import PortraitCore

/// Produces and admits a Drawing without retaining it.
package struct PortraitFlowDrawingProducer: DrawingProducing {
  package struct Input: Sendable {
    package let data: Data
    package let sourcePixelExtent: PortraitSourceCropExtent?
    package let preparedSource: PortraitSourcePreparation?
    package let input: SourceLink<ImageInputRef>
    package let parent: SourceLink<DrawingRef>
    package let photo: FrozenPhotoRecord?

    package init(data: Data, sourcePixelExtent: PortraitSourceCropExtent? = nil,
      preparedSource: PortraitSourcePreparation? = nil,
      input: SourceLink<ImageInputRef> = .unavailable(reason: "Transient Flow input has not been retained", knownRef: nil),
      parent: SourceLink<DrawingRef> = .none, photo: FrozenPhotoRecord? = nil) {
      self.data = data; self.sourcePixelExtent = sourcePixelExtent
      self.preparedSource = preparedSource; self.input = input; self.parent = parent; self.photo = photo
    }
  }

  package struct Settings: Codable, Equatable, Sendable {
    package let recipe: FlowArtistRecipe
    package let analysisOptions: PortraitAnalysisOptions
    package let strokeStyle: StrokeStyle
    package let nominalPenWidthMM: Double?
    package let materialContext: PortraitMaterialContext?
    package var vectorOptions: PortraitVectorOptions {
      var value = recipe.vectorOptions; value.materialContext = materialContext; return value
    }

    package init(recipe: FlowArtistRecipe, analysisOptions: PortraitAnalysisOptions,
      strokeStyle: StrokeStyle, nominalPenWidthMM: Double? = nil, materialContext: PortraitMaterialContext? = nil) {
      self.recipe = recipe; self.analysisOptions = analysisOptions
      self.strokeStyle = strokeStyle; self.nominalPenWidthMM = nominalPenWidthMM; self.materialContext = materialContext
    }
  }

  /// External artifact admission explicitly does not assert a fresh render.
  package enum Origin: String, Codable, Sendable {
    case providedArtifacts, reusedArtifacts
  }

  /// A validator's caller supplies the expected frozen origin. Recognizing a
  /// rendered receipt verifies artifact binding, not renderer authentication or
  /// deterministic reproduction. Only produce invokes the live renderer.
  package enum ReceiptOrigin: String, Sendable {
    case rendered, providedArtifacts, reusedArtifacts
  }

  package init() {}

  package func produce(input: Input, settings: Settings) async throws -> DrawingProduction<PortraitRenderResult> {
    try await produce(input: input, settings: settings, preparationCache: nil)
  }

  package func produce(input: Input, settings: Settings,
    preparationCache: PortraitFlowPreparationCache?) async throws -> DrawingProduction<PortraitRenderResult> {
    let (rendered, initialClaim) = try await PortraitFlowProducerClaim.renderAndClaim(input: input, settings: settings, preparationCache: preparationCache)
    var result = rendered
    let boundInput: Input
    let claim: PortraitFlowProducerClaim
    let frozen: FrozenImageInputRecord?
    if let preparationCache {
      frozen = try await preparationCache.imageInput(result: rendered, input: input, settings: settings)
    } else if let photo = input.photo {
      frozen = try PortraitDrawingImages.input(result: rendered, data: input.data, photo: photo,
        identity: .init(issuer: photo.reference.issuer))
    } else { frozen = nil }
    if let photo = input.photo, let frozen {
      result.drawingInput = frozen
      boundInput = Input(data: input.data, sourcePixelExtent: input.sourcePixelExtent, preparedSource: input.preparedSource,
        input: .present(frozen.reference), parent: input.parent, photo: photo)
      // Only the ImageInput link changed. The concrete render's raster/program,
      // source/settings and validated proof remain the identical values.
      claim = initialClaim.bindingImageInput(frozen.reference)
    } else { boundInput = input; claim = initialClaim }
    do {
      return try Self.admitBound(result: result, input: boundInput, settings: settings, claim: claim)
    } catch is CancellationError { throw CancellationError() }
    catch {
      guard let preparedSource = result.preparedSource else { throw error }
      throw PortraitPreparedRenderFailure(underlyingError: error,
        preparedSource: preparedSource, timings: result.timings ?? .init())
    }
  }

  package static func admit(result: PortraitRenderResult, input: Input, settings: Settings,
    origin: Origin) throws -> DrawingProduction<PortraitRenderResult> {
    if let photo = input.photo, let frozen = try PortraitDrawingImages.input(result: result, data: input.data, photo: photo,
      identity: .init(issuer: photo.reference.issuer)) {
      var bound = result; bound.drawingInput = frozen
      let prepared = Input(data: input.data, sourcePixelExtent: input.sourcePixelExtent, preparedSource: input.preparedSource,
        input: .present(frozen.reference), parent: input.parent, photo: photo)
      return try admitBound(result: bound, input: prepared, settings: settings, origin: origin.rawValue)
    }
    return try admitBound(result: result, input: input, settings: settings, origin: origin.rawValue)
  }

  /// Validate the exact artifacts against the caller's expected origin.
  package static func validator(result: PortraitRenderResult, input: Input,
    settings: Settings, origin: Origin) throws -> DrawingProducerValidator {
    try validator(result: result, input: input, settings: settings,
      expectedOrigin: origin == .providedArtifacts ? .providedArtifacts : .reusedArtifacts)
  }

  package static func validator(result: PortraitRenderResult, input: Input,
    settings: Settings, expectedOrigin: ReceiptOrigin) throws -> DrawingProducerValidator {
    let claim = try PortraitFlowProducerClaim(result: result, input: input,
      settings: settings, origin: expectedOrigin.rawValue)
    return boundValidator(claim: claim, program: result.program)
  }

  private static func boundValidator(claim: PortraitFlowProducerClaim,
    program expectedProgram: DrawingProgram) -> DrawingProducerValidator {
    { receipt, context in
      guard receipt.id == PortraitFlowProducerClaim.producerID,
        receipt.version == PortraitFlowProducerClaim.version,
        receipt.record == .hash(receipt.originalJSON),
        context.program.contentHash == expectedProgram.contentHash,
        context.input == claim.input, context.parent == claim.parent,
        context.units.nominalPenWidthMM == claim.settings.nominalPenWidthMM,
        context.units.intendedPhysicalFieldMM == nil,
        context.units.historical == nil, context.units.historicalReceipt == nil else {
        throw DrawingExchangeError.invalidProducer(receipt.id)
      }
      let frozen: PortraitFlowProducerClaim
      do { frozen = try JSONDecoder().decode(PortraitFlowProducerClaim.self, from: receipt.originalJSON) }
      catch { throw DrawingExchangeError.invalidProducer(receipt.id) }
      guard frozen == claim else { throw DrawingExchangeError.invalidProducer(receipt.id) }
    }
  }

  private static func admitBound(result: PortraitRenderResult, input: Input, settings: Settings,
    origin: String) throws -> DrawingProduction<PortraitRenderResult> {
    let claim = try PortraitFlowProducerClaim(result: result, input: input, settings: settings, origin: origin)
    return try admitBound(result: result, input: input, settings: settings, claim: claim)
  }

  private static func admitBound(result: PortraitRenderResult, input: Input, settings: Settings,
    claim: PortraitFlowProducerClaim) throws -> DrawingProduction<PortraitRenderResult> {
    let receipt = try DrawingProducerReceipt(id: PortraitFlowProducerClaim.producerID,
      version: PortraitFlowProducerClaim.version,
      recordJSON: PortraitCandidateCoding.encoder().encode(claim))
    let validator = boundValidator(claim: claim, program: result.program)
    let drawing = try DrawingAdmission.produced(program: result.program, input: input.input, parent: input.parent,
      producer: receipt, units: DrawingUnits(nominalPenWidthMM: settings.nominalPenWidthMM),
      validator: validator)
    return DrawingProduction(drawing: drawing, artifacts: result)
  }
}

/// Metadata only: image/raster bytes stay in the transient artifacts, not JSON.
/// Verification binds a supplied artifact set; it is not deterministic replay
/// or proof that arbitrary geometry was produced by a particular algorithm.
package struct PortraitFlowProducerClaim: Codable, Equatable, Sendable {
  package static let producerID = "adaptiveplotter.flow-native"
  package static let version = "2"
  package let schemaVersion: Int
  package let origin: String
  package let sourceSHA256: String
  package let sourcePixelExtent: PortraitSourceCropExtent?
  package let sourceWidth: Int
  package let sourceHeight: Int
  package let input: SourceLink<ImageInputRef>
  package let parent: SourceLink<DrawingRef>
  package let rasterSHA256: String
  package let rasterWidth: Int
  package let rasterHeight: Int
  package let settings: PortraitFlowDrawingProducer.Settings
  package let recipeRevision: String
  package let rendererRevision: String
  package let warpManifest: PortraitHeadWarpManifest?
  package let programHash: String

  /// External artifacts always pass the owning validator, regardless of origin.
  package init(result: PortraitRenderResult, input: PortraitFlowDrawingProducer.Input,
    settings: PortraitFlowDrawingProducer.Settings, origin: String) throws {
    try result.raster.validateAnalysisEvidence()
    try self.init(result: result, input: input, settings: settings, origin: origin,
      validation: .validated)
  }

  private enum ValidationPostcondition { case validated }

  /// Both paths own concrete analysis: fresh render takes analyze(), or the
  /// sealed cache supplies a raster that only its own analyze() can install.
  /// Neither path accepts arbitrary cached raster evidence from an Input.
  static func renderAndClaim(input: PortraitFlowDrawingProducer.Input,
    settings: PortraitFlowDrawingProducer.Settings,
    preparationCache: PortraitFlowPreparationCache? = nil) async throws -> (PortraitRenderResult, Self) {
    let result: PortraitRenderResult
    let cachedRasterDigest: String?
    if let preparationCache {
      let rendered = try await preparationCache.render(input: input, settings: settings)
      result = rendered.0; cachedRasterDigest = rendered.1
    }
    else { cachedRasterDigest = nil; result = try await PortraitImageAnalyzer().render(.init(data: input.data,
      pose: .front, style: .flowEdges, options: settings.analysisOptions, cachedRaster: nil,
      strokeStyle: settings.strokeStyle, vectorOptions: settings.vectorOptions,
      sourcePixelExtent: input.sourcePixelExtent, preparedSource: input.preparedSource)) }
    do {
      let claim = try Self(result: result, input: input, settings: settings, origin: "rendered",
        validation: .validated, rasterDigest: cachedRasterDigest)
      return (result, claim)
    } catch is CancellationError { throw CancellationError() }
    catch {
      guard let preparedSource = result.preparedSource else { throw error }
      throw PortraitPreparedRenderFailure(underlyingError: error,
        preparedSource: preparedSource, timings: result.timings ?? .init())
    }
  }

  fileprivate func bindingImageInput(_ reference: ImageInputRef) -> Self {
    Self(copying: self, imageInput: reference)
  }

  private init(copying claim: Self, imageInput: ImageInputRef) {
    schemaVersion = claim.schemaVersion; origin = claim.origin
    sourceSHA256 = claim.sourceSHA256; sourcePixelExtent = claim.sourcePixelExtent
    sourceWidth = claim.sourceWidth; sourceHeight = claim.sourceHeight
    input = .present(imageInput); parent = claim.parent
    rasterSHA256 = claim.rasterSHA256; rasterWidth = claim.rasterWidth; rasterHeight = claim.rasterHeight
    settings = claim.settings; recipeRevision = claim.recipeRevision; rendererRevision = claim.rendererRevision
    warpManifest = claim.warpManifest; programHash = claim.programHash
  }

  private init(result: PortraitRenderResult, input: PortraitFlowDrawingProducer.Input,
    settings: PortraitFlowDrawingProducer.Settings, origin: String,
    validation: ValidationPostcondition, rasterDigest: String? = nil) throws {
    guard !input.data.isEmpty, ["rendered", "providedArtifacts", "reusedArtifacts"].contains(origin),
      settings.nominalPenWidthMM.map({ $0.isFinite && $0 > 0 }) ?? true else {
      throw DrawingExchangeError.invalidProducer(Self.producerID)
    }
    if case .none = input.input { throw DrawingExchangeError.invalidProducer("Flow requires an image input declaration") }
    let encoder = PortraitCandidateCoding.encoder()
    // Read encoded source dimensions without materializing a second image or
    // rerunning source analysis. Orientation is separately in raster geometry.
    guard let image = CGImageSourceCreateWithData(input.data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
      let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
      width.intValue > 0, height.intValue > 0 else {
      throw DrawingExchangeError.invalidProducer("Unreadable Flow source dimensions")
    }
    schemaVersion = 2; self.origin = origin
    sourceSHA256 = PortraitCandidateCoding.digest(input.data)
    sourcePixelExtent = input.sourcePixelExtent; sourceWidth = width.intValue; sourceHeight = height.intValue
    self.input = input.input; parent = input.parent
    if let rasterDigest { rasterSHA256 = rasterDigest }
    else { rasterSHA256 = PortraitCandidateCoding.digest(try encoder.encode(result.raster)) }
    rasterWidth = result.raster.width; rasterHeight = result.raster.height
    self.settings = settings; recipeRevision = FlowArtistRecipe.revision
    rendererRevision = PortraitFlowRenderer.revision(for: settings.vectorOptions)
    warpManifest = result.warpManifest; programHash = result.program.contentHash.description
    if origin == "rendered" {
      var options = settings.vectorOptions.resolved(rasterHeight: result.raster.height)
      options.tonalStrength = max(PortraitStyle.flowEdges.tonalStrengthRange.lowerBound, options.tonalStrength)
      if let material = options.materialContext { options = try material.adapting(options, raster: result.raster) }
      let expected = "portrait-v3|metric=\(result.raster.metricProvenance)|\(result.raster.provenance)|pose=\(PortraitPose.front.rawValue)|style=\(PortraitStyle.flowEdges.rawValue)|\(options.provenance)|flow=\(rendererRevision)"
      guard result.program.source.kind == "portrait",
        result.program.source.sourceIdentifier == expected || result.program.source.sourceIdentifier.hasPrefix(expected + "|"),
        result.program.strokes.allSatisfy({ $0.style == settings.strokeStyle }),
        result.warpManifest == nil else { throw DrawingExchangeError.invalidProducer(Self.producerID) }
    }
  }
}
