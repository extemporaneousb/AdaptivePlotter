import AppKit
import SwiftUI
import DrawingLibrary
import PortraitCore
import PortraitLibrary
import PortraitStudioUI
import PortraitArtists

/// Packaging runs the linked catalog without starting AppKit, a library or a camera.
@main
enum PortraitStudioEntry {
  @MainActor static func main() {
    if CommandLine.arguments.dropFirst().first == "--artist-guide" {
      do { print(try StudioArtists.guide(), terminator: "") }
      catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(EXIT_FAILURE)
      }
      return
    }
    if CommandLine.arguments.dropFirst().first == "--ranking-study" {
      RankingStudyApp.main()
      return
    }
    PortraitStudioApp.main()
  }
}

private struct RankingStudyApp: App {
  var body: some Scene {
    Window("Local ranking study", id: "ranking-study") {
      StudioStudyScreen(arguments: Array(CommandLine.arguments.dropFirst(2)))
    }.defaultSize(width: 1160, height: 720)
  }
}

struct PortraitStudioApp: App {
  @NSApplicationDelegateAdaptor(PortraitStudioApplicationDelegate.self) private var delegate
  @State private var authoring: PortraitAuthoringModel
  @State private var acquisition: PortraitStudioModel
  private let launchError: String?
  private let library: DrawingLibrary

  static var defaultLibraryURL: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/PortraitStudio/DrawingLibrary", isDirectory: true)
  }

  init() {
    let args = CommandLine.arguments
    var location = Self.defaultLibraryURL
    var error: String?
    if let index = args.firstIndex(of: "--library") {
      if args.filter({ $0 == "--library" }).count == 1, index + 1 < args.count, args[index + 1].hasPrefix("/") {
        location = URL(fileURLWithPath: args[index + 1], isDirectory: true)
      } else { error = "--library requires one absolute directory path." }
    }
    let owner = DrawingLibrary(directoryURL: location, payloadValidators: DrawingDestinationResult.payloadValidators)
    library = owner
    let model = PortraitAuthoringModel(directory: location, library: owner)
    model.population.study = .audition
    _authoring = State(initialValue: model)
    _acquisition = State(initialValue: PortraitStudioModel(library: owner))
    launchError = error
  }

  var body: some Scene {
    Window("Portrait Studio", id: "portrait-studio") {
      if let launchError {
        ContentUnavailableView("Drawing Library configuration", systemImage: "folder.badge.questionmark", description: Text(launchError))
      } else {
        PortraitStudioAuthoringWindow(authoring: authoring, acquisition: acquisition, library: library, delegate: delegate,
          codexTransport: CodexArtistClient())
      }
    }.defaultSize(width: 1440, height: 940)
      .commands { PortraitStudioFileCommands() }
  }
}

struct PortraitStudioAuthoringWindow: View {
  @Environment(\.openWindow) private var openWindow
  @Bindable var authoring: PortraitAuthoringModel
  @Bindable var acquisition: PortraitStudioModel
  let library: DrawingLibrary
  private let showsCaptureLight: Bool
  @ObservedObject var delegate: PortraitStudioApplicationDelegate
  @State private var libraryError: String?
  @State private var reviewingAgent = false
  @State private var browserModel: DrawingLibraryBrowserModel
  @State private var corpusReview: StudioCorpusReviewModel
  @State private var showsCorpusReview = false
  @State private var browsedDrawing: DrawingLibraryEntry?
  @State private var routeEpoch: UInt64 = 0
  @State private var sessionOpened = false
  @State private var sending = false
  @State private var showsArchive = false
  @AppStorage("PortraitStudio.destination.v1") private var savedDestination = ""
  private var destination: PortraitStudioDestination {
    .restored(savedDestination, route: route.wrappedValue, hasSavedRoute: !savedRoute.isEmpty || routeOverride != nil)
  }
  private var destinationBinding: Binding<PortraitStudioDestination> {
    Binding(get: { destination }, set: { next in
      if next == destination {
        if !authoring.isBusy, let ref = route.wrappedValue.photoForAuthoring(in: next),
          !authoring.hasLoadedPhoto(ref) { routeEpoch &+= 1 }
        return
      }
      savedDestination = next.rawValue
      route.wrappedValue.workspace = next == .photos ? .library : .drawingStudio
    })
  }
  @AppStorage("PortraitStudio.libraryRoute.v1") private var savedRoute = Data()
  private let routeOverride: Binding<DrawingLibraryRoute>?
  private var route: Binding<DrawingLibraryRoute> {
    Binding(get: { routeOverride?.wrappedValue ?? .restored(savedRoute) }, set: { next in
      // Saving the first photo creates a bookmark. Keep the active tab instead
      // of reinterpreting its new bookmark as a legacy Photos destination.
      if savedDestination.isEmpty { savedDestination = destination.rawValue }
      if (routeOverride?.wrappedValue ?? .restored(savedRoute)) != next { browserModel.cancelRedraw() }
      authoring.invalidatePhotoAcquisition(); routeEpoch &+= 1
      if let routeOverride { routeOverride.wrappedValue = next } else { savedRoute = next.encoded }
    })
  }
  init(authoring: PortraitAuthoringModel, acquisition: PortraitStudioModel, library: DrawingLibrary,
    delegate: PortraitStudioApplicationDelegate, route: Binding<DrawingLibraryRoute>? = nil, showsCaptureLight: Bool = true,
    codexTransport: (any DrawingModelProvider)? = nil) {
    self.authoring = authoring; self.acquisition = acquisition; self.library = library; self.delegate = delegate
    routeOverride = route; self.showsCaptureLight = showsCaptureLight
    _corpusReview = State(initialValue: StudioCorpusReviewModel(library: library))
    _browserModel = State(initialValue: DrawingLibraryBrowserModel.portraitStudio(sketches: acquisition.sketches,
      corpusCaptureStatus: authoring.corpusCaptureStatus, codexTransport: codexTransport))
    let location = library.directoryURL.standardizedFileURL.resolvingSymlinksInPath()
    let isDefault = location == PortraitStudioApp.defaultLibraryURL.standardizedFileURL.resolvingSymlinksInPath()
    let key = "PortraitStudio.libraryRoute.v1" + (isDefault ? "" : "." + location.path)
    _savedRoute = AppStorage(wrappedValue: Data(), key)
    _savedDestination = AppStorage(wrappedValue: "", "PortraitStudio.destination.v1" + (isDefault ? "" : "." + location.path))
  }
  /// Install the same route binding used by the window; a document can arrive
  /// before this callback exists, so the delegate retains only its reveal ref.
  func installDocumentHandling() {
    delegate.installDocumentHandling(library: library, acquisition: acquisition) { reference in
      var next = route.wrappedValue
      next.showDrawing(reference)
      next.workspace = .drawingStudio
      route.wrappedValue = next
      destinationBinding.wrappedValue = .drawing
    }
  }
  var drawingBrowser: DrawingLibraryBrowser { drawingBrowser(detailOnly: false) }
  private func drawingBrowser(detailOnly: Bool) -> DrawingLibraryBrowser {
    DrawingLibraryBrowser(sketches: acquisition.sketches, close: {},
      handoff: { drawing, request in
        guard request.isCurrent else { return "Drawing handoff was cancelled." }
        return await prepareDrawingAtDestination(drawing, isStillCurrent: { request.isCurrent })
      }, route: route, openStudio: openPhoto, model: browserModel, embedded: true, detailOnly: detailOnly,
      browsedDrawing: browsedDrawing, authoringTarget: delegate.authoringTarget,
      retainedComparison: { authoring.population.retentionRevision &+= 1 })
  }
  private func prepareDrawingAtDestination(_ drawing: Drawing,
    isStillCurrent: @escaping @MainActor () -> Bool = { true }) async -> String? {
    let opening = route.wrappedValue, epoch = routeEpoch
    return await delegate.prepareAtDestination(drawing, isStillCurrent: {
      routeEpoch == epoch && route.wrappedValue == opening && isStillCurrent()
    })
  }
  private func openPhoto(_ ref: PhotoRef) async -> String? {
    let openingWorkspace = route.wrappedValue.workspace, epoch = routeEpoch
    await authoring.open(forFraming: true)
    guard routeEpoch == epoch, route.wrappedValue.photo == ref, route.wrappedValue.workspace == openingWorkspace else { return "The Library selection changed." }
    let failure = await authoring.selectPhoto(ref, isStillCurrent: {
      routeEpoch == epoch && route.wrappedValue.photo == ref && route.wrappedValue.workspace == openingWorkspace
    })
    guard routeEpoch == epoch, route.wrappedValue.photo == ref, route.wrappedValue.workspace == openingWorkspace else { return "The Library selection changed." }
    if let failure { return failure }
    guard authoring.hasLoadedPhoto(ref), authoring.error == nil else { return authoring.error ?? "The exact Photo is unavailable for authoring." }
    route.wrappedValue.focusPhoto(ref)
    destinationBinding.wrappedValue = .drawing
    return nil
  }
  private var showsRetainedDrawing: Bool {
    destination == .photos || (destination == .drawing && route.wrappedValue.drawing != nil)
  }
  var sendUnavailableReason: String? {
    if !authoring.acceptsChanges { return "Studio is closing." }
    if authoring.needsRecovery { return "Recover the Library before sending or exporting." }
    if sending { return "Sending drawing…" }
    guard showsRetainedDrawing, let selected = route.wrappedValue.drawing else { return "Save and open a drawing before sending it." }
    guard selected == acquisition.sketches.selected?.reference else { return "Wait for the exact selected drawing to load." }
    return browserModel.canSendSelected ? nil : "Finish loading or editing a supported nonempty drawing before sending."
  }
  var canSendToPlotter: Bool { sendUnavailableReason == nil }
  private func sendToPlotter() async {
    guard canSendToPlotter else { return }
    let epoch = routeEpoch, opening = route.wrappedValue, currentDestination = destination
    sending = true; defer { sending = false }
    let current: @MainActor () -> Bool = {
      routeEpoch == epoch && route.wrappedValue == opening && destination == currentDestination
    }
    await browserModel.sendSelected { drawing, request in
      guard current(), request.isCurrent else { return "Drawing handoff was cancelled." }
      return await delegate.prepareAtDestination(drawing, isStillCurrent: { current() && request.isCurrent })
    }
  }
  private func importPhotos(multiple: Bool) async {
    guard authoring.acceptsChanges, !authoring.isBusy, !authoring.needsRecovery else { return }
    let epoch = routeEpoch, opening = route.wrappedValue, openingDestination = destination
    let current: @MainActor () -> Bool = {
      routeEpoch == epoch && route.wrappedValue == opening && destination == openingDestination && authoring.acceptsChanges
    }
    let result = await PortraitPhotoAcquisition.importPhotos(model: authoring, multiple: multiple, isStillCurrent: current)
    guard current(), result.presentationIsCurrent() else { return }
    if let reference = result.adopted {
      route.wrappedValue.focusPhoto(reference)
      destinationBinding.wrappedValue = .drawing
    }
    libraryError = result.failures.isEmpty ? nil : result.failures.joined(separator: "\n")
  }
  private func exportSelected() async {
    guard canSendToPlotter else { return }
    let epoch = routeEpoch, opening = route.wrappedValue, tab = destination
    guard let url = await PortraitAuthoringFiles.exportDrawing(), epoch == routeEpoch,
      route.wrappedValue == opening, tab == destination, canSendToPlotter,
      let reference = opening.drawing, acquisition.sketches.selected?.reference == reference else { return }
    do { try await library.exportDrawing(reference, to: url) }
    catch { if epoch == routeEpoch { libraryError = error.localizedDescription } }
  }

  private var drawingTools: StudioDrawingTools {
    StudioDrawingTools(model: browserModel, authoring: authoring, route: route, target: delegate.authoringTarget)
  }

  private var drawingWorkspace: some View {
    HSplitView {
      PortraitAuthoringSidebar(model: authoring, photoSelected: { reference in
        route.wrappedValue.focusPhoto(reference)
      }, retainedDrawing: route.wrappedValue.drawing,
        retainedPhoto: route.wrappedValue.drawing == nil ? nil : route.wrappedValue.photo,
        retainedName: { browserModel.editedName(of: $0) },
        retainedSelectionValidated: acquisition.sketches.selected?.reference == route.wrappedValue.drawing,
        retainedSelected: { photo, entry in
          browsedDrawing = entry
          route.wrappedValue.showDrawing(entry.reference, forPhoto: photo)
        })
        .frame(minWidth: 240, idealWidth: 260, maxWidth: 310)
      if showsRetainedDrawing {
        drawingBrowser(detailOnly: true)
      } else if let ref = route.wrappedValue.photo, !authoring.hasLoadedPhoto(ref) {
        ContentUnavailableView {
          Label(authoring.error == nil ? "Opening the selected photo" : "Photo unavailable", systemImage: "photo")
        } description: {
          Text(authoring.error ?? "Loading the original photo.")
        } actions: {
          if !authoring.needsRecovery, sessionOpened, !authoring.isBusy, authoring.error != nil {
            Button("Retry photo") { routeEpoch &+= 1 }.accessibilityIdentifier("portraitStudio.retryPhoto")
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if route.wrappedValue.photo == nil {
        ContentUnavailableView("Choose a photo", systemImage: "photo", description: authoring.error.map { Text($0) })
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        PortraitAuthoringView(model: authoring, showsSidebar: false, tools: drawingTools,
          openSavedDrawing: { photo, drawing in
            guard destination == .drawing, !showsRetainedDrawing, route.wrappedValue.photo == authoring.currentPhotoRef,
              photo == nil || photo == authoring.currentPhotoRef else { return }
            browsedDrawing = nil
            route.wrappedValue.showDrawing(drawing, forPhoto: photo)
          })
      }
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      PortraitStudioHeader(destination: destinationBinding, canSend: canSendToPlotter,
        sendReason: sendUnavailableReason, tools: route.wrappedValue.photo == nil || showsRetainedDrawing ? drawingTools : nil,
        showSend: showsRetainedDrawing && route.wrappedValue.drawing != nil, send: { Task { await sendToPlotter() } })
      Divider()
      drawingTools.agentStatus(reviewing: $reviewingAgent)
      drawingTools.swiftSketchStatus { id in
        let epoch = routeEpoch
        Task {
          guard let photo = await authoring.returnToSwiftSketch(id, isStillCurrent: { routeEpoch == epoch }) else { return }
          route.wrappedValue.focusPhoto(photo)
          destinationBinding.wrappedValue = .drawing
        }
      }
      if destination == .booth {
        PortraitStudioBooth(model: authoring, camera: acquisition,
          showsSource: route.wrappedValue.photo.map(authoring.hasLoadedPhoto) == true,
          showsCaptureLight: showsCaptureLight, presentationIsCurrent: {
            destination == .booth
          }, photoSelected: { ref in
          if destination == .booth { route.wrappedValue.selectPhoto(ref) }
        }) {
          route.wrappedValue.focusPhoto(authoring.currentPhotoRef)
          destinationBinding.wrappedValue = .drawing
        }
      } else if destination == .photos { drawingBrowser }
      else { drawingWorkspace }
    }
    .disabled(!authoring.acceptsChanges || authoring.needsRecovery)
    .onChange(of: browserModel.comparisonDrawing) { _, reference in
      // An agent can finish while the Booth is open. Only a requested
      // comparison of the newly selected revision needs the drawing browser.
      if let reference, destination == .booth, route.wrappedValue.drawing == reference {
        destinationBinding.wrappedValue = .drawing
      }
    }
    .sheet(isPresented: $showsCorpusReview) { StudioCorpusReview(model: corpusReview) }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      let needsRecoveryAction = authoring.needsRecovery
      if needsRecoveryAction || libraryError != nil || delegate.documentError != nil || delegate.destinationStatus != nil ||
        authoring.corpusCaptureStatus.issue != nil {
        VStack {
          if needsRecoveryAction {
            HStack {
              Text(authoring.autosaveStatus).foregroundStyle(.red)
              Button("Recover autosave") {
                let epoch = routeEpoch
                Task {
                  await authoring.recoverAutosave()
                  guard !authoring.needsRecovery, authoring.acceptsChanges, epoch == routeEpoch,
                    let ref = route.wrappedValue.photoForAuthoring(in: destination),
                    !authoring.hasLoadedPhoto(ref) else { return }
                  routeEpoch &+= 1
                }
              }
                .disabled(authoring.isBusy).accessibilityIdentifier("portraitStudio.recoverAutosave")
            }
          }
          if let libraryError {
            HStack {
              Text(libraryError).foregroundStyle(.red)
              Button("Dismiss") { self.libraryError = nil }
            }
          }
          if let error = delegate.documentError { Text(error).foregroundStyle(.red) }
          if let status = delegate.destinationStatus { Text(status).foregroundStyle(.secondary) }
          if let issue = authoring.corpusCaptureStatus.issue {
            HStack {
              Text(issue.message).foregroundStyle(.secondary)
              Button("Dismiss") { authoring.corpusCaptureStatus.clear() }
            }.accessibilityIdentifier("portrait.corpusCaptureIssue")
          }
        }.padding(12).frame(maxWidth: .infinity)
      }
    }
    .frame(minWidth: 1100, minHeight: 720)
    .focusedSceneValue(\.portraitStudioFileActions, PortraitStudioFileActions(
      canImport: authoring.acceptsChanges && !authoring.isBusy && !authoring.needsRecovery && !browserModel.isAuthoringStroke,
      canExport: canSendToPlotter, openArchive: browserModel.editor == nil && !browserModel.isBusy ? { showsArchive = true } : nil,
      reviewPrivacy: { showsCorpusReview = true },
      importPhotos: { multiple in Task { await importPhotos(multiple: multiple) } }, export: { Task { await exportSelected() } }))
    .sheet(isPresented: $showsArchive) {
      StudioArchiveView(library: library, model: authoring) { reference, photo in
        browsedDrawing = nil
        route.wrappedValue.showDrawing(reference, forPhoto: photo)
        destinationBinding.wrappedValue = .drawing
      }
    }
    // Restore only the current destination's original. A tab switch during
    // initialization supersedes the launch bookmark, including a cleared photo.
    .task(id: sessionOpened ? routeEpoch : nil) { [epoch = routeEpoch, ready = sessionOpened] in
      guard ready, !Task.isCancelled, routeEpoch == epoch,
        let ref = route.wrappedValue.photoForAuthoring(in: destination),
        !authoring.hasLoadedPhoto(ref) else { return }
      _ = await authoring.selectPhoto(ref, isStillCurrent: {
        routeEpoch == epoch && route.wrappedValue.photoForAuthoring(in: destination) == ref
      })
    }
    .task {
      let launchEpoch = routeEpoch
      delegate.authoring = authoring
      delegate.stopModelWork = { [browserModel] in await browserModel.stopCodexWork() }
      installDocumentHandling()
      delegate.restorePortfolioWindow = {
        openWindow(id: "portrait-studio")
        NSApp.activate(ignoringOtherApps: true)
      }
      do { try await library.open() }
      catch { libraryError = "Drawing Library unavailable: " + error.localizedDescription }
      await authoring.open(forFraming: true)
      guard !Task.isCancelled else { return }
      if launchEpoch == routeEpoch, route.wrappedValue.drawing == nil, route.wrappedValue.photo == nil,
        let ref = authoring.currentPhotoRef {
        route.wrappedValue.selectPhoto(ref)
      }
      sessionOpened = true
      while !Task.isCancelled {
        await delegate.recoverDestinationRequests()
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }
}

@MainActor
final class PortraitStudioApplicationDelegate: NSObject, NSApplicationDelegate, ObservableObject {
  @Published var destinationStatus: String?
  @Published var documentError: String?
  var authoring: PortraitAuthoringModel?
  var acquisition: PortraitStudioModel?
  var library: DrawingLibrary?
  var restorePortfolioWindow: (() -> Void)?
  var stopModelWork: (@MainActor () async -> Void)?
  /// AppKit response adapter for the standalone termination gate.
  var replyToTermination: @MainActor (NSApplication, Bool) -> Void = {
    $0.reply(toApplicationShouldTerminate: $1)
  }
  private var revealDrawing: ((DrawingRef) -> Void)?
  private var pendingDrawingReveal: DrawingRef?
  private var pendingDestinationReplies: [DrawingDestinationResponse] = []
  @Published private(set) var authoringTarget: DrawingDestinationAuthoringTarget?
  private var pendingDrawingDocuments: [URL] = []
  private var drawingDocumentTask: Task<Void, Never>?
  private var terminating = false
  var destinationRoot: URL = DrawingDestinationFiles.defaultRoot
  var openDestination: ((URL) async throws -> Void)?
  private var destinationClient: DrawingDestinationClient?
  private var handoffs = 0
  private var handoffWaiters: [CheckedContinuation<Void, Never>] = []
  private func finishHandoff() {
    handoffs -= 1
    if handoffs == 0 { let waiters = handoffWaiters; handoffWaiters = []; waiters.forEach { $0.resume() } }
  }
  func prepareAtDestination(_ drawing: Drawing, isStillCurrent: @escaping @MainActor () -> Bool = { true }) async -> String? {
    guard !terminating, isStillCurrent() else { return "Drawing handoff was cancelled." }
    guard let library else { return "The Drawing Library is unavailable." }
    handoffs += 1; defer { finishHandoff() }
    destinationStatus = nil
    do {
      let retained = try await library.retain(drawing, reason: "destination-handoff")
      guard !terminating else { return nil }
      guard isStillCurrent() else { return "Drawing handoff was cancelled." }
      let client = destinationClient ?? DrawingDestinationClient(library: library, root: destinationRoot)
      destinationClient = client
      let delivery = try await client.enqueue(.prepare(retained.reference), drawing: retained.reference)
      // Enqueue admission is durable. Closing the source after it is admitted
      // may leave Prepare queued, but must not foreground an obsolete window.
      guard !terminating, isStillCurrent() else { return nil }
      let url = DrawingDestinationFiles.requestURL(root: client.root, client: delivery.client, delivery: delivery.id)
      if let openDestination {
        try await openDestination(url)
        guard !terminating, isStillCurrent() else { return nil }
        destinationStatus = "Opening the drawing preview in AdaptivePlotter. Review it before choosing Draw."
        return nil
      }
      guard let application = Self.plotterApplicationURL() else {
        return "AdaptivePlotter is unavailable. The preparation request is retained for retry."
      }
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.activates = true
      try await NSWorkspace.shared.open([url], withApplicationAt: application, configuration: configuration)
      guard !terminating, isStillCurrent() else { return nil }
      destinationStatus = "Opening the drawing preview in AdaptivePlotter. Review it before choosing Draw."
      return nil
    } catch { return terminating || !isStillCurrent() ? nil : error.localizedDescription }
  }
  private static func plotterApplicationURL() -> URL? {
    let identifier = "com.bullard.AdaptivePlotter"
    let sibling = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("AdaptivePlotter.app")
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
      .filter { !$0.isTerminated }.compactMap(\.bundleURL)
    if let paired = running.first(where: { $0.resolvingSymlinksInPath() == sibling.resolvingSymlinksInPath() }) { return paired }
    if let current = running.first { return current }
    if Bundle(url: sibling)?.bundleIdentifier == identifier { return sibling }
    return NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
  }
  func recoverDestinationRequests() async {
    guard !terminating, let library else { return }
    handoffs += 1; defer { finishHandoff() }
    let client = destinationClient ?? DrawingDestinationClient(library: library, root: destinationRoot)
    destinationClient = client
    do {
      pendingDestinationReplies += try await client.recoverPendingResponses()
      presentRecoveredDestinationReplies()
    } catch {
      if !terminating { documentError = "Drawing handoff recovery failed: " + error.localizedDescription }
    }
  }
  private func presentRecoveredDestinationReplies() {
    guard !terminating else { return }
    let replies = pendingDestinationReplies; pendingDestinationReplies = []
    for response in replies {
      let reply = response.reply
      if case .refused = reply { documentError = "The drawing could not be prepared. Review it in AdaptivePlotter." }
      if case .referencePreview = reply {
        authoringTarget = nil
        documentError = nil
        destinationStatus = "Drawing opened in AdaptivePlotter. Restore placement calibration to prepare a motion plan."
      }
      if case .prepared = reply {
        authoringTarget = response.authoringTarget
        documentError = nil
        destinationStatus = response.authoringTarget == nil
          ? "Preparation received from AdaptivePlotter. No authoring target was available. Review the preview before choosing Draw."
          : "Preparation received from AdaptivePlotter. Review the preview before choosing Draw."
      }
    }
  }
  func installDocumentHandling(library: DrawingLibrary, acquisition: PortraitStudioModel,
    reveal: @escaping (DrawingRef) -> Void) {
    self.library = library; self.acquisition = acquisition; revealDrawing = reveal
    drainDrawingDocuments()
  }
  func application(_ sender: NSApplication, open urls: [URL]) {
    guard !terminating else { return }
    pendingDrawingDocuments += urls
    drainDrawingDocuments()
  }
  func settleDrawingDocuments() async { await drawingDocumentTask?.value }
  private func drainDrawingDocuments() {
    guard !terminating, drawingDocumentTask == nil,
      pendingDrawingReveal != nil || !pendingDrawingDocuments.isEmpty,
      let library, let acquisition else { return }
    handoffs += 1
    drawingDocumentTask = Task {
      defer { finishHandoff(); drawingDocumentTask = nil }
      while !terminating && (pendingDrawingReveal != nil || !pendingDrawingDocuments.isEmpty) {
        do {
          let reference: DrawingRef
          if let pending = pendingDrawingReveal {
            reference = pending
          } else {
            let url = pendingDrawingDocuments.removeFirst()
            let refs = try await library.importDrawings(from: url)
            guard let imported = refs.first else { throw DrawingExchangeError.malformed("Drawing document has no Drawing") }
            reference = imported
            pendingDrawingReveal = reference
          }
          // Import is durable independently of whether this window still owns
          // presentation. Cold-load first, then adopt only while quit is open.
          guard !terminating else { break }
          if acquisition.sketches.selected?.reference != reference {
            let drawing = try await library.drawing(reference)
            guard !terminating else { break }
            try acquisition.sketches.selectLoaded(drawing)
          }
          guard !terminating else { break }
          documentError = nil
          destinationStatus = "Drawing opened in Library."
          guard let revealDrawing else { break }
          pendingDrawingReveal = nil
          revealDrawing(reference)
          restorePortfolioWindow?()
        } catch {
          pendingDrawingReveal = nil
          if !terminating { documentError = "Drawing could not be opened: " + error.localizedDescription }
        }
      }
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard !terminating else { return .terminateLater }
    if authoring?.hasPendingWrites == true {
      restorePortfolioWindow?()
      let alert = NSAlert(); alert.messageText = "Studio autosave needs recovery"
      alert.informativeText = "Resolve the write error and use Recover autosave before closing. Pending edits remain in this window."
      alert.addButton(withTitle: "Return to Studio"); alert.runModal()
      return .terminateCancel
    }
    // Close admission in this AppKit turn, before model or Library drains suspend.
    // A refused shutdown reopens authoring in prepareForShutdown().
    terminating = true
    authoring?.closeMutationAdmission()
    Task {
      await stopModelWork?()
      if await authoring?.shutdown() == false {
        terminating = false
        await drawingDocumentTask?.value
        drainDrawingDocuments()
        presentRecoveredDestinationReplies()
        restorePortfolioWindow?()
        replyToTermination(sender, false)
        return
      }
      if handoffs > 0 { await withCheckedContinuation { handoffWaiters.append($0) } }
      await acquisition?.shutdown()
      await library?.closeLibrary()
      replyToTermination(sender, true)
    }
    return .terminateLater
  }
}
