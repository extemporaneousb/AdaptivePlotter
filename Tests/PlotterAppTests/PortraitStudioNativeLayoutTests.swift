import DrawingLibrary
@testable import PortraitArtists
import AppKit
import Foundation
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import PlotterModel
import Vision
import PlotterUI
import SwiftUI
import Testing
@testable import PlotterApp

/// Production Studio and Drawing panels hosted in owned, offscreen test windows. This
/// exercises hosted geometry and programmatic document scrolling by default.
/// Strict accessibility workflow assertions require the explicit
/// PORTRAIT_NATIVE_AX_CHECK=1 environment prerequisite; they remain pending in
/// SwiftPM hosts that cannot expose a known standalone SwiftUI AX control.
/// This is not an attended input, signed-launch, camera, motion, or ink receipt.
@Suite("Native Studio and shared Drawing panel routing", .serialized)
@MainActor
struct PortraitStudioNativeLayoutTests {
  private let sectionOrder = [
    "drawing.section.placement", "drawing.section.material",
    "drawing.section.paper", "drawing.section.run",
  ]

  @Test("production shared Drawing panel hosts placement and run geometry at three dock widths")
  func productionPanelGeometryAndSelection() async throws {
    try await runPanelChecks(requiresAX: false)
  }

  @Test("native AX shared Drawing order and Draw reachability require an AX-capable host",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_NATIVE_AX_CHECK"] == "1"))
  func productionPanelAXOrderAndReachability() async throws {
    await diagnoseKnownSwiftUIControl()
    try await runPanelChecks(requiresAX: true)
  }

  @Test("production Portrait route retains one isolated authoring with reachable photos, branches and stage controls")
  func productionPortraitWorkspace() async throws {
    try await runPortraitChecks(requiresAX: false)
  }

  @Test("native authoring navigation and explicit choices require an AX-capable host",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_NATIVE_AX_CHECK"] == "1"))
  func authoringAXInteraction() async throws {
    await diagnoseKnownSwiftUIControl()
    try await runPortraitChecks(requiresAX: true)
  }

  private func runPortraitChecks(requiresAX: Bool) async throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let owner = PortraitStudioModel(library: DrawingLibrary(directoryURL: directory.appendingPathComponent("current-library")))
    let fixture = try await DrawingWorkbenchApplicationFixture.make()
    defer { fixture.stores.remove() }
    let application = fixture.application
    let authoring = FlowAuthoringModel(library: owner.library, strokeStyle: application.drawingStrokeStyle)
    do {
      await authoring.open()
      let photo = try portraitTestImage()
      await authoring.addPhoto(data: photo, title: "Source 01")
      authoring.count = 3; await authoring.generate(refining: false)
      let anchor = try #require(authoring.roundCandidates.first)
      await authoring.browseCandidate(anchor.id)
      await authoring.generate(refining: true)
      await authoring.generate(refining: false)
      await authoring.browseCandidate(anchor.id, prune: true)
      await authoring.edit(.remove, ids: [try #require(authoring.program?.strokes.first?.id)])
      await authoring.edit(.completeTarget)
      await authoring.presentRanking(scope: .round(try #require(authoring.round?.id)), count: 2)
      await authoring.fit()
      for index in 2...18 { await authoring.addPhoto(data: photo, title: String(format: "Source %02d", index)) }
      await authoring.browseCandidate(anchor.id)
      try #require(authoring.error == nil && authoring.document?.sources.count == 18)
      try #require(authoring.document?.rounds.count == 3)
      #expect(authoring.document?.purpose == .artist && authoring.directory.path.hasPrefix(directory.path))
      let store = try #require(authoring.store)
      let renders = authoring.document?.candidates.count ?? 0
      let stages: [FlowAuthoringModel.Stage] = requiresAX ? [.explore, .history] : FlowAuthoringModel.Stage.allCases
      for size in [NSSize(width: 1000, height: 550), NSSize(width: 1280, height: 650)] {
        for stage in stages {
          authoring.stage = stage
          let revision = authoring.document?.revision, choices = authoring.document?.choices.count
          let selectedSource = authoring.selectedSource?.id, selectedCandidate = authoring.candidate?.id
          let programHash = authoring.program?.contentHash
          let generationHistory = authoring.population.rounds
          let host = NSHostingController(rootView:
            FlowAuthoringView(model: authoring, camera: owner, selectCamera: { nil })
              .background(Color(nsColor: .windowBackgroundColor))
              .environment(\.colorScheme, .light))
          host.sizingOptions = []
          let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false)
          window.isReleasedWhenClosed = false
          window.appearance = NSAppearance(named: .aqua)
          window.backgroundColor = .windowBackgroundColor
          window.contentViewController = host; window.setContentSize(size); window.orderFront(nil)
          do {
            if stage == .explore {
              let deadline = ContinuousClock.now.advanced(by: .seconds(10))
              while !views(host.view).contains(where: { $0 is PortraitPhotoRegionNSView }) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
              }
            }
            await settle(host.view)
            let name = "authoring-" + stage.rawValue.lowercased().replacingOccurrences(of: " ", with: "-")
            try captureOptionalSnapshots(host: host.view, width: Int(size.width), stage: name)
            try assertAuthoringGeometry(host: host.view, window: window, size: size, stage: stage, authoring: authoring)
            #expect(authoring.store === store)
            #expect((authoring.document?.candidates.count ?? 0) == renders)
            #expect(!owner.cameraIsRunning && !owner.isCapturing && owner.preview.frame == nil)
            #expect(authoring.document?.revision == revision && authoring.document?.choices.count == choices)
            #expect(authoring.selectedSource?.id == selectedSource && authoring.candidate?.id == selectedCandidate)
            #expect(authoring.program?.contentHash == programHash && authoring.stage == stage)
            #expect(authoring.population.rounds == generationHistory && authoring.population.selectedID == nil)
            if requiresAX {
              try await exerciseAuthoringAX(authoring, in: window, host: host.view)
              #expect((authoring.document?.candidates.count ?? 0) == renders)
            } else {
              let scrollers = views(host.view).compactMap { $0 as? NSScrollView }.filter {
                !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 && $0.bounds.height > 0
              }
              for scroll in scrollers { try await assertReachableDocument(scroll, host: host.view) }
              #expect(authoring.document?.revision == revision && authoring.document?.choices.count == choices,
                "Scrolling photo, branch and drawing documents must not create feedback or navigation records.")
              #expect(authoring.selectedSource?.id == selectedSource && authoring.candidate?.id == selectedCandidate)
              #expect(authoring.document?.candidates.count ?? 0 == renders)
              try captureOptionalSnapshots(host: host.view, width: Int(size.width), stage: name + "-scrolled")
              if stage == .fit || stage == .explore {
                let observation = try renderedAuthoringLabels(host.view)
                let visible = observation.labels.map(normalizeAuthoringLabel)
                let actions = stage == .fit ? ["Crop & draw", "Results", "Activate"] : ["Generate population", "Draw background"]
                for title in actions {
                  #expect(visible.contains { $0.contains(normalizeAuthoringLabel(title)) },
                    "\(stage.rawValue) controls must remain reachable after scrolling at \(size): \(visible). OCR modes: \(observation.diagnostic)")
                }
              }
            }
            window.close()
          } catch { window.close(); throw error }
        }
      }
      _ = await authoring.shutdown(); await owner.shutdown(); await application.shutdown()
    } catch { _ = await authoring.shutdown(); await owner.shutdown(); await application.shutdown(); throw error }
  }

  private func assertAuthoringGeometry(host: NSView, window: NSWindow, size: NSSize, stage: FlowAuthoringModel.Stage, authoring: FlowAuthoringModel) throws {
    #expect(!window.isKeyWindow)
    #expect(abs(host.bounds.width - size.width) < 2 && abs(host.bounds.height - size.height) < 2)
    let bounds = host.bounds.insetBy(dx: -2, dy: -2)
    let all = views(host)
    let scrolls = all.compactMap { $0 as? NSScrollView }.filter {
      !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 && $0.bounds.height > 0
    }
    let sidebar = scrolls.filter { $0.convert($0.bounds, to: host).maxX < size.width / 2 }
    #expect(sidebar.count == 1, "Photos and their exploration branches must share one tree viewport.")
    for scroll in scrolls {
      let rect = scroll.convert(scroll.bounds, to: host)
      #expect(bounds.contains(rect), "Embedded \(stage.rawValue) viewport is clipped at \(size): \(rect)")
      let document = try #require(scroll.documentView)
      #expect(document.bounds.width <= scroll.contentView.bounds.width + 2,
        "Embedded \(stage.rawValue) document unexpectedly overflows horizontally: \(document.bounds), \(scroll.contentView.bounds)")
    }
    let branchScroll = try #require(sidebar.min { a, b in
      window.convertToScreen(a.convert(a.bounds, to: nil)).minY
        < window.convertToScreen(b.convert(b.bounds, to: nil)).minY
    })
    // Framing targets the original photo. History reveals its chosen drawing.
    if stage == .history {
      try assertVisibleBranchRow(branchScroll.contentView, host: host, size: size, stage: stage)
    }
    if stage == .explore {
      let crop = try #require(all.first { $0 is PortraitPhotoRegionNSView })
      #expect(crop.bounds.width >= 340 && crop.bounds.height >= 180)
      #expect(bounds.contains(crop.convert(crop.bounds, to: host)))
    }
    let controls = all.compactMap { $0 as? NSControl }.filter {
      !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 && $0.bounds.height > 0 && !($0 is NSTableView)
    }
    #expect(!controls.isEmpty)
    for control in controls {
      let rect = control.convert(control.bounds, to: host)
      if documentScrolls(of: control).isEmpty {
        #expect(bounds.contains(rect), "Embedded pinned control is clipped: \(rect) in \(host.bounds)")
      } else {
        #expect(rect.minX >= bounds.minX && rect.maxX <= bounds.maxX,
          "Embedded document control overflows horizontally: \(rect) in \(host.bounds)")
      }
    }
    // Stage controls at larger sizes are covered by the bounded-workspace suite.
    // Keep the production minimum-size labels and unique inactive-fit status.
    guard size.width == 1000 || stage == .fit else { return }
    let observation = try renderedAuthoringLabels(host)
    let labels = observation.labels.map(normalizeAuthoringLabel)
    var required = ["Drawing", "Capture Photo", "Photos & Drawings"]
    if stage != .explore { required += ["Crop & draw", "Earlier sets", "Prune", "Rank", "Flow training"] }
    switch stage {
    case .explore: required += ["Start a population", "Whole photo", "Previous", "Draw background"]
    case .history: required += ["Compare this set"]
    case .prune: required += ["Finish pruning", "Original"]
    case .rank: required += ["Rank by artistic preference", "Next pair"]
    case .fit: required += ["Fit portfolio"]
    }
    for title in required {
      #expect(labels.contains { $0.contains(normalizeAuthoringLabel(title)) },
        "Embedded \(stage.rawValue) core control '\(title)' is not visible at \(size): \(labels). OCR modes: \(observation.diagnostic)")
    }
    if stage == .fit {
      #expect(authoring.activeCheckpoint == nil)
      #expect(labels.contains { $0.contains(normalizeAuthoringLabel("No active checkpoint")) },
        "The exact inactive checkpoint status must be visible at \(size): \(labels). OCR modes: \(observation.diagnostic)")
    }
  }

  private func assertVisibleBranchRow(_ clip: NSClipView, host: NSView, size: NSSize, stage: FlowAuthoringModel.Stage) throws {
    // Rich SwiftUI plain-button rows need not have NSButton backing views.
    // Inspect only the real branch viewport so a photo-row label cannot satisfy
    // the drawing-row contract, while strict action semantics remain in AX tests.
    // Cache the composited host first: caching the clip alone leaves its inherited
    // background transparent, making black heading glyphs invisible to OCR.
    let hostBitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: hostBitmap)
    let hostImage = try #require(hostBitmap.cgImage)
    let clipFrame = clip.convert(clip.bounds, to: host)
    let scaleX = CGFloat(hostImage.width) / host.bounds.width
    let scaleY = CGFloat(hostImage.height) / host.bounds.height
    let top = host.isFlipped ? clipFrame.minY - host.bounds.minY : host.bounds.maxY - clipFrame.maxY
    let pixels = CGRect(x: (clipFrame.minX - host.bounds.minX) * scaleX, y: top * scaleY,
      width: clipFrame.width * scaleX, height: clipFrame.height * scaleY)
    let image = try #require(hostImage.cropping(to: pixels))
    let bitmap = NSBitmapImageRep(cgImage: image)
    if let path = ProcessInfo.processInfo.environment["PORTRAIT_NATIVE_LAYOUT_SNAPSHOT_DIR"], path.hasPrefix("/") {
      let name = stage.rawValue.lowercased().replacingOccurrences(of: " ", with: "-")
      let url = URL(fileURLWithPath: path).appendingPathComponent("studio-\(Int(size.width))-authoring-\(name)-branches.png")
      try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }
    let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]; request.minimumTextHeight = 0.005
    try VNImageRequestHandler(cgImage: image).perform([request])
    let rows = (request.results ?? []).compactMap { observation -> (String, CGRect)? in
      guard let text = observation.topCandidates(1).first?.string else { return nil }
      return (normalizeAuthoringLabel(text), observation.boundingBox)
    }
    let labels = rows.map(\.0)
    for text in ["Drawing 1", "1 removed target"] {
      #expect(labels.contains { $0.contains(normalizeAuthoringLabel(text)) },
        "Branch viewport must show its heading and complete first drawing at \(size): \(labels)")
    }
    let title = try #require(rows.first { $0.0 == "drawing1" }?.1)
    let subtitle = try #require(rows.first { $0.0.contains("1removedtarget") }?.1)
    let center = title.union(subtitle).midY * clip.bounds.height
    // The 76pt thumbnail plus 5pt padding on each side defines the actual 86pt
    // row. Allow 2pt for optical glyph bounds versus the text-layout center.
    #expect(center - 43 >= -2 && center + 43 <= clip.bounds.height + 2,
      "The complete 86pt drawing row must fit the tree viewport: center=\(center), height=\(clip.bounds.height)")
  }

  private func assertReachableDocument(_ scroll: NSScrollView, host: NSView) async throws {
    let document = try #require(scroll.documentView), clip = scroll.contentView
    guard document.bounds.height > clip.bounds.height + 2 else { return }
    // Selecting the original photo can already have scrolled to the final row.
    let initialTail = document.isFlipped ? document.bounds.maxY - 1 : document.bounds.minY + 1
    if clip.bounds.minY <= initialTail && clip.bounds.maxY >= initialTail {
      let start = document.isFlipped ? document.bounds.minY : document.bounds.maxY - clip.bounds.height
      document.scrollToVisible(NSRect(x: document.bounds.minX, y: start, width: clip.bounds.width, height: clip.bounds.height))
      scroll.reflectScrolledClipView(clip); await settle(host)
    }
    let before = clip.bounds.origin
    var reachedStableEnd = false
    // LazyVStack replaces estimated heights when the final rows materialize.
    // Follow the current end until it settles; never treat a stale first extent
    // as proof that the actual final photo or drawing is unreachable.
    for _ in 0..<6 {
      let height = document.bounds.height
      let end = document.isFlipped ? max(0, document.bounds.maxY - clip.bounds.height) : document.bounds.minY
      document.scrollToVisible(NSRect(x: document.bounds.minX, y: end,
        width: clip.bounds.width, height: clip.bounds.height))
      scroll.reflectScrolledClipView(clip); await settle(host)
      let tail = document.isFlipped ? document.bounds.maxY - 1 : document.bounds.minY + 1
      if abs(document.bounds.height - height) < 1 && clip.bounds.minY <= tail && clip.bounds.maxY >= tail {
        reachedStableEnd = true; break
      }
    }
    #expect(clip.bounds.origin != before, "An overflowing authoring document must allow navigation to its end.")
    #expect(reachedStableEnd,
      "The final photo, branch or drawing must be reachable after bounded layout settling: document=\(document.bounds), visible=\(clip.bounds)")
  }

  private func documentScrolls(of view: NSView) -> [NSScrollView] {
    var found: [NSScrollView] = [], current = view.superview
    while let parent = current {
      if let scroll = parent as? NSScrollView, let document = scroll.documentView, view.isDescendant(of: document) { found.append(scroll) }
      current = parent.superview
    }
    return found
  }

  private func renderedAuthoringLabels(_ host: NSView) throws -> (labels: [String], diagnostic: String) {
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let image = try #require(bitmap.cgImage)
    // The two fixed Vision modes segment small native captions differently.
    // Both inspect the same original pixels; exact text assertions remain below.
    var labels: [String] = [], modes: [String] = []
    for (name, level) in [("accurate", VNRequestTextRecognitionLevel.accurate), ("fast", .fast)] {
      let request = VNRecognizeTextRequest(); request.recognitionLevel = level
      request.recognitionLanguages = ["en-US"]; request.minimumTextHeight = 0.005
      request.usesLanguageCorrection = true
      request.customWords = ["checkpoint", "No active checkpoint", "Fit portfolio", "Flow Edge"]
      try VNImageRequestHandler(cgImage: image).perform([request])
      let candidates = (request.results ?? []).flatMap { $0.topCandidates(5).map(\.string) }
      labels += candidates
      modes.append("\(name): \(candidates)")
    }
    labels += views(host).compactMap { view -> String? in
      guard let button = view as? NSButton, !button.isHiddenOrHasHiddenAncestor,
        host.bounds.insetBy(dx: -2, dy: -2).contains(button.convert(button.bounds, to: host)),
        documentScrolls(of: button).allSatisfy({ $0.contentView.bounds.insetBy(dx: -2, dy: -2).contains(button.convert(button.bounds, to: $0.contentView)) }) else { return nil }
      return button.title.isEmpty ? button.accessibilityLabel() : button.title
    }
    return (labels, modes.joined(separator: "\n"))
  }

  private func normalizeAuthoringLabel(_ value: String) -> String {
    value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
  }

  private func exerciseAuthoringAX(_ authoring: FlowAuthoringModel, in window: NSWindow, host: NSView) async throws {
    _ = try requiredElement("flowAuthoring.workspace", in: window)
    // SwiftUI can expose the workspace's inherited identifier on these header
    // buttons. Their exact accessible action label is the native fallback.
    for (id, title) in [("flowAuthoring.openCamera", "Capture Photo")] {
      _ = try #require(descendants(window).first { element in
        element.accessibilityIdentifier() == id || (element.accessibilityRole() == .button
          && [element.accessibilityLabel(), (element as? NSButton)?.title].compactMap { $0 }
            .contains { normalizeAuthoringLabel($0) == normalizeAuthoringLabel(title) })
      }, "Missing native header action: \(title).")
    }
    #expect(!descendants(window).contains {
      ["portrait.style", "portrait.adjustmentInspector", "portrait.exploration.next", "flowAuthoring.broad", "flowAuthoring.refine"]
        .contains($0.accessibilityIdentifier() ?? "")
    })
    if authoring.stage == .explore {
      for id in ["population.crop.previous", "population.crop.background", "population.history", "population.generate"] {
        let control = try requiredElement(id, in: window)
        reveal(control, in: window); await settle(host)
        #expect(control.isAccessibilityEnabled() && window.frame.contains(control.accessibilityFrame()))
      }
      #expect(authoring.population.selectedID == nil && authoring.population.rounds.isEmpty)
      return
    }
    try #require(authoring.stage == .history)
    let originalChoices = authoring.document?.choices.count ?? 0
    let candidate = try #require(authoring.roundCandidates.first)
    let browse = try requiredElement("flowAuthoring.tile." + String(candidate.slot), in: window)
    reveal(browse, in: window); await settle(host)
    #expect(browse.accessibilityPerformPress())
    let browseDeadline = ContinuousClock.now.advanced(by: .seconds(3))
    while authoring.stage != .prune && ContinuousClock.now < browseDeadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(authoring.stage == .prune && authoring.candidate?.id == candidate.id)
    #expect(authoring.document?.choices.count == originalChoices, "Opening a drawing must not cast a preference vote.")
    authoring.stage = .history; await settle(host)
  }

  private func runPanelChecks(requiresAX: Bool) async throws {
    _ = NSApplication.shared
    let fixture = try await DrawingWorkbenchApplicationFixture.make()
    defer { fixture.stores.remove() }
    let application = fixture.application
    do {
      let first = try portraitPersistenceCandidate(seed: 801)
      let second = try portraitPersistenceCandidate(seed: 802)
      let firstValue = try await application.receivedDrawings.sketches.retain(drawingTestValue(program: first.program), reason: "save")
      let secondValue = try await application.receivedDrawings.sketches.retain(drawingTestValue(program: second.program), reason: "save")
      let firstRef = try #require(firstValue.reference), secondRef = try #require(secondValue.reference)
      #expect(application.drawingMaterials.createNominal(name: "Native layout nominal material", widthMM: 1.2) == nil)
      // Only the synthetic draft owner is touched. No Draw or movement request
      // is submitted, and the view's application-startup task is never mounted.
      let selectionProjection = application.plotterUIProjection(
        selectedItemID: application.testCurrentLearningPathItemID,
        manualDraft: ManualMotionDraft(), includesLearningPath: true,
        pendingDrawingProgram: first.program)
      let selectionRequest = try #require(selectionProjection.semantic.request(
        matching: .drawingDraft(.selectProgram(first.program))))
      let selectionOutcome = await application.submitPlotterUIRequest(selectionRequest)
      try #require(selectionOutcome == .accepted(requestID: selectionRequest.id),
        "Synthetic draft selection was refused: \(selectionOutcome).")
      for width in [300, 390, 600] {
        try await application.receivedDrawings.sketches.select(firstRef)
        try await inspectPanel(application: application, width: width, alternateSelection: secondRef, requiresAX: requiresAX)
      }
      await application.shutdown()
    } catch {
      await application.shutdown()
      throw error
    }
  }

  private func inspectPanel(application: PlotterApplicationRuntime, width: Int, alternateSelection: DrawingRef, requiresAX: Bool) async throws {
    let drawingPreview = try #require(application.drawingStudioPresentation.drawingPreview)
    #expect(drawingPreview.plane.geometry(in: CGSize(width: width - 24, height: 160)) != nil)
    let panel = PlotterApplicationRuntimeView(application: application).panelContent(.drawing)
    let host = NSHostingController(rootView: panel
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, .light))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: CGFloat(width), height: 700),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    window.backgroundColor = .windowBackgroundColor
    window.contentViewController = host
    window.setContentSize(NSSize(width: width, height: 700))
    // Ordering the owned offscreen window materializes native accessibility;
    // neither making a key window nor activating an application is necessary.
    window.orderFront(nil)
    defer { window.close() }
    await settle(host.view)
    try assertHostedGeometry(host: host.view, window: window, width: width)
    try captureOptionalSnapshots(host: host.view, width: width, stage: "initial")
    if requiresAX {
      _ = NSAccessibility.unignoredChildrenForOnlyChild(from: host.view)
      try assertSectionOrder(in: window, width: width)
      try assertControlsFitHorizontally(in: window, width: width)
    }

    try await application.receivedDrawings.sketches.select(alternateSelection)
    await settle(host.view)
    #expect(application.receivedDrawings.sketches.selected?.reference == alternateSelection)
    #expect(application.drawingStudioPresentation.drawingPreview == drawingPreview,
      "Browsing a saved Studio drawing must not substitute the Drawing panel's program or plan.")
    try assertHostedGeometry(host: host.view, window: window, width: width)
    try captureOptionalSnapshots(host: host.view, width: width, stage: "selected")
    let outerScroll = try #require(views(host.view).compactMap { $0 as? NSScrollView }.first)
    let pinnedPreview = try pinnedPreviewPixels(host: host.view, controls: outerScroll)
    guard requiresAX else {
      let document = try #require(outerScroll.documentView)
      let before = outerScroll.contentView.bounds.origin
      let bottomY = document.isFlipped ? max(0, document.bounds.maxY - outerScroll.contentView.bounds.height) : document.bounds.minY
      document.scrollToVisible(NSRect(x: document.bounds.minX, y: bottomY,
        width: outerScroll.contentView.bounds.width, height: outerScroll.contentView.bounds.height))
      outerScroll.reflectScrolledClipView(outerScroll.contentView)
      await settle(host.view)
      if document.bounds.height > outerScroll.contentView.bounds.height + 2 {
        #expect(outerScroll.contentView.bounds.origin != before,
          "An overflowing Drawing document must allow vertical scrolling at \(width) pt.")
      } else {
        #expect(outerScroll.contentView.bounds.origin == before,
          "A complete Drawing panel should stay visible without scrolling at \(width) pt.")
      }
      #expect(try pinnedPreviewPixels(host: host.view, controls: outerScroll) == pinnedPreview,
        "The production drawing preview must remain fixed while the Drawing controls scroll.")
      try captureOptionalSnapshots(host: host.view, width: width, stage: "scrolled")
      // This proves document geometry and conditional scrolling; the opt-in
      // AX test additionally identifies Draw and checks its visible frame.
      return
    }
    try assertSectionOrder(in: window, width: width)
    let preview = try requiredElement("drawing.previewSection", in: window)
    #expect(descendants(window).filter { $0.accessibilityIdentifier() == "drawing.previewSection" }.count == 1)
    #expect(containingScrollViews(preview, in: window).isEmpty,
      "The sole Drawing preview must be outside the control scroller.")
    let previewFrame = preview.accessibilityFrame()
    #expect(window.frame.contains(previewFrame))

    // The material and run owners are generic; Portrait authoring and its
    // former rating/training sections do not belong to this scroll document.
    _ = try requiredElement("drawing.material.apply", in: window)
    try assertControlsFitHorizontally(in: window, width: width)

    let draw = try requiredElement("drawing.draw", in: window)
    let scrolls = containingScrollViews(draw, in: window)
    #expect(!scrolls.isEmpty, "Draw must remain inside the real panel scroll view.")
    let before = scrolls.map { $0.contentView.bounds.origin }
    let requiredScrolling = scrolls.contains { scroll in
      let clip = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil))
      return (scroll.documentView?.bounds.height ?? 0) > scroll.contentView.bounds.height + 2
        && !clip.insetBy(dx: -2, dy: -2).contains(draw.accessibilityFrame())
    }
    reveal(draw, in: window)
    await settle(host.view)
    #expect(preview.accessibilityFrame() == previewFrame)
    #expect(try pinnedPreviewPixels(host: host.view, controls: outerScroll) == pinnedPreview)
    let frame = draw.accessibilityFrame()
    #expect(frame.width > 0 && frame.height > 0)
    for scroll in scrolls {
      let clip = window.convertToScreen(scroll.contentView.convert(scroll.contentView.bounds, to: nil)).insetBy(dx: -2, dy: -2)
      #expect(clip.contains(frame), "Draw is clipped after scrolling at \(width) pt: target=\(frame), clip=\(clip).")
    }
    if requiredScrolling {
      #expect(zip(before, scrolls).contains { $0.0 != $0.1.contentView.bounds.origin },
        "An initially clipped Draw action must be reachable by scrolling at \(width) pt.")
    }
    let run = try requiredElement("drawing.section.run", in: window)
    #expect(descendants(run).contains { $0.accessibilityIdentifier() == "drawing.draw" },
      "Draw must belong to the final run section.")
    // Never press Draw: disabled and enabled controls have identical geometry
    // requirements, while their admission authority remains separately tested.
  }

  private func assertHostedGeometry(host: NSView, window: NSWindow, width: Int) throws {
    #expect(abs(host.bounds.width - CGFloat(width)) <= 1)
    #expect(abs(host.bounds.height - 700) <= 1)
    #expect(!window.isKeyWindow, "The owned layout probe must not become the key window.")
    let nativeViews = views(host)
    let outerScroll = try #require(nativeViews.compactMap { $0 as? NSScrollView }.first)
    let clip = outerScroll.contentView
    let document = try #require(outerScroll.documentView)
    #expect(clip.bounds.width > 0 && clip.bounds.width <= CGFloat(width) + 1)
    #expect(clip.bounds.height > 0 && clip.bounds.height <= 701)
    #expect(document.bounds.width <= clip.bounds.width + 2,
      "Production Drawing unexpectedly overflows horizontally at \(width) pt: document=\(document.bounds), clip=\(clip.bounds).")
    #expect(document.bounds.height > 0,
      "The Drawing document must have a nonempty layout.")
    let controls = nativeViews.compactMap { $0 as? NSControl }.filter {
      !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 && $0.bounds.height > 0
    }
    #expect(!controls.isEmpty, "Production panel must host real native controls.")
    for control in controls {
      #expect(control.bounds.width <= clip.bounds.width + 2,
        "Native \(String(reflecting: type(of: control))) exceeds panel width \(width): \(control.bounds).")
      if !control.isDescendant(of: document) {
        #expect(host.bounds.insetBy(dx: -2, dy: -2).contains(control.convert(control.bounds, to: host)),
          "A pinned Drawing preview control must remain inside its viewport.")
        continue
      }
      let rect = control.convert(control.bounds, to: document)
      #expect(rect.minX >= document.bounds.minX - 2 && rect.maxX <= document.bounds.maxX + 2,
        "Native control extends beyond the hosted document at \(width) pt: \(rect).")
      if document.bounds.height <= clip.bounds.height + 2 {
        let viewportRect = control.convert(control.bounds, to: clip)
        #expect(clip.bounds.insetBy(dx: -2, dy: -2).contains(viewportRect),
          "A compact Drawing panel control is outside the visible viewport at \(width) pt: \(viewportRect).")
      }
    }
  }

  private func pinnedPreviewPixels(host: NSView, controls: NSScrollView) throws -> Data {
    let controlsFrame = controls.convert(controls.bounds, to: host)
    let top = host.isFlipped ? host.bounds.minY : controlsFrame.maxY
    let height = host.isFlipped ? controlsFrame.minY - host.bounds.minY
      : host.bounds.maxY - controlsFrame.maxY
    try #require(height > 40, "The actual production panel must retain a visible preview above its scroller.")
    let rect = CGRect(x: host.bounds.minX, y: top, width: host.bounds.width, height: height)
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: rect))
    host.cacheDisplay(in: rect, to: bitmap)
    return try #require(bitmap.representation(using: .png, properties: [:]))
  }

  private func assertSectionOrder(in window: NSWindow, width: Int) throws {
    let all = descendants(window)
    var indices: [Int] = []
    var frames: [CGRect] = []
    for identifier in sectionOrder {
      let matches = all.enumerated().filter { $0.element.accessibilityIdentifier() == identifier }
      #expect(matches.count == 1, "Expected one accessible \(identifier) at \(width) pt; found \(matches.count). IDs: \(all.compactMap { $0.accessibilityIdentifier() }.joined(separator: ", ")).")
      let match = try #require(matches.first)
      indices.append(match.offset)
      frames.append(match.element.accessibilityFrame())
    }
    #expect(zip(indices, indices.dropFirst()).allSatisfy { $0 < $1 }, "Native accessibility reading order differs from Drawing workflow at \(width) pt: \(indices).")
    #expect(frames.allSatisfy { $0.width > 0 && $0.height > 0 }, "Section frame is empty at \(width) pt: \(frames).")
    // Screen coordinates increase upwards; successive vertical sections must
    // appear below their predecessors even when outside the current viewport.
    #expect(zip(frames, frames.dropFirst()).allSatisfy { $0.minY >= $1.maxY - 3 },
      "Drawing sections overlap or reverse visual order at \(width) pt: \(frames).")
  }

  private func assertControlsFitHorizontally(in window: NSWindow, width: Int) throws {
    let actionRoles: Set<NSAccessibility.Role> = [.button, .popUpButton, .textField, .slider, .checkBox, .radioButton, .comboBox]
    let controls = descendants(window).filter { element in
      guard let role = element.accessibilityRole() else { return false }
      return actionRoles.contains(role)
    }
    #expect(!controls.isEmpty)
    for control in controls {
      let frame = control.accessibilityFrame()
      guard frame.width > 0, frame.height > 0 else { continue }
      let identifier = control.accessibilityIdentifier() ?? control.accessibilityLabel() ?? "unidentified control"
      let scrolls = containingScrollViews(control, in: window)
      for scroll in scrolls {
        // Thumbnail galleries may intentionally scroll horizontally. Each
        // complete action must nevertheless fit within its containing clip.
        #expect(frame.width <= scroll.contentView.bounds.width + 2,
          "\(identifier) exceeds the available horizontal action width at \(width) pt: \(frame.width) > \(scroll.contentView.bounds.width).")
      }
      // Outside deliberately horizontal galleries, screen X must fit the
      // panel's viewport even when the control is vertically offscreen.
      let hasHorizontalGallery = scrolls.contains { scroll in
        (scroll.documentView?.bounds.width ?? 0) > scroll.contentView.bounds.width + 2
      }
      if !hasHorizontalGallery {
        let panel = window.convertToScreen(window.contentView!.bounds)
        #expect(frame.minX >= panel.minX - 2 && frame.maxX <= panel.maxX + 2,
          "\(identifier) is horizontally clipped at \(width) pt: target=\(frame), panel=\(panel).")
      }
    }
  }

  private func requiredElement(_ identifier: String, in window: NSWindow) throws -> any NSAccessibilityProtocol {
    try #require(descendants(window).first { $0.accessibilityIdentifier() == identifier }, "Missing native accessibility element: \(identifier).")
  }

  private func descendants(_ root: any NSAccessibilityProtocol) -> [any NSAccessibilityProtocol] {
    var result: [any NSAccessibilityProtocol] = [], pending: [any NSAccessibilityProtocol] = [root]
    var visited: Set<ObjectIdentifier> = []
    while let element = pending.popLast(), result.count < 8192 {
      guard visited.insert(ObjectIdentifier(element)).inserted else { continue }
      result.append(element)
      let children = (element.accessibilityChildren() ?? []).compactMap { $0 as? any NSAccessibilityProtocol }
      pending.append(contentsOf: children.reversed())
    }
    if let window = root as? NSWindow, !result.contains(where: { $0.accessibilityIdentifier() != nil }),
      let content = window.contentView {
      let direct = descendants(content)
      if direct.contains(where: { $0.accessibilityIdentifier() != nil }) {
        return [window] + direct
      }
      let unignored = NSAccessibility.unignoredChildrenForOnlyChild(from: content)
        .compactMap { $0 as? any NSAccessibilityProtocol }
      let resolved = unignored.flatMap(descendants)
      if resolved.contains(where: { $0.accessibilityIdentifier() != nil }) {
        return [window] + resolved
      }
    }
    return result
  }

  private func diagnoseKnownSwiftUIControl() async {
    let identifier = "native-layout.sanity.button"
    let content = VStack {
      Text("Known SwiftUI accessibility control")
      Button("Sanity button") { }.accessibilityIdentifier(identifier)
    }.padding(12)
    let host = NSHostingController(rootView: content
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, .light))
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 160),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .aqua)
    window.backgroundColor = .windowBackgroundColor
    window.contentViewController = host
    window.setContentSize(NSSize(width: 300, height: 160))
    window.orderFront(nil)
    defer { window.close() }
    await settle(host.view)
    _ = NSAccessibility.unignoredChildrenForOnlyChild(from: host.view)
    let before = descendants(window)
    print("Studio AX known-control before finishLaunching: found=\(before.contains { $0.accessibilityIdentifier() == identifier }) finishedLaunching=\(NSRunningApplication.current.isFinishedLaunching) active=\(NSApp.isActive) key=\(window.isKeyWindow) roles=\(before.map { String(describing: $0.accessibilityRole()) }.joined(separator: ","))")
    // SwiftPM constructs NSApplication without necessarily completing AppKit's
    // normal process-local initialization. Completing it is not activation,
    // ordering a key window, or sending an event to another application.
    if !NSRunningApplication.current.isFinishedLaunching {
      NSApplication.shared.finishLaunching()
      await settle(host.view)
    }
    _ = NSAccessibility.unignoredChildrenForOnlyChild(from: host.view)
    let after = descendants(window)
    print("Studio AX known-control after finishLaunching: found=\(after.contains { $0.accessibilityIdentifier() == identifier }) finishedLaunching=\(NSRunningApplication.current.isFinishedLaunching) active=\(NSApp.isActive) key=\(window.isKeyWindow) identifiers=\(after.compactMap { $0.accessibilityIdentifier() }.joined(separator: ","))")
    // This independent probe diagnoses the host. It never skips or converts
    // any missing Studio section/control into a successful assertion.
  }

  private func captureOptionalSnapshots(host: NSView, width: Int, stage: String) throws {
    guard let path = ProcessInfo.processInfo.environment["PORTRAIT_NATIVE_LAYOUT_SNAPSHOT_DIR"],
      path.hasPrefix("/") else { return }
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    func capture(_ view: NSView, name: String) throws {
      view.layoutSubtreeIfNeeded()
      let bounds = view.bounds
      guard bounds.width > 0, bounds.height > 0, bounds.width * bounds.height <= 20_000_000 else {
        print("Studio native bitmap unavailable: \(name), bounds=\(bounds)"); return
      }
      guard let bitmap = view.bitmapImageRepForCachingDisplay(in: bounds) else {
        print("Studio native bitmap allocation unavailable: \(name), bounds=\(bounds)"); return
      }
      view.cacheDisplay(in: bounds, to: bitmap)
      guard let bytes = bitmap.representation(using: .png, properties: [:]) else {
        print("Studio native bitmap encoding unavailable: \(name)"); return
      }
      let url = directory.appendingPathComponent(name)
      try bytes.write(to: url, options: .atomic)
      print("Studio native bitmap saved: \(url.path), bounds=\(bounds), pixels=\(bitmap.pixelsWide)x\(bitmap.pixelsHigh)")
    }
    try capture(host, name: "studio-\(width)-\(stage)-viewport.png")
    if let outerScroll = views(host).compactMap({ $0 as? NSScrollView }).first,
      let document = outerScroll.documentView {
      try capture(document, name: "studio-\(width)-\(stage)-document.png")
    }
  }

  private func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }

  private func containingScrollViews(_ target: any NSAccessibilityProtocol, in window: NSWindow) -> [NSScrollView] {
    guard let root = window.contentView else { return [] }
    let scrolls = views(root).compactMap { $0 as? NSScrollView }.filter { scroll in
      guard let document = scroll.documentView else { return false }
      return descendants(document).contains {
        ObjectIdentifier($0) == ObjectIdentifier(target)
          || (target.accessibilityIdentifier() != nil && $0.accessibilityIdentifier() == target.accessibilityIdentifier())
      }
    }
    return Array(scrolls.reversed())
  }

  private func reveal(_ target: any NSAccessibilityProtocol, in window: NSWindow) {
    for scroll in containingScrollViews(target, in: window) {
      guard let document = scroll.documentView else { continue }
      let rect = document.convert(window.convertFromScreen(target.accessibilityFrame()), from: nil)
      document.scrollToVisible(rect.insetBy(dx: -4, dy: -4))
      scroll.reflectScrolledClipView(scroll.contentView)
      window.contentView?.layoutSubtreeIfNeeded()
    }
    window.displayIfNeeded()
  }

  private func settle(_ view: NSView) async {
    var previous: [CGRect] = [], stablePasses = 0
    for _ in 0..<20 {
      view.window?.layoutIfNeeded(); view.layoutSubtreeIfNeeded()
      view.window?.displayIfNeeded(); view.displayIfNeeded()
      let geometry = views(view).map { $0.convert($0.bounds, to: view) }
      stablePasses = geometry == previous ? stablePasses + 1 : 0
      if stablePasses >= 3 { return }
      previous = geometry
      try? await Task.sleep(for: .milliseconds(20))
    }
    view.layoutSubtreeIfNeeded(); view.window?.displayIfNeeded(); view.displayIfNeeded()
  }
}
