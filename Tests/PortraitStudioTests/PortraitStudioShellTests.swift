import AppKit
import DrawingLibrary
import Foundation
import Observation
import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import PlotterRuntime
import PlotterModel
import PlotterTestSupport
import SwiftUI
import Testing
@testable import PortraitStudio

@Suite("Portrait Studio shell and photo region", .serialized)
@MainActor
struct PortraitStudioShellTests {
  @Test("Legacy bookmarks restore to the three Studio destinations")
  func routeCompatibility() {
    var route = DrawingLibraryRoute()
    #expect(PortraitStudioDestination.restored("", route: route, hasSavedRoute: false) == .booth)
    #expect(PortraitStudioDestination.restored("", route: route, hasSavedRoute: true) == .photos)
    route.workspace = .drawingStudio
    #expect(PortraitStudioDestination.restored("", route: route, hasSavedRoute: true) == .drawing)
    #expect(PortraitStudioDestination.restored("booth", route: route, hasSavedRoute: true) == .booth)
  }

  @Test("Native photo region excludes letterboxing and supports new, moved and resized selections")
  func nativeRegionGestures() throws {
    _ = NSApplication.shared
    let view = PortraitPhotoRegionNSView(frame: CGRect(x: 0, y: 0, width: 600, height: 400))
    view.image = NSImage(size: CGSize(width: 400, height: 200))
    let fit = PortraitPhotoRegionGeometry.imageRect(image: try #require(view.image).size, viewport: view.bounds.size)
    #expect(fit == CGRect(x: 0, y: 50, width: 600, height: 300))
    var changes = 0
    view.changed = { _ in changes += 1 }
    try drag(view, from: CGPoint(x: 120, y: 110), to: CGPoint(x: 420, y: 290))
    var region = try #require(view.region)
    #expect(abs(region.x - 0.2) < 0.001 && abs(region.y - 0.2) < 0.001)
    #expect(abs(region.width - 0.5) < 0.001 && abs(region.height - 0.6) < 0.001)
    try drag(view, from: CGPoint(x: 200, y: 150), to: CGPoint(x: 260, y: 180))
    region = try #require(view.region)
    #expect(abs(region.x - 0.3) < 0.001 && abs(region.y - 0.3) < 0.001)
    #expect(abs(region.width - 0.5) < 0.001 && abs(region.height - 0.6) < 0.001)
    let bottomRight = PortraitPhotoRegionGeometry.display(region, in: fit)
    try drag(view, from: CGPoint(x: bottomRight.maxX, y: bottomRight.maxY), to: CGPoint(x: 540, y: 320))
    region = try #require(view.region)
    #expect(abs(region.width - 0.6) < 0.001 && abs(region.height - 0.6) < 0.001)
    let count = changes
    try drag(view, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 70, y: 100))
    #expect(changes == count, "A gesture starting in a letterbox cannot create a crop.")
    view.selectionOnly = true
    try drag(view, from: CGPoint(x: 200, y: 150), to: CGPoint(x: 300, y: 200))
    #expect(changes == count, "Selection-only inspection never changes the source region.")
    view.selectionOnly = false; view.region = .init(x: 0, y: 0, width: 1, height: 1)
    try drag(view, from: CGPoint(x: fit.maxX, y: fit.maxY), to: CGPoint(x: 540, y: 320))
    let wholeResize = try #require(view.region)
    #expect(abs(wholeResize.width - 0.9) < 0.001 && abs(wholeResize.height - 0.9) < 0.001,
      "Whole-photo handles remain draggable at the exact image boundary.")
    let portrait = PortraitPhotoRegionGeometry.imageRect(image: CGSize(width: 200, height: 400), viewport: CGSize(width: 600, height: 400))
    #expect(portrait == CGRect(x: 200, y: 0, width: 200, height: 400))
  }

  @Test("Photo-only route cannot send a hidden previously loaded drawing")
  func hiddenSelectionGate() async throws {
    let directory = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let owner = PortraitStudioModel(library: library)
    let model = PortraitAuthoringModel(directory: directory, library: library)
    await model.open(); await model.addPhoto(data: FlowAuthoringFixture.image(1), title: "Photo A")
    let prior = try await owner.sketches.retain(DrawingEditFixture.value(), reason: "prior selection")
    let reference = try #require(prior.reference)
    try await owner.sketches.select(reference)
    await model.addPhoto(data: FlowAuthoringFixture.image(2), title: "Photo 29")
    let b = try #require(model.currentPhotoRef)
    try #require(owner.sketches.selected?.reference == reference)
    var navigation = DrawingLibraryRoute(); navigation.selectPhoto(b)
    let shell = PortraitStudioAuthoringWindow(authoring: model, acquisition: owner, library: library,
      delegate: PortraitStudioApplicationDelegate(), route: Binding(get: { navigation }, set: { navigation = $0 }))
    #expect(!shell.canSendToPlotter)
    navigation.workspace = .drawingStudio
    #expect(!shell.canSendToPlotter, "Entering Drawing cannot enable a drawing absent from the current route.")
    _ = await model.shutdown(); await owner.shutdown(); await library.closeLibrary()
  }

  @Test("Preparing the File menu and importing photos leave archive recovery dormant")
  func fileCommandsAreLazy() {
    var opens = 0
    let actions = PortraitStudioFileActions(canImport: true, canExport: true, openArchive: { opens += 1 },
      importPhotos: { _ in }, export: {})
    actions.importPhotos(true)
    actions.export()
    #expect(opens == 0)
    actions.openArchive?()
    #expect(opens == 1)
  }

  @Test("AX-capable host: a photo opens directly into framing, a selection drives variations and the saved revision owns Send",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_NATIVE_AX_CHECK"] == "1"))
  func productionShellControls() async throws {
    _ = NSApplication.shared
    HostedAccessibility.enable()
    let directory = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let owner = PortraitStudioModel(library: library)
    let model = PortraitAuthoringModel(directory: directory, library: library)
    // A cold window must load a library-only photo without pre-opening the model.
    let bytes = try PopulationAuditionTests.source()
    let imported = try PortraitDrawingImages.photo(data: bytes, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: Date())
    try await library.commitRecords([], closure: .init(photo: imported))
    let photo = imported.reference
    #expect(model.currentPhotoRef == nil && model.sourceData == nil)
    #expect(try await library.drawings(in: .photo(photo)).entries.isEmpty)
    // Exercise the window's real AppStorage route. A closure-only Binding in
    // this host has no view owning its state, so it never invalidates the pane.
    let scope = library.directoryURL.standardizedFileURL.resolvingSymlinksInPath().path
    let routeKey = "PortraitStudio.libraryRoute.v1." + scope
    let destinationKey = "PortraitStudio.destination.v1." + scope
    var initialRoute = DrawingLibraryRoute()
    initialRoute.selectPhoto(photo)
    UserDefaults.standard.set(initialRoute.encoded, forKey: routeKey)
    defer {
      UserDefaults.standard.removeObject(forKey: routeKey)
      UserDefaults.standard.removeObject(forKey: destinationKey)
    }
    func selectedDrawing() -> DrawingRef? {
      DrawingLibraryRoute.restored(UserDefaults.standard.data(forKey: routeKey) ?? Data()).drawing
    }
    let delegate = PortraitStudioApplicationDelegate(); delegate.destinationRoot = directory.appendingPathComponent("fake-destination")
    var deliveries: [URL] = []
    delegate.openDestination = { deliveries.append($0) }
    let transport = DrawingToolsTransport()
    let shell = PortraitStudioAuthoringWindow(authoring: model, acquisition: owner, library: library,
      delegate: delegate, codexTransport: transport)
    // Exercise the production countdown in an offscreen, active SwiftUI scene.
    let host = NSHostingController(rootView: shell.frame(width: 1280, height: 850)
      .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light)
      .environment(\.scenePhase, .active))
    host.sizingOptions = []
    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 1280, height: 850),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua)
    window.contentViewController = host; window.setContentSize(NSSize(width: 1280, height: 850)); window.orderFront(nil)
    defer { window.orderOut(nil); window.contentViewController = nil; window.close() }
    try #require(await wait { self.button("portraitStudio.destination.photos", in: window) != nil }, "\(diagnostic(window))")
    let actions = HostedAccessibility.tree(window).filter { $0.accessibilityRole() == .button }
    #expect(!actions.contains { $0.accessibilityIdentifier() == "portraitStudio.send" })
    for id in ["booth", "photos", "drawing"] { #expect(button("portraitStudio.destination." + id, in: window) != nil) }
    try press("portraitStudio.destination.drawing", in: window)
    try #require(await wait {
      self.button("population.generate", in: window)?.isAccessibilityEnabled() == true
        && self.views(host.view).contains { ($0 as? PortraitPhotoRegionNSView)?.image != nil }
    }, "The restored original must have pixels before Draw is available. \(diagnostic(window))")
    #expect(model.sourceData == bytes && model.currentPhotoRef == photo)
    #expect(try await library.drawings(in: .photo(photo)).entries.isEmpty)
    #expect(!owner.cameraIsRunning && !owner.isCapturing && owner.selectedDeviceID == nil)
    #expect(model.population.rounds.isEmpty)
    try snapshot(host.view, name: "studio-production-crop.png")
    for (action, close) in [
      ("drawing.codex.author", "drawing.codex.cancel"),
      ("population.artists", "population.artist.cancel")
    ] {
      try press(action, in: window)
      try #require(await wait {
        guard let sheet = window.attachedSheet else { return false }
        return self.button(close, in: sheet)?.isAccessibilityEnabled() == true
      }, "Unable to use \(action). \(diagnostic(window.attachedSheet ?? window))")
      let sheet = try #require(window.attachedSheet)
      if action == "drawing.codex.author" {
        try #require(await wait { self.button("drawing.codex.generate", in: sheet)?.isAccessibilityEnabled() == false })
      } else {
        try #require(await wait(timeout: .seconds(60)) { self.button("population.artist.example.0", in: sheet) != nil })
        try press("population.artist.example.0", in: sheet)
        try #require(await wait { self.button("population.artist.use", in: sheet)?.isAccessibilityEnabled() == true })
      }
      try snapshot(try #require(sheet.contentView), name: "studio-\(action).png")
      try press(close, in: sheet)
      try #require(await wait {
        window.attachedSheet == nil && !model.population.guidePresented
          && self.button(action, in: window)?.isAccessibilityEnabled() == true
      })
    }
    #expect(await transport.requests.isEmpty && model.population.rounds.isEmpty)
    #expect(try await library.drawings(in: .photo(photo)).entries.isEmpty)
    #expect(button("drawing.library.stroke.author", in: window) == nil)
    try await submittedAgent(in: window)
    #expect(await transport.requests.count == 1)
    #expect(try await library.drawings(in: .photo(photo)).entries.isEmpty)
    try press("population.artists", in: window)
    try #require(await wait {
      guard let sheet = window.attachedSheet else { return false }
      return self.button("population.artist.example.2", in: sheet)?.isAccessibilityEnabled() == true
    })
    let guide = try #require(window.attachedSheet)
    try press("population.artist.example.2", in: guide)
    try #require(await wait { self.button("population.artist.use", in: guide)?.isAccessibilityEnabled() == true })
    try press("population.artist.use", in: guide)
    try #require(await wait {
      window.attachedSheet == nil && !model.population.guidePresented && !model.isBusy
        && self.button("population.variations", in: window)?.isAccessibilityEnabled() == true
    })
    #expect(model.population.current?.search.selectedArtist == .flow)
    try press("population.crop", in: window)
    try #require(await wait { self.button("population.generate", in: window)?.isAccessibilityEnabled() == true })
    try press("population.generate", in: window)
    try #require(await wait(timeout: .seconds(60)) {
      !model.isBusy && self.button("population.select.0", in: window) != nil
    }, "\(model.error ?? diagnostic(window))")
    let first = try #require(model.population.selectedID)
    let members = model.population.members
    try #require(members.count == 6)
    #expect(model.population.review?.events.isEmpty == true)
    #expect(button("population.evolve", in: window) == nil)
    #expect(button("portraitStudio.send", in: window) == nil)
    #expect(button("population.variations", in: window)?.isAccessibilityEnabled() == false)
    try press("population.select.0", in: window)
    try #require(await wait { self.button("population.variations", in: window)?.isAccessibilityEnabled() == true })
    try snapshot(host.view, name: "studio-production-shell.png")
    try press("population.crop", in: window)
    try #require(await wait { self.button("population.return", in: window) != nil })
    try press("population.return", in: window)
    try #require(await wait { self.button("population.variations", in: window)?.isAccessibilityEnabled() == true })
    try press("population.variations", in: window)
    try #require(await wait(timeout: .seconds(30)) {
      !model.isBusy && self.button("population.previousSet", in: window) != nil
    }, "\(model.error ?? diagnostic(window))")
    #expect(model.population.gallery.panel.allSatisfy { $0.parents == [members[0].id] })
    try snapshot(host.view, name: "studio-production-variations.png")
    try press("population.previousSet", in: window)
    try #require(await wait {
      !model.isBusy && model.population.selectedID == first
        && self.button("population.variations", in: window)?.isAccessibilityEnabled() == true
    })
    #expect(try await library.drawings(in: .photo(photo)).entries.isEmpty)
    try press("population.reviewTools", in: window)
    try #require(await wait { self.button("population.evolve", in: window)?.isAccessibilityEnabled() == true })
    try press("population.compare", in: window)
    try #require(await wait { self.button("population.preferA", in: window)?.isAccessibilityEnabled() == true })
    try snapshot(host.view, name: "studio-production-pair.png")
    #expect(button("population.previousPair", in: window)?.isAccessibilityEnabled() == false)
    try #require(await wait(timeout: .seconds(25)) {
      self.button("population.previousPair", in: window)?.isAccessibilityEnabled() == true
        && self.button("population.preferA", in: window)?.isAccessibilityEnabled() == true
    })
    #expect(model.population.review?.events.isEmpty == true && model.population.selectedID == first)
    try press("population.previousPair", in: window)
    try #require(await wait {
      self.button("population.previousPair", in: window)?.isAccessibilityEnabled() == false
        && self.button("population.preferA", in: window)?.isAccessibilityEnabled() == true
    })
    try press("population.preferA", in: window)
    try #require(await wait { !model.isBusy && model.population.review?.events.last?.vote == .preferFirst })
    #expect(model.population.review?.killed.isEmpty == true)
    try press("population.allDrawings", in: window)
    try #require(await wait { self.button("population.reject.2", in: window)?.isAccessibilityEnabled() == true })
    try press("population.reject.2", in: window)
    try #require(await wait {
      !model.isBusy && model.population.review?.labels[members[2].id] == .reject
        && self.button("population.evolve", in: window)?.isAccessibilityEnabled() == true
    })
    try #require(await wait {
      self.button("population.reject.2", in: window) == nil &&
        self.button("population.removed", in: window)?.isAccessibilityEnabled() == true
    })
    #expect(model.population.gallery.panel == members.filter { $0.id != members[2].id })
    try snapshot(host.view, name: "studio-production-judged.png")
    try press("population.removed", in: window)
    let undo = "population.undo." + members[2].id.uuidString
    try #require(await wait { self.button(undo, in: window)?.isAccessibilityEnabled() == true })
    try snapshot(host.view, name: "studio-production-removed.png")
    try press(undo, in: window)
    try #require(await wait {
      !model.isBusy && self.button("population.reject.2", in: window)?.isAccessibilityEnabled() == true
    })
    #expect(model.population.gallery.panel == members && model.population.selectedID == first)
    try press("population.reject.2", in: window)
    try #require(await wait {
      !model.isBusy && self.button("population.reject.2", in: window) == nil &&
        self.button("population.evolve", in: window)?.isAccessibilityEnabled() == true
    })
    try press("population.evolve", in: window)
    let didEvolve = await wait(timeout: .seconds(60)) {
      !model.isBusy && model.population.current?.summary.previous == first
        && self.button("population.pause", in: window)?.isAccessibilityEnabled() == true
        && self.button("population.save.0", in: window)?.isAccessibilityEnabled() == true
    }
    try #require(didEvolve, "\(model.error ?? diagnostic(window))")
    try press("population.pause", in: window)
    try #require(await wait {
      self.button("population.evolve", in: window)?.isAccessibilityEnabled() == true
        && self.button("population.save.0", in: window)?.isAccessibilityEnabled() == true
    })
    let updated = model.population.members
    let child = try #require(updated.first)
    #expect(child.id != members[0].id && !child.parents.isEmpty)
    #expect(!child.parents.contains(members[2].id))
    #expect(updated.dropFirst().map(\.id) == members.dropFirst().map(\.id))
    let recorded = model.population.review?.events.count
    #expect(recorded == 0)
    let retained = try await library.drawings(in: .photo(photo)).entries.count
    #expect(retained == 0)
    #expect(model.population.gallery.panel.count == 6)
    #expect(model.population.gallery.removed == [members[2]])
    #expect(button("population.reject.2", in: window) == nil)
    try snapshot(host.view, name: "studio-production-evolved.png")
    try press("population.step", in: window)
    try #require(await wait(timeout: .seconds(60)) {
      !model.isBusy && self.button("population.resample", in: window)?.isAccessibilityEnabled() == true
    }, "\(model.error ?? diagnostic(window))")
    let beforeSample = model.population.gallery.panel
    let generation = model.population.selectedID
    try press("population.resample", in: window)
    try #require(await wait {
      model.population.gallery.panel != beforeSample &&
        self.button("population.save.0", in: window)?.isAccessibilityEnabled() == true
    })
    #expect(model.population.selectedID == generation)
    #expect(model.population.review?.events.isEmpty == true)
    #expect(!model.population.gallery.panel.contains(members[2]))
    try snapshot(host.view, name: "studio-production-resampled.png")
    try press("population.save.0", in: window)
    let savedReady = await wait(timeout: .seconds(20)) {
      selectedDrawing() != nil && owner.sketches.selected?.reference == selectedDrawing()
        && self.button("portraitStudio.send", in: window)?.isAccessibilityEnabled() == true
    }
    if !savedReady {
      try snapshot(host.view, name: "studio-save-failure.png")
      let voted = model.population.review?.savedDrawing(for: child.id) != nil
      let routed = selectedDrawing() != nil
      let loaded = owner.sketches.selected?.reference == selectedDrawing()
      Issue.record("Save failed, recorded \(voted), routed \(routed), loaded \(loaded), \(model.error ?? diagnostic(window))")
      return
    }
    let expected = try #require(selectedDrawing())
    let saved = try #require(model.population.review?.events.last)
    #expect(saved.vote == .save && saved.targets == [child.id] && saved.drawing == expected)
    #expect(try await library.drawing(expected).program.strokes.count == child.lines.count)
    try snapshot(host.view, name: "studio-production-retained.png")
    try press("portraitStudio.send", in: window)
    try #require(await wait { deliveries.count == 1 })
    let delivery = try JSONDecoder().decode(DrawingDestinationDelivery.self, from: Data(contentsOf: try #require(deliveries.first)))
    #expect(delivery.request == .prepare(expected))
    #expect(delegate.documentError == nil)
    // The test delegate records a local request without opening a receiver.
    window.contentViewController = nil
    _ = await model.shutdown(); await owner.shutdown(); await library.closeLibrary()
  }

  @Test("AX-capable host: confirm style trials, compare, then kill a card without stopping the next birth",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_NATIVE_AX_CHECK"] == "1"))
  func auditionPlayback() async throws {
    _ = NSApplication.shared
    HostedAccessibility.enable()
    let directory = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let owner = PortraitStudioModel(library: library)
    let model = PortraitAuthoringModel(directory: directory, library: library)
    await model.open()
    let photo = try ProcessInfo.processInfo.environment["PORTRAIT_AUDITION_PHOTO"].map {
      try Data(contentsOf: URL(fileURLWithPath: $0))
    } ?? PopulationAuditionTests.source()
    await model.addPhoto(data: photo, title: "Audition")
    let state = model.population
    state.study = .audition
    state.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 414)
    let start = try #require(state.current, "\(model.error ?? "Missing start")")
    let host = NSHostingController(rootView: PortraitAuthoringView(model: model)
      .frame(width: 1440, height: 940).environment(\.scenePhase, .active)
      .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 1440, height: 940),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua)
    window.contentViewController = host; window.orderFront(nil)
    defer { state.pause(); window.orderOut(nil); window.contentViewController = nil; window.close() }
    try #require(await wait { self.button("population.reviewTools", in: window) != nil })
    try press("population.reviewTools", in: window)
    try #require(await wait { self.button("population.keepPanel", in: window)?.isAccessibilityEnabled() == true })
    try snapshot(host.view, name: "studio-production-audition.png")
    let count = state.gallery.panel.count
    try press("population.keepPanel", in: window)
    try #require(await wait(timeout: .seconds(25)) { !model.isBusy && state.review?.events.count == count })
    #expect(state.selectedID == start.summary.id && !state.playing)
    try press("population.compare", in: window)
    try #require(await wait { self.button("population.preferB", in: window)?.isAccessibilityEnabled() == true })
    try press("population.preferB", in: window)
    try #require(await wait { !model.isBusy && state.review?.events.last?.vote == .preferSecond })
    try press("population.allDrawings", in: window)
    try #require(await wait { self.button("population.evolve", in: window)?.isAccessibilityEnabled() == true })
    let identifiers = HostedAccessibility.tree(window).map { $0.accessibilityIdentifier() }
    #expect(identifiers.contains("population.fixedScoring"))
    #expect(identifiers.contains("population.fixedRounds"))
    #expect(!identifiers.contains("population.fitness"))
    #expect(state.selectedID == start.summary.id && !state.playing)
    state.seconds = 6
    try press("population.evolve", in: window)
    try #require(await wait(timeout: .seconds(90)) { state.runStep == 1 && state.playing && !model.isBusy },
      "\(model.error ?? diagnostic(window))")
    let clock = state.clockID
    let victim = try #require(state.gallery.panel.first)
    let ref = state.members.firstIndex { $0.id == victim.id }.map(String.init) ?? victim.id.uuidString
    try press("population.reject." + ref, in: window)
    try #require(await wait(timeout: .seconds(25)) { state.review?.killed.contains(victim.id) == true && !model.isBusy })
    #expect(state.playing && clock == state.clockID && !state.gallery.panel.contains(victim))
    #expect(state.gallery.panel.count == count)
    try #require(await wait(timeout: .seconds(90)) { state.runStep >= 2 && state.playing && !model.isBusy },
      "\(model.error ?? diagnostic(window))")
    try snapshot(host.view, name: "studio-production-running.png")
    try press("population.pause", in: window)
    #expect(state.review?.killed.contains(victim.id) == true)
    window.contentViewController = nil
    _ = await model.shutdown(); await owner.shutdown(); await library.closeLibrary()
  }

  @Test("AX-capable host: the latest Booth crop transfers without rendering and survives generation and restoration",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_NATIVE_AX_CHECK"] == "1"))
  func latestBoothCropTransfersToPopulation() async throws {
    _ = NSApplication.shared
    HostedAccessibility.enable()
    let directory = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let owner = PortraitStudioModel(library: library)
    let model = PortraitAuthoringModel(directory: directory, library: library)
    await model.open(); await model.addPhoto(data: FlowAuthoringFixture.image(4), title: "Region fixture")
    let photo = try #require(model.currentPhotoRef)
    let original = try await library.recordRevision()
    var opened = false
    let host = NSHostingController(rootView: PortraitStudioBooth(model: model, camera: owner, openDrawing: { opened = true })
      .frame(width: 1200, height: 800).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 1200, height: 800),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua); window.contentViewController = host; window.orderFront(nil)
    defer { window.orderOut(nil); window.contentViewController = nil; window.close() }
    try #require(await wait { self.views(host.view).contains { $0 is PortraitPhotoRegionNSView } })
    let canvas = try #require(views(host.view).compactMap { $0 as? PortraitPhotoRegionNSView }.first)
    let fit = PortraitPhotoRegionGeometry.imageRect(image: try #require(canvas.image).size, viewport: canvas.bounds.size)
    func point(_ x: Double, _ y: Double) -> CGPoint { .init(x: fit.minX + x * fit.width, y: fit.minY + y * fit.height) }
    try drag(canvas, from: point(0.2, 0.2), to: point(0.7, 0.7))
    let first = try #require(canvas.region)
    try drag(canvas, from: point(0.05, 0.05), to: point(0.95, 0.9))
    let newer = try #require(canvas.region)
    #expect(newer != first && model.population.options.manualRegion == newer)
    #expect(try await library.recordRevision() == original)
    #expect(model.population.rounds.isEmpty)
    try snapshot(host.view, name: "studio-booth-manual-crop.png")
    try press("portraitStudio.drawPhoto", in: window)
    try #require(await wait { opened })
    #expect(model.population.options.manualRegion == newer && model.population.rounds.isEmpty)
    window.contentViewController = nil
    await model.generatePopulation(seed: 40)
    let generated = try #require(model.population.rounds.first)
    #expect(generated.options.manualRegion == newer)
    model.newPopulation()
    #expect(model.population.selectedID == nil && model.population.options.manualRegion == newer)
    let restored = await model.openPopulation(generated.id, photo: photo)
    #expect(restored && model.population.options.manualRegion == newer && model.population.review?.events.isEmpty == true)
    _ = await model.shutdown(); await owner.shutdown(); await library.closeLibrary()
  }

  @Test("AX-capable host: production Booth reuses its fake camera across captures and releases it on tab leave",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_NATIVE_AX_CHECK"] == "1"))
  func nativeCameraLifecycle() async throws {
    _ = NSApplication.shared
    HostedAccessibility.enable()
    let directory = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory), driver = StudioShellCameraDriver()
    let owner = PortraitStudioModel(camera: CameraCapture(driver: driver), library: library, photoAcquirer: StudioShellPhotoAcquirer())
    let model = PortraitAuthoringModel(directory: directory, library: library)
    await model.open()
    var navigation = DrawingLibraryRoute()
    let delegate = PortraitStudioApplicationDelegate(); delegate.destinationRoot = directory.appendingPathComponent("fake-destination")
    let host = NSHostingController(rootView: PortraitStudioAuthoringWindow(authoring: model, acquisition: owner, library: library,
      delegate: delegate, route: Binding(get: { navigation }, set: { navigation = $0 }), showsCaptureLight: false).frame(width: 1280, height: 850).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 1280, height: 850), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua); window.contentViewController = host; window.orderFront(nil)
    defer { window.orderOut(nil); window.contentViewController = nil; window.close() }
    try #require(await wait { self.button("portraitStudio.destination.booth", in: window) != nil })
    try press("portraitStudio.destination.booth", in: window)
    try #require(await wait { self.button("portraitStudio.livePreview", in: window) != nil })
    #expect(!owner.cameraIsRunning && owner.selectedDeviceID == nil)
    try press("portraitStudio.livePreview", in: window)
    try #require(await wait { !owner.devices.isEmpty })
    #expect(await driver.starts == 0 && owner.selectedDeviceID == owner.devices.first?.id)
    try #require(await wait { self.button("portraitStudio.startPreview", in: window)?.isAccessibilityEnabled() == true })
    try press("portraitStudio.startPreview", in: window)
    try #require(await wait { owner.cameraIsRunning && owner.preview.frame != nil })
    for count in 1...2 {
      let previous = model.currentPhotoRef
      if count == 1 { try sendKey(window, keyCode: 49, characters: " ") }
      else { try press("portraitStudio.capture", in: window) }
      try #require(await wait {
        model.currentPhotoRef != nil && model.currentPhotoRef != previous && !owner.isCapturing && !model.isBusy
      })
      #expect(try await library.photos().entries.count == count)
      #expect(navigation.photo == model.currentPhotoRef && owner.cameraIsRunning)
      #expect(button("portraitStudio.capture", in: window) != nil, "The live Booth must stay mounted after adopting a still.")
    }
    #expect(await driver.starts == 1)
    try press("portraitStudio.destination.photos", in: window)
    try #require(await wait { !owner.cameraIsRunning && owner.preview.frame == nil && !owner.screenIlluminationActive })
    window.contentViewController = nil
    _ = await model.shutdown(); await owner.shutdown(); await library.closeLibrary()
  }

  @Test("AX-capable host: date disclosure leaves the selected generation and its votes in evolution history",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_NATIVE_AX_CHECK"] == "1"))
  func generationDisclosureAndRestoration() async throws {
    _ = NSApplication.shared
    HostedAccessibility.enable()
    let directory = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let owner = PortraitStudioModel(library: library)
    let model = PortraitAuthoringModel(directory: directory, library: library)
    await model.open(); await model.addPhoto(data: FlowAuthoringFixture.image(7), title: "Generation tree")
    await model.generatePopulation(seed: 7)
    let parent = try #require(model.population.selectedID)
    await model.judgePopulation(.reject, targets: [try #require(model.population.members.first?.id)])
    let review = try #require(model.population.review)
    await model.generatePopulation(evolving: true, seed: 8)
    let child = try #require(model.population.selectedID)
    try #require(child != parent)
    let rounds = model.population.rounds
    let photo = try #require(model.currentPhotoRef)
    let date = try #require(try await library.photoEntries([photo]).first?.sortDate)
    let day = Calendar.current.startOfDay(for: date)
    let suite = UUID().uuidString
    let settings = try #require(UserDefaults(suiteName: suite))
    defer { settings.removePersistentDomain(forName: suite) }
    let host = NSHostingController(rootView: PortraitAuthoringView(model: model)
      .defaultAppStorage(settings)
      .frame(width: 1280, height: 850).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 1280, height: 850),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua)
    window.contentViewController = host; window.orderFront(nil)
    defer { window.orderOut(nil); window.contentViewController = nil; window.close() }
    let photoID = "studioNavigator.photo." + photo.issuer.uuidString + "." + photo.revision.uuidString + "." + photo.digest.description
    let disclosure = "studioNavigator.day." + String(Int(day.timeIntervalSince1970))
    try #require(await wait { self.button(photoID, in: window) != nil }, "\(diagnostic(window))")
    #expect(HostedAccessibility.tree(window).contains { $0.accessibilityIdentifier() == "population.history" })
    try press(disclosure, in: window)
    try #require(await wait { self.button(photoID, in: window) == nil })
    #expect(model.population.selectedID == child)
    try snapshot(host.view, name: "studio-date-collapsed.png")
    try press(disclosure, in: window)
    try #require(await wait { self.button(photoID, in: window) != nil })
    #expect(button("studioNavigator.population." + parent.uuidString, in: window) == nil)
    #expect(button("studioNavigator.population." + child.uuidString, in: window) == nil)
    try snapshot(host.view, name: "studio-date-expanded.png")
    try press("studioNavigator.collapseAll", in: window)
    try #require(await wait { self.button(photoID, in: window) == nil })
    try #require(await model.openPopulation(parent, photo: photo))
    #expect(model.population.review?.events == review.events)
    try #require(await model.openPopulation(child, photo: photo))
    #expect(model.population.rounds == rounds && model.population.review?.events.isEmpty == true)
    #expect(button(photoID, in: window) == nil)
    try press("studioNavigator.expandAll", in: window)
    try #require(await wait { self.button(photoID, in: window) != nil })
    try press("population.crop", in: window)
    try #require(await wait { self.button("population.generate", in: window) != nil })
    #expect(model.population.editingCrop && model.population.selectedID == child && model.population.rounds == rounds)
    try press("population.return", in: window)
    try #require(await wait { self.button("population.crop", in: window) != nil })
    #expect(!model.population.editingCrop && model.population.selectedID == child)
    window.contentViewController = nil
    _ = await model.shutdown(); await owner.shutdown(); await library.closeLibrary()
  }

  @Test("A saved drawing supports select, delete, undo and redo in the common editor")
  func generatedPruningWindowDispatch() async throws {
    _ = NSApplication.shared
    let directory = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    try await library.open()
    let reference = try await library.retain(DrawingEditFixture.value(), reason: "editor-test").reference
    let original = try await library.drawing(reference).program
    let collection = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel(sketches: collection)
    await browser.select(reference).value
    let editor = try #require(browser.beginEdit())
    let host = NSHostingController(rootView: DrawingMembershipEditor(model: editor, completion: {}, cancel: {})
      .frame(width: 1280, height: 850).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 1280, height: 850), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua); window.contentViewController = host; window.orderFront(nil)
    defer { window.orderOut(nil); window.contentViewController = nil; window.close() }
    try #require(await wait { self.views(host.view).compactMap { $0 as? PortraitLineEditorNSView }.first?.editingEnabled == true })
    let canvas = try #require(views(host.view).compactMap { $0 as? PortraitLineEditorNSView }.first)
    editor.tool = .lasso
    try #require(await wait { canvas.tool == .lasso })
    let hit = try clickLine(canvas, through: window)
    try #require(await wait { editor.selection == [hit] && canvas.selected == [hit] })
    try snapshot(host.view, name: "saved-drawing-selected.png")
    try sendKey(window, keyCode: 51, characters: "\u{7f}")
    try #require(await wait { !editor.isBusy && editor.removed == [hit] && canvas.editingEnabled && canvas.removed == [hit] })
    try snapshot(host.view, name: "saved-drawing-deleted.png")
    try sendKey(window, keyCode: 6, characters: "z", modifiers: .command)
    try #require(await wait { !editor.isBusy && editor.removed.isEmpty && canvas.editingEnabled && canvas.removed.isEmpty })
    try sendKey(window, keyCode: 6, characters: "z", modifiers: [.command, .shift])
    try #require(await wait { !editor.isBusy && editor.removed == [hit] && canvas.editingEnabled && canvas.removed == [hit] })
    try #require(await editor.save())
    let sent = try #require(editor.savedDrawing)
    #expect(sent.parent == .present(reference))
    #expect(sent.program.strokes == original.strokes.filter { $0.id != hit })
    #expect(sent.program.strokes.count == original.strokes.count - 1)
    window.contentViewController = nil
    browser.close()
    await collection.shutdown(); await library.closeLibrary()
  }

  @Test("Disposable historical77 editor receives owned-window pointer/key dispatch and saves an exact child",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_RETAINED77_ROOT"] != nil))
  func retained77WindowDispatch() async throws {
    _ = NSApplication.shared
    let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["PORTRAIT_RETAINED77_ROOT"]))
    try #require(root.path.hasPrefix("/tmp/portrait-studio-native-") || root.path.hasPrefix("/private/tmp/portrait-studio-native-"))
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("library"))
    var route = try JSONDecoder().decode(DrawingLibraryRoute.self, from: Data(contentsOf: root.appendingPathComponent("retained77-route.json")))
    let reference = try #require(route.drawing), original = try await library.drawing(reference)
    try #require(original.program.strokes.count == 77)
    let browser = DrawingLibraryBrowserModel(sketches: PortraitSketchCollection(library: library))
    // Use one borrowed collection for both the production view and its editor owner.
    let collection = browser.sketches
    let host = NSHostingController(rootView: DrawingLibraryBrowser(sketches: collection, close: {}, route: Binding(get: { route }, set: { route = $0 }), model: browser, embedded: true).frame(width: 1280, height: 850).background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
    let window = NSWindow(contentRect: CGRect(x: -10000, y: -10000, width: 1280, height: 850), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua); window.contentViewController = host; window.orderFront(nil)
    defer { window.orderOut(nil); window.contentViewController = nil; window.close() }
    try #require(await wait { !browser.isBusy && collection.selected?.reference == reference })
    let editor = try #require(browser.beginEdit())
    try #require(await wait { self.views(host.view).compactMap { $0 as? PortraitLineEditorNSView }.first?.editingEnabled == true })
    let canvas = try #require(views(host.view).compactMap { $0 as? PortraitLineEditorNSView }.first)
    editor.tool = .lasso
    try #require(await wait { canvas.tool == .lasso })
    let hit = try clickLine(canvas, through: window)
    try #require(await wait { editor.selection == [hit] && canvas.selected == [hit] })
    try snapshot(host.view, name: "retained77-selected.png")
    try sendKey(window, keyCode: 51, characters: "\u{7f}")
    #expect(editor.removed == [hit] && editor.remainingCount == 76)
    try sendKey(window, keyCode: 6, characters: "z", modifiers: .command)
    #expect(editor.removed.isEmpty && editor.remainingCount == 77)
    try sendKey(window, keyCode: 6, characters: "z", modifiers: [.command, .shift])
    #expect(editor.removed == [hit] && editor.remainingCount == 76)
    try #require(await wait { canvas.removed == [hit] })
    try snapshot(host.view, name: "retained77-deleted.png")
    try #require(await editor.save())
    let child = try #require(editor.savedDrawing)
    try #require(browser.finishEdit(editor))
    #expect(child.parent == .present(reference) && child.program.strokes == original.program.strokes.filter { $0.id != hit })
    #expect(try await library.drawing(reference).program.strokes.count == 77)
    await browser.select(child.reference).value
    let reopened = try #require(browser.beginEdit()); await reopened.load()
    #expect(reopened.base.reference == child.reference && reopened.remainingCount == 76)
    #expect(reopened.base.program == child.program && reopened.original?.program == child.program)
    #expect(reopened.removed.isEmpty, "A new draft starts from the saved76-stroke child; it does not reapply the parent's removal mask.")
    browser.dismissEditor(); browser.close(); window.contentViewController = nil
    await collection.shutdown(); await library.closeLibrary()
  }

  private func clickLine(_ canvas: PortraitLineEditorNSView, through window: NSWindow) throws -> StrokeID {
    let artwork = try #require(canvas.model?.canvasArtwork)
    let geometry = PortraitLineSelectionGeometry(artwork: artwork, size: canvas.bounds.size)
    let point = try #require(geometry.lines.first?.points.first)
    let id = try #require(geometry.hit(point, excluding: []))
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try #require(NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      window.sendEvent(event)
    }
    return id
  }
  private func sendKey(_ window: NSWindow, keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags = []) throws {
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
    if modifiers.contains(.command) || characters == " " { try #require(window.performKeyEquivalent(with: event), "The owned window must route its shortcut; first responder: \(String(describing: window.firstResponder)).") }
    else { window.sendEvent(event) }
  }
  private func snapshot(_ view: NSView, name: String) throws {
    guard let directory = ProcessInfo.processInfo.environment["PORTRAIT_WORKSPACE_SNAPSHOT_DIR"] else { return }
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    view.layoutSubtreeIfNeeded(); view.displayIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
  }

  private func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }

  private func drag(_ view: NSView, from start: CGPoint, to end: CGPoint) throws {
    func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
      try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
    view.mouseDown(with: try event(.leftMouseDown, start))
    view.mouseDragged(with: try event(.leftMouseDragged, end))
    view.mouseUp(with: try event(.leftMouseUp, end))
  }
  private func diagnostic(_ window: NSWindow) -> String {
    let children = HostedAccessibility.tree(window).prefix(40).map { item in
      "\(type(of: item.object)) \(item.accessibilityRole()?.rawValue ?? "-") \(item.accessibilityIdentifier() ?? "-")"
    }
    return children.joined(separator: ", ")
  }
  private func submittedAgent(in window: NSWindow) async throws {
    try press("drawing.codex.author", in: window)
    try #require(await wait {
      guard let sheet = window.attachedSheet else { return false }
      return HostedAccessibility.tree(sheet).contains { $0.accessibilityIdentifier() == "drawing.codex.transmission" }
    })
    let draft = try #require(window.attachedSheet)
    let consent = try #require(HostedAccessibility.tree(draft).first { $0.accessibilityIdentifier() == "drawing.codex.transmission" })
    try #require(consent.accessibilityPerformPress())
    try #require(await wait { self.button("drawing.codex.generate", in: draft)?.isAccessibilityEnabled() == true })
    try press("drawing.codex.generate", in: draft)
    for id in ["drawing.agent.hide", "drawing.codex.cancel"] {
      try #require(await wait {
        window.attachedSheet == nil && self.button("drawing.agent.review", in: window)?.isAccessibilityEnabled() == true
      }, "Missing background result. \(diagnostic(window))")
      try press("drawing.agent.review", in: window)
      try #require(await wait {
        guard let sheet = window.attachedSheet else { return false }
        return self.button("drawing.codex.save", in: sheet)?.isAccessibilityEnabled() == true
      })
      let review = try #require(window.attachedSheet)
      try snapshot(try #require(review.contentView), name: "studio-agent-review.png")
      try press(id, in: review)
    }
    try #require(await wait {
      window.attachedSheet == nil && self.button("drawing.codex.author", in: window)?.isAccessibilityEnabled() == true
    })
  }

  private func button(_ id: String, in window: NSWindow) -> HostedAccessibility? {
    HostedAccessibility.tree(window).first { $0.accessibilityRole() == .button && $0.accessibilityIdentifier() == id }
  }
  private func press(_ id: String, in window: NSWindow) throws {
    let match = button(id, in: window)
    let action = try #require(match, "Missing native action \(id). \(diagnostic(window))")
    let enabled = action.isAccessibilityEnabled()
    try #require(enabled, "Disabled action \(id)")
    let pressed = action.accessibilityPerformPress()
    try #require(pressed, "Failed to press \(id)")
  }
  private func wait(timeout: Duration = .seconds(8), _ predicate: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while ContinuousClock.now < deadline {
      if predicate() { return true }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return predicate()
  }
}

private actor StudioShellCameraDriver: CameraCaptureDriver {
  private(set) var starts = 0
  private var frames: Task<Void, Never>?
  func authorizationState() async -> CameraAuthorizationState { .authorized }
  func requestAccess() async -> Bool { true }
  func discoverDevices() async -> [CameraDevice] { [.init(id: .init(rawValue: "studio-shell-fake"), name: "Studio acceptance fake camera")] }
  func start(deviceID: CameraDeviceID, maximumFramesPerSecond: Double?, eventHandler: @escaping @Sendable (CameraDriverEvent) -> Void) async throws -> CameraCaptureDriverStartResult {
    starts += 1
    frames = Task {
      var stamp: UInt64 = 1
      while !Task.isCancelled {
        eventHandler(.frame(.init(width: 2, height: 2, rowBytes: 8, bytes: Data(repeating: UInt8(stamp % 255), count: 16), captureNanoseconds: stamp)))
        stamp += 1
        do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
      }
    }
    return .init(appliedMaximumFramesPerSecond: maximumFramesPerSecond)
  }
  func stop() async { let old = frames; frames = nil; old?.cancel(); await old?.value }
}
private actor StudioShellPhotoAcquirer: PortraitPhotoAcquiring {
  func acquire(_ frame: StampedFrame) async throws -> PortraitAcquiredPhoto {
    return .init(data: FlowAuthoringFixture.image(Int(frame.captureNanoseconds % 20)), sourcePixelExtent: nil)
  }
}
