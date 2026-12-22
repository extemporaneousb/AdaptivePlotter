import AppKit
import Foundation
@testable import Drawing
import DrawingLibrary
import ImageIO
import PlotterEpisodeModel
@testable import PlotterEpisodeRuntime
import PlotterRuntime
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
import PortraitStudioUI
import QuartzCore
import SwiftUI
import Testing
@testable import PlotterApp

@Suite("Shared drawing paint and placement gate")
@MainActor
struct DrawingRenderGeometryGateTests {
  @Test("Production Studio, Plotter and bitmap paths agree at two sizes, viewports and pixel densities")
  func productionPaint() async throws {
    let fixture = try await DrawingRunEpisodeFixtureCache.load()
    #expect(throws: ArtistArtwork.Refusal.penOrRole) { try ArtistArtwork(mixedProgram()) }
    var rows = [String]()
    let output = ProcessInfo.processInfo.environment["DRAWING_RENDER_GATE_OUTPUT"].map {
      URL(fileURLWithPath: $0, isDirectory: true)
    }
    for height in [50.0, 100.0] {
      let width = height == 50 ? 0.4 : 1.1
      let program = try mixedProgram(singlePen: width)
      let artwork = try ArtistArtwork(program, heightMM: height)
      let reference = try artwork.referenceImage()
      let region = try DrawableMachineRegion(bounds: .init(minX: 0, minY: 0, maxX: 220, maxY: 150))
      let placement = try DrawingPlacement(fieldAnchor: .init(x: 90, y: 60),
        machineAnchor: .init(x: 116, y: 81), uniformScale: height / 120)
      let hash = program.contentHash
      let plan = try DrawingPlanner.plan(program: program, placement: placement, drawableRegion: region,
        provenance: .init(modelRevisionID: .init(), modelContentHash: hash,
          registrationRevisionID: .init(), registrationContentHash: hash))
      let plotter = try preparedPlotPreviewFixture(program, plan: plan, registration: fixture.registration)
      let schedule = try #require(try plotter.schedule())
      for size in [CGSize(width: 620, height: 320), CGSize(width: 410, height: 570)] {
        let authoredScale = min(size.width / 180, size.height / 120)
        let machineScale = min(size.width / 220, size.height / 150)
        let editor = PortraitLineSelectionGeometry(artwork: artwork, size: size)
        let transform = try #require(editor.transform)
        let disjoint = CGPoint(x: size.width / 2, y: size.height / 2)
        #expect(editor.hit(disjoint, excluding: [], tolerance: 0.2) == nil)
        for (index, fieldPoint) in try [Point2<FieldSpace>(x: 62, y: 90), .init(x: 132, y: 49)].enumerated() {
          let screen = transform.point(fieldPoint)
          let restored = try #require(transform.inverse(screen))
          #expect(fieldPoint.distance(to: restored) < 1e-10)
          #expect(editor.hit(screen, excluding: [], tolerance: 0) == program.strokes[index].id)
          #expect(editor.hit(screen, excluding: [program.strokes[index].id]) == nil)
        }
        #expect(editor.lines.map(\.id) == program.strokes.map(\.id))
        #expect(editor.lines.map(\.appearance.source) == [.unknown, .unknown])

        for density in [1.0, 2.0] {
          let studioPixels = try render(Image(decorative: reference, scale: 1)
            .resizable().scaledToFit().background(.white), size: size, density: density)
          let plotterPixels = try render(PortraitPlaneProgramPreview(schedule: schedule), size: size, density: density)
          let bitmap = try PortraitDrawingPreview.legacyImage(program, viewport: size, backingScale: density,
            physicalHeightMM: height)
          for (name, image, scale) in [("studio", studioPixels, min(size.width, size.height) * 624 / 640 / 180),
            ("plotter", plotterPixels, machineScale * height / 120), ("bitmap", bitmap, authoredScale)] {
            let xBias = name == "plotter" ? 6 * machineScale : 0
            let yBias = name == "plotter" ? -6 * machineScale : 0
            let x = size.width / 2 + xBias, y = size.height / 2 + yBias
            let thin = CGPoint(x: x - 28 * scale, y: y - 30 * scale)
            let wide = CGPoint(x: x + 42 * scale, y: y + 11 * scale)
            let measuredThin = try crossSection(image, about: thin, vertical: true, density: density)
            let measuredWide = try crossSection(image, about: wide, vertical: false, density: density)
            let expectedThin = width * 120 / height * scale * density
            let expectedWide = width * 120 / height * scale * density
            #expect(abs(measuredThin.width - expectedThin) < 0.85)
            #expect(abs(measuredWide.width - expectedWide) < 0.85)
            #expect(abs(measuredThin.center - thin.y * density) < 0.65)
            #expect(abs(measuredWide.center - wide.x * density) < 0.65)
            #expect(try rgb(image, x: Int((x - 28 * scale) * density),
              y: Int((y + 30 * scale) * density)).0 > 0.96)
            if let output {
              let file = "\(name)-\(Int(height))mm-\(Int(size.width))x\(Int(size.height))-\(Int(density))x.png"
              let destination = try #require(CGImageDestinationCreateWithURL(output.appendingPathComponent(file) as CFURL,
                "public.png" as CFString, 1, nil))
              CGImageDestinationAddImage(destination, image, nil)
              try #require(CGImageDestinationFinalize(destination))
            }
            rows.append("\(name) height=\(height) viewport=\(Int(size.width))x\(Int(size.height)) density=\(density) widths=\(measuredThin.width),\(measuredWide.width) expected=\(expectedThin),\(expectedWide)")
          }
        }
      }
    }
    print("DRAWING_RENDER_GATE\n" + rows.joined(separator: "\n"))
  }

  @Test("Mounted production artwork preserves the selected appearance evidence and actual pixel widths",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_PREVIEW_BENCHMARK"] == "1"))
  func mountedAppearanceSources() async throws {
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: .init())
    let stroke = try LogicalStroke(id: .init(), path: .init(points: [.init(x: 20, y: 54), .init(x: 100, y: 54)]),
      style: style, ordering: 0)
    let program = try DrawingProgram(id: .init(), fieldExtent: .init(width: 120, height: 80), strokes: [stroke],
      source: .init(kind: "test", sourceIdentifier: "mounted-material-appearance"))
    let region = try DrawableMachineRegion(bounds: .init(minX: 0, minY: 0, maxX: 120, maxY: 80))
    let placement = try DrawingPlacement(fieldAnchor: .init(x: 60, y: 40),
      machineAnchor: .init(x: 60, y: 40), uniformScale: 0.5)
    let hash = program.contentHash
    let plan = try DrawingPlanner.plan(program: program, placement: placement, drawableRegion: region,
      provenance: .init(modelRevisionID: .init(), modelContentHash: hash,
        registrationRevisionID: .init(), registrationContentHash: hash))
    let measurementID = UUID()
    let measured = try DrawingMaterialProfileRevision(name: "Synthetic measured pen", nominalWidthMM: 0.4,
      qualification: .independentlyMeasured, depositedWidth: .init(medianMM: 1, lowerBoundMM: 0.8,
        upperBoundMM: 1.2, uncertaintyMM: 0.05, sampleCount: 16),
      measurementEvidenceID: measurementID, physicalMetricRevision: "fixture-optics")
    let substitute = try DrawingMaterialProfileRevision(name: "Synthetic replacement pen", nominalWidthMM: 0.9)
    func claim(_ profile: DrawingMaterialProfileRevision, applicable: Bool) -> DrawingTarget.Material {
      let width = DrawingMaterialGeometryPolicy.selectWidth(profile: profile, measurementIsApplicable: applicable)
      return .init(profileKey: profile.key, paperStock: "fixture-stock", nominalWidthMM: profile.nominalWidthMM,
        widthSource: width.source, applicableQualification: width.qualification,
        applicableDepositedWidth: width.depositedWidth, measurementEvidenceID: width.measurementEvidenceID,
        minimumUsefulLengthMM: nil, minimumClearGapMM: nil, minimumCenterlineSpacingMM: nil)
    }
    struct Control {
      let name: String
      let targetMaterial: DrawingTarget.Material?
      let unknown: Bool
      let source: DrawingStrokeAppearance.Source
      let widthMM: Double?
      let measurement: UUID?
      let label: String
    }
    let controls: [Control] = [
      .init(name: "unknown", targetMaterial: nil, unknown: true, source: .unknown, widthMM: nil,
        measurement: nil, label: "Unknown width"),
      .init(name: "nominal", targetMaterial: nil, unknown: false, source: .nominal, widthMM: 0.4,
        measurement: nil, label: "Nominal stroke widths"),
      .init(name: "applicable-measured", targetMaterial: claim(measured, applicable: true), unknown: false,
        source: .applicableMeasured, widthMM: 1.25, measurement: measurementID,
        label: "Applicable material measurement"),
      .init(name: "stale-fallback", targetMaterial: claim(measured, applicable: false), unknown: false,
        source: .nominal, widthMM: 0.4, measurement: nil, label: "inapplicable"),
      .init(name: "substituted", targetMaterial: claim(substitute, applicable: false), unknown: false,
        source: .substituted, widthMM: 0.9, measurement: nil, label: "Substituted material")
    ]
    let size = CGSize(width: 600, height: 400)
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(origin: .init(x: -10000, y: -10000), size: size),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let fixture = try await DrawingRunEpisodeFixtureCache.load()
    let initial = try preparedPlotPreviewFixture(program, plan: plan, registration: fixture.registration)
    let first = try #require(try initial.schedule())
    let host = NSHostingView(rootView: PortraitPlaneProgramPreview(schedule: first))
    host.frame = CGRect(origin: .zero, size: size)
    window.contentView = host
    window.orderFront(nil)
    let output = ProcessInfo.processInfo.environment["DRAWING_APPEARANCE_GATE_OUTPUT"].map {
      URL(fileURLWithPath: $0, isDirectory: true)
    }

    func sample(_ name: String, schedule: DrawingStudioPreview.Schedule, centerY: Double, width: Double,
      ink: DrawingStrokeAppearance, qualifier: String) async throws -> Double {
      host.rootView = PortraitPlaneProgramPreview(schedule: schedule)
      host.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      CATransaction.flush()
      await Task.yield()
      let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      let image = try #require(bitmap.cgImage)
      let density = Double(image.width) / size.width
      let measured = try crossSection(image, about: .init(x: 300, y: centerY), vertical: true, density: density)
      #expect(abs(measured.width - width * density) < 0.65)
      #expect(abs(measured.center - centerY * density) < 0.65)
      #expect(try rgb(image, x: Int(300 * density), y: Int((centerY + 18) * density)).0 > 0.96)
      if let output {
        let file = output.appendingPathComponent("appearance-" + name + ".png")
        let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
      }
      print("DRAWING_APPEARANCE_GATE \(name) density=\(density) source=\(ink.source.rawValue) widthMM=\(ink.widthMM.map { String($0) } ?? "unknown") materialRevision=\(ink.materialRevision ?? "absent") measurement=\(ink.measurementEvidenceID?.uuidString ?? "absent") expectedPx=\(width * density) observedPx=\(measured.width) centroidErrorPx=\(abs(measured.center - centerY * density)) status=\(qualifier)")
      return measured.width / density
    }

    var actual = [String: Double]()
    for control in controls {
      let draw = try preparedPlotPreviewFixture(program, plan: plan, registration: fixture.registration,
        material: control.targetMaterial, unknownWidth: control.unknown)
      let schedule = try #require(try draw.schedule())
      let preview = schedule.plane
      let line = try #require(preview.geometry(in: size)?.viewport.lines.first)
      let label = try #require(draw.materialStatus)
      #expect(label.contains(control.label))
      #expect(line.appearance.source == control.source)
      #expect(line.appearance.widthMM == control.widthMM)
      #expect(line.appearance.materialRevision == control.targetMaterial?.profileKey)
      #expect(line.appearance.measurementEvidenceID == control.measurement)
      if control.unknown {
        #expect(line.projectedWidth == nil)
        #expect(schedule.key.unknownAuthoredWidth)
      }
      let expectedViewWidth = control.widthMM.map { 5 * $0 } ?? 1
      actual[control.name] = try await sample("plotter-" + control.name, schedule: schedule, centerY: 165,
        width: expectedViewWidth, ink: line.appearance, qualifier: label)
    }
    let nominal = try #require(actual["nominal"])
    let fallback = try #require(actual["stale-fallback"])
    let applicable = try #require(actual["applicable-measured"])
    #expect(abs(nominal - fallback) < 0.05)
    #expect(applicable - fallback > 3.5)

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("appearance-gate-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let receipt = try DrawingProducerReceipt(id: "adaptiveplotter.fixture", version: "1", recordJSON: Data("{}".utf8))
    var storedDrawings = [(unknown: Bool, units: DrawingUnits, ref: DrawingRef)]()
    for unknown in [true, false] {
      let units = try DrawingUnits(nominalPenWidthMM: unknown ? nil : 0.4,
        intendedPhysicalFieldMM: .init(width: 72, height: 48))
      let drawing = try Drawing(program: program, input: .none, parent: .none, producer: receipt, units: units)
      let stored = try await library.retain(drawing, reason: "save")
      storedDrawings.append((unknown, units, stored.reference))
    }
    await library.closeLibrary()
    let coldLibrary = DrawingLibrary(directoryURL: root)
    for (unknown, units, ref) in storedDrawings {
      let reopened = try await coldLibrary.drawing(ref)
      #expect(reopened.units == units && reopened.program == program)
      let artwork = try ArtistArtwork(drawing: reopened)
      let reference = try artwork.referenceImage()
      let center = 320 - 14.0 * 624 / 120
      let observed = try crossSection(reference, about: .init(x: 320, y: center), vertical: true, density: 1)
      #expect(abs(observed.width - 0.4 * (80 / 48.0) * 624 / 120) < 0.85)
      #expect(artwork.geometry.paths.first?.appearance == .unknown)
      #expect(artwork.estimate.details.contains(unknown ? "reference pen width" : "nominal pen width"))
    }
    await coldLibrary.closeLibrary()
  }

  @Test("Extreme and thin fits stay centered and editing refuses letterbox or frame hits")
  func robustFitAndPicking() throws {
    for magnitude in [1e-18, 1e18] {
      let viewport = CGRect(x: 0, y: 0, width: 451, height: 23)
      let source = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0,
        maxX: magnitude, maxY: magnitude / 2)
      let transform = try #require(DrawingViewportTransform(source: source, in: viewport, verticalAxis: .up))
      #expect(transform.rect == CGRect(x: 202.5, y: 0, width: 46, height: 23))
      let start = try Point2<FieldSpace>(x: magnitude / 3, y: magnitude / 3)
      let end = try Point2<FieldSpace>(x: magnitude / 2, y: magnitude / 3)
      let displayed = transform.point(start)
      let restored = try #require(transform.inverse(displayed))
      #expect(start.distance(to: restored) / magnitude < 1e-14)
      let id = StrokeID()
      let artwork = transform.project(.init(paths: [.init(id: id, points: [start, end], appearance: .unknown, width: nil)]))
      #expect(artwork.lines[0].appearance.source == .unknown)
      #expect(artwork.lines[0].projectedWidth == nil && artwork.lines[0].paintWidth() == 1)
      #expect(artwork.hit(displayed) == id)
      #expect(artwork.hit(CGPoint(x: transform.rect.minX - 0.25, y: displayed.y), tolerance: 100) == nil)
      let frame = transform.project(.init(paths: [.init(id: id, points: [start, end],
        appearance: .unknown, width: nil, isFrame: true)]))
      #expect(frame.hit(displayed) == nil)
      let lasso = [CGPoint(x: displayed.x - 2, y: displayed.y - 2), CGPoint(x: displayed.x + 2, y: displayed.y - 2),
        CGPoint(x: displayed.x + 2, y: displayed.y + 2), CGPoint(x: displayed.x - 2, y: displayed.y + 2)]
      #expect(artwork.lasso(lasso) == [id])
      #expect(frame.lasso(lasso).isEmpty)
    }

    let source = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0, maxX: 1e18, maxY: 1e-18)
    let transform = try #require(DrawingViewportTransform(source: source,
      in: CGRect(x: 0, y: 0, width: 480, height: 270), verticalAxis: .up))
    let center = transform.point(try .init(x: 0.5e18, y: 0.5e-18))
    #expect(abs(center.x - 240) < 1e-12 && center.y == 135)
    #expect(!transform.supportsInverse && transform.inverse(center) == nil)
    #expect(transform.clipRect.height == 270)
  }

  @Test("Shared bitmap clips pen radius at an artwork edge and preserves separate pen-down paths")
  func edgeClip() throws {
    let style = try StrokeStyle(nominalLineWidth: 4, penProfileID: .init())
    let program = try DrawingProgram(id: .init(), fieldExtent: .init(width: 70, height: 30),
      strokes: [LogicalStroke(id: .init(), path: .init(points: [.init(x: 8, y: 0), .init(x: 28, y: 0)]),
        style: style, ordering: 0),
      LogicalStroke(id: .init(), path: .init(points: [.init(x: 42, y: 22), .init(x: 60, y: 22)]),
        style: style, ordering: 1)], source: .init(kind: "test", sourceIdentifier: "edge"))
    let size = CGSize(width: 350, height: 274)
    let bitmap = try PortraitDrawingPreview.legacyImage(program, viewport: size, backingScale: 2, physicalHeightMM: 30)
    #expect(try rgb(bitmap, x: 180, y: 428).0 == 1)
    #expect(try rgb(bitmap, x: 180, y: 414).0 < 0.01)
    #expect(try rgb(bitmap, x: 350, y: 314).0 == 1)
  }

  @Test("Historical width records still validate without authorizing mixed-pen artwork")
  func historicalContext() throws {
    let program = try mixedProgram()
    let evidence = try PortraitDisplayEvidence(mode: .reference,
      programContentHash: program.contentHash.description, widthSource: .nominalProgram)
    let old = try PortraitPresentationContext(inkWidthMM: 0.8, displayEvidence: evidence)
    let encoded = try JSONEncoder().encode(old)
    let retained = try JSONDecoder().decode(PortraitPresentationContext.self, from: encoded)
    try retained.validateDisplayEvidence(program: program)
    #expect(retained.inkWidthMM == 0.8)
    let current = try PortraitPresentationContext(drawingHeightMM: 50, inkWidthMM: 0.4,
      displayEvidence: evidence, usesSharedPlane: true)
    try current.validateDisplayEvidence(program: program)
    #expect(current.rendererRevision == PortraitPresentationContext.sharedPlaneRendererRevision)
    let unknown = try PortraitPresentationContext(inkWidthMM: nil, displayEvidence: .init(mode: .reference,
      programContentHash: program.contentHash.description, widthSource: .unknown),
      usesSharedPlane: true, strokeAppearance: .unknown)
    try unknown.validateDisplayEvidence(program: program)
    #expect(unknown.inkWidthMM == nil)
    #expect(throws: ArtistArtwork.Refusal.penOrRole) { try ArtistArtwork(program, heightMM: current.drawingHeightMM) }
  }

  @Test("A raw EXIF photograph uses the retained crop transform once and declines unverifiable mappings")
  func sourcePhotoProjection() async throws {
    let bytes = try rotatedSource()
    let program = try mixedProgram(singlePen: 0.4)
    let photo = try PortraitDrawingImages.photo(data: bytes, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: .now)
    let extent = try PortraitSourceCropExtent(widthPixels: 60, heightPixels: 80)
    let geometry = PortraitAnalysisGeometry(sourcePixelExtent: extent, decodedWidth: 60, decodedHeight: 80,
      crop: .init(x: 10, y: 15, width: 40, height: 54), rasterWidth: 2, rasterHeight: 2,
      contrastLow: 0, contrastHigh: 1, contrastApplied: true)
    let raster = PortraitRaster(width: 2, height: 2, luminance: [0.2, 0.4, 0.6, 0.8],
      provenance: "source-overlay-fixture", analysisSummary: "EXIF right with nonzero crop",
      sourceCropExtent: extent, analysisGeometry: geometry)
    let input = try PortraitDrawingImages.input(result: .init(raster: raster, program: program),
      data: bytes, photo: photo, identity: .init(issuer: photo.reference.issuer))
    let prepared = try #require(input)
    let receipt = try DrawingProducerReceipt(id: "adaptiveplotter.fixture", version: "1", recordJSON: Data("{}".utf8))
    let drawing = try Drawing(program: program, input: .present(prepared.reference), parent: .none,
      producer: receipt, units: .init(nominalPenWidthMM: 0.4))
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("source-overlay-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let saved = try await library.retain(drawing, reason: "save", closure: .init(input: prepared))
    let reopened = try await library.drawing(saved.reference)
    let verified = try await library.input(prepared.reference)
    #expect(!verified.record.supportedSemantics)
    #expect(verified.record.supportsSourceProjection)
    let overlay = try DrawingSourceOverlay(drawing: reopened, input: verified)
    let marker = try Point2<FieldSpace>(x: 62, y: 90)
    // EXIF 6 maps raw (x,y) to oriented (60-y,x). Apply the recorded
    // translation and scaling only after that orientation.
    let expectedX = 15 + 54 * 0.25
    let expectedY = 60 - (10 + 40 * 62.0 / 180)
    let raw = try overlay.sourcePoint(marker)
    #expect(abs(raw.x - expectedX) < 1e-10 && abs(raw.y - expectedY) < 1e-10)
    #expect(try overlay.fieldPoint(raw).distance(to: marker) < 1e-10)
    #expect(overlay.image.width == 80 && overlay.image.height == 60)
    let size = CGSize(width: 400, height: 360)
    let output = try render(DrawingSourceOverlayCanvas(overlay: overlay), size: size, density: 2)
    let sourceX = Int(expectedX * 5 * 2), sourceY = Int((30 + expectedY * 5) * 2)
    let pixel = try rgb(output, x: sourceX, y: sourceY)
    let nearby = try rgb(output, x: sourceX + 12, y: sourceY)
    #expect(pixel.0 + 0.45 < nearby.0 && pixel.1 > nearby.1 + 0.3 && pixel.2 > nearby.2 + 0.3)
    #expect(nearby.0 > 0.75 && nearby.1 < 0.2)

    #expect(PortraitLineEditModel.canShowSource(reopened))
    let sketches = PortraitSketchCollection(library: library)
    try sketches.selectLoaded(reopened)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches)
    await #expect(throws: (any Error).self) { try await browser.redrawSizing(for: reopened) }
    let draftEditor = PortraitLineEditModel(base: reopened, sketches: sketches)
    await draftEditor.load()
    let edited = program.strokes[0].id, removed = program.strokes[1].id
    draftEditor.selection = [edited]
    let reshaped = try [Point2<FieldSpace>(x: 20, y: 55), .init(x: 104, y: 55)]
    draftEditor.reshapeSelected(points: reshaped)
    draftEditor.moveSelected(by: try .init(dx: 0, dy: -5))
    draftEditor.addStroke(points: try [.init(x: 40, y: 70), .init(x: 80, y: 70)])
    let added = try #require(draftEditor.displayProgram?.strokes.last?.id)
    draftEditor.remove([removed])
    draftEditor.showsPhoto = true

    let changedDraft = try #require(draftEditor.sourceArtwork)
    let draftOverlay = try DrawingSourceOverlay(drawing: reopened, input: verified, draft: changedDraft)
    #expect(draftOverlay.artwork.paths.map(\.id) == [edited, added])
    let movedPoint = try Point2<FieldSpace>(x: 20, y: 50)
    let projectedMove = try #require(draftOverlay.artwork.paths.first?.points.first)
    #expect(try projectedMove.distance(to: overlay.sourcePoint(movedPoint)) < 1e-10)
    let draftPixels = try render(DrawingSourceOverlayCanvas(overlay: draftOverlay), size: size, density: 2)
    #expect(try rgb(draftPixels, x: sourceX, y: sourceY).0 > 0.75)
    draftEditor.undo()
    let restoredDraft = try #require(draftEditor.sourceArtwork)
    let restoredOverlay = try DrawingSourceOverlay(drawing: reopened, input: verified, draft: restoredDraft)
    #expect(restoredOverlay.artwork.paths.map(\.id) == [edited, removed, added])
    draftEditor.redo()
    let redoneDraft = try #require(draftEditor.sourceArtwork)
    let redoneOverlay = try DrawingSourceOverlay(drawing: reopened, input: verified, draft: redoneDraft)
    #expect(redoneOverlay.artwork.paths.map(\.id) == [edited, added])
    #expect(draftEditor.original?.program == program && draftEditor.savedDrawing == nil)
    #expect(try await library.drawings().entries.count == 1)
    draftEditor.close()

    let editor = PortraitLineEditModel(base: reopened, sketches: sketches)
    await editor.load()
    editor.stretch(widthFactor: 1, heightFactor: 1)
    #expect(!editor.hasUnsavedChanges && editor.draftCompilationCount == 0)
    editor.stretch(widthFactor: 1.5, heightFactor: 0.5)
    let stretchedExtent = try Size2<FieldSpace>(width: 270, height: 60)
    #expect(editor.displayProgram?.fieldExtent == stretchedExtent)
    #expect(!editor.canEdit && editor.draftCompilationCount == 1)
    let stretchedDraft = try #require(editor.sourceArtwork)
    let stretchComparison = try DrawingSourceOverlay(drawing: reopened, input: verified, draft: stretchedDraft)
    let comparisonMarker = try DrawingArtworkRevision.remap(marker, from: program.fieldExtent, to: stretchedExtent)
    #expect(try stretchComparison.sourcePoint(comparisonMarker).distance(to: raw) < 1e-10)
    #expect(stretchComparison.artwork.paths.map(\.id) == program.strokes.map(\.id))
    editor.undo(); #expect(editor.displayProgram == program && editor.canEdit)
    editor.redo(); #expect(editor.displayProgram?.fieldExtent == stretchedExtent)
    #expect(await editor.save())
    let stretched = try #require(editor.savedDrawing)
    #expect(stretched.units == reopened.units && stretched.sourceFieldExtent == program.fieldExtent)
    #expect(stretched.program.strokes.map(\.id) == program.strokes.map(\.id))
    let stretchedMarker = try DrawingArtworkRevision.remap(marker, from: program.fieldExtent, to: stretchedExtent)
    let stretchedOverlay = try DrawingSourceOverlay(drawing: stretched, input: verified)
    #expect(try stretchedOverlay.sourcePoint(stretchedMarker).distance(to: raw) < 1e-10)
    #expect(try stretchedOverlay.fieldPoint(raw).distance(to: stretchedMarker) < 1e-10)
    let prune = PortraitLineEditModel(base: stretched, sketches: sketches)
    await prune.load(); prune.remove([program.strokes[1].id])
    #expect(await prune.save())
    let descendant = try #require(prune.savedDrawing)
    #expect(descendant.membershipUniverse == stretched.reference && descendant.sourceFieldExtent == program.fieldExtent)
    #expect(descendant.program.strokes == Array(stretched.program.strokes.prefix(1)))
    let descendantOverlay = try DrawingSourceOverlay(drawing: descendant, input: verified)
    #expect(try descendantOverlay.sourcePoint(stretchedMarker).distance(to: raw) < 1e-10)
    let stretchedPixels = try render(DrawingSourceOverlayCanvas(overlay: descendantOverlay), size: size, density: 2)
    let stretchedPixel = try rgb(stretchedPixels, x: sourceX, y: sourceY)
    #expect(stretchedPixel.0 + 0.45 < nearby.0 && stretchedPixel.1 > nearby.1 + 0.3)
    if let fixtureRoot = ProcessInfo.processInfo.environment["DRAWING_ARTWORK_GATE_OUTPUT"] {
      let url = URL(fileURLWithPath: fixtureRoot, isDirectory: true).appendingPathComponent("stretched-photo-descendant.zip")
      try await library.exportDrawing(try #require(descendant.reference), to: url)
    }
    let wrongDrawing = try Drawing(program: program, input: .none, parent: .none, producer: receipt)
    #expect(throws: (any Error).self) { try DrawingSourceOverlay(drawing: wrongDrawing, input: verified) }
    let singular = try DrawingImageRecords.input(identity: .init(issuer: photo.reference.issuer), photo: photo,
      raster: #require(prepared.assets.first { $0.descriptor.asset == prepared.record.raster }),
      width: 2, height: 2, orientation: "up", sourceToInput: .init([1,0,0,0,0,0,0,0,1]),
      inputToField: prepared.record.inputToField, mask: .none,
      operations: [.init(kind: "identity", parametersJSON: Data("{}".utf8))], preparation: receipt)
    let singularDrawing = try Drawing(program: program, input: .present(singular.reference), parent: .none, producer: receipt)
    let singularSaved = try await library.retain(singularDrawing, reason: "save", closure: .init(input: singular))
    let singularSource = try await library.input(singular.reference)
    let singularReopened = try await library.drawing(singularSaved.reference)
    #expect(singularSource.record.supportsSourceProjection)
    #expect(throws: GeometryError.singularTransform) {
      try DrawingSourceOverlay(drawing: singularReopened, input: singularSource)
    }
    await sketches.shutdown()
    await library.closeLibrary()
  }

  @Test("Camera artwork uses the focused image transform and redraws width changes exactly")
  func cameraArtwork() async throws {
    let config = CameraConfigurationID()
    let source = FrameSourceIdentity.live(CameraDeviceID(rawValue: "drawing-render-gate"))
    func frame(_ configuration: CameraConfigurationID) throws -> DisplayedFrame {
      DisplayedFrame(source: source, frame: try StampedFrame(sequence: 9, captureNanoseconds: 9,
        cameraConfigurationID: configuration, width: 160, height: 100, rowBytes: 640, pixelFormat: .bgra8,
        bytes: OwnedFrameBytes(Array(repeating: 255, count: 64000))))
    }
    let camera = try frame(config)
    let provenance = ExactFrameOverlayProvenance(camera)
    let draft = PlotterDrawingDraftSnapshot.initial(environment: .live,
      toolAssemblyRevision: ToolAssemblyRevision(), paper: PaperRevisionContext(
        instance: PaperInstanceRevision(), contactPlane: PaperContactPlaneRevision()))
    let fixture = try await DrawingRunEpisodeFixtureCache.load()
    let cameraPath = try Polyline<CameraPixelSpace>(points: [.init(x: 32, y: 25), .init(x: 101, y: 25)])
    let optics = try DrawingCameraGeometry(cameraFromMachine: .init(m11: 1, m12: 0, m21: 0, m22: 1, tx: 0, ty: 0))
    func content(_ displayed: DisplayedFrame, width: Double) throws -> ActionSurfaceOverlayContent {
      var builder = try StrokeDocumentBuilder(id: .init(), fieldExtent: .init(width: 160, height: 100),
        source: .init(kind: "test", sourceIdentifier: "camera"))
      try builder.appendStroke([.init(x: 32, y: 25), .init(x: 101, y: 25)],
        style: .init(nominalLineWidth: width, penProfileID: .init()))
      let program = try StrokeCompiler.compile(builder.document())
      let plan = try DrawingPlanner.plan(program: program, placement: .init(fieldAnchor: .init(x: 0, y: 0),
        machineAnchor: .init(x: 0, y: 0), uniformScale: 1), drawableRegion: .init(bounds: .init(
          minX: 0, minY: 0, maxX: 160, maxY: 100)), provenance: fixture.plan.plan.provenance)
      let prepared = try preparedPlotPreviewFixture(program, plan: plan, registration: fixture.registration)
      let schedule = try #require(try prepared.schedule())
      let target = DrawingStudioTargetPreview(provenance: provenance,
        programContentHash: program.contentHash.description, status: .ready,
        camera: try DrawingStudioPreview.Camera(schedule, optics: optics))
      let canvas = DrawingStudioCanvasPresentation(draftProjection: draft.projection, placement:
        .init(centerCameraPixel: nil, uniformScale: 1, allowedScale: 0.1...5,
          rotationDegrees: 0, placementIsEnabled: false), targetPreview: target)
      return ActionSurfaceOverlayContent(presentation: .init(displayedFrame: displayed, overlays: [],
        drawingStudioCanvas: canvas))
    }
    let size = CGSize(width: 240, height: 360)
    let transform = try #require(CameraPixelToViewTransform(frameWidth: 160, frameHeight: 100, viewWidth: size.width,
      viewHeight: size.height, focusRegion: .init(x: 40, y: 20, width: 80, height: 60)))
    let narrow = try content(camera, width: 1), wide = try content(camera, width: 3)
    #expect(narrow != wide)
    #expect(try content(frame(.init()), width: 1).targetPreview == nil)
    let cache = ActionSurfaceOverlayContentCache()
    _ = cache.resolve(narrow, transform: transform)
    #expect(cache.resolve(wide, transform: transform) == wide)
    let pixels = try render(ActionSurfaceOverlayCanvas(content: wide, transform: transform,
      diagnostics: nil).background(.white), size: size, density: 2)
    let pt = transform.point(try .init(x: 65, y: 25))
    let center = try rgb(pixels, x: Int(pt.x * 2), y: Int(pt.y * 2))
    #expect(center.0 < 0.5 && center.1 > 0.55 && center.2 > 0.7)
    #expect(try rgb(pixels, x: Int(pt.x * 2), y: Int(pt.y * 2) - 14).0 > 0.95)
    // The leading endpoint is outside the focus crop but inside the camera.
    let croppedPoint = transform.point(cameraPath.start)
    #expect(croppedPoint.x < 0)
  }

  private func mixedProgram(singlePen: Double? = nil) throws -> DrawingProgram {
    let pen = PenProfileID()
    let strokes = try [
      LogicalStroke(id: .init(), path: .init(points: [.init(x: 20, y: 90), .init(x: 104, y: 90)]),
        style: .init(nominalLineWidth: singlePen ?? 0.4, penProfileID: pen), ordering: 0),
      LogicalStroke(id: .init(), path: .init(points: [.init(x: 132, y: 26), .init(x: 132, y: 72)]),
        style: .init(nominalLineWidth: singlePen ?? 1.1, penProfileID: pen), ordering: 1),
    ]
    return try DrawingProgram(id: .init(), fieldExtent: .init(width: 180, height: 120),
      strokes: strokes, source: .init(kind: "test", sourceIdentifier: "asymmetric-mixed-width"))
  }

  private func render(_ content: some View, size: CGSize, density: Double) throws -> CGImage {
    let renderer = ImageRenderer(content: content.frame(width: size.width, height: size.height))
    renderer.scale = density
    return try #require(renderer.cgImage)
  }

  private func crossSection(_ image: CGImage, about point: CGPoint, vertical: Bool,
    density: Double) throws -> (width: Double, center: Double) {
    let center = Int((vertical ? point.y : point.x) * density)
    let fixed = Int((vertical ? point.x : point.y) * density)
    var mass = 0.0, moment = 0.0
    for i in (center - 14)...(center + 14) {
      let shade = try rgb(image, x: vertical ? fixed : i, y: vertical ? i : fixed).0
      let ink = 1 - shade
      mass += ink
      moment += (Double(i) + 0.5) * ink
    }
    return (mass, moment / mass)
  }

  private func rgb(_ image: CGImage, x: Int, y: Int) throws -> (Double, Double, Double) {
    let crop = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
    var bytes = [UInt8](repeating: 0, count: 4)
    try bytes.withUnsafeMutableBytes { data in
      let context = try #require(CGContext(data: data.baseAddress, width: 1, height: 1,
        bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return (Double(bytes[0]) / 255, Double(bytes[1]) / 255, Double(bytes[2]) / 255)
  }

  private func rotatedSource() throws -> Data {
    let context = try #require(CGContext(data: nil, width: 80, height: 60, bitsPerComponent: 8,
      bytesPerRow: 320, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 80, height: 60))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 20, y: 17, width: 20, height: 14))
    let output = NSMutableData()
    let encoder = try #require(CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(encoder, try #require(context.makeImage()),
      [kCGImagePropertyOrientation: 6, kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
    try #require(CGImageDestinationFinalize(encoder))
    return output as Data
  }
}

@MainActor
func preparedPlotPreviewFixture(_ program: DrawingProgram, plan: ExecutionPlanRevision, registration: TipCameraRegistration,
  material: DrawingTarget.Material? = nil, unknownWidth: Bool = false) throws -> DrawingStudioPreview {
  let machine = try drawingRunReadySnapshot(position: MachinePosition(x: 10, y: 10)).machine
  let policy = material ?? DrawingRunAttemptContext.targetMaterial(profile: nil, applicability: nil,
    paperStock: nil, registration: registration, drawingFeed: 500, pen: .initialDefaults, referenceProgram: program)
  let device = try DrawingDevicePreparation(program: program, plan: plan, machine: machine,
    acceptedMovementBounds: plan.drawableRegion.bounds, material: policy,
    travelFeedMMPerMinute: 500, drawingFeedMMPerMinute: 500, penActuationProfile: .initialDefaults)
  let plot = PlotterDrawingPreparedPlot(program: program, plan: plan, placementID: UUID(), registration: registration,
    frameStrokeIDs: [], preparation: device)
  return try #require(DrawingStudioPreview.resolve(draftProgram: program, draftPlan: plan, retainedPlan: nil,
    runOwnsPlan: false, preparation: .prepared(plot), unknownAuthoredWidth: unknownWidth))
}
