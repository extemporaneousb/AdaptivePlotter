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
  @Test("Photos root all aliases and exact refinement ancestry; collapse and grouping do not mutate the portfolio")
  func hierarchyAndCollapse() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open(); model.count = 3
    await model.addPhoto(data: FlowAuthoringFixture.image(2), title: "First photo")
    let source = try #require(model.selectedSource), photo = try #require(model.currentPhotoRef)
    await model.generate(refining: false)
    let broad = try #require(model.round), parent = try #require(model.roundCandidates.first)
    await model.exploreCandidate(parent.id)
    let refinement = try #require(model.round), child = try #require(model.roundCandidates.last)
    let store = try #require(model.store)
    let alias = try await store.addTreePhotoAlias(source)
    await model.selectSource(alias.id); await model.generate(refining: false)
    let aliasRound = try #require(model.round)
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Second photo")
    let otherPhoto = try #require(model.currentPhotoRef)
    await model.generate(refining: false)
    let otherRound = try #require(model.round), snapshot = try #require(model.document)
    let entries = try await #require(model.drawingLibrary).photoEntries([photo, otherPhoto])
    let tree = FlowExplorationTree(photos: entries, document: snapshot, groupByDate: false, hierarchical: true)
    #expect(tree.roots.count == 2)
    let firstPageOnly = FlowExplorationTree(photos: Array(entries.prefix(1)), document: snapshot, groupByDate: false, hierarchical: true)
    #expect(firstPageOnly.roots.count == 2 && firstPageOnly.path(to: .round(otherRound.id)) != nil)
    #expect(tree.path(to: .round(refinement.id)) == [.photo(photo), .round(broad.id), .drawing(parent.id), .round(refinement.id)])
    #expect(tree.path(to: .drawing(child.id)) == [.photo(photo), .round(broad.id), .drawing(parent.id), .round(refinement.id), .drawing(child.id)])
    #expect(tree.path(to: .round(aliasRound.id)) == [.photo(photo), .round(aliasRound.id)])
    #expect(tree.path(to: .round(otherRound.id)) == [.photo(otherPhoto), .round(otherRound.id)])
    let flat = FlowExplorationTree(photos: entries, document: snapshot, groupByDate: false)
    #expect(flat.path(to: .drawing(child.id)) == [.photo(photo), .drawing(child.id)])
    #expect(flat.path(to: .round(refinement.id)) == nil)
    var disclosure = FlowExplorationExpansion()
    disclosure.expandAll(in: flat)
    #expect(flat.rows(expanded: disclosure.expanded).count == snapshot.candidates.count + entries.count)
    disclosure.collapseAll()
    disclosure.reveal(.drawing(child.id), in: tree)
    #expect(tree.rows(expanded: disclosure.expanded).contains { $0.id == .drawing(child.id) })
    disclosure.collapseAll()
    #expect(tree.rows(expanded: disclosure.expanded).map(\.id) == tree.roots.map(\.id))
    let grouped = FlowExplorationTree(photos: entries, document: snapshot, groupByDate: true, hierarchical: true)
    let collapsed = grouped.rows(expanded: disclosure.expanded)
    #expect(collapsed.filter { if case .photo = $0.node.value { true } else { false } }.count == 2)
    #expect(!collapsed.contains { if case .round = $0.node.value { true } else { false } })
    #expect(model.document == snapshot, "Tree projection/disclosure/grouping cannot cast feedback or change selection.")
    disclosure.reveal(.drawing(child.id), in: grouped)
    #expect(grouped.rows(expanded: disclosure.expanded).contains { $0.id == .drawing(child.id) })
    // A round/candidate can publish after the user collapses an already-started
    // generation. Only a later navigation intent may reopen that path.
    disclosure.collapseAll(intent: 41)
    let suppressed = disclosure.reveal(.drawing(child.id), in: grouped, automaticIntent: 41)
    #expect(!suppressed)
    #expect(!grouped.rows(expanded: disclosure.expanded).contains { $0.id == .drawing(child.id) })
    let newRequest = disclosure.reveal(.drawing(child.id), in: grouped, automaticIntent: 42)
    #expect(newRequest)
    #expect(grouped.rows(expanded: disclosure.expanded).contains { $0.id == .drawing(child.id) })
    let pendingNavigation = disclosure.collapseRevision
    disclosure.collapseAll(intent: 42)
    let pendingResult = disclosure.reveal(.drawing(child.id), in: grouped, afterCollapseRevision: pendingNavigation)
    #expect(!pendingResult)
    let newClick = disclosure.reveal(.drawing(child.id), in: grouped, afterCollapseRevision: disclosure.collapseRevision)
    #expect(newClick)
    #expect(await model.shutdown())
  }

  @Test("Cross-photo set and drawing navigation publish the exact Photo without voting or rendering")
  func crossPhotoNavigation() async throws {
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open(); model.count = 3
    await model.addPhoto(data: FlowAuthoringFixture.image(4), title: "Photo A"); await model.generate(refining: false)
    let a = try #require(model.currentPhotoRef), roundA = try #require(model.round), drawingA = try #require(model.roundCandidates.last)
    await model.addPhoto(data: FlowAuthoringFixture.image(5), title: "Photo B"); await model.generate(refining: false)
    let b = try #require(model.currentPhotoRef), roundB = try #require(model.round)
    let before = try #require(model.document)
    var callbacks: [PhotoRef] = []
    let sidebar = PortraitAuthoringSidebar(model: model, photoSelected: { callbacks.append($0) })
    await sidebar.openDrawing(drawingA)
    #expect(callbacks == [a] && model.currentPhotoRef == a && model.candidate?.id == drawingA.id && model.canEdit)
    await sidebar.openRound(roundB)
    #expect(callbacks == [a, b] && model.currentPhotoRef == b && model.round?.id == roundB.id)
    await sidebar.openRound(roundA)
    #expect(callbacks == [a, b, a] && model.currentPhotoRef == a)
    #expect(model.document?.choices == before.choices && model.document?.candidates == before.candidates)
    #expect(model.document?.pruneRevisions == before.pruneRevisions && model.document?.rankings == before.rankings)
    let cancelled = Task { await sidebar.openDrawing(drawingA) }
    cancelled.cancel(); await cancelled.value
    #expect(callbacks == [a, b, a], "A revoked navigation task must not publish a late Photo route.")
    let navigationIntent = model.navigationIntentRevision
    model.invalidatePhotoAcquisition() // The window's route publication/revocation.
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
      let tree = FlowExplorationTree(photos: try await library.photoEntries([reference]), document: snapshot, groupByDate: false)
      guard case .photo(let photo) = try #require(tree.roots.first).value else { Issue.record("Expected a Photo root"); continue }
      #expect(photo.title == (title ?? "Photo 1"))
      #expect(model.document == snapshot, "Presentation cannot rewrite old source metadata to display a rename.")
    }
    #expect(await model.shutdown())
  }

  @Test("The production sidebar has one viewport, large visual rows, and a working pinned Collapse all", arguments: [CGFloat(300), 380])
  func renderedTree(_ width: CGFloat) async throws {
    _ = NSApplication.shared
    let root = DrawingEditFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open(); model.count = 3
    await model.addPhoto(data: FlowAuthoringFixture.image(8), title: "Tree photo")
    await model.generate(refining: false)
    let drawing = try #require(model.roundCandidates.first)
    await model.browseCandidate(drawing.id, prune: true)
    let before = try #require(model.document)
    let reference = try #require(model.currentPhotoRef), library = try #require(model.drawingLibrary)
    let date = try #require(try await library.photoEntries([reference]).first?.sortDate)
    let host = NSHostingController(rootView: PortraitAuthoringSidebar(model: model)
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
    #expect(!labels.contains { $0.contains("tree photo") || $0.contains("set 1") })
    #expect(labels.contains { $0.contains("drawing 1") })
    let clip = try #require(scrolls.first?.contentView)
    #expect(clip.bounds.width <= width && clip.bounds.height > 500)
    try shortcut(window, characters: "\u{f702}", keyCode: 123)
    await settle(host.view)
    let collapsed = try screenshot(host.view, name: "tree-collapsed-\(Int(width))")
    let collapsedLabels = try text(collapsed).map { $0.0.lowercased() }
    #expect(!collapsedLabels.contains { $0.contains("tree photo") })
    #expect(!collapsedLabels.contains { $0.contains("drawing 1") || $0.contains("set 1") })
    #expect(model.document == before, "Collapse all must preserve the exact selected drawing and feedback.")
    // A metadata refresh must not undo a user's collapse.
    await model.renameCandidate(drawing.id, title: "Renamed drawing"); await settle(host.view)
    let refreshed = try screenshot(host.view, name: "tree-refreshed-\(Int(width))")
    #expect(!(try text(refreshed)).contains { $0.0.lowercased().contains("renamed drawing") })
    try shortcut(window, characters: "g", keyCode: 5)
    await settle(host.view)
    let grouped = try screenshot(host.view, name: "tree-grouped-\(Int(width))")
    let groupedRows = try text(grouped)
    #expect(!groupedRows.contains { $0.0.lowercased().contains("renamed drawing") })
    let dateRows = groupedRows.filter { $0.0.contains(date.formatted(date: .abbreviated, time: .omitted)) }
    #expect(dateRows.count == 1)
    #expect(!groupedRows.contains { $0.0.localizedCaseInsensitiveContains("Tree photo") })
    try shortcut(window, characters: "h", keyCode: 4)
    try shortcut(window, characters: "\u{f703}", keyCode: 124)
    await settle(host.view)
    let hierarchy = try text(try screenshot(host.view, name: "tree-hierarchy-\(Int(width))"))
    #expect(hierarchy.contains { $0.0.localizedCaseInsensitiveContains("Set 1") })
    #expect(hierarchy.contains { $0.0.localizedCaseInsensitiveContains("Renamed drawing") })
    #expect(model.candidate?.id == drawing.id && model.document?.choices == before.choices)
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
