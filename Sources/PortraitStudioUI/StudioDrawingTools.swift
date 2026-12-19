import AppKit
import PortraitCore
import PortraitLibrary
import PortraitArtists
import SwiftUI
import UniformTypeIdentifiers

/// The Drawing workspace keeps its framing and selection while the same draft
/// editor used by Photos runs in a sheet. Navigation revokes the draft.
package struct StudioDrawingTools: View {
  let model: DrawingLibraryBrowserModel
  let authoring: PortraitAuthoringModel
  @Binding var route: DrawingLibraryRoute
  let target: DrawingDestinationAuthoringTarget?
  @State private var presenting = false

  package init(model: DrawingLibraryBrowserModel, authoring: PortraitAuthoringModel,
    route: Binding<DrawingLibraryRoute>, target: DrawingDestinationAuthoringTarget?) {
    self.model = model
    self.authoring = authoring
    _route = route
    self.target = target
  }

  package var body: some View {
    let unavailable = authoring.isBusy || authoring.needsRecovery || model.isBusy || model.editor != nil || model.isAuthoringStroke
    return HStack(spacing: 8) {
      StudioDraftActions(model: model, route: $route, authoring: authoring, target: target) {
        presenting = true
      }
    }
    .disabled(unavailable)
    .focusedSceneValue(\.newStrokeDrawing, unavailable ? nil : {
      authoring.population.pause()
      if model.beginStrokeAuthoring() != nil { presenting = true }
    })
    .sheet(isPresented: $presenting) {
      StudioDraftEditor(model: model, route: $route)
        .padding(20).frame(width: 640, height: 570)
        .interactiveDismissDisabled()
    }
    .onChange(of: presenting) { _, visible in
      authoring.population.guidePresented = visible
    }
    .onChange(of: model.isAuthoringStroke) { _, active in
      if !active { presenting = false }
    }
    .onChange(of: route) { _, _ in closeDraft() }
    .onDisappear { closeDraft() }
  }

  private func closeDraft() {
    guard presenting else { return }
    presenting = false
    authoring.population.guidePresented = false
    if model.codexDraft != nil || model.strokeDraft != nil { model.dismissStrokeAuthoring() }
  }
}

/// Both the embedded browser and the Drawing toolbar bind the same commands.
/// Discovery only reads local state. It cannot prepare a crop or send a request.
struct StudioDraftActions: View {
  let model: DrawingLibraryBrowserModel
  @Binding var route: DrawingLibraryRoute
  let authoring: PortraitAuthoringModel?
  let target: DrawingDestinationAuthoringTarget?
  let presented: @MainActor () -> Void

  struct Action: Identifiable {
    let artist: StudioArtists.Descriptor
    let context: StudioArtists.Context
    let open: @MainActor () -> Bool
    var id: String { artist.id }
  }

  private var context: StudioArtists.Context {
    if let drawing = route.drawing, model.sketches.selected?.reference != drawing { return .verifying }
    if let authoring, route.drawing == nil, let photo = route.photo, !authoring.hasLoadedPhoto(photo) { return .verifying }
    return route.input == nil && route.photo == nil ? .blank : .photo
  }

  var actions: [Action] {
    var result: [Action] = []
    if model.codexTransport != nil {
      result.append(.init(artist: StudioArtists.codex.descriptor, context: context) {
        if let authoring { return model.beginCodexForDrawing(authoring, route: route, observation: target) != nil }
        return model.beginCodexAuthoring(route: route, observation: target) != nil
      })
    }
    if authoring == nil {
      result.append(.init(artist: StudioArtists.stroke.descriptor, context: .blank) {
        model.beginStrokeAuthoring() != nil
      })
    }
    return result
  }

  var body: some View {
    ForEach(actions) { action in
      Button {
        guard let current = actions.first(where: { $0.id == action.id }),
          current.artist.availability(current.context).ready else { return }
        authoring?.population.pause()
        if current.open() { presented() }
      } label: {
        Label(action.artist.title, systemImage: action.artist.symbol)
          .frame(maxWidth: authoring == nil ? nil : .infinity)
      }
      .disabled(model.isBusy || model.editor != nil || model.isAuthoringStroke ||
        !action.artist.availability(action.context).ready)
      .help(action.artist.help)
      .accessibilityIdentifier(action.artist.accessibilityID)
    }
  }
}

struct StudioDraftEditor: View {
  let model: DrawingLibraryBrowserModel
  @Binding var route: DrawingLibraryRoute
  @Environment(\.drawingPresentationPolicy) private var presentationPolicy
  @State private var panel: NSOpenPanel?

  var body: some View {
    Group {
      if let draft = model.codexDraft {
        StudioCodexAuthoringView(draft: draft, library: model.sketches.library, generate: { correcting in
          model.generateCodex(draft, correcting: correcting, route: $route)
        }, save: {
          model.saveCodex(draft, route: $route)
        }, close: { model.dismissCodexAuthoring() })
      } else if let draft = model.strokeDraft {
        StrokeAuthoringView(draft: draft, openFile: {
          model.openStrokeFile(draft, route: $route, choose: chooseStrokeFile)
        }, save: {
          model.saveStroke(draft, route: $route)
        }, cancel: { model.dismissStrokeAuthoring() })
      }
    }.onDisappear { panel?.cancel(nil) }
      .onChange(of: presentationPolicy.modalUnavailableReason) { _, reason in
        if reason != nil { panel?.cancel(nil) }
      }
  }

  private func chooseStrokeFile() async -> URL? {
    if let reason = presentationPolicy.modalUnavailableReason { model.report(reason); return nil }
    guard !Task.isCancelled, panel == nil else { return nil }
    let picker = NSOpenPanel()
    picker.title = "Open Stroke Source"
    picker.canChooseFiles = true
    picker.canChooseDirectories = false
    picker.allowsMultipleSelection = false
    if let type = UTType(filenameExtension: "stroke", conformingTo: .plainText) {
      picker.allowedContentTypes = [type]
    }
    panel = picker
    defer { panel = nil }
    guard await picker.begin() == .OK, !Task.isCancelled else { return nil }
    return picker.url
  }
}
