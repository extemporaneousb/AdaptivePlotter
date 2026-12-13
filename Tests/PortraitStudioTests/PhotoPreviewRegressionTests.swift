import AppKit
import ImageIO
import PortraitArtists
import PortraitCore
@testable import PortraitStudioUI
import Testing

@Suite("Photo preview and crop interactions")
struct PhotoPreviewRegressionTests {
  @Test("Preview receives the exact oriented pixels before the first Vision pass")
  func earlyPreview() throws {
    let context = try #require(CGContext(data: nil, width: 32, height: 64, bitsPerComponent: 8, bytesPerRow: 128,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let bytes = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), [kCGImagePropertyOrientation: 6] as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    var displayed: CGImage?
    var reachedVision = false
    do {
      _ = try PortraitImageAnalyzer.prepareSource(data: bytes as Data, didDecode: { displayed = $0 },
        faceAnalyzer: { image in
          reachedVision = true
          #expect(displayed === image)
          throw CancellationError()
        })
      Issue.record("The injected analyzer must interrupt preparation.")
    } catch is CancellationError {}
    #expect(reachedVision)
    #expect(displayed?.width == 64 && displayed?.height == 32)
  }

  @MainActor
  @Test("A missing source retries on byte arrival without changing photo or generating drawings")
  func sourceArrival() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(2), title: "Preview")
    let photo = try #require(model.currentPhotoRef)
    let data = try #require(model.sourceData)
    let cache = await model.population.worker.preparationCache
    let preview = PopulationCropPreview()
    let missing = PopulationCropPreview.Request(photo: photo, data: nil)
    let loaded = PopulationCropPreview.Request(model)
    #expect(missing != loaded)
    await preview.load(photo: photo, data: nil, cache: cache)
    if case .failed = preview.phase(for: missing) {} else { Issue.record("Missing originals must explain the failure.") }
    if case .preparing = preview.phase(for: loaded) {} else { Issue.record("Old failures must disappear on byte arrival.") }
    #expect(!preview.isReady(for: model))
    await preview.load(photo: photo, data: data, cache: cache)
    #expect(preview.isReady(for: model))
    if case .ready(let frame) = preview.phase(for: loaded) {
      #expect(frame.photo == photo)
      let prepared = try await cache.preparedSource(data: data)
      #expect(frame.pixels === prepared.image)
    } else {
      Issue.record("A crop must be ready before any drawings exist.")
    }
    await model.addPhoto(data: FlowAuthoringFixture.image(4), title: "Next")
    #expect(!preview.isReady(for: model))
    #expect(model.population.rounds.isEmpty)
    #expect(await model.shutdown())
  }

  @Test("Custom mode gets usable handles when padded face bounds cover the entire photo")
  func wholeFaceToCustom() {
    let region = PopulationCrop.customRegion(startingAt: .init(x: 0, y: 0, width: 1, height: 1))
    #expect(PopulationCrop(.init(manualRegion: region)) == .custom(region))
    let narrow = PortraitNormalizedRegion(x: 0.1, y: 0, width: 0.4, height: 1)
    #expect(PopulationCrop.customRegion(startingAt: narrow) == narrow)
  }

  @MainActor private func canvas() -> PortraitPhotoRegionNSView {
    _ = NSApplication.shared
    let view = PortraitPhotoRegionNSView(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
    view.image = NSImage(size: view.bounds.size)
    view.region = .init(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
    return view
  }

  @MainActor private func mouse(_ view: NSView, _ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
    try #require(NSEvent.mouseEvent(with: type, location: view.convert(CGPoint(x: x, y: y), to: nil),
      modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
      context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
  }

  @MainActor
  @Test("A narrow crop resizes from the nearest corner when hit targets overlap")
  func nearestCorner() throws {
    let view = canvas()
    view.region = .init(x: 0.25, y: 0.25, width: 0.02, height: 0.50)
    view.mouseDown(with: try mouse(view, .leftMouseDown, 108, 100))
    view.mouseDragged(with: try mouse(view, .leftMouseDragged, 200, 100))
    let result = try #require(view.region)
    #expect(abs(result.x - 0.25) < 0.001 && abs(result.width - 0.25) < 0.001)
  }

  @MainActor
  @Test("Resizing preserves the pointer offset and pins the opposite corner at minimum size")
  func pinnedCorner() throws {
    let view = canvas()
    view.mouseDown(with: try mouse(view, .leftMouseDown, 106, 105))
    view.mouseDragged(with: try mouse(view, .leftMouseDragged, 146, 105))
    let first = try #require(view.region)
    #expect(abs(first.x - 0.35) < 0.001 && abs(first.y - 0.25) < 0.001)
    view.mouseDragged(with: try mouse(view, .leftMouseDragged, 305, 304))
    let last = try #require(view.region)
    #expect(abs(last.x + last.width - 0.75) < 0.001)
    #expect(abs(last.y + last.height - 0.75) < 0.001)
    #expect(abs(last.width - 0.02) < 0.001 && abs(last.height - 0.02) < 0.001)
  }

  @MainActor
  @Test("An interrupted gesture cannot apply to another image, read-only canvas or changed viewport")
  func interruptedGesture() throws {
    let view = canvas()
    var updates = 0
    view.changed = { _ in updates += 1 }
    try view.mouseDown(with: mouse(view, .leftMouseDown, 200, 200))
    view.image = NSImage(size: view.bounds.size)
    try view.mouseDragged(with: mouse(view, .leftMouseDragged, 245, 210))
    try view.mouseDown(with: mouse(view, .leftMouseDown, 200, 200))
    view.selectionOnly = true
    view.selectionOnly = false
    try view.mouseDragged(with: mouse(view, .leftMouseDragged, 245, 210))
    try view.mouseDown(with: mouse(view, .leftMouseDown, 200, 200))
    view.setFrameSize(.init(width: 500, height: 500))
    try view.mouseDragged(with: mouse(view, .leftMouseDragged, 245, 210))
    #expect(updates == 0)
  }
}
