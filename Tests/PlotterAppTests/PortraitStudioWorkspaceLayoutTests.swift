@testable import PortraitArtists
@testable import PortraitStudioUI
import AppKit
import DrawingLibrary
import Foundation
import PortraitCore
import PortraitLibrary
import PlotterModel
import SwiftUI
import Testing
import Vision
@testable import PlotterApp

/// Owned offscreen hosts and a disposable Library only. This proves
/// native layout and rendered controls, not interactive inspection of the app.
@Suite("Portrait Studio bounded workspace", .serialized)
@MainActor
struct PortraitStudioWorkspaceLayoutTests {
  @Test("Framing and population review survive resize without regenerating or publishing work")
  func controlsFit() async throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let owner = PortraitStudioModel(library: library)
    let authoring = PortraitAuthoringModel(library: library, strokeStyle: try portraitTestStyle())
    do {
      await authoring.open()
      let photo = try portraitTestImage()
      await authoring.addPhoto(data: photo, title: "Disposable portrait layout fixture")
      let selected = try #require(authoring.currentPhotoRef)
      for index in 2...18 {
        await authoring.addPhoto(data: photo, title: "Photo \(index)")
      }
      await authoring.selectPhoto(selected)
      try #require(authoring.error == nil && authoring.currentPhotoRef == selected)
      try #require(try await library.photos().entries.count == 18)
      let revision = try await library.recordRevision()
      let retained = try await library.drawings().entries.map(\.reference)
      for size in [CGSize(width: 1100, height: 720), CGSize(width: 1440, height: 940)] {
        try await inspect(authoring: authoring, size: size)
        #expect(try await library.recordRevision() == revision)
        #expect(authoring.currentPhotoRef == selected)
        #expect(authoring.population.rounds.isEmpty && authoring.population.members.isEmpty)
      }
      authoring.newPopulation()
      await authoring.generatePopulation(seed: 25)
      let generation = try #require(authoring.population.selectedID)
      let members = authoring.population.members
      try #require(members.count == 6)
      await authoring.judgePopulation(.preferFirst, targets: [members[0].id, members[1].id])
      let votes = try #require(authoring.population.review?.events)
      try #require(votes.count == 1)
      let reviewed = try await library.recordRevision()
      try #require(authoring.population.fixedRounds == 0)
      for (rounds, label) in [(0, "Unscored"), (1, "Fixed scoring")] {
        authoring.population.fixedRounds = rounds
        for size in [CGSize(width: 1100, height: 720), CGSize(width: 1440, height: 940)] {
          try await inspect(authoring: authoring, size: size, scoring: label)
          #expect(authoring.population.selectedID == generation && authoring.population.members == members)
          #expect(authoring.population.review?.events == votes && authoring.population.rounds.count == 1)
          #expect(try await library.recordRevision() == reviewed)
          #expect(try await library.drawings().entries.map(\.reference) == retained,
            "Generating, judging and resizing a population must leave Saved Drawings unchanged.")
        }
      }
      _ = await authoring.shutdown(); await owner.shutdown()
    } catch {
      _ = await authoring.shutdown(); await owner.shutdown()
      throw error
    }
  }

  @Test("The Booth camera panel exposes preview, capture and recovery actions without starting a real camera")
  func cameraPanelLayout() async throws {
    _ = NSApplication.shared
    let owner = PortraitStudioModel(library: DrawingFirstTestStorage.library())
    let host = NSHostingController(rootView: PortraitStudioBoothCamera(
      camera: owner, savingCapture: false, needsRecovery: false,
      selectionChanged: {}, startPreview: {}, capture: {})
      .padding(16)
      .frame(width: 640, height: 600).background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 640, height: 600),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentViewController = host
    window.appearance = NSAppearance(named: .aqua); window.orderFront(nil)
    do {
      try await settle(host.view)
      let bitmap = try #require(host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds))
      host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
      let image = try #require(bitmap.cgImage)
      if let directory = ProcessInfo.processInfo.environment["PORTRAIT_WORKSPACE_SNAPSHOT_DIR"] {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try PortraitImageAnalyzer.encodedImage(image).write(to:
          URL(fileURLWithPath: directory).appendingPathComponent("authoring-camera-panel-640x600.png"))
      }
      let controls = descendants(host.view).compactMap { $0 as? NSButton }.filter {
        !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 && $0.bounds.height > 0
      }
      let labels = controls.map { $0.title + " " + ($0.accessibilityLabel() ?? "") }
      // SwiftUI draws some button labels separately from its title-less native
      // NSButton. Verify rendered labels plus actual bounded native controls.
      let recognize = VNRecognizeTextRequest()
      recognize.recognitionLevel = .accurate; recognize.recognitionLanguages = ["en-US"]
      recognize.minimumTextHeight = 0.005
      try VNImageRequestHandler(cgImage: image).perform([recognize])
      let rendered = (recognize.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      let diagnostic = "native=\(labels) rendered=\(rendered)"
      print("FLOW_AUTHORING_CAMERA_LAYOUT \(diagnostic)")
      #expect(controls.count >= 3, "Camera actions must remain real native controls: \(diagnostic)")
      for title in ["Refresh cameras", "Start preview", "Capture photo"] {
        #expect((labels + rendered).contains { normalize($0).contains(normalize(title)) },
          "Camera action '\(title)' is not visibly rendered: \(diagnostic)")
      }
      for button in controls {
        #expect(host.view.bounds.insetBy(dx: -2, dy: -2).contains(button.convert(button.bounds, to: host.view)),
          "Camera control lies outside the panel: \(button.title) \(button.frame)")
      }
      #expect(!owner.cameraIsRunning && !owner.isCapturing)
      window.close(); await owner.shutdown()
    } catch { window.close(); await owner.shutdown(); throw error }
  }

  private func inspect(authoring: PortraitAuthoringModel,
    size: CGSize, scoring: String = "Unscored") async throws {
    let host = NSHostingController(rootView: PortraitAuthoringView(model: authoring)
      .padding(12)
      .frame(width: size.width, height: size.height)
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, .light))
    host.sizingOptions = []
    let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -10000, y: -10000), size: size),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    window.backgroundColor = .windowBackgroundColor
    window.contentViewController = host
    window.setContentSize(size)
    window.orderFront(nil)
    defer { window.close() }
    let framing = authoring.population.selectedID == nil
    let name = framing ? "framing" : (scoring == "Unscored" ? "gallery" : "gallery-fixed")
    if framing {
      let deadline = ContinuousClock.now.advanced(by: .seconds(10))
      while !descendants(host.view).contains(where: { $0 is PortraitPhotoRegionNSView }) && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
      }
    }
    try await settle(host.view)
    #expect(!window.isKeyWindow)
    #expect(abs(host.view.bounds.width - size.width) < 1 && abs(host.view.bounds.height - size.height) < 1)
    #expect(!authoring.isBusy && authoring.error == nil)

    let bitmap = try #require(host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds))
    host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
    let image = try #require(bitmap.cgImage)
    if let directory = ProcessInfo.processInfo.environment["PORTRAIT_WORKSPACE_SNAPSHOT_DIR"] {
      try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
      try PortraitImageAnalyzer.encodedImage(image).write(to: URL(fileURLWithPath: directory)
        .appendingPathComponent("authoring-\(name)-\(Int(size.width))x\(Int(size.height)).png"))
    }
    // Read the full frame plus overlapping bands: small native labels otherwise
    // disappear in OCR segmentation beside the large blank drawing canvas.
    let bandHeight = CGFloat(image.height) * 0.6
    let bands = [image, image.cropping(to: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: bandHeight)),
      image.cropping(to: CGRect(x: 0, y: CGFloat(image.height) - bandHeight, width: CGFloat(image.width), height: bandHeight))].compactMap { $0 }
    var rendered: [String] = []
    for band in bands {
      let recognize = VNRecognizeTextRequest()
      recognize.recognitionLevel = .accurate
      recognize.recognitionLanguages = ["en-US"]
      recognize.minimumTextHeight = 0.005
      try VNImageRequestHandler(cgImage: band).perform([recognize])
      rendered += (recognize.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }
    // Disabled native controls can be too low-contrast for OCR. A real native
    // button title is also evidence when its complete frame is in the viewport.
    let nativeLabels = descendants(host.view).compactMap { view -> String? in
      guard let button = view as? NSButton, !button.isHiddenOrHasHiddenAncestor,
        button.bounds.width > 0, button.bounds.height > 0,
        host.view.bounds.insetBy(dx: -2, dy: -2).contains(button.convert(button.bounds, to: host.view)),
        scrollingAncestors(of: button).allSatisfy({ $0.contentView.bounds.insetBy(dx: -2, dy: -2).contains(button.convert(button.bounds, to: $0.contentView)) }) else { return nil }
      return button.title.isEmpty ? button.accessibilityLabel() : button.title
    }
    let normalized = (rendered + nativeLabels).map(normalize)
    let diagnostic = "stage=\(name) size=\(size) native=\(nativeLabels) rendered=\(rendered)"
    print("STUDIO_AUTHORING_HOSTED_LAYOUT \(diagnostic)")
    for obsolete in ["Generate population", "Start a population", "Kill", "Evolve", "Try local ranking", "Step", "Flow archive", "Train A/B", "Adaptive", "Earlier sets", "Hierarchy", "Prune", "Rank", "Flow training", "Compare this set",
      "Finish pruning", "Fit portfolio", "Rank by artistic preference"] {
      #expect(!normalized.contains(normalize(obsolete)), "Obsolete control '\(obsolete)' is still visible. \(diagnostic)")
    }
    for label in ["Photos & Drawings", "Group by date"] + coreLabels(framing: framing) {
      #expect(normalized.contains { $0.contains(normalize(label)) }, "Core action '\(label)' is not visibly rendered: \(diagnostic)")
    }

    let bounds = host.view.bounds.insetBy(dx: -2, dy: -2)
    let views = descendants(host.view)
    let controls = views.compactMap { $0 as? NSControl }.filter {
      !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 && $0.bounds.height > 0 && !($0 is NSTableView)
    }
    try #require(!controls.isEmpty)
    // Archive cards and the photo list may scroll. The viewport
    // and every action outside a document must still fit the supported window.
    for control in controls where scrollingAncestors(of: control).isEmpty {
      let rect = control.convert(control.bounds, to: host.view)
      #expect(bounds.contains(rect), "Pinned \(name) control exceeds \(size): \(type(of: control)) \(rect).")
    }
    let scrolls = views.compactMap { $0 as? NSScrollView }.filter {
      !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 && $0.bounds.height > 0
    }
    for scroll in scrolls where scrollingAncestors(of: scroll).isEmpty {
      let rect = scroll.convert(scroll.bounds, to: host.view)
      #expect(bounds.contains(rect), "\(name) scroll viewport exceeds \(size): \(rect).")
    }
    if framing {
      let crop = try #require(views.first { $0 is PortraitPhotoRegionNSView })
      #expect(crop.bounds.width >= 340 && crop.bounds.height >= 280)
      #expect(bounds.contains(crop.convert(crop.bounds, to: host.view)))
    }
    let sidebar = try #require(scrolls.first { scroll in
      scroll.convert(scroll.bounds, to: host.view).maxX < size.width / 2
    })
    #expect((238...312).contains(sidebar.bounds.width), "The photo browser should stay compact at \(size).")
    let contentViewport = try #require(scrolls.first { scroll in
      scroll.convert(scroll.bounds, to: host.view).midX > size.width / 2
    })
    #expect(contentViewport.contentView.bounds.height >= 180, "The drawing panel must remain usable at \(size).")
    #expect(!views.contains { $0 is PortraitLineEditorNSView }, "Only an explicit Edit should mount the editor.")
  }

  private func coreLabels(framing: Bool) -> [String] {
    return framing
      ? ["Whole photo", "Previous", "Draw background", "Choose crop", "Draw 6 drawings"]
      : ["Choose a drawing", "Explore styles", "Review tools", "History"]
  }
  private func normalize(_ value: String) -> String {
    value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
  }
  private func settle(_ view: NSView) async throws {
    var previous: [CGRect] = [], stablePasses = 0
    for _ in 0..<20 {
      view.window?.layoutIfNeeded(); view.layoutSubtreeIfNeeded()
      view.window?.displayIfNeeded(); view.displayIfNeeded()
      let geometry = descendants(view).map { $0.convert($0.bounds, to: view) }
      stablePasses = geometry == previous ? stablePasses + 1 : 0
      if stablePasses >= 3 { return }
      previous = geometry
      try await Task.sleep(for: .milliseconds(20))
    }
    view.layoutSubtreeIfNeeded(); view.window?.displayIfNeeded(); view.displayIfNeeded()
  }
  private func descendants(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(descendants) }
  private func scrollingAncestors(of view: NSView) -> [NSScrollView] {
    var result: [NSScrollView] = [], ancestor = view.superview
    while let current = ancestor {
      if let scroll = current as? NSScrollView, let document = scroll.documentView, view.isDescendant(of: document) {
        result.append(scroll)
      }
      ancestor = current.superview
    }
    return result
  }
}
