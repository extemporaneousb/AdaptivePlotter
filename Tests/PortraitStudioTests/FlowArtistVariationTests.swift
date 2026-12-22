import CoreGraphics
import DrawingLibrary
import Foundation
import ImageIO
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitStudioUI
import Testing

@Suite("Native Flow recipe, marks and retained evidence", .serialized)
struct FlowArtistVariationTests {
  @Test("A shared cropped input retains distinct Drawings, producer settings and cold source transforms")
  func sharedInputRetention() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let data = FlowAuthoringFixture.image(4)
    let photo = try PortraitDrawingImages.photo(data: data, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: .now)
    let region = PortraitNormalizedRegion(x: 0.125, y: 0.125, width: 0.75, height: 0.75)
    let options = PortraitAnalysisOptions(cropToFace: true, removeBackground: false, manualRegion: region)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let producer = StudioArtists.flow.make(), cache = PortraitFlowPreparationCache()
    let settings = PortraitFlowDrawingProducer.Settings(recipe: .standard,
      analysisOptions: options, strokeStyle: style, nominalPenWidthMM: 0.4)
    var drawings: [DrawingRef] = [], inputs: [ImageInputRef] = []
    var expectedInput: FrozenImageInputRecord?
    var expectedRaster: PortraitRaster?
    for _ in 0..<2 {
      let produced = try await producer.draw(input: .init(data: data, photo: photo),
        settings: settings, preparationCache: cache)
      let frozen = try #require(produced.pendingInput)
      inputs.append(frozen.reference)
      expectedInput = frozen; expectedRaster = produced.artifacts.raster
      let encodedClaim = try JSONDecoder().decode(PortraitFlowProducerClaim.self, from: produced.drawing.producer.originalJSON)
      #expect(encodedClaim.settings.analysisOptions == options)
      #expect(produced.artifacts.raster.analysisGeometry?.crop == PortraitAnalysisCrop(x: 5, y: 5, width: 30, height: 30))
      let claim = try PortraitFlowProducerClaim(result: produced.artifacts,
        input: .init(data: data, input: .present(frozen.reference), photo: photo),
        settings: settings, origin: "rendered")
      #expect(try PortraitCandidateCoding.encoder().encode(claim) == produced.drawing.producer.originalJSON)
      let saved = try await library.retain(produced.drawing, reason: "Shared input", closure: .init(input: frozen))
      drawings.append(saved.reference)
    }
    #expect(inputs[0] == inputs[1])
    let first = try await library.drawing(drawings[0])
    let second = try await library.drawing(drawings[1])
    #expect(first.reference != second.reference && first.program == second.program)
    #expect(first.input == second.input)
    await library.closeLibrary()
    let reopened = DrawingLibrary(directoryURL: directory)
    let cold = try await reopened.drawing(drawings[1])
    #expect(cold.reference == second.reference && cold.input == second.input && cold.program == second.program)
    let coldClaim = try JSONDecoder().decode(PortraitFlowProducerClaim.self, from: cold.producer.originalJSON)
    #expect(coldClaim.schemaVersion == 2 && coldClaim.recipeRevision == FlowArtistRecipe.revision)
    #expect(coldClaim.settings == settings && cold.producer == second.producer)
    guard case .present(let inputReference) = cold.input else {
      Issue.record("Retained cropped drawing lost its exact image input"); await reopened.closeLibrary(); return
    }
    let coldInput = try await reopened.input(inputReference)
    let rasterAsset = try #require(coldInput.assets.first { $0.descriptor.asset.object.description == coldClaim.rasterSHA256 })
    #expect(try JSONDecoder().decode(PortraitRaster.self, from: rasterAsset.bytes) == expectedRaster)
    let originalInput = try #require(expectedInput)
    #expect(coldInput.record.originalJSON == originalInput.record.originalJSON)
    #expect(coldInput.record.sourceToInput == originalInput.record.sourceToInput)
    #expect(coldInput.record.inputToField == originalInput.record.inputToField)
    #expect(coldInput.photo.reference == photo.reference)
    #expect(coldInput.photo.record.original.object == .hash(data))
    #expect(coldInput.photo.assets.contains { $0.bytes == data && $0.descriptor.asset == photo.record.original })
    await reopened.closeLibrary()
    let otherPhoto = try PortraitDrawingImages.photo(data: data, issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: Date())
    let wider = try StrokeStyle(nominalLineWidth: 0.6, penProfileID: PenProfileID())
    let other = try await producer.draw(input: .init(data: data, photo: otherPhoto),
      settings: .init(recipe: .standard, analysisOptions: options, strokeStyle: wider, nominalPenWidthMM: 0.6),
      preparationCache: cache)
    #expect(other.pendingInput?.reference != inputs[0])
    #expect(other.pendingInput?.photo.reference == otherPhoto.reference)
    #expect(other.drawing.units.nominalPenWidthMM == 0.6)
  }

  @Test("selected oriented region retains exact original Photo and truthful source transform")
  func selectedRegionOriginalTransform() async throws {
    let image = try PortraitImageAnalyzer.image(from: FlowAuthoringFixture.image(4))
    let bytes = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    let data = bytes as Data
    let photo = try PortraitDrawingImages.photo(data: data, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: Date())
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let options = PortraitAnalysisOptions(cropToFace: true, removeBackground: false,
      manualRegion: .init(x: 0.2, y: 0.1, width: 0.6, height: 0.7))
    let production = try await StudioArtists.flow.make().draw(input: .init(data: data, photo: photo),
      settings: .init(recipe: .standard, analysisOptions: options, strokeStyle: style),
      preparationCache: PortraitFlowPreparationCache())
    let input = try #require(production.pendingInput)
    #expect(input.photo.reference == photo.reference && input.record.photo == photo.reference)
    #expect(input.photo.record.original.object == .hash(data))
    let crop = try #require(production.artifacts.raster.analysisGeometry?.crop)
    #expect(crop.x == 8 && crop.y == 4 && crop.width == 24 && crop.height == 28)
    let matrix = input.record.sourceToInput.values
    func transformed(_ x: Double, _ y: Double) -> (Double, Double) {
      (matrix[0] * x + matrix[1] * y + matrix[2], matrix[3] * x + matrix[4] * y + matrix[5])
    }
    let topLeft = transformed(4, 32), bottomRight = transformed(32, 8)
    #expect(abs(topLeft.0) < 1e-9 && abs(topLeft.1) < 1e-9)
    #expect(abs(bottomRight.0 - Double(production.artifacts.raster.width)) < 1e-9)
    #expect(abs(bottomRight.1 - Double(production.artifacts.raster.height)) < 1e-9)
  }

  @Test("trusted preparation matches uncached admission and invalidates on region, options, extent and bytes")
  func trustedPreparationParity() async throws {
    let data = FlowAuthoringFixture.image(4), cache = PortraitFlowPreparationCache()
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let options = PortraitAnalysisOptions(cropToFace: false, removeBackground: false)
    let input = PortraitFlowDrawingProducer.Input(data: data)
    let settings = PortraitFlowDrawingProducer.Settings(recipe: .standard,
      analysisOptions: options, strokeStyle: style, nominalPenWidthMM: 0.4)
    let fresh = try await StudioArtists.flow.make().draw(input: input, settings: settings)
    let cold = try await StudioArtists.flow.make().draw(input: input, settings: settings, preparationCache: cache)
    let warm = try await StudioArtists.flow.make().draw(input: input, settings: settings, preparationCache: cache)
    #expect(cold.artifacts.raster == fresh.artifacts.raster && warm.artifacts.raster == fresh.artifacts.raster)
    #expect(cold.drawing.program == fresh.drawing.program && warm.drawing.program == fresh.drawing.program)
    #expect(cold.drawing.producer.originalJSON == fresh.drawing.producer.originalJSON)
    #expect(warm.drawing.producer.originalJSON == fresh.drawing.producer.originalJSON)
    #expect(cold.artifacts.timings?.rasterCacheHit == false && warm.artifacts.timings?.rasterCacheHit == true)
    #expect(warm.artifacts.flowWorkspace?.diagnostics.sourceCacheHit == true)
    #expect(warm.artifacts.flowWorkspace?.diagnostics.sourceBuilds == 1)
    let croppedOptions = PortraitAnalysisOptions(cropToFace: true, removeBackground: false,
      manualRegion: .init(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
    let croppedSettings = PortraitFlowDrawingProducer.Settings(recipe: .standard,
      analysisOptions: croppedOptions, strokeStyle: style)
    let cropped = try await StudioArtists.flow.make().draw(input: input, settings: croppedSettings, preparationCache: cache)
    #expect(cropped.artifacts.timings?.sourceCacheHit == true && cropped.artifacts.timings?.rasterCacheHit == false)
    #expect(cropped.artifacts.raster.analysisGeometry?.crop != warm.artifacts.raster.analysisGeometry?.crop)
    let changedExtent = PortraitFlowDrawingProducer.Input(data: data,
      sourcePixelExtent: try .init(widthPixels: 4_000, heightPixels: 4_000))
    let extentResult = try await StudioArtists.flow.make().draw(input: changedExtent,
      settings: croppedSettings, preparationCache: cache)
    #expect(extentResult.artifacts.timings?.sourceCacheHit == false && extentResult.artifacts.timings?.rasterCacheHit == false)
    let changedBytes = PortraitFlowDrawingProducer.Input(data: FlowAuthoringFixture.image(5))
    let other = try await StudioArtists.flow.make().draw(input: changedBytes, settings: settings, preparationCache: cache)
    #expect(other.artifacts.timings?.sourceCacheHit == false && other.artifacts.timings?.rasterCacheHit == false)
    let tiny = PortraitFlowPreparationCache(sourceByteLimit: 0, workspaceByteLimit: 0)
    _ = try await StudioArtists.flow.make().draw(input: input, settings: settings, preparationCache: tiny)
    let tinyStats = await tiny.statistics()
    #expect(tinyStats.sourceBytes == 0 && tinyStats.workspaceBytes == 0)
    let stats = await cache.statistics()
    #expect(stats.sourceBytes <= 48 * 1_024 * 1_024 && stats.workspaceBytes <= 64 * 1_024 * 1_024)
    let cancelledCache = PortraitFlowPreparationCache()
    let cancelled = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await cancelledCache.analyzedRaster(data: data, options: options)
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    let cancelledStats = await cancelledCache.statistics()
    #expect(cancelledStats.sourceBytes == 0 && cancelledStats.rasterPixelBytes == 0)
    let analyzed = try await cache.analyzedRaster(data: data, options: options)
    let production = try await StudioArtists.flow.make().draw(input: input,
      settings: settings, preparationCache: cache)
    #expect(production.artifacts.timings?.rasterCacheHit == true)
    #expect(production.artifacts.raster == analyzed)
    #expect(production.artifacts.flowWorkspace?.diagnostics.sourceBuilds == 1)
  }

  @Test("Retained native and loop coordinates replay exactly and malformed encodings are refused")
  func retainedRecipe() throws {
    var values = FlowArtistRecipe.standard.values
    values[6] = 1
    values[11] = 1
    let legacy = FlowArtistRecipe(values: values, marks: .init(wave: 0.3, polygon: 0.4, loop: 1, scale: 0.6))
    let bytes = try DrawingArtifactCoding.encoder().encode(legacy)
    let decoded = try JSONDecoder().decode(FlowArtistRecipe.self, from: bytes)
    #expect(decoded == legacy && decoded.vectorOptions.flowMarks?.loop == 1)
    #expect(decoded.vectorOptions.flowRectilinearity == 1 && decoded.vectorOptions.regionalTreatment?.angularity == 1)
    #expect(decoded.vectorOptions.drawingParameters == nil && decoded.vectorOptions.semanticHead == nil)
    for invalid in [Array(values.dropLast()), values + [0], Array(repeating: 1.01, count: values.count)] {
      let malformed = try JSONSerialization.data(withJSONObject: ["values": invalid])
      #expect(throws: DecodingError.self) { try JSONDecoder().decode(FlowArtistRecipe.self, from: malformed) }
    }
    let malformed = try JSONSerialization.data(withJSONObject: ["values": values,
      "marks": ["wave": 0.3, "polygon": 0.4, "loop": -1, "scale": 0.6]] as [String: Any])
    #expect(throws: DecodingError.self) { try JSONDecoder().decode(FlowArtistRecipe.self, from: malformed) }
  }

  @Test("The cached live producer admits one program and retains preparation after admission failure")
  func liveProducerCache() async throws {
    let producer = StudioArtists.flow.make(), cache = PortraitFlowPreparationCache()
    let input = PortraitFlowDrawingProducer.Input(data: FlowAuthoringFixture.image(4))
    let style = try StrokeStyle(nominalLineWidth: 0.6, penProfileID: PenProfileID())
    let settings = PortraitFlowDrawingProducer.Settings(recipe: .standard,
      analysisOptions: PortraitAuthoringRenderer.analysisOptions, strokeStyle: style, nominalPenWidthMM: 0.6)
    await #expect(throws: (any Error).self) {
      try await producer.draw(input: input, settings: .init(recipe: .standard,
        analysisOptions: settings.analysisOptions, strokeStyle: style, nominalPenWidthMM: -1), preparationCache: cache)
    }
    await #expect(throws: PortraitPreparedRenderFailure.self) {
      try await producer.draw(input: input, settings: .init(recipe: .standard,
        analysisOptions: settings.analysisOptions, strokeStyle: style, nominalPenWidthMM: 0.4), preparationCache: cache)
    }
    let produced = try await producer.draw(input: input, settings: settings, preparationCache: cache)
    #expect(produced.drawing.program == produced.artifacts.program)
    #expect(produced.drawing.programDigest == produced.artifacts.program.contentHash)
    #expect(produced.drawing.units.nominalPenWidthMM == 0.6)
    #expect(produced.drawing.capabilities.producerVerified)
    #expect(produced.artifacts.timings?.sourceCacheHit == true)
    #expect(produced.artifacts.preparedSource != nil)
    if case .unavailable = produced.drawing.input { } else { Issue.record("Transient input must remain explicitly unavailable") }
    let claim = try #require(JSONSerialization.jsonObject(with: produced.drawing.producer.originalJSON) as? [String: Any])
    #expect(claim["origin"] as? String == "rendered")

    let fullyValidatedClaim = try PortraitFlowProducerClaim(result: produced.artifacts,
      input: input, settings: settings, origin: "rendered")
    #expect(try PortraitCandidateCoding.encoder().encode(fullyValidatedClaim) == produced.drawing.producer.originalJSON)
    let validator = try PortraitFlowDrawingProducer.validator(result: produced.artifacts,
      input: input, settings: settings, expectedOrigin: .rendered)
    let key = DrawingProducerKey(id: PortraitFlowProducerClaim.producerID, version: PortraitFlowProducerClaim.version)
    let validators = DrawingProducerValidators([key: validator])
    let frozen = try DrawingExchangeCodec.freeze(produced.drawing, identity: .init(issuer: UUID()), createdAt: Date())
    let objects = [ExchangeDigest.hash(frozen.originalProgramJSON): frozen.originalProgramJSON,
      produced.drawing.producer.record: produced.drawing.producer.originalJSON]
    guard case .materialized(let reloaded) = try DrawingExchangeCodec.decode(frozen.originalJSON,
      objects: objects, expected: frozen.reference, validators: validators) else {
      Issue.record("Native rendered drawing unexpectedly opaque"); return
    }
    #expect(reloaded.drawing.capabilities.producerVerified)
    #expect(reloaded.drawing.program == produced.drawing.program)
    #expect(DrawingExchangeCodec.encode(reloaded) == frozen.originalJSON)
    #expect(reloaded.drawing.producer.originalJSON == produced.drawing.producer.originalJSON)
    let envelope = try #require(JSONSerialization.jsonObject(with: frozen.originalJSON) as? [String: Any])
    for field in ["sourceWidth", "rasterSHA256", "recipeRevision", "origin"] {
      var changedClaim = claim
      switch field {
      case "sourceWidth": changedClaim[field] = 999
      case "rasterSHA256": changedClaim[field] = String(repeating: "0", count: 64)
      case "recipeRevision": changedClaim[field] = "forged-recipe"
      default: changedClaim[field] = "reusedArtifacts"
      }
      let changedBytes = try JSONSerialization.data(withJSONObject: changedClaim, options: [.sortedKeys])
      let changedDigest = ExchangeDigest.hash(changedBytes)
      var changedEnvelope = envelope
      var producer = try #require(changedEnvelope["producer"] as? [String: Any])
      producer["record"] = changedDigest.description
      changedEnvelope["producer"] = producer
      let changedRecord = try JSONSerialization.data(withJSONObject: changedEnvelope, options: [.sortedKeys])
      var changedObjects = objects; changedObjects[changedDigest] = changedBytes
      // Outer record and producer digest are coherent; rejection must be semantic.
      do {
        _ = try DrawingExchangeCodec.decode(changedRecord, objects: changedObjects, validators: validators)
        Issue.record("Admitted tampered native claim: \(field)")
      } catch {
        #expect(error as? DrawingExchangeError == .invalidProducer(PortraitFlowProducerClaim.producerID))
      }
    }
    for field in ["input", "parent", "units"] {
      var changedEnvelope = envelope
      if field == "units" {
        var representation = try #require(changedEnvelope["representation"] as? [String: Any])
        representation["nominalPenWidthMillimeters"] = 0.8
        changedEnvelope["representation"] = representation
      } else if field == "input" {
        changedEnvelope[field] = ["state": "none"]
      } else {
        changedEnvelope[field] = ["state": "unavailable", "reason": "Forged parent"]
      }
      let changedRecord = try JSONSerialization.data(withJSONObject: changedEnvelope, options: [.sortedKeys])
      do {
        _ = try DrawingExchangeCodec.decode(changedRecord, objects: objects, validators: validators)
        Issue.record("Admitted mismatched native authored context: \(field)")
      } catch {
        #expect(error as? DrawingExchangeError == .invalidProducer(PortraitFlowProducerClaim.producerID))
      }
    }
  }

  @Test("Caller-supplied raster evidence cannot inherit a local-render validation proof")
  func suppliedRasterAlwaysValidates() async throws {
    let data = FlowAuthoringFixture.image(4)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let input = PortraitFlowDrawingProducer.Input(data: data)
    let settings = PortraitFlowDrawingProducer.Settings(recipe: .standard,
      analysisOptions: PortraitAuthoringRenderer.analysisOptions, strokeStyle: style, nominalPenWidthMM: 0.4)
    let produced = try await StudioArtists.flow.make().draw(input: input, settings: settings)
    let base = produced.artifacts.raster, width = base.width, height = base.height
    let geometry = try #require(base.analysisGeometry)
    let mask = PortraitPersonMask(status: .applied, requestRevision: 1, platformVersion: "test",
      width: width, height: height, sourceMaskWidth: width, sourceMaskHeight: height,
      sourceMaskCrop: .init(x: 0, y: 0, width: Double(width), height: Double(height)),
      alpha: Array(repeating: 1, count: width * height))
    func raster(luminance: [Double]? = nil, personMask: PortraitPersonMask? = nil,
      analysisGeometry: PortraitAnalysisGeometry? = nil) -> PortraitRaster {
      PortraitRaster(width: width, height: height, luminance: luminance ?? base.luminance,
        provenance: base.provenance, analysisSummary: base.analysisSummary,
        faceBounds: base.faceBounds, sourceCropExtent: base.sourceCropExtent,
        analysisGeometry: analysisGeometry ?? geometry, personMask: personMask ?? mask, faceAnalysis: base.faceAnalysis)
    }
    let healthy = PortraitRenderResult(raster: raster(), program: produced.drawing.program)
    for origin in [PortraitFlowDrawingProducer.ReceiptOrigin.providedArtifacts, .reusedArtifacts, .rendered] {
      _ = try PortraitFlowDrawingProducer.validator(result: healthy, input: input,
        settings: settings, expectedOrigin: origin)
    }
    _ = try PortraitFlowProducerClaim(result: healthy, input: input, settings: settings, origin: "rendered")
    var nanLuminance = base.luminance; nanLuminance[0] = .nan
    var nanMask = mask; nanMask.alpha?[0] = .nan
    var outOfRangeMask = mask; outOfRangeMask.alpha?[0] = Double(1).nextUp
    var shortMask = mask; shortMask.alpha?.removeLast()
    let impossibleStatus = PortraitPersonMask(status: .notRequested, platformVersion: "test",
      width: width, height: height, sourceMaskWidth: width, sourceMaskHeight: height,
      sourceMaskCrop: mask.sourceMaskCrop, alpha: mask.alpha)
    let badGeometry = PortraitAnalysisGeometry(sourcePixelExtent: geometry.sourcePixelExtent,
      decodedWidth: geometry.decodedWidth, decodedHeight: geometry.decodedHeight, crop: geometry.crop,
      rasterWidth: width + 1, rasterHeight: height, contrastLow: geometry.contrastLow,
      contrastHigh: geometry.contrastHigh, contrastApplied: geometry.contrastApplied)
    let invalidRasters = [raster(luminance: nanLuminance), raster(luminance: Array(base.luminance.dropLast())),
      raster(personMask: nanMask), raster(personMask: outOfRangeMask), raster(personMask: shortMask),
      raster(personMask: impossibleStatus), raster(analysisGeometry: badGeometry)]
    for invalidRaster in invalidRasters {
      let result = PortraitRenderResult(raster: invalidRaster, program: produced.drawing.program)
      for origin in [PortraitFlowDrawingProducer.ReceiptOrigin.providedArtifacts, .reusedArtifacts, .rendered] {
        #expect(throws: PortraitDrawingError.self) {
          try PortraitFlowDrawingProducer.validator(result: result, input: input, settings: settings, expectedOrigin: origin)
        }
      }
      #expect(throws: PortraitDrawingError.self) {
        try PortraitFlowProducerClaim(result: result, input: input, settings: settings, origin: "rendered")
      }
    }
  }

  @Test("Absent and zero mark coordinates preserve legacy recipe bytes and exact geometry")
  func zeroIdentity() throws {
    let encoder = DrawingArtifactCoding.encoder(), original = FlowArtistRecipe.standard
    let bytes = try encoder.encode(original)
    let decoded = try JSONDecoder().decode(FlowArtistRecipe.self, from: bytes)
    let zero = FlowArtistRecipe(values: original.values, marks: .init())
    #expect(try encoder.encode(zero) == bytes)
    #expect(decoded == original && zero == original)
    let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    #expect(object["marks"] == nil)
    #expect((object["values"] as? [Double])?.count == 12)
    let raster = field(), style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    var options = original.vectorOptions
    let before = try PortraitVectorizer.program(from: raster, pose: .front, style: .flowEdges,
      strokeStyle: style, vectorOptions: options)
    options.flowMarks = .init()
    let after = try PortraitVectorizer.program(from: raster, pose: .front, style: .flowEdges,
      strokeStyle: style, vectorOptions: options)
    #expect(before == after)
    #expect(before.source.sourceIdentifier.contains("|flow=flow-edge-v1"))
  }

  @Test("New forms alter tonal geometry while retaining exact structural curves and image bounds")
  func marks() throws {
    let raster = field()
    var base = matchedBase.vectorOptions
    base.flowSupport = nil; base.flowStructureSupport = nil
    let original = try PortraitFlowRenderer.layers(from: raster, options: base)
    #expect(!original.structure.isEmpty && !original.tone.isEmpty)
    for marks in forms.dropFirst().map(\.1) {
      var options = base; options.flowMarks = marks
      let result = try PortraitFlowRenderer.layers(from: raster, options: options)
      let repeated = try PortraitFlowRenderer.layers(from: raster, options: options)
      #expect(result.structure == original.structure)
      #expect(result.tone == repeated.tone)
      #expect(!result.tone.isEmpty && result.tone != original.tone)
      #expect(result.tone.reduce(0) { $0 + $1.count } < 100_000)
      for path in result.tone {
        #expect(path.count >= 2 && length(path) >= 12)
        #expect(path.allSatisfy { $0.x.isFinite && $0.y.isFinite
          && $0.x >= 1 && $0.y >= 1 && $0.x < Double(raster.width - 2) && $0.y < Double(raster.height - 2) })
      }
      if marks?.loop == 1 { #expect(result.tone.contains { $0.first == $0.last }) }
    }
  }

  @Test("Closed marks reject interior chord barriers, white regions, unsupported samples and cancellation")
  func closedBounds() async throws {
    func trace(blocked: Bool = false, light: Double = 0.2, confidence: Double = 1, sides: Int? = nil,
      clearance: Double = 0)
      throws -> PortraitFlowMarkTracer.Result? {
      try PortraitFlowMarkTracer.closed(seed: .init(x: 30, y: 30), radius: 5,
        polygonSides: sides, phase: 0, minimumLength: 12, width: 64, height: 64,
        spacing: { _ in 2 }, luminance: { _ in light },
        intersects: { p, _ in blocked && p.y > 32 }, support: { _ in confidence }, minimumSupport: 0.3,
        minimumClearance: clearance)
    }
    let circle = try #require(try trace()), polygon = try #require(try trace(sides: 4))
    #expect(circle.path.first == circle.path.last && polygon.path.count == 5)
    #expect(circle.samples.count >= circle.path.count - 1)
    #expect(polygon.samples.count > polygon.path.count)
    #expect(try trace(blocked: true) == nil)
    #expect(try trace(light: 1) == nil)
    #expect(try trace(confidence: 0) == nil)
    #expect(try trace(clearance: 10) == nil)
    #expect(try trace(sides: 3, clearance: 5) == nil)
    #expect(try trace(clearance: 3) != nil)
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try PortraitFlowMarkTracer.closed(seed: .init(x: 30, y: 30), radius: 5,
        polygonSides: nil, phase: 0, minimumLength: 12, width: 64, height: 64,
        spacing: { _ in 2 }, luminance: { _ in 0.2 }, intersects: { _, _ in false },
        support: nil, minimumSupport: 0)
    }
    await #expect(throws: CancellationError.self) { try await task.value }
  }

  private var matchedBase: FlowArtistRecipe {
    .init(nativeValues: [5, 3, 0.18, 1.2, 1.5, 0.015, 0, 0.15, 0.2, 0.4, 0.25, 0])
  }
  private var forms: [(String, FlowArtistMarks?)] {
    [("fluid", nil), ("wavy", .init(wave: 1, scale: 0.45)),
     ("angular", .init(polygon: 1, scale: 0.8)), ("looped", .init(loop: 1, scale: 0.8)),
     ("polygon-loops", .init(polygon: 0.85, loop: 1, scale: 0.8)),
     ("blend", .init(wave: 0.6, polygon: 0.6, loop: 0.6, scale: 0.55))]
  }
  private func field(light: Double = 0.25) -> PortraitRaster {
    let width = 96, height = 96
    let values = (0..<(width * height)).map { index in
      let x = index % width, y = index / width
      return x < 5 || y < 5 || x > 90 || y > 90 ? 1.0 : x < 40 ? light : min(0.9, light + 0.15)
    }
    return .init(width: width, height: height, luminance: values,
      provenance: "native-mark-fixture-\(light)", analysisSummary: "Synthetic bounds fixture")
  }
  private func length(_ points: [CGPoint]) -> Double {
    zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
  }
}
