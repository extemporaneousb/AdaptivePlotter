import CoreGraphics
@testable import Drawing
import DrawingLibrary
import Foundation
import ImageIO
import PlotterModel
import PlotterRuntime
@testable import PortraitArtists
import PortraitCore
import Testing

@Suite("Flow host, retained redraw and simulated target", .serialized)
struct FlowArtistHostIntegrationTests {
  @Test("Real Flow coalesces unchanged compilation and redraws a verified Library crop at two sizes")
  func flowHostAndRedraw() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("flow-artist-host-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("Library")
    let library = DrawingLibrary(directoryURL: directory)
    let image = try PortraitImageAnalyzer.image(from: FlowAuthoringFixture.image(4))
    let encoded = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(encoded, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    let bytes = encoded as Data
    let photo = try PortraitDrawingImages.photo(data: bytes, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: Date())
    let host = ArtistHost()
    let cache = PortraitFlowPreparationCache()
    let producer = StudioArtists.flow.make(host: host)
    let style = try StrokeStyle(nominalLineWidth: 0.8,
      penProfileID: PenProfileID(UUID(uuidString: "D457EDB2-E655-4F6B-93E6-B7DFB596ED96")!))
    let settings = PortraitFlowDrawingProducer.Settings(recipe: .standard,
      analysisOptions: .init(cropToFace: false, removeBackground: false,
        manualRegion: .init(x: 0.125, y: 0.125, width: 0.75, height: 0.75)),
      strokeStyle: style, nominalPenWidthMM: 0.8)
    let input = PortraitFlowDrawingProducer.Input(data: bytes, photo: photo)
    let firstAttempt = UUID(), secondAttempt = UUID()
    let coldBegan = ContinuousClock.now
    let cold = try await producer.draw(input: input, settings: settings, preparationCache: cache, attempt: .sample(firstAttempt))
    let coldElapsed = coldBegan.duration(to: .now)
    let warmBegan = ContinuousClock.now
    let warm = try await producer.draw(input: input, settings: settings, preparationCache: cache, attempt: .sample(secondAttempt))
    let warmElapsed = warmBegan.duration(to: .now)
    let statistics = await host.statistics()
    #expect(cold.drawing.program == warm.drawing.program)
    #expect(cold.provenance.attempt == .sample(firstAttempt))
    #expect(warm.provenance.attempt == .sample(secondAttempt))
    #expect(cold.use == .executed && warm.use == .compilerReplay)
    #expect(cold.dependencies.isEmpty && warm.dependencies.isEmpty)
    #expect(cold.drawing.producer.originalJSON == warm.drawing.producer.originalJSON)
    #expect(cold.artifacts.timings?.sourceCacheHit == false && warm.artifacts.timings?.sourceCacheHit == true)
    #expect(cold.artifacts.timings?.rasterCacheHit == false && warm.artifacts.timings?.rasterCacheHit == true)
    #expect(statistics.compilations == 1 && statistics.cacheHits == 1)
    let frozen = try #require(cold.pendingInput)
    #expect(cold.artifacts.raster.analysisGeometry?.contrastApplied == true)
    guard case .image(let hash, let geometry, let link) = cold.provenance.input else {
      Issue.record("Missing pending input proof")
      return
    }
    #expect(hash == .hash(bytes) && link == .present(frozen.reference))
    #expect(geometry.encodedSourceToInput == frozen.record.sourceToInput)
    #expect(geometry.inputToField == frozen.record.inputToField)
    // An arbitrary ref cannot be attached to a fresh render or accepted as
    // a validated source by the importer even if its digest looks plausible.
    let forged = ImageInputRef(issuer: frozen.reference.issuer, revision: UUID(), digest: frozen.reference.digest)
    let forgedInput = PortraitFlowDrawingProducer.Input(data: bytes, input: .present(forged), photo: photo)
    await #expect(throws: DrawingExchangeError.self) {
      try await producer.draw(input: forgedInput, settings: settings, preparationCache: cache)
    }
    #expect(throws: DrawingExchangeError.self) {
      _ = try PortraitFlowDrawingProducer.validator(result: cold.artifacts,
        input: forgedInput, settings: settings, expectedOrigin: .rendered)
    }
    #expect(frozen.record.sourceToInput.values[1] < 0)
    #expect(frozen.record.sourceToInput.values[3] > 0)
    let baseRef = try await library.retain(cold.drawing, reason: "synthetic-flow-host",
      closure: .init(input: frozen)).reference
    await library.closeLibrary()
    let reopened = DrawingLibrary(directoryURL: directory)
    let base = try await reopened.drawing(baseRef)
    #expect(PortraitFlowDrawingProducer.supportsRedraw(base))
    let inputRecord = try await reopened.input(frozen.reference)
    let smallSize = try Size2<MachineSpace>(width: 38, height: 38)
    let largeSize = try Size2<MachineSpace>(width: 110, height: 110)
    let provisional = try prepare(base.program, height: 38)
    let actual = provisional.capture.target
    let small = try await producer.redraw(parent: base, retainedInput: inputRecord, size: smallSize, target: actual)
    let large = try await producer.redraw(parent: base, retainedInput: inputRecord, size: largeSize)
    let beforeStale = await host.statistics()
    let proofBeforeStale = await producer.redrawVerificationStatistics()
    await #expect(throws: DrawingExchangeError.self) {
      try await producer.redraw(parent: base, retainedInput: inputRecord, size: largeSize, target: actual)
    }
    let afterStale = await host.statistics()
    let proofAfterStale = await producer.redrawVerificationStatistics()
    #expect(beforeStale.compilations == afterStale.compilations && beforeStale.cacheHits == afterStale.cacheHits)
    #expect(proofBeforeStale.replays == proofAfterStale.replays && proofBeforeStale.cacheHits == proofAfterStale.cacheHits)
    let count = { (drawing: Drawing) in drawing.cachedSummary.pointCount }
    #expect(count(small.drawing) != count(large.drawing))
    #expect(small.pendingInput == nil && small.dependencies == [baseRef])
    #expect(small.drawing.program.fieldExtent == base.program.fieldExtent)
    #expect(small.drawing.input == base.input && large.drawing.input == base.input)
    #expect(small.drawing.parent == .present(baseRef) && large.drawing.parent == .present(baseRef))
    let smallReceipt = try JSONDecoder().decode(PortraitFlowProducerClaim.self, from: small.drawing.producer.originalJSON)
    let invocation = try #require(smallReceipt.redraw)
    #expect(smallReceipt.redrawRecipe == baseRef && invocation == small.provenance)
    #expect(invocation.target == actual && actual.resolutionEvidence.source == .simulation)
    #expect(invocation.requestedSize == smallSize)
    #expect(large.provenance.target == nil)
    guard case let .image(digest, crop, reference) = invocation.input else {
      Issue.record("Missing exact original and crop"); return
    }
    #expect(digest == .hash(bytes) && reference == .present(frozen.reference))
    #expect(crop.encodedSourceToInput == inputRecord.record.sourceToInput && crop.inputToField == inputRecord.record.inputToField)
    #expect(crop.cropX == 5 && crop.cropY == 5 && crop.cropWidth == 30 && crop.cropHeight == 30)
    await #expect(throws: DrawingExchangeError.self) {
      try await producer.redraw(parent: base, retainedInput: inputRecord, size: Size2(width: 60, height: 70))
    }
    let childRef = try await reopened.retain(small.drawing, reason: "synthetic-flow-redraw").reference
    let archive = root.appendingPathComponent("resized.drawing.zip")
    try await reopened.exportDrawing(childRef, to: archive)
    let child = try await reopened.drawing(childRef)
    let successor = try await producer.redraw(parent: child, retainedInput: inputRecord, size: smallSize,
      target: actual, loadDrawing: { try await reopened.drawing($0) })
    #expect(successor.drawing.parent == .present(childRef))
    #expect(successor.drawing.program == small.drawing.program)
    #expect(successor.dependencies == [childRef, baseRef])
    let membership = base.program.strokes.dropLast().map(\.id)
    let edit = try base.applying(.membership(membership), to: baseRef, programID: ProgramID(UUID()))
    let editRef = try await reopened.retain(edit, reason: "synthetic-stroke-prune").reference
    let editedParent = try await reopened.drawing(editRef)
    let redrawnEdit = try await producer.redraw(parent: editedParent, recipeLineage: [base],
      retainedInput: inputRecord, size: largeSize)
    #expect(redrawnEdit.drawing.parent == .present(editRef))
    #expect(redrawnEdit.dependencies == [editRef, baseRef])
    #expect(redrawnEdit.drawing.program == large.drawing.program)
    #expect(try await reopened.drawing(editRef).program == edit.program)
    await #expect(throws: DrawingExchangeError.self) {
      try await producer.redraw(parent: editedParent, recipeLineage: [child],
        retainedInput: inputRecord, size: largeSize)
    }
    #expect(try await reopened.drawing(baseRef).program == cold.drawing.program)
    let portableImport = DrawingLibrary(directoryURL: root.appendingPathComponent("Imported"))
    #expect(try await portableImport.importDrawings(from: archive).contains(childRef))
    let imported = try await portableImport.drawing(childRef)
    #expect(imported.program == child.program && imported.input == child.input)
    #expect(imported.parent == child.parent && imported.producer.originalJSON == child.producer.originalJSON)
    let regenerated = try await producer.redraw(parent: base, retainedInput: inputRecord,
      size: smallSize, target: actual)
    let source = PortraitFlowDrawingProducer.Input(data: bytes, input: imported.input,
      parent: imported.parent, photo: inputRecord.photo)
    let verify = try PortraitFlowDrawingProducer.validator(result: regenerated.artifacts,
      input: source, settings: smallReceipt.settings, expectedOrigin: .rendered, redrawRecipe: baseRef)
    let context = DrawingProducerContext(program: imported.program, input: imported.input,
      parent: imported.parent, units: imported.units, artifacts: .empty)
    try verify(imported.producer, context)
    for forgedKey in ["redrawRecipe", "redraw"] {
      var json = try ExchangeJSON.validate(imported.producer.originalJSON)
      if forgedKey == "redrawRecipe" {
        json[forgedKey] = try JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(childRef))
      } else {
        var authoring = try #require(json[forgedKey] as? [String: Any])
        authoring["instructions"] = "Unexpected author instructions"
        json[forgedKey] = authoring
      }
      let altered = try DrawingProducerReceipt(id: imported.producer.id, version: imported.producer.version,
        recordJSON: JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]))
      #expect(throws: DrawingExchangeError.self) { try verify(altered, context) }
    }
    await portableImport.closeLibrary()
    let prepared = try prepare(child.program, height: smallSize.height)
    #expect(prepared.capture.target.intendedSize == smallSize)
    #expect(prepared.capture.target.resolutionEvidence.source == .simulation)
    if let destination = ProcessInfo.processInfo.environment["STROKE_PHASE4_FLOW_RECEIPT"] {
      try FileManager.default.copyItem(at: archive, to: URL(fileURLWithPath: destination).appendingPathComponent("flow-redraw.zip"))
      try PortraitDrawingPreview.png(large.drawing).write(to: URL(fileURLWithPath: destination).appendingPathComponent("flow-large.png"))
      try PortraitDrawingPreview.png(child).write(to: URL(fileURLWithPath: destination).appendingPathComponent("flow-small.png"))
    }
    let final = await host.statistics()
    #expect(final.compilations == 3 && final.cacheHits == 6)
    let verification = await producer.redrawVerificationStatistics()
    #expect(verification.replays == 2 && verification.cacheHits >= 4)
    print("Flow recipe verification: \(verification.replays) exact replays, \(verification.cacheHits) memo hits, \(verification.elapsed)")
    print("Stroke Gate 4 Flow: cold \(coldElapsed), warm \(warmElapsed), compilation \(statistics.compilationTime), initial \(statistics.compilations) compile + \(statistics.cacheHits) hit; small \(small.drawing.cachedSummary.strokeCount) strokes/\(count(small.drawing)) points, large \(large.drawing.cachedSummary.strokeCount) strokes/\(count(large.drawing)) points, final \(final.compilations) compiles/\(final.cacheHits) hits; simulated target \(prepared.capture.target.axisResolution.xStepsPerMM) × \(prepared.capture.target.axisResolution.yStepsPerMM) steps/mm")
    let load: @Sendable (DrawingRef) async throws -> Drawing = { try await reopened.drawing($0) }
    let coldProof = StudioArtists.flow.make(host: host)
    let missingTarget = DrawingExchangeError.unsupportedFeature("The previous redraw's target evidence is unavailable")
    for service in [producer, coldProof] {
      await #expect(throws: missingTarget) {
        try await service.redraw(parent: child, retainedInput: inputRecord, size: largeSize, loadDrawing: load)
      }
    }

    // Reconstruct a historically unbound descendant of the target-bound
    // child. A successful replay with a target must not leak a memo entry to
    // a later caller that lacks the ancestor's independent admission.
    var descendantJSON = try ExchangeJSON.validate(large.drawing.producer.originalJSON)
    descendantJSON["parent"] = try JSONSerialization.jsonObject(
      with: DrawingArtifactCoding.encoder().encode(SourceLink<DrawingRef>.present(childRef)))
    descendantJSON["redrawRecipe"] = try JSONSerialization.jsonObject(
      with: DrawingArtifactCoding.encoder().encode(childRef))
    let unboundReceipt = try DrawingProducerReceipt(id: large.drawing.producer.id, version: large.drawing.producer.version,
      recordJSON: JSONSerialization.data(withJSONObject: descendantJSON, options: [.sortedKeys, .withoutEscapingSlashes]))
    let unbound = try Drawing(program: large.drawing.program, input: large.drawing.input, parent: .present(childRef),
      producer: unboundReceipt, units: large.drawing.units)
    let descendantRef = try await reopened.retain(unbound, reason: "synthetic-historical-unbound").reference
    let descendant = try await reopened.drawing(descendantRef)
    _ = try await producer.redraw(parent: descendant, retainedInput: inputRecord, size: smallSize,
      target: actual, loadDrawing: load)
    for service in [producer, coldProof] {
      await #expect(throws: missingTarget) {
        try await service.redraw(parent: descendant, retainedInput: inputRecord, size: largeSize, loadDrawing: load)
      }
    }
    await reopened.closeLibrary()
  }

  @Test("A matched original and both redraw generations keep the exact externally prepared crop")
  func matchedRedrawLineage() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let bytes = FlowAuthoringFixture.image(4)
    let photo = try PortraitDrawingImages.photo(data: bytes, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: Date())
    let options = PortraitAnalysisOptions(cropToFace: false, removeBackground: false,
      manualRegion: .init(x: 0.125, y: 0.125, width: 0.75, height: 0.75))
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let producer = StudioArtists.flow.make()
    let original = try await producer.draw(input: .init(data: bytes, photo: photo),
      settings: .init(recipe: .standard, analysisOptions: options, strokeStyle: style))
    let input = try #require(original.pendingInput)
    let size = try Size2<MachineSpace>(width: 60, height: 60)
    let attempt = UUID()
    let matched = try await producer.matchedFlow(retainedInput: input, raster: original.artifacts.raster,
      style: style, size: nil, target: nil, budget: .standard, attempt: .sample(attempt))
    #expect(matched.provenance.attempt == .sample(attempt))
    #expect(matched.drawing.input == .present(input.reference))
    let library = DrawingLibrary(directoryURL: root)
    let base = try await library.retain(matched.drawing, reason: "matched-test", closure: .init(input: input)).reference
    let first = try await producer.redraw(parent: library.drawing(base), retainedInput: input, size: size,
      attempt: .sample(UUID()))
    let rounded = try await producer.redraw(parent: library.drawing(base), retainedInput: input,
      size: .init(width: 60.02, height: 60))
    #expect(rounded.provenance.requestedSize == size)
    #expect(rounded.drawing.units == first.drawing.units)
    #expect(rounded.drawing.program == first.drawing.program)
    let child = try await library.retain(first.drawing, reason: "redraw-test").reference
    await library.closeLibrary()
    let reopened = DrawingLibrary(directoryURL: root)
    let cold = StudioArtists.flow.make(host: ArtistHost())
    let second = try await cold.redraw(parent: reopened.drawing(child), retainedInput: reopened.input(input.reference),
      size: size, loadDrawing: { try await reopened.drawing($0) })
    #expect(second.dependencies == [child, base])
    #expect(second.drawing.program == first.drawing.program)
    #expect(second.drawing.parent == .present(child) && second.drawing.input == .present(input.reference))
    #expect(await cold.redrawVerificationStatistics().replays == 2)
    await reopened.closeLibrary()
  }

  @Test("Flow selects marks at the requested size before compilation and preserves historical matched recipes")
  func matchedSelection() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let bytes = FlowAuthoringFixture.image(4)
    let photo = try PortraitDrawingImages.photo(data: bytes, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: Date())
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let producer = StudioArtists.flow.make()
    let original = try await producer.draw(input: .init(data: bytes, photo: photo),
      settings: .init(recipe: .standard, analysisOptions: .init(cropToFace: false, removeBackground: false),
        strokeStyle: style))
    let input = try #require(original.pendingInput)
    let recipe = try ExchangeDigest.hash(DrawingArtifactCoding.encoder().encode(FlowArtistRecipe.standard))
    let legacy = [PortraitFlowRenderer.legacyRevision, FlowArtistRecipe.revision, recipe.description].joined(separator: "|")
    func matched(_ height: Double, revision: String? = nil) async throws -> Drawing {
      try await producer.matchedFlow(retainedInput: input, raster: original.artifacts.raster, style: style,
        size: .init(width: height, height: height), target: nil, budget: .standard, replayRevision: revision).drawing
    }
    let historical = try await matched(100, revision: legacy)
    let current = try await matched(100)
    #expect(current.program == historical.program)
    #expect(current.producer.originalJSON != historical.producer.originalJSON)
    await #expect(throws: ArtistArtwork.Refusal.clearance) { try await matched(38, revision: legacy) }
    let small = try await matched(38)
    let artwork = try ArtistArtwork(drawing: small)
    #expect(artwork.estimate.policy.heightMM == 38)
    #expect(small.units.nominalPenWidthMM == nil)
    #expect(small.program.strokes.map(\.path) != historical.program.strokes.map(\.path))
    let library = DrawingLibrary(directoryURL: root)
    let ref = try await library.retain(historical, reason: "legacy-matched-test", closure: .init(input: input)).reference
    let fresh = try await StudioArtists.flow.make().redraw(parent: library.drawing(ref), retainedInput: input,
      size: .init(width: 38, height: 38))
    #expect(fresh.drawing.program == small.program)
    #expect(try await library.drawing(ref).program == historical.program)
    await library.closeLibrary()
  }

  @Test("Oriented and encoded crop transforms round trip rotated and mirrored source corners", arguments: [2, 6])
  func exifCoordinateBases(_ orientation: Int) throws {
    let image = try PortraitImageAnalyzer.image(from: FlowAuthoringFixture.image(4))
    let encoded = NSMutableData()
    let writer = try #require(CGImageDestinationCreateWithData(encoded, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(writer, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    try #require(CGImageDestinationFinalize(writer))
    let bytes = encoded as Data
    let options = PortraitAnalysisOptions(cropToFace: false, removeBackground: false,
      manualRegion: .init(x: 0.15, y: 0.25, width: 0.5, height: 0.65))
    let raster = try PortraitImageAnalyzer.analyze(data: bytes, options: options, maximumDimension: 320)
    guard case .image(let input) = try PortraitDrawingImages.artistInput(data: bytes, raster: raster,
      fieldExtent: PortraitVectorizer.fieldExtent(for: raster)) else {
      Issue.record("Missing oriented source geometry"); return
    }
    let crop = input.geometry
    #expect(crop.encodedEXIFOrientation == orientation)
    let oriented = try #require(crop.orientedSourceToInput).values
    let raw = try #require(crop.encodedSourceToInput).values
    for (x, u) in [(crop.cropX, 0.0), (crop.cropX + crop.cropWidth, Double(raster.width))] {
      for (y, v) in [(crop.cropY, 0.0), (crop.cropY + crop.cropHeight, Double(raster.height))] {
        let encodedX = orientation == 6 ? y : Double(image.width) - x
        let encodedY = orientation == 6 ? Double(image.height) - x : y
        #expect(abs(oriented[0] * x + oriented[2] - u) < 1e-8)
        #expect(abs(oriented[4] * y + oriented[5] - v) < 1e-8)
        #expect(abs(raw[0] * encodedX + raw[1] * encodedY + raw[2] - u) < 1e-8)
        #expect(abs(raw[3] * encodedX + raw[4] * encodedY + raw[5] - v) < 1e-8)
        #expect(abs((u - oriented[2]) / oriented[0] - x) < 1e-8)
        #expect(abs((v - oriented[5]) / oriented[4] - y) < 1e-8)
      }
    }
  }

  @Test("Out-of-range decoded framing cannot enter retained option replay")
  func untrustedDecodedExtent() throws {
    let geometry = PortraitAnalysisGeometry(sourcePixelExtent: try .init(widthPixels: 40, heightPixels: 40),
      decodedWidth: Int.max, decodedHeight: 40, crop: .init(x: 1, y: 1, width: 10, height: 10),
      rasterWidth: 4, rasterHeight: 4, preprocessingRevision: "portrait-analysis-v2",
      contrastLow: 0.2, contrastHigh: 0.2, contrastApplied: false)
    let raster = PortraitRaster(width: 4, height: 4, luminance: Array(repeating: 0.2, count: 16),
      provenance: "synthetic", analysisSummary: "Synthetic untrusted extent", analysisGeometry: geometry)
    #expect(throws: DrawingExchangeError.unsupportedFeature("Retained Flow framing evidence")) {
      try PortraitImageAnalyzer.validateRetainedOptions(.init(cropToFace: false), raster: raster)
    }
  }

  @Test("Resize uses applicable measured or recorded target width, clear gap and nominal stale fallback",
    arguments: [MaterialWidthQualification.independentlyMeasured, .bounded])
  func resizeMaterialApplicability(_ qualification: MaterialWidthQualification) throws {
    let distribution = try DepositedWidthDistribution(medianMM: 1, lowerBoundMM: 0.8, upperBoundMM: 1.1,
      uncertaintyMM: 0.1, sampleCount: 3)
    let profile = try DrawingMaterialProfileRevision(name: "Synthetic material evidence", nominalWidthMM: 0.4,
      qualification: qualification, depositedWidth: distribution, measurementEvidenceID: UUID(),
      physicalMetricRevision: "synthetic-calibration")
    let options = PortraitVectorOptions(materialContext: try .init(profile: profile, drawingHeightMM: 65))
    let raster = PortraitRaster(width: 32, height: 16, luminance: Array(repeating: 0.5, count: 512),
      provenance: "synthetic material crop", analysisSummary: "Synthetic material crop",
      sourceCropExtent: try .init(widthPixels: 32, heightPixels: 16))
    let requestedSize = try Size2<MachineSpace>(width: 20, height: 10)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let artwork = try DrawingProgramCatalog.program(for: .metricRectangle40x20, style: style)

    func admittedMaterial(measurementApplies: Bool, gap: Double? = nil) throws -> DrawingTarget {
      let bearing = DrawingMaterialGeometryPolicy.selectWidth(profile: profile, measurementIsApplicable: measurementApplies)
      let material = DrawingTarget.Material(profileKey: profile.key, paperStock: "Synthetic",
        nominalWidthMM: profile.nominalWidthMM, widthSource: bearing.source,
        applicableQualification: bearing.qualification, applicableDepositedWidth: bearing.depositedWidth,
        measurementEvidenceID: bearing.measurementEvidenceID,
        minimumUsefulLengthMM: DrawingMaterialGeometryPolicy.minimumUsefulLength(width: bearing.width),
        minimumClearGapMM: gap ?? DrawingMaterialGeometryPolicy.minimumClearGap(width: bearing.width),
        minimumCenterlineSpacingMM: DrawingMaterialGeometryPolicy.minimumCenterlineSpacing(width: bearing.width))
      return try prepare(artwork, height: 40, material: material).capture.target
    }

    let measured = try admittedMaterial(measurementApplies: true)
    let stale = try admittedMaterial(measurementApplies: false)
    let clearGap = try admittedMaterial(measurementApplies: true, gap: 2)
    #expect(measured.resolutionEvidence.source == .simulation)
    #expect(stale.material.widthSource == .nominalFallback && stale.material.applicableDepositedWidth == nil)
    let measuredResult = try options.resolved(for: raster, style: .flowEdges, requestedSize: requestedSize, target: measured)
    let staleResult = try options.resolved(for: raster, style: .flowEdges, requestedSize: requestedSize, target: stale)
    let clearGapResult = try options.resolved(for: raster, style: .flowEdges, requestedSize: requestedSize, target: clearGap)
    let standalone = try options.resolved(for: raster, style: .flowEdges, requestedSize: requestedSize)
    let measuredSpacing = try #require(measuredResult.requestedCenterlineSpacingPixels)
    let staleSpacing = try #require(staleResult.requestedCenterlineSpacingPixels)
    let clearGapSpacing = try #require(clearGapResult.requestedCenterlineSpacingPixels)
    #expect(abs(measuredSpacing - 2.88) < 1e-9 && abs(staleSpacing - 0.96) < 1e-9)
    #expect(abs(clearGapSpacing - 5.12) < 1e-9 && standalone.requestedCenterlineSpacingPixels == staleSpacing)
    #expect(standalone.materialContext == nil && staleResult.materialContext == nil)
    let tiny = try Size2<MachineSpace>(width: Double.leastNonzeroMagnitude, height: Double.leastNonzeroMagnitude)
    #expect(throws: PortraitCandidateError.self) {
      try PortraitVectorOptions().resolved(for: raster, style: .flowEdges, requestedSize: tiny)
    }
  }

  private func prepare(_ program: DrawingProgram, height: Double, material: DrawingTarget.Material = .unknown)
    throws -> DrawingDevicePreparation {
    let bounds = try AxisAlignedBounds<MachineSpace>(minX: 0, minY: 0, maxX: 250, maxY: 250)
    let region = try DrawableMachineRegion(bounds: bounds)
    let digest = try Digest(bytes: Array(repeating: 7, count: Digest.byteCount))
    let calibration = DrawingPlanningProvenance(modelRevisionID: DrawingModelRevisionID(),
      modelContentHash: digest, registrationRevisionID: DrawingRegistrationRevisionID(), registrationContentHash: digest)
    let placement = try DrawingPlacement(fieldAnchor: Point2(x: 0, y: 0), machineAnchor: Point2(x: 5, y: 5),
      uniformScale: height / program.fieldExtent.height)
    let plan = try DrawingPlanner.plan(program: program, placement: placement,
      drawableRegion: region, provenance: calibration)
    let preparation = try DrawingDevicePreparation(program: program, plan: plan,
      machine: DrawingDeviceProducerGateTests.machine(), acceptedMovementBounds: bounds, material: material,
      travelFeedMMPerMinute: 500, drawingFeedMMPerMinute: 500, penActuationProfile: .initialDefaults)
    let observation = try DrawingRunObservationPlan(executionPlan: plan,
      acceptedMovementBounds: bounds, currentPosition: MachinePosition(x: 0, y: 0))
    try preparation.validateNominalTravel(observation)
    return preparation
  }
}
