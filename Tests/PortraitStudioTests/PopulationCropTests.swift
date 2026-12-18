import DrawingLibrary
import AppKit
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
@testable import PortraitStudioUI
import SwiftUI
import Testing

@Suite("Population source framing")
struct PopulationCropTests {
  @Test("Crop history isolates equal-byte occurrences and preserves committed background alternatives")
  func history() {
    let digest = ExchangeDigest.hash(Data("same pixels".utf8))
    let ref = PhotoRef(issuer: UUID(), revision: UUID(), digest: digest)
    let other = PhotoRef(issuer: ref.issuer, revision: UUID(), digest: digest)
    let full = PortraitAnalysisOptions(cropToFace: false)
    let legacyFull = PortraitAnalysisOptions(manualRegion: .init(x: 0, y: 0, width: 1, height: 1))
    let custom = PortraitAnalysisOptions(manualRegion: .init(x: 0.1, y: 0.15, width: 0.6, height: 0.4))
    var background = custom
    background.removeBackground = false
    let face = PortraitAnalysisOptions(faceCropMargin: 0.17)
    let hidden = PortraitAnalysisOptions(faceCropMargin: 0.77)
    func round(_ photo: PhotoRef, _ options: PortraitAnalysisOptions) -> PopulationSummary {
      .init(id: UUID(), photo: photo, title: "Fixture", previous: nil, createdAt: Date(), options: options)
    }
    let history = [round(ref, background), round(ref, full), round(ref, background), round(other, hidden),
      round(ref, legacyFull), round(ref, custom)]
    let choices = PopulationCrop.history(photo: ref, generations: history, committed: face)
    #expect(choices == [background, full, custom, face])
    #expect(PopulationCrop.history(photo: other, generations: history, committed: nil) == [hidden])
  }

  @Test("Automatic framing uses the analyzer's exact top-left pixel crop and manual framing wins")
  func faceBounds() {
    let face = PortraitAnalysisCrop(x: 30, y: 135, width: 105, height: 70)
    let expected = PortraitImageAnalyzer.faceCrop(
      bounds: CGRect(x: 30.0 / 600, y: 1 - 205.0 / 400, width: 105.0 / 600, height: 70.0 / 400),
      imageWidth: 600, imageHeight: 400, margin: 0.35)
    let auto = PopulationCrop(.init(cropToFace: true, faceCropMargin: 0.35))
    #expect(auto.region(face: face, width: 600, height: 400) == .init(x: expected.minX / 600, y: expected.minY / 400,
      width: expected.width / 600, height: expected.height / 400))
    #expect(auto.region(face: nil, width: 600, height: 400) == nil)
    let manual = PortraitNormalizedRegion(x: 0.45, y: 0.17, width: 0.48, height: 0.62)
    #expect(PopulationCrop(.init(cropToFace: true, manualRegion: manual)) == .custom(manual))
  }

  @MainActor
  @Test("The compact crop editor handles real region gestures without rendering a population or changing history")
  func dragDraft() async throws {
    _ = NSApplication.shared
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(2), title: "Framing fixture")
    let original = try #require(model.loadedPhoto)
    let library = try #require(model.drawingLibrary)
    let before = try await library.recordRevision()
    var draft = PortraitAnalysisOptions(cropToFace: false, removeBackground: false)
    let host = NSHostingController(rootView: PopulationCropView(model: model,
      options: Binding(get: { draft }, set: { draft = $0 })).frame(width: 360, height: 340))
    host.sizingOptions = []
    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 360, height: 340),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentViewController = host
    window.setContentSize(NSSize(width: 360, height: 340))
    window.orderFront(nil)
    defer { window.orderOut(nil); window.contentViewController = nil; window.close() }
    func region(_ view: NSView) -> PortraitPhotoRegionNSView? {
      if let region = view as? PortraitPhotoRegionNSView { return region }
      for subview in view.subviews { if let found = region(subview) { return found } }
      return nil
    }
    for _ in 0..<300 {
      host.view.layoutSubtreeIfNeeded()
      if region(host.view)?.image != nil { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    let canvas = try #require(region(host.view))
    let image = try #require(canvas.image)
    #expect(canvas.bounds.height >= 180)
    let fit = PortraitPhotoRegionGeometry.imageRect(image: image.size, viewport: canvas.bounds.size)
    func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
      let point = CGPoint(x: fit.minX + x * fit.width, y: fit.minY + y * fit.height)
      return try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil),
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    canvas.mouseDown(with: try mouse(.leftMouseDown, 0.25, 0.10))
    canvas.mouseDragged(with: try mouse(.leftMouseDragged, 0.75, 0.90))
    canvas.mouseUp(with: try mouse(.leftMouseUp, 0.75, 0.90))
    let selected = try #require(draft.manualRegion)
    #expect(abs(selected.x - 0.25) < 0.005 && abs(selected.y - 0.1) < 0.005)
    #expect(abs(selected.width - 0.5) < 0.005 && abs(selected.height - 0.8) < 0.005)
    #expect(!draft.cropToFace && !draft.removeBackground)
    #expect(model.loadedPhoto?.reference == original.reference)
    #expect(model.loadedPhoto?.options == original.options)
    #expect(try await library.recordRevision() == before)
    #expect(model.population.rounds.isEmpty)
    if let path = ProcessInfo.processInfo.environment["PORTRAIT_WORKSPACE_SNAPSHOT_DIR"] {
      try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
      host.view.layoutSubtreeIfNeeded()
      host.view.displayIfNeeded()
      let bitmap = try #require(host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds))
      host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
      try #require(bitmap.representation(using: .png, properties: [:]))
        .write(to: URL(fileURLWithPath: path).appendingPathComponent("population-crop-compact.png"))
    }
    window.contentViewController = nil
    #expect(await model.shutdown())
  }
}
