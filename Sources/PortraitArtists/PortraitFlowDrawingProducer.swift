import CoreGraphics
import Drawing
import Foundation
import ImageIO
import PlotterModel
import PortraitCore

/// Produces and admits a Drawing without retaining it.
package struct PortraitFlowDrawingProducer: Sendable {
  package struct Input: Sendable {
    package let data: Data
    package let sourcePixelExtent: PortraitSourceCropExtent?
    package let input: SourceLink<ImageInputRef>
    package let parent: SourceLink<DrawingRef>
    package let photo: FrozenPhotoRecord?

    package init(data: Data, sourcePixelExtent: PortraitSourceCropExtent? = nil,
      input: SourceLink<ImageInputRef> = .unavailable(reason: "Transient Flow input has not been retained", knownRef: nil),
      parent: SourceLink<DrawingRef> = .none, photo: FrozenPhotoRecord? = nil) {
      self.data = data; self.sourcePixelExtent = sourcePixelExtent
      self.input = input; self.parent = parent; self.photo = photo
    }
  }

  package struct Settings: Codable, Equatable, Sendable {
    package let recipe: FlowArtistRecipe
    package let analysisOptions: PortraitAnalysisOptions
    package let strokeStyle: StrokeStyle
    package let nominalPenWidthMM: Double?
    package let materialContext: PortraitMaterialContext?
    // nil is the exact pre-selection receipt. Regeneration of a retained
    // ancestor must use its own settings, even when new work would omit ink.
    fileprivate var selection: PortraitVectorOptions.FlowSelection? = nil
    // Matched Flow receives the exact prepared raster. It never re-applies
    // automatic cropping or background removal to those pixels.
    fileprivate static func matched(_ style: StrokeStyle, selection: PortraitVectorOptions.FlowSelection?) -> Self {
      var settings = Self(recipe: .standard, analysisOptions: .init(cropToFace: false, removeBackground: false), strokeStyle: style)
      settings.selection = selection
      return settings
    }
    fileprivate var redrawNominalWidthMM: Double? {
      nominalPenWidthMM ?? materialContext.map {
        DrawingMaterialGeometryPolicy.selectWidth(profile: $0.profile, measurementIsApplicable: false).width
      }
    }
    fileprivate func redrawSettings(selection: PortraitVectorOptions.FlowSelection?) -> Self {
      var settings = Self(recipe: recipe, analysisOptions: analysisOptions, strokeStyle: strokeStyle,
        nominalPenWidthMM: redrawNominalWidthMM)
      settings.selection = selection
      return settings
    }
    package var vectorOptions: PortraitVectorOptions {
      var value = recipe.vectorOptions
      value.materialContext = materialContext
      value.flowSelection = selection
      return value
    }

    package init(recipe: FlowArtistRecipe, analysisOptions: PortraitAnalysisOptions,
      strokeStyle: StrokeStyle, nominalPenWidthMM: Double? = nil, materialContext: PortraitMaterialContext? = nil) {
      self.recipe = recipe; self.analysisOptions = analysisOptions
      self.selection = .physical
      self.strokeStyle = strokeStyle; self.nominalPenWidthMM = nominalPenWidthMM; self.materialContext = materialContext
    }
  }

  /// A validator's caller supplies the expected frozen origin. Recognizing a
  /// rendered receipt verifies artifact binding, not renderer authentication or
  /// deterministic reproduction. Fresh work always enters through the registry.
  package enum ReceiptOrigin: String, Sendable {
    case rendered, providedArtifacts, reusedArtifacts
  }

  private let host: ArtistHost
  private let redrawProofs = RedrawProofCache()

  init(host: ArtistHost) { self.host = host }

  package func draw(input: Input, settings: Settings, preparationCache: PortraitFlowPreparationCache? = nil,
    attempt: ArtistAttempt = .replay)
    async throws -> StudioArtistDraft<PortraitRenderResult> {
    try Task.checkCancellation()
    // A fresh request cannot assert a retained crop or a parent. Redraw and
    // comparison own the checks for those exact, already published inputs.
    guard case .unavailable(_, nil) = input.input, input.parent == .none else {
      throw DrawingExchangeError.mismatchedParent
    }
    try input.input.validate()
    if let photo = input.photo, photo.record.original.object != ExchangeDigest.hash(input.data) {
      throw DrawingExchangeError.digestMismatch("Flow photo and original")
    }
    let (rendered, initialClaim) = try await PortraitFlowProducerClaim.renderAndClaim(input: input,
      settings: settings, preparationCache: preparationCache, host: host, attempt: attempt)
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
      result.artistProvenance = result.artistProvenance?.bindingImageInput(frozen.reference)
      boundInput = Input(data: input.data, sourcePixelExtent: input.sourcePixelExtent,
        input: .present(frozen.reference), parent: input.parent, photo: photo)
      // Only the ImageInput link changed. The concrete render's raster/program,
      // source/settings and validated proof remain the identical values.
      claim = initialClaim.bindingImageInput(frozen.reference)
    } else { boundInput = input; claim = initialClaim }
    do {
      return try Self.admitBound(result: result, input: boundInput, settings: settings, claim: claim, pendingInput: frozen)
    } catch is CancellationError { throw CancellationError() }
    catch {
      guard let preparedSource = result.preparedSource else { throw error }
      throw PortraitPreparedRenderFailure(underlyingError: error,
        preparedSource: preparedSource, timings: result.timings ?? .init())
    }
  }

  /// Invoke the current Flow artist on the exact recorded source and crop.
  /// A same-input stroke edit can supply its verified chain back to its
  /// recipe. Every reference in that chain must match the retained parent link.
  package func redraw(parent: Drawing, recipeLineage: [Drawing] = [],
    retainedInput: FrozenImageInputRecord, size: Size2<MachineSpace>, target: DrawingTarget? = nil,
    loadDrawing: (@Sendable (DrawingRef) async throws -> Drawing)? = nil, attempt: ArtistAttempt = .replay,
    capture: ArtistCapture? = nil)
    async throws -> StudioArtistDraft<PortraitRenderResult> {
    try Task.checkCancellation()
    var source = parent
    var editDependencies = [DrawingRef]()
    guard recipeLineage.count <= 64 else { throw DrawingExchangeError.mismatchedParent }
    for ancestor in recipeLineage {
      try Task.checkCancellation()
      guard Self.isRedrawLineageEdit(source), let reference = ancestor.reference,
        source.parent == .present(reference), source.input == ancestor.input else {
        throw DrawingExchangeError.mismatchedParent
      }
      editDependencies.append(reference)
      source = ancestor
    }
    guard let parentRef = parent.reference, let recipeRef = source.reference,
      let claim = Self.redrawClaim(source),
      parent.requiredFeatures.isEmpty, parent.input == source.input,
      parent.input == .present(retainedInput.reference),
      let original = retainedInput.photo.assets.first(where: {
        $0.descriptor.asset == retainedInput.photo.record.original
      })?.bytes,
      claim.sourceSHA256 == retainedInput.photo.record.original.object.description,
      let rasterAsset = retainedInput.assets.first(where: {
        $0.descriptor.asset.object.description == claim.rasterSHA256
      }) else { throw DrawingExchangeError.unsupportedFeature("Exact retained Flow source and crop") }
    let raster = try JSONDecoder().decode(PortraitRaster.self, from: rasterAsset.bytes)
    try raster.validateAnalysisEvidence()
    guard raster.analysisGeometry != nil, raster.width == claim.rasterWidth, raster.height == claim.rasterHeight,
      PortraitImageAnalyzer.cachedRasterIsCompatible(raster, with: .flowEdges) else {
      throw DrawingExchangeError.unsupportedFeature("Exact Flow raster")
    }
    let field = try PortraitVectorizer.fieldExtent(for: raster)
    try Self.checkTarget(target, field: field, size: size)
    let expectedWidth = size.height * field.width / field.height
    // A rounded width can describe the original framing. Bind the exact
    // projection to new standalone drawings. Never change a device target.
    let tolerance = target == nil ? min(0.05, expectedWidth * 0.01) : 1e-8
    guard expectedWidth.isFinite, expectedWidth > 0, abs(size.width - expectedWidth) <= tolerance else {
      throw DrawingExchangeError.unsupportedFeature("Flow redraw requires the retained crop aspect ratio")
    }
    let authoringSize = try target?.intendedSize ?? Size2<MachineSpace>(width: expectedWidth, height: size.height)
    // Compare the current producer's complete input closure, including its
    // mask, recorded operations, preparation asset and EXIF transforms.
    let identity = ExchangeIdentity(issuer: retainedInput.reference.issuer, revision: retainedInput.reference.revision)
    let verifiedInput = try PortraitDrawingImages.input(result: .init(raster: raster, program: source.program),
      data: original, photo: retainedInput.photo, identity: identity)
    guard verifiedInput?.reference == retainedInput.reference,
      verifiedInput?.record.originalJSON == retainedInput.record.originalJSON else {
      throw DrawingExchangeError.digestMismatch("Retained Flow preparation and input transforms")
    }
    try Task.checkCancellation()
    let proof = try await verifyRecipeOwner(source, claim: claim, raster: raster, original: original,
      retainedInput: retainedInput, admittedTarget: target, loadDrawing: loadDrawing)
    let settings = claim.settings.redrawSettings(selection: .physical)
    let sourceInput = Input(data: original, sourcePixelExtent: claim.sourcePixelExtent,
      input: .present(retainedInput.reference), parent: .present(parentRef), photo: retainedInput.photo)
    let result = try await renderRetained(raster: raster, input: sourceInput, settings: settings,
      size: authoringSize, target: target, workspace: proof.workspace, attempt: attempt, capture: capture)
    let checked = try PortraitFlowProducerClaim(result: result, input: sourceInput,
      settings: settings, origin: ReceiptOrigin.rendered.rawValue, redrawRecipe: recipeRef)
    return try Self.admitBound(result: result, input: sourceInput, settings: settings, claim: checked,
      dependencies: [parentRef] + editDependencies + proof.ancestors)
  }

  private static var legacyMatchedRevision: String {
    get throws {
      let recipe = FlowArtistRecipe.standard
      let digest = try ExchangeDigest.hash(DrawingArtifactCoding.encoder().encode(recipe))
      return [PortraitFlowRenderer.revision(for: recipe.vectorOptions), FlowArtistRecipe.revision,
        digest.description].joined(separator: "|")
    }
  }

  package static var matchedRevision: String {
    get throws { try legacyMatchedRevision + "|" + PortraitVectorOptions.FlowSelection.physical.rawValue }
  }

  /// A fresh matched baseline renders the exact retained prepared raster.
  /// The original image stays local and binds the Photo and ImageInput proof.
  package func matchedFlow(retainedInput: FrozenImageInputRecord, raster: PortraitRaster,
    style: StrokeStyle, size: Size2<MachineSpace>?, target: DrawingTarget?, budget: ArtistBudget,
    attempt: ArtistAttempt = .replay, capture: ArtistCapture? = nil, replayRevision: String? = nil)
    async throws -> StudioArtistDraft<PortraitRenderResult> {
    try Task.checkCancellation()
    try raster.validateAnalysisEvidence()
    guard PortraitImageAnalyzer.cachedRasterIsCompatible(raster, with: .flowEdges),
      let data = retainedInput.photo.assets.first(where: { $0.descriptor.asset == retainedInput.photo.record.original })?.bytes else {
      throw DrawingExchangeError.unsupportedFeature("Matched Flow requires an exact retained Flow crop")
    }
    let identity = ExchangeIdentity(issuer: retainedInput.reference.issuer, revision: retainedInput.reference.revision)
    let field = try PortraitVectorizer.fieldExtent(for: raster)
    try Self.checkTarget(target, field: field, size: size)
    guard let verified = try PortraitDrawingImages.input(raster: raster, field: field, data: data,
      photo: retainedInput.photo, identity: identity), verified.reference == retainedInput.reference,
      verified.record.originalJSON == retainedInput.record.originalJSON else {
      throw DrawingExchangeError.digestMismatch("Matched Flow crop and field")
    }
    let input = Input(data: data, input: .present(retainedInput.reference), photo: retainedInput.photo)
    let selection: PortraitVectorOptions.FlowSelection?
    if let replayRevision, replayRevision != (try Self.matchedRevision) {
      let legacy = try Self.legacyMatchedRevision
      if replayRevision == legacy { selection = nil }
      else if replayRevision == legacy + "|" + PortraitVectorOptions.FlowSelection.legacyPhysical.rawValue {
        selection = .legacyPhysical
      } else { throw DrawingExchangeError.unsupportedFeature("Unknown matched Flow authoring revision") }
    } else { selection = .physical }
    let settings = Settings.matched(style, selection: selection)
    let result = try await renderRetained(raster: raster, input: input, settings: settings,
      size: size, target: target, workspace: nil, attempt: attempt, capture: capture, budget: budget)
    let claim = try PortraitFlowProducerClaim(result: result, input: input, settings: settings,
      origin: ReceiptOrigin.rendered.rawValue, matched: true)
    return try Self.admitBound(result: result, input: input, settings: settings, claim: claim)
  }

  // Older receipts can record a size limited by a smaller device target.
  // Replay their exact request, but never apply stale evidence to new work.
  private static func checkTarget(_ target: DrawingTarget?, field: Size2<FieldSpace>,
    size: Size2<MachineSpace>?) throws {
    if let target, target.field != field || target.intendedSize != size {
      throw DrawingExchangeError.unsupportedFeature("Refresh the drawing target before continuing.")
    }
  }

  private func renderRetained(raster: PortraitRaster, input: Input, settings: Settings,
    size: Size2<MachineSpace>?, target: DrawingTarget?, workspace: PortraitFlowRenderer.Workspace?,
    attempt: ArtistAttempt, capture: ArtistCapture? = nil, budget: ArtistBudget = .standard)
    async throws -> PortraitRenderResult {
    try Task.checkCancellation()
    return try await PortraitImageAnalyzer(artistHost: host).render(.init(data: input.data,
      pose: .front, style: .flowEdges, options: settings.analysisOptions, cachedRaster: raster,
      strokeStyle: settings.strokeStyle, vectorOptions: settings.vectorOptions,
      sourcePixelExtent: input.sourcePixelExtent, flowWorkspace: workspace, requestedSize: size,
      target: target, inputReference: input.input, nominalPenWidthMM: settings.nominalPenWidthMM, capture: capture, budget: budget, attempt: attempt))
  }

  package struct RedrawVerificationStatistics: Sendable {
    package fileprivate(set) var replays = 0
    package fileprivate(set) var cacheHits = 0
    package fileprivate(set) var elapsed: Duration = .zero
  }

  package func redrawVerificationStatistics() async -> RedrawVerificationStatistics {
    await redrawProofs.statistics
  }

  private actor RedrawProofCache {
    struct Key: Equatable, Sendable {
      let drawing: DrawingRef
      let input: ImageInputRef
    }

    private var verified: [Key] = []
    private(set) var statistics = RedrawVerificationStatistics()

    func contains(_ key: Key) -> Bool {
      guard let index = verified.firstIndex(of: key) else { return false }
      statistics.cacheHits += 1
      let proof = verified.remove(at: index)
      verified.append(proof)
      return true
    }

    func recordReplay(verified key: Key?, elapsed: Duration) {
      statistics.replays += 1
      statistics.elapsed += elapsed
      guard let key, !Task.isCancelled else { return }
      verified.removeAll { $0 == key }
      verified.append(key)
      if verified.count > 16 { verified.removeFirst() }
    }
  }

  /// Opaque Exchange records can describe a recipe. Only an exact retained
  /// replay can make it an authoring input for a new drawing.
  private func verifyRecipeOwner(_ source: Drawing, claim: PortraitFlowProducerClaim, raster: PortraitRaster,
    original: Data, retainedInput: FrozenImageInputRecord, admittedTarget: DrawingTarget?,
    loadDrawing: (@Sendable (DrawingRef) async throws -> Drawing)?)
    async throws -> (workspace: PortraitFlowRenderer.Workspace?, ancestors: [DrawingRef]) {
    var ancestors: [DrawingRef] = []
    var remaining = [(reference: DrawingRef, programHash: Digest, claim: PortraitFlowProducerClaim, replay: Bool)]()
    var owner = source, recorded = claim
    var prior: (DrawingRef, PortraitFlowProducerClaim)?
    var walked = 0
    while true {
      try Task.checkCancellation()
      guard let ref = owner.reference else { throw DrawingExchangeError.mismatchedParent }
      if let historicalTarget = recorded.authoringContext?.target, historicalTarget != admittedTarget {
        throw DrawingExchangeError.unsupportedFeature("The previous redraw's target evidence is unavailable")
      }
      let key = RedrawProofCache.Key(drawing: ref, input: retainedInput.reference)
      // The memo only skips regeneration. Every use still resolves all
      // exact ancestors and rechecks their historical target requirements.
      let verified = await redrawProofs.contains(key)
      remaining.append((ref, owner.program.contentHash, recorded, !verified))
      guard let recipe = recorded.redrawRecipe else { break }
      guard let loadDrawing else { throw DrawingExchangeError.unsupportedFeature("Retained redraw recipe lineage") }
      // Resolve the nearest eligible recipe and reject skipped Flow records
      // or ancestry that changes the bound crop.
      repeat {
        try Task.checkCancellation()
        guard walked < 64, case let .present(parent) = owner.parent else {
          throw DrawingExchangeError.mismatchedParent
        }
        walked += 1
        owner = try await loadDrawing(parent)
        guard owner.reference == parent, owner.input == .present(retainedInput.reference) else {
          throw DrawingExchangeError.mismatchedParent
        }
        ancestors.append(parent)
      } while Self.isRedrawLineageEdit(owner)
      guard owner.reference == recipe, let next = Self.redrawClaim(owner) else {
        throw DrawingExchangeError.mismatchedParent
      }
      recorded = next
    }

    var workspace: PortraitFlowRenderer.Workspace?
    let clock = ContinuousClock()
    for (ref, programHash, expected, replay) in remaining.reversed() {
      try Task.checkCancellation()
      let began = clock.now
      let size = expected.authoringContext?.requestedSize
      guard expected.sourcePixelExtent.map({ $0 == raster.analysisGeometry?.sourcePixelExtent }) ?? true else {
        throw DrawingExchangeError.invalidProducer("Retained Flow source extent")
      }
      if let recipe = expected.redrawRecipe {
        guard let prior, prior.0 == recipe,
          prior.1.settings.redrawSettings(selection: expected.settings.selection) == expected.settings,
          prior.1.sourcePixelExtent == expected.sourcePixelExtent, size != nil else {
          throw DrawingExchangeError.invalidProducer("Retained Flow redraw recipe")
        }
      } else if expected.matched != nil {
        guard expected.origin == ReceiptOrigin.rendered.rawValue, expected.sourcePixelExtent == nil,
          expected.settings == .matched(expected.settings.strokeStyle, selection: expected.settings.selection) else {
          throw DrawingExchangeError.invalidProducer("Retained matched Flow recipe")
        }
      } else {
        // Only the ordinary root requested analysis. Descendants inherit
        // the verified crop, even when a matched root used an external crop.
        try PortraitImageAnalyzer.validateRetainedOptions(expected.settings.analysisOptions, raster: raster)
      }
      prior = (ref, expected)
      guard replay else { continue }
      let input = Input(data: original, sourcePixelExtent: expected.sourcePixelExtent,
        input: expected.input, parent: expected.parent, photo: retainedInput.photo)
      do {
        let reproduced = try await renderRetained(raster: raster, input: input, settings: expected.settings,
          size: size, target: expected.authoringContext?.target, workspace: workspace,
          attempt: expected.authoringContext?.attempt ?? .replay, budget: expected.authoringContext?.budget ?? .standard)
        let replayed = try PortraitFlowProducerClaim(result: reproduced, input: input, settings: expected.settings,
          origin: expected.origin, redrawRecipe: expected.redrawRecipe, matched: expected.matched != nil)
        guard reproduced.program.contentHash == programHash, replayed == expected else {
          throw DrawingExchangeError.invalidProducer("Retained Flow program or authoring evidence could not be reproduced")
        }
        try Task.checkCancellation()
        workspace = reproduced.flowWorkspace
        let key = RedrawProofCache.Key(drawing: ref, input: retainedInput.reference)
        await redrawProofs.recordReplay(verified: key,
          elapsed: began.duration(to: clock.now))
      } catch {
        await redrawProofs.recordReplay(verified: nil, elapsed: began.duration(to: clock.now))
        throw error
      }
    }
    return (workspace, ancestors)
  }

  package static func isRedrawLineageEdit(_ drawing: Drawing) -> Bool {
    drawing.capabilities.producerVerified && drawing.requiredFeatures.isEmpty && drawing.producer.version == "1"
      && ["adaptiveplotter.stroke-membership", "adaptiveplotter.stroke-artwork"].contains(drawing.producer.id)
  }

  package static func supportsRedraw(_ drawing: Drawing) -> Bool { redrawClaim(drawing) != nil }

  package static func hasRedrawWidthEvidence(_ drawing: Drawing) -> Bool {
    redrawClaim(drawing)?.settings.redrawNominalWidthMM != nil
  }

  private static func redrawClaim(_ drawing: Drawing) -> PortraitFlowProducerClaim? {
    guard drawing.reference != nil, drawing.requiredFeatures.isEmpty, case .present = drawing.input,
      let claim = try? PortraitFlowProducerClaim.recorded(in: drawing),
      claim.recipeRevision == FlowArtistRecipe.revision,
      claim.rendererRevision == PortraitFlowRenderer.revision(for: claim.settings.vectorOptions),
      claim.settings.nominalPenWidthMM == drawing.units.nominalPenWidthMM
    else { return nil }
    return claim
  }

  /// Historical claims are verified against their supplied artifacts. This
  /// reader does not mint drafts, invoke the artist or claim a new attempt.
  package static func validator(result: PortraitRenderResult, input: Input,
    settings: Settings, expectedOrigin: ReceiptOrigin, redrawRecipe: DrawingRef? = nil) throws -> DrawingProducerValidator {
    let claim = try PortraitFlowProducerClaim(result: result, input: input,
      settings: settings, origin: expectedOrigin.rawValue, redrawRecipe: redrawRecipe)
    if case .present(let reference) = input.input {
      guard let photo = input.photo,
        let expected = try PortraitDrawingImages.input(result: result, data: input.data,
          photo: photo, identity: .init(issuer: reference.issuer, revision: reference.revision)),
        expected.reference == reference else {
        throw DrawingExchangeError.invalidProducer("Flow claim does not describe the supplied image preparation")
      }
    }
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
        context.units.intendedPhysicalFieldMM == claim.intendedPhysicalField,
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
    claim: PortraitFlowProducerClaim, pendingInput: FrozenImageInputRecord? = nil,
    dependencies: [DrawingRef] = []) throws -> StudioArtistDraft<PortraitRenderResult> {
    guard let provenance = result.artistProvenance, let use = result.artistUse,
      case let .image(digest, geometry, reference) = provenance.input,
      digest.description == claim.sourceSHA256, reference == input.input,
      geometry.encodedSourceToInput != nil, geometry.inputToField != nil,
      provenance.identity == ArtistIdentity(artist: PortraitFlowProducerClaim.producerID,
        revision: claim.rendererRevision), claim.input == input.input, claim.parent == input.parent,
      claim.settings == settings, claim.programHash == result.program.contentHash.description else {
      throw DrawingExchangeError.invalidProducer(PortraitFlowProducerClaim.producerID)
    }
    let receipt = try DrawingProducerReceipt(id: PortraitFlowProducerClaim.producerID,
      version: PortraitFlowProducerClaim.version,
      recordJSON: PortraitCandidateCoding.encoder().encode(claim))
    let validator = boundValidator(claim: claim, program: result.program)
    let drawing = try DrawingAdmission.produced(program: result.program, input: input.input, parent: input.parent,
      producer: receipt, units: DrawingUnits(nominalPenWidthMM: settings.nominalPenWidthMM,
        intendedPhysicalFieldMM: claim.intendedPhysicalField),
      validator: validator)
    if settings.selection != nil || claim.authoringContext != nil {
      _ = try ArtistArtwork(drawing: drawing, target: provenance.target)
    }
    return try StudioArtistDraft(drawing: drawing, artifacts: result, provenance: provenance,
      pendingInput: pendingInput, dependencies: dependencies, use: use)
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
  /// Optional extension of the v2 receipt. Earlier receipts keep their bytes
  /// and carry their original authoring evidence in the existing fields.
  package let redraw: ArtistProvenance?
  package let redrawRecipe: DrawingRef?
  package let matched: ArtistProvenance?
  var authoringContext: ArtistProvenance? { redraw ?? matched }
  package var intendedPhysicalField: Size2<FieldSpace>? {
    authoringContext?.requestedSize.flatMap { try? Size2(width: $0.width, height: $0.height) }
  }

  static func recorded(in drawing: Drawing) throws -> Self {
    let receipt = drawing.producer
    guard receipt.id == producerID, receipt.version == version else {
      throw DrawingExchangeError.invalidProducer(receipt.id)
    }
    let claim = try JSONDecoder().decode(Self.self, from: receipt.originalJSON)
    guard claim.schemaVersion == 2, PortraitFlowDrawingProducer.ReceiptOrigin(rawValue: claim.origin) != nil,
      claim.programHash == drawing.program.contentHash.description, claim.input == drawing.input,
      claim.parent == drawing.parent, claim.intendedPhysicalField == drawing.units.intendedPhysicalFieldMM,
      (claim.redraw == nil) == (claim.redrawRecipe == nil), claim.matched == nil || claim.redraw == nil else {
      throw DrawingExchangeError.invalidProducer(receipt.id)
    }
    if claim.redrawRecipe == nil {
      guard claim.parent == .none else { throw DrawingExchangeError.mismatchedParent }
    } else {
      guard case .present = claim.parent else { throw DrawingExchangeError.mismatchedParent }
    }
    return claim
  }

  /// External artifacts always pass the owning validator, regardless of origin.
  package init(result: PortraitRenderResult, input: PortraitFlowDrawingProducer.Input,
    settings: PortraitFlowDrawingProducer.Settings, origin: String, redrawRecipe: DrawingRef? = nil, matched: Bool = false) throws {
    try result.raster.validateAnalysisEvidence()
    try self.init(result: result, input: input, settings: settings, origin: origin,
      validation: .validated, redrawRecipe: redrawRecipe, matched: matched)
  }

  private enum ValidationPostcondition { case validated }

  /// Both paths own concrete analysis: fresh render takes analyze(), or the
  /// sealed cache supplies a raster that only its own analyze() can install.
  /// Neither path accepts arbitrary cached raster evidence from an Input.
  static func renderAndClaim(input: PortraitFlowDrawingProducer.Input,
    settings: PortraitFlowDrawingProducer.Settings,
    preparationCache: PortraitFlowPreparationCache?, host: ArtistHost, attempt: ArtistAttempt) async throws -> (PortraitRenderResult, Self) {
    let result: PortraitRenderResult
    let cachedRasterDigest: String?
    if let preparationCache {
      let rendered = try await preparationCache.render(input: input, settings: settings, host: host, attempt: attempt)
      result = rendered.0; cachedRasterDigest = rendered.1
    }
    else { cachedRasterDigest = nil; result = try await PortraitImageAnalyzer(artistHost: host).render(.init(data: input.data,
      pose: .front, style: .flowEdges, options: settings.analysisOptions, cachedRaster: nil,
      strokeStyle: settings.strokeStyle, vectorOptions: settings.vectorOptions,
      sourcePixelExtent: input.sourcePixelExtent,
      inputReference: input.input, nominalPenWidthMM: settings.nominalPenWidthMM, attempt: attempt)) }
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
    redraw = claim.redraw?.bindingImageInput(imageInput)
    redrawRecipe = claim.redrawRecipe
    matched = claim.matched?.bindingImageInput(imageInput)
  }

  private init(result: PortraitRenderResult, input: PortraitFlowDrawingProducer.Input,
    settings: PortraitFlowDrawingProducer.Settings, origin: String,
    validation: ValidationPostcondition, rasterDigest: String? = nil, redrawRecipe: DrawingRef? = nil, matched: Bool = false) throws {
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
    redraw = matched ? nil : result.artistProvenance.flatMap { $0.requestedSize == nil ? nil : $0 }
    self.matched = matched ? result.artistProvenance : nil
    self.redrawRecipe = redrawRecipe
    guard (redraw == nil) == (redrawRecipe == nil), !matched || self.matched != nil else {
      throw DrawingExchangeError.invalidProducer(Self.producerID)
    }
    if let context = authoringContext {
      guard origin == "rendered", case let .image(digest, _, reference) = context.input,
        digest.description == sourceSHA256, reference == input.input,
        context.identity.artist == Self.producerID, context.identity.revision == rendererRevision else {
        throw DrawingExchangeError.invalidProducer(Self.producerID)
      }
    }
    if origin == "rendered" {
      let options = try settings.vectorOptions.resolved(for: result.raster, style: .flowEdges,
        requestedSize: authoringContext?.requestedSize, target: authoringContext?.target, nominalPenWidthMM: settings.nominalPenWidthMM)
      let expected = "portrait-v3|metric=\(result.raster.metricProvenance)|\(result.raster.provenance)|pose=\(PortraitPose.front.rawValue)|style=\(PortraitStyle.flowEdges.rawValue)|\(options.provenance)|flow=\(rendererRevision)"
      guard result.program.source.kind == "portrait",
        result.program.source.sourceIdentifier == expected || result.program.source.sourceIdentifier.hasPrefix(expected + "|"),
        result.program.strokes.allSatisfy({ $0.style == settings.strokeStyle }),
        result.warpManifest == nil else { throw DrawingExchangeError.invalidProducer(Self.producerID) }
    }
  }
}
