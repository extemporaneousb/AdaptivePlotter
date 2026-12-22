@testable import PortraitStudioUI
import AppKit
import QuartzCore
import SwiftUI
import Testing
import PlotterModel
@testable import PlotterApp

@Suite("Portrait preview reuse", .serialized)
@MainActor
struct PortraitPlanePreviewCacheTests {
  @Test("The viewport, scheduled ink, placement and camera invalidate otherwise reusable paths")
  func invalidation() async throws {
    let device = try await DrawingRunEpisodeFixtureCache.load()
    func schedule(_ source: PreviewCacheFixture, unknownWidth: Bool = false) throws -> DrawingStudioPreview.Schedule {
      let prepared = try preparedPlotPreviewFixture(source.program, plan: source.plan,
        registration: device.registration, unknownWidth: unknownWidth)
      return try #require(try prepared.schedule())
    }
    let fixture = try PreviewCacheFixture()
    let original = try schedule(fixture)
    let cache = PortraitPlanePreviewCache()
    let size = CGSize(width: 600, height: 500)
    let first = try #require(cache.resolve(original.plane, size: size))
    for _ in 0..<10 {
      let reused = try #require(cache.resolve(original.plane, size: size))
      #expect(reused.paths == first.paths)
    }
    #expect(cache.buildCount == 1)
    #expect(cache.hitCount == 10)

    let camera = try DrawingCameraGeometry(cameraFromMachine: .init(
      m11: -1.7, m12: 0.2, m21: 0.04, m22: -1.34, tx: 1600, ty: 280))
    let unknown = try schedule(fixture, unknownWidth: true)
    #expect(unknown.key.scheduleIdentity == original.key.scheduleIdentity)
    #expect(unknown.geometry.paths.first?.appearance.source == .unknown)
    let rotated = try schedule(PreviewCacheFixture(program: fixture.program, rotation: 37))
    let projected = try schedule(PreviewCacheFixture(program: fixture.program, camera: camera))
    let different = try schedule(PreviewCacheFixture(program: previewCacheProgram(strokes: 3, points: 6)))
    let cases: [(PortraitPlanePreview, CGSize)] = [
      (original.plane, CGSize(width: 800, height: 500)),
      (original.plane, size), (unknown.plane, size), (original.plane, size),
      (rotated.plane, size), (projected.plane, size), (different.plane, size)
    ]
    for (preview, viewport) in cases {
      let before = cache.buildCount
      let cached = try #require(cache.resolve(preview, size: viewport))
      let exact = try #require(PortraitPlaneDrawing(preview: preview, size: viewport))
      #expect(cache.buildCount == before + 1)
      #expect(cached.paths == exact.paths)
      #expect(cached.outline == exact.outline)
      #expect(cached.lineWidth == exact.lineWidth)
      _ = cache.resolve(preview, size: viewport)
      #expect(cache.buildCount == before + 1)
    }
    #expect(cache.resolve(original.plane, size: .zero) == nil)
    #expect(cache.retainedPointCount == 0)
  }

  @Test("Cache limits discard buffers without truncating the scheduled drawing")
  func retentionBound() async throws {
    let device = try await DrawingRunEpisodeFixtureCache.load()
    let fixture = try PreviewCacheFixture()
    let prepared = try preparedPlotPreviewFixture(fixture.program, plan: fixture.plan,
      registration: device.registration)
    let schedule = try #require(try prepared.schedule())
    let size = CGSize(width: 600, height: 500)
    let exact = try #require(PortraitPlaneDrawing(preview: schedule.plane, size: size))
    let strokes = schedule.geometry.paths.count
    let points = schedule.geometry.paths.reduce(0) { $0 + $1.points.count }
    for (maxPoints, maxStrokes) in [(points - 1, strokes), (points, strokes - 1), (points, strokes)] {
      let cache = PortraitPlanePreviewCache(maximumPoints: maxPoints, maximumStrokes: maxStrokes)
      let fits = maxPoints == points && maxStrokes == strokes
      for _ in 0..<2 {
        let drawing = try #require(cache.resolve(schedule.plane, size: size))
        #expect(drawing.pointCount == points)
        #expect(drawing.paths.count == strokes)
        #expect(drawing.paths == exact.paths)
        #expect(cache.retainedPointCount == (fits ? points : 0))
      }
      #expect(cache.buildCount == (fits ? 1 : 2))
    }
  }

  @Test("native hosted repaint preserves pixels and measures warm reuse",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_PREVIEW_BENCHMARK"] == "1"))
  func nativeRepaint() async throws {
    _ = NSApplication.shared
    // 18,400 segments fit the 20,000-segment material verification budget.
    let program = try previewCacheProgram(strokes: 800, points: 24, columns: 5)
    // Give the synthetic machine enough room for the dense workload to meet
    // the same pen-clearance check as every other mounted schedule.
    let region = try DrawableMachineRegion(bounds: .init(minX: 0, minY: 0, maxX: 150, maxY: 150))
    let placement = try DrawingPlacement(fieldAnchor: .init(x: 0, y: 0),
      machineAnchor: .init(x: 0, y: 0), uniformScale: 1.5)
    let hash = program.contentHash
    let plan = try DrawingPlanner.plan(program: program, placement: placement, drawableRegion: region,
      provenance: .init(modelRevisionID: .init(), modelContentHash: hash,
        registrationRevisionID: .init(), registrationContentHash: hash))
    let fixture = try await DrawingRunEpisodeFixtureCache.load()
    let prepared = try preparedPlotPreviewFixture(program, plan: plan, registration: fixture.registration)
    let schedule = try #require(try prepared.schedule())
    let preview = schedule.plane
    let size = CGSize(width: 800, height: 650)
    let cache = PortraitPlanePreviewCache()
    let baseline = PreviewBaselineCounter()
    func makeHost() -> (NSWindow, NSHostingView<AnyView>) {
      let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -10000, y: -10000), size: size),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      let host = NSHostingView(rootView: AnyView(Color.white))
      host.frame = CGRect(origin: .zero, size: size)
      window.contentView = host
      window.orderFront(nil)
      return (window, host)
    }
    // Keep both view identities mounted: replacing one view type with the other
    // would measure remounting rather than unchanged-preview repaint work.
    let cachedHost = makeHost(), uncachedHost = makeHost()
    defer { cachedHost.0.close(); uncachedHost.0.close() }
    var samples: [String: [Double]] = ["uncached": [], "cached": []]
    var updateSamples: [String: [Double]] = ["uncached": [], "cached": []]
    var synchronousBaselineBuilds = 0
    var coldSamples: [String: Double] = [:]
    var pixels: [String: Data] = [:]
    // Alternate paths so background load and window warmup do not favor one.
    for index in 0..<26 {
      for cached in index.isMultiple(of: 2) ? [false, true] : [true, false] {
        let (window, host) = cached ? cachedHost : uncachedHost
        let started = ContinuousClock.now
        let baselineBuildsBefore = baseline.buildCount
        host.rootView = cached
          ? AnyView(PortraitPlaneProgramPreview(schedule: schedule, cache: cache)
            .accessibilityValue("Update \(index)"))
          : AnyView(UncachedPreview(preview: preview, counter: baseline, update: index))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
        let updateElapsed = started.duration(to: .now)
        let updateMS = Double(updateElapsed.components.seconds) * 1000
          + Double(updateElapsed.components.attoseconds) / 1e15
        if !cached { synchronousBaselineBuilds += baseline.buildCount - baselineBuildsBefore }
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        CATransaction.flush()
        let elapsed = started.duration(to: .now)
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        let name = cached ? "cached" : "uncached"
        if index == 0 { coldSamples[name] = ms }
        if index >= 2 {
          samples[name, default: []].append(ms)
          updateSamples[name, default: []].append(updateMS)
        }
        if index == 25 {
          let data = try #require(bitmap.bitmapData)
          pixels[name] = Data(bytes: data, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
          let center = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2,
            y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
          let corner = try #require(bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB))
          #expect(center.redComponent < 0.5 && center.alphaComponent > 0.9)
          #expect(corner.redComponent > 0.9 && corner.alphaComponent > 0.9)
        }
        await Task.yield()
      }
    }
    #expect(!cachedHost.0.isKeyWindow && !uncachedHost.0.isKeyWindow)
    #expect(pixels["cached"] == pixels["uncached"])
    #expect(baseline.buildCount >= 24)
    #expect(synchronousBaselineBuilds >= 24)
    #expect(cache.buildCount == 1)
    func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
    #if DEBUG
    let configuration = "debug"
    #else
    let configuration = "release"
    #endif
    var report: [String: Any] = [
      "workload": "800 scheduled strokes, 19200 points, 800x650 native NSHostingView repaint",
      "uncachedMedianMS": median(samples["uncached"]!),
      "cachedMedianMS": median(samples["cached"]!),
      "samplesMS": samples, "coldMS": coldSamples,
      "uncachedUpdateMedianMS": median(updateSamples["uncached"]!),
      "cachedUpdateMedianMS": median(updateSamples["cached"]!),
      "updateSamplesMS": updateSamples,
      "synchronousBaselineBuilds": synchronousBaselineBuilds,
      "updateTimingScope": "root update, layout, displayIfNeeded and transaction flush; bitmap capture and GPU completion excluded",
      "baselineBuilds": baseline.buildCount, "cachedBuilds": cache.buildCount,
      "cacheHits": cache.hitCount, "pixelsEqual": pixels["cached"] == pixels["uncached"],
      "buildConfiguration": configuration,
      "liveUserSession": false, "physicalEvidence": false
    ]
    // Equality must not suppress layout-driven invalidation inside the child.
    let buildsBeforeResize = cache.buildCount
    var resizedPixels: [Data] = []
    var resizeSamples: [Double] = []
    for (window, host) in [cachedHost, uncachedHost] {
      let started = ContinuousClock.now
      window.setContentSize(CGSize(width: 640, height: 480))
      host.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      let data = try #require(bitmap.bitmapData)
      resizedPixels.append(Data(bytes: data, count: bitmap.bytesPerRow * bitmap.pixelsHigh))
      let elapsed = started.duration(to: .now)
      resizeSamples.append(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
    }
    #expect(cache.buildCount == buildsBeforeResize + 1)
    #expect(resizedPixels[0] == resizedPixels[1])
    report["cachedResizeBuilds"] = cache.buildCount - buildsBeforeResize
    report["resizeMS"] = ["cached": resizeSamples[0], "uncached": resizeSamples[1]]
    report["resizePixelsEqual"] = resizedPixels[0] == resizedPixels[1]
    let bytes = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    print("PORTRAIT_NATIVE_PREVIEW " + String(decoding: bytes, as: UTF8.self))
    if let path = ProcessInfo.processInfo.environment["PORTRAIT_PREVIEW_BENCHMARK_OUTPUT"] {
      try bytes.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
  }
}

@MainActor
private final class PreviewBaselineCounter {
  var buildCount = 0
}

private struct UncachedPreview: View {
  let preview: PortraitPlanePreview
  let counter: PreviewBaselineCounter
  let update: Int
  var body: some View {
    Canvas { context, size in
      counter.buildCount += 1
      PortraitPlaneDrawing(preview: preview, size: size)?.draw(in: &context)
    }.background(.white).accessibilityValue("Update \(update)")
  }
}

private struct PreviewCacheFixture {
  let program: DrawingProgram
  let region: DrawableMachineRegion
  let plan: ExecutionPlanRevision
  init(program: DrawingProgram? = nil, rotation: Double = 0, camera: DrawingCameraGeometry? = nil) throws {
    self.program = try program ?? previewCacheProgram(strokes: 4, points: 8)
    region = try .init(bounds: AxisAlignedBounds(minX: -310, minY: -210, maxX: -90, maxY: -70), edgeClearance: 10)
    let placement = try DrawingPlacement(fieldAnchor: Point2(x: 50, y: 50),
      machineAnchor: Point2(x: -185, y: -135), uniformScale: 0.5,
      rotationRadians: rotation * .pi / 180, cameraGeometry: camera)
    let hash = self.program.contentHash
    plan = try DrawingPlanner.plan(program: self.program, placement: placement, drawableRegion: region,
      provenance: .init(modelRevisionID: DrawingModelRevisionID(), modelContentHash: hash,
        registrationRevisionID: DrawingRegistrationRevisionID(), registrationContentHash: hash))
  }
}

private func previewCacheProgram(strokes: Int, points: Int, columns: Int = 1) throws -> DrawingProgram {
  let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
  let paths = try (0..<strokes).map { index in
    let rows = strokes / columns
    let xOffset = Double(index / rows) * 100
    let samples = try (0..<points).map { point in
      let x = (xOffset + 5 + 90 * Double(point) / Double(points - 1)) / Double(columns)
      let phase = (Double(point) - Double(points - 1) / 2) * 0.3
      let wave = columns == 1 ? sin(Double(point) * 0.3) : cos(phase)
      return try Point2<FieldSpace>(x: x, y: 5 + 88 * Double(index % rows) / Double(rows) + wave)
    }
    return LogicalStroke(id: StrokeID(), path: try Polyline(points: samples), style: style, ordering: UInt32(index))
  }
  return try DrawingProgram(id: ProgramID(), fieldExtent: .init(width: 100, height: 100),
    strokes: paths, source: .init(kind: "test", sourceIdentifier: "preview-cache"))
}
