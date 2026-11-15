import AppKit
import DrawingLibrary
import PlotterModel
import PlotterRuntime
import PortraitStudioUI
import SwiftUI
import Testing
import Vision

@Suite("Photo Booth shutter layout and keyboard", .serialized)
@MainActor
struct PortraitStudioBoothCameraTests {
  @Test("The actual Booth camera keeps its shutter and instructions separated at compact and full heights", arguments: [ColorScheme.light, .dark])
  func shutterLayout(_ scheme: ColorScheme) async throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let owner = PortraitStudioModel(camera: CameraCapture(driver: BoothLayoutCameraDriver()), library: DrawingLibrary(directoryURL: directory))
    await owner.discover(excluding: nil); await owner.startCamera()
    for size in [NSSize(width: 398, height: 368), NSSize(width: 480, height: 600), NSSize(width: 650, height: 740)] {
      let host = NSHostingController(rootView: PortraitStudioBoothCamera(camera: owner, savingCapture: false, needsRecovery: false,
        selectionChanged: {}, startPreview: {}, capture: {})
        .padding(16).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, scheme))
      host.sizingOptions = []
      let window = NSWindow(contentRect: .init(origin: .init(x: -10000, y: -10000), size: size),
        styleMask: [.borderless], backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
      window.isReleasedWhenClosed = false; window.contentViewController = host; window.setContentSize(size); window.orderFront(nil)
      await settle(host.view)
      let bitmap = try #require(host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds))
      host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
      if let path = ProcessInfo.processInfo.environment["PORTRAIT_WORKSPACE_SNAPSHOT_DIR"] {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path)
          .appendingPathComponent("booth-camera-\(scheme)-\(Int(size.width))x\(Int(size.height)).png"))
      }
      let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate
      request.recognitionLanguages = ["en-US"]; request.minimumTextHeight = 0.005
      try VNImageRequestHandler(cgImage: try #require(bitmap.cgImage)).perform([request])
      let rows = (request.results ?? []).compactMap { observation -> (String, CGRect)? in
        guard let text = observation.topCandidates(1).first?.string else { return nil }
        return (text.lowercased(), observation.boundingBox)
      }
      let diagnostic = "\(size): \(rows.map(\.0))"
      let shutter = try #require(rows.first { $0.0.contains("capture photo") && !$0.0.contains("frame your") }?.1, "Missing visible shutter: \(diagnostic)")
      let hint = try #require(rows.first { $0.0.contains("space to take") }?.1, "Missing visible keyboard hint: \(diagnostic)")
      let status = try #require(rows.first { $0.0.contains("next photo") }?.1, "Missing complete ready status: \(diagnostic)")
      #expect(hint.maxY < shutter.minY && shutter.maxY < status.minY, "Text and shutter cannot overlap: \(diagnostic)")
      #expect(shutter.minY * size.height >= 40 && shutter.maxY * size.height <= size.height - 40,
        "The shutter must have room for its full hit target inside the window.")
      #expect(rows.contains { $0.0.contains("refresh cameras") } && rows.contains { $0.0.contains("restart preview") })
      window.orderOut(nil); window.contentViewController = nil; window.close()
    }
    await owner.shutdown()
  }

  @Test("Space activates the production shutter repeatedly without restarting preview and is disabled while saving")
  func spaceShutter() async throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let driver = BoothLayoutCameraDriver()
    let owner = PortraitStudioModel(camera: CameraCapture(driver: driver), library: DrawingLibrary(directoryURL: directory))
    await owner.discover(excluding: nil); await owner.startCamera()
    var presses = 0
    let cameraView = { (saving: Bool) in
      PortraitStudioBoothCamera(camera: owner, savingCapture: saving, needsRecovery: false,
        selectionChanged: {}, startPreview: {}, capture: { presses += 1 })
        .padding(16).background(Color(nsColor: .windowBackgroundColor))
    }
    let host = NSHostingController(rootView: cameraView(false)); host.sizingOptions = []
    let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: 480, height: 600),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentViewController = host; window.orderFront(nil)
    defer { window.orderOut(nil); window.contentViewController = nil; window.close() }
    await settle(host.view)
    for count in 1...2 {
      let event = try spaceEvent(window)
      #expect(window.performKeyEquivalent(with: event), "The live shutter must register unmodified Space.")
      #expect(presses == count)
    }
    host.rootView = cameraView(true); await settle(host.view)
    _ = window.performKeyEquivalent(with: try spaceEvent(window))
    #expect(presses == 2)
    host.rootView = cameraView(false); await settle(host.view)
    _ = window.performKeyEquivalent(with: try spaceEvent(window))
    #expect(presses == 3 && owner.cameraIsRunning)
    #expect(await driver.starts == 1)
    await owner.shutdown()
  }

  private func spaceEvent(_ window: NSWindow) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
  }
  private func settle(_ view: NSView) async {
    for _ in 0..<12 { view.layoutSubtreeIfNeeded(); view.displayIfNeeded(); try? await Task.sleep(for: .milliseconds(20)) }
  }
}

private actor BoothLayoutCameraDriver: CameraCaptureDriver {
  private(set) var starts = 0
  func authorizationState() async -> CameraAuthorizationState { .authorized }
  func requestAccess() async -> Bool { true }
  func discoverDevices() async -> [CameraDevice] { [.init(id: .init(rawValue: "layout-fake"), name: "FaceTime layout fixture")] }
  func start(deviceID: CameraDeviceID, maximumFramesPerSecond: Double?, eventHandler: @escaping @Sendable (CameraDriverEvent) -> Void) async throws -> CameraCaptureDriverStartResult {
    starts += 1
    return .init(appliedMaximumFramesPerSecond: maximumFramesPerSecond)
  }
  func stop() async {}
}
