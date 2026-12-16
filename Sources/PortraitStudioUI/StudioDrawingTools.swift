import AppKit
import PortraitCore
import PortraitLibrary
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

  private var canUseSelection: Bool {
    if let drawing = route.drawing { return model.sketches.selected?.reference == drawing }
    guard let photo = route.photo else { return true }
    return authoring.hasLoadedPhoto(photo) && authoring.stage == .explore
  }

  package var body: some View {
    HStack(spacing: 8) {
      if model.codexTransport != nil {
        Button("Prompt Codex", systemImage: "text.bubble") {
          authoring.population.pause()
          presenting = model.beginCodexForDrawing(authoring, route: route, observation: target) != nil
        }
        .disabled(!canUseSelection)
        .help("Draft a Stroke drawing from a blank field or the selected crop. Review the input before sending.")
        .accessibilityIdentifier("drawing.codex.author")
      }
      Button("Author Stroke", systemImage: "chevron.left.forwardslash.chevron.right") {
        authoring.population.pause()
        presenting = model.beginStrokeAuthoring() != nil
      }
      .help("Type Stroke text or open a .stroke file.")
      .accessibilityIdentifier("drawing.library.stroke.author")
    }
    .disabled(authoring.isBusy || authoring.needsRecovery || model.isBusy || model.editor != nil || model.isAuthoringStroke)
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
