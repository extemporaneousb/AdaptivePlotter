import AppKit
import DrawingLibrary
import Foundation
import PortraitCore
import PortraitArtists
@testable import PortraitLibrary
import PortraitStudioUI
import SwiftUI
import Testing
import Vision

@Suite("Photo-rooted exploration tree", .serialized)
@MainActor
struct FlowExplorationTreeTests {
  @Test("Aliases and refinements cannot assign a source-free retained drawing to an original")
  func retainedRows() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open(); model.count = 3
    await model.addPhoto(data: FlowAuthoringFixture.image(2), title: "First photo")
    let source = try #require(model.selectedSource), photo = try #require(model.currentPhotoRef)
    await model.generate(refining: false)
    let parent = try #require(model.roundCandidates.first)
    await model.exploreCandidate(parent.id)
    let child = try #require(model.roundCandidates.last)
    let store = try #require(model.store), library = try #require(model.drawingLibrary)
    let alias = try await store.addTreePhotoAlias(source)
    await model.selectSource(alias.id); await model.generate(refining: false)
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Second photo")
    let otherPhoto = try #require(model.currentPhotoRef)
    await model.generate(refining: false)
    let before = try #require(model.document)
    let entries = try await library.photoEntries([photo, otherPhoto])
    await model.browseCandidate(child.id, prune: true)
    #expect(model.currentPhotoRef == photo && model.candidate?.id == child.id && model.canEdit)
    let drawing = try #require(try await model.retainedDrawing().reference)
    let counts = try await library.drawingCountsByPhoto([photo, otherPhoto])
    let snapshot = try #require(model.document)
    #expect(snapshot.choices == before.choices && snapshot.pruneRevisions == before.pruneRevisions)
    #expect(snapshot.rankings == before.rankings && snapshot.candidates.count == before.candidates.count)
    #expect(snapshot.candidates.contains { $0.id == child.id && $0.parentCandidateID == parent.id })
    // The synthetic render lacks a Photo-to-raster mapping. Its Drawing
    // remains in the global collection, never in an inferred photo branch.
    #expect(try await library.drawings().entries.map(\.reference).contains(drawing))
    #expect(counts[photo] == 0 && counts[otherPhoto] == 0)
    let tree = FlowExplorationTree(photos: Array(entries.prefix(1)), sources: snapshot.sources, groupByDate: false,
      retainedDrawingCounts: counts)
    #expect(tree.roots.count == 2)
    #expect(tree.roots.first { $0.id == .photo(photo) }?.drawingCount == counts[photo])
    #expect(tree.rows(expanded: tree.disclosures).count == 2)
    #expect(tree.path(to: .retained(otherPhoto)) == nil)
    #expect(tree.path(to: .retained(photo)) == nil)
    #expect(model.document == snapshot, "Browsing must never cast feedback or change selection.")
    #expect(await model.shutdown())
  }

  @Test("Opening an original across photos does not vote, regenerate, or publish a cancelled selection")
  func crossPhotoNavigation() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open(); model.count = 3
    await model.addPhoto(data: FlowAuthoringFixture.image(4), title: "Photo A"); await model.generate(refining: false)
    let a = try #require(model.currentPhotoRef)
    await model.addPhoto(data: FlowAuthoringFixture.image(5), title: "Photo B"); await model.generate(refining: false)
    let b = try #require(model.currentPhotoRef)
    let before = try #require(model.document)
    var callbacks: [PhotoRef] = []
    let sidebar = PortraitAuthoringSidebar(model: model, photoSelected: { callbacks.append($0) })
    await sidebar.openPhoto(a)
    #expect(callbacks == [a] && model.currentPhotoRef == a && model.stage == .explore)
    await sidebar.openPhoto(b)
    #expect(callbacks == [a, b] && model.currentPhotoRef == b)
    #expect(model.document?.choices == before.choices && model.document?.candidates == before.candidates)
    #expect(model.document?.pruneRevisions == before.pruneRevisions && model.document?.rankings == before.rankings)
    let cancelled = Task { await sidebar.openPhoto(a) }
    cancelled.cancel(); await cancelled.value
    #expect(callbacks == [a, b], "A revoked navigation task must not publish a late Photo route.")
    let navigationIntent = model.navigationIntentRevision
    model.invalidatePhotoAcquisition()
    #expect(model.navigationIntentRevision == navigationIntent)
    #expect(await model.shutdown())
  }

  @Test("Automatic photo dates are shown once without stripping genuine custom names")
  func photoNames() {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let generated = "Photo 12 · " + date.formatted(date: .abbreviated, time: .shortened)
    #expect(PortraitPhotoDisplayName.title(generated, date: date) == "Photo 12")
    #expect(PortraitPhotoDisplayName.title("Photo 12 · beach", date: date) == "Photo 12 · beach")
    #expect(PortraitPhotoDisplayName.title("Photo · beach", date: date) == "Photo · beach")
    #expect(PortraitPhotoDisplayName.title("Anniversary · " + date.formatted(date: .abbreviated, time: .shortened), date: date).hasPrefix("Anniversary · "))
    #expect(PortraitPhotoDisplayName.title("Frame 0.8s", date: date, fallback: "Photo 2") == "Photo 2")
    #expect(PortraitPhotoDisplayName.title("Frame of mind", date: date) == "Frame of mind")
    #expect(PortraitPhotoDisplayName.title(nil, date: nil) == "Photo")
  }

  @Test("Fresh catalog photo names and explicit clears override stale source titles")
  func catalogPhotoNames() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open(); await model.addPhoto(data: FlowAuthoringFixture.image(7), title: "Previous photo title")
    let reference = try #require(model.currentPhotoRef), library = try #require(model.drawingLibrary)
    let snapshot = try #require(model.document)
    for title in [String?.some("Renamed in Photos"), nil] {
      try await library.updatePhotoMetadata(reference, patch: .init(title: .set(title)))
      let tree = FlowExplorationTree(photos: try await library.photoEntries([reference]), sources: snapshot.sources, groupByDate: false)
      guard case .photo(let photo) = try #require(tree.roots.first).value else { Issue.record("Expected a Photo root"); continue }
      #expect(photo.title == (title ?? "Photo 1"))
      #expect(model.document == snapshot, "Presentation cannot rewrite old source metadata to display a rename.")
    }
    #expect(await model.shutdown())
  }

  @Test("Date groups, retained rows and pinned shortcuts work across sidebar widths", arguments: [CGFloat(240), 310])
  func renderedTree(_ width: CGFloat) async throws {
    _ = NSApplication.shared
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open(); model.count = 3
    let data = FlowAuthoringFixture.image(4)
    await model.addPhoto(data: data, title: "Harbor")
    await model.generate(refining: false)
    let source = try #require(model.selectedSource), store = try #require(model.store)
    let frozen = try await store.sourcePhoto(source.id)
    let options = PortraitAnalysisOptions(cropToFace: true, removeBackground: false,
      manualRegion: .init(x: 0.125, y: 0.125, width: 0.75, height: 0.75))
    let round = try await store.beginRound(sourceID: source.id, recipes: [.standard], analysisOptions: options)
    let production = try await PortraitAuthoringRenderer().produce(data: data, recipe: .standard, strokeStyle: model.strokeStyle,
      nominalPenWidthMM: nil, photo: frozen, analysisOptions: options)
    let drawing = try await store.completeCandidate(roundID: round.id, slot: 0, production: production,
      previewPNG: PortraitAuthoringRenderer.preview(production.drawing.program))
    try await store.finishRound(round.id)
    await model.browseCandidate(drawing.id, prune: true)
    await model.renameCandidate(drawing.id, title: "Etching")
    let selected = try #require(try await model.retainedDrawing().reference)
    let before = try #require(model.document)
    let reference = try #require(model.currentPhotoRef), library = try #require(model.drawingLibrary)
    try #require(try await library.drawings(in: .photo(reference)).entries.map(\.reference) == [selected])
    try #require(try await library.drawingCountsByPhoto([reference])[reference] == 1)
    let date = try #require(try await library.photoEntries([reference]).first?.sortDate)
    let suite = UUID().uuidString
    let settings = try #require(UserDefaults(suiteName: suite))
    defer { settings.removePersistentDomain(forName: suite) }
    let host = NSHostingController(rootView: PortraitAuthoringSidebar(model: model,
      retainedDrawing: selected, retainedPhoto: reference, retainedSelectionValidated: true,
      retainedSelected: { _, _ in Issue.record("Disclosure must never open a drawing") })
      .defaultAppStorage(settings)
      .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .light))
    host.sizingOptions = []
    let window = NSWindow(contentRect: .init(x: -10000, y: -10000, width: width, height: 720), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .aqua)
    window.contentViewController = host; window.setContentSize(.init(width: width, height: 720)); window.orderFront(nil)
    defer { window.orderOut(nil); window.contentViewController = nil; window.close() }
    await settle(host.view)
    let scrolls = views(host.view).compactMap { $0 as? NSScrollView }
    #expect(scrolls.count == 1, "One tree must replace the two independent scroll controls.")
    let image = try screenshot(host.view, name: "tree-expanded-\(Int(width))")
    let labels = try text(image).map { $0.0.lowercased() }
    #expect(!labels.contains { $0.contains("hierarchy") || $0.contains("set 1") || $0.contains("drawing 1") })
    #expect(labels.contains { $0.contains("harbor") })
    #expect(labels.contains { $0.contains("etching") })
    let clip = try #require(scrolls.first?.contentView)
    #expect(clip.bounds.width <= width && clip.bounds.height > 500)
    try shortcut(window, characters: "\u{f702}", keyCode: 123)
    await settle(host.view)
    let collapsed = try screenshot(host.view, name: "tree-collapsed-\(Int(width))")
    let collapsedLabels = try text(collapsed).map { $0.0.lowercased() }
    let heading = date.formatted(date: .abbreviated, time: .omitted).lowercased()
    #expect(collapsedLabels.filter { $0.contains(heading) }.count == 1)
    #expect(!collapsedLabels.contains { $0.contains("harbor") || $0.contains("etching") })
    #expect(model.document == before, "Collapse all must preserve the exact selected drawing and feedback.")
    model.population.retentionRevision &+= 1
    await settle(host.view)
    let refreshed = try screenshot(host.view, name: "tree-refreshed-\(Int(width))")
    #expect(!(try text(refreshed)).contains { $0.0.lowercased().contains("etching") })
    try shortcut(window, characters: "g", keyCode: 5)
    await settle(host.view)
    let flat = try text(try screenshot(host.view, name: "tree-flat-\(Int(width))"))
    #expect(flat.contains { $0.0.localizedCaseInsensitiveContains("Harbor") })
    #expect(!flat.contains { $0.0.localizedCaseInsensitiveContains("Etching") })
    try shortcut(window, characters: "g", keyCode: 5)
    try shortcut(window, characters: "\u{f703}", keyCode: 124)
    await settle(host.view)
    let expanded = try text(try screenshot(host.view, name: "tree-reopened-\(Int(width))"))
    #expect(expanded.contains { $0.0.localizedCaseInsensitiveContains("Harbor") })
    #expect(expanded.contains { $0.0.localizedCaseInsensitiveContains("Etching") })
    #expect(model.document == before)
    window.contentViewController = nil
    #expect(await model.shutdown())
  }

  private func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(views) }
  private func settle(_ view: NSView) async {
    for _ in 0..<25 { view.layoutSubtreeIfNeeded(); view.displayIfNeeded(); try? await Task.sleep(for: .milliseconds(20)) }
  }
  private func screenshot(_ view: NSView, name: String) throws -> CGImage {
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    if let path = ProcessInfo.processInfo.environment["PORTRAIT_WORKSPACE_SNAPSHOT_DIR"] {
      try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
      try #require(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }
    return try #require(bitmap.cgImage)
  }
  private func text(_ image: CGImage) throws -> [(String, CGRect)] {
    let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate; request.minimumTextHeight = 0.005
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).compactMap { row in row.topCandidates(1).first.map { ($0.string, row.boundingBox) } }
  }
  private func shortcut(_ window: NSWindow, characters: String, keyCode: UInt16) throws {
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
      characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
    try #require(window.performKeyEquivalent(with: event), "The actual tree control must own this keyboard action.")
  }
}

private extension FlowPortfolioStore {
  func addTreePhotoAlias(_ original: FlowPortfolioSource) async throws -> FlowPortfolioSource {
    let alias = FlowPortfolioSource(id: UUID(), createdAt: Date(), title: original.title, image: original.image,
      photo: original.photo)
    var next = state; next.sources.append(alias); next.selectedSourceID = alias.id
    next.currentRoundID = nil; next.currentCandidateID = nil; next.currentPruneRevisionID = nil
    try await commit(next); return alias
  }
}
