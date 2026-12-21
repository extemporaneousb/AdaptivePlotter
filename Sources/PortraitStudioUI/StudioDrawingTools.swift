import AppKit
import PortraitCore
import PortraitLibrary
import PortraitArtists
import SwiftUI
import UniformTypeIdentifiers

/// The Drawing workspace keeps its framing and selection while the same draft
/// editor used by Photos runs in a sheet. Submitted requests stay with Studio.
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

  /// Hosted above the destinations so route changes never dismiss the result.
  @ViewBuilder package func agentStatus(reviewing: Binding<Bool>) -> some View {
    if model.codexInBackground, let draft = model.codexDraft {
      HStack(spacing: 12) {
        if draft.busy { ProgressView().controlSize(.small) }
        else { Image(systemName: draft.candidate == nil ? "exclamationmark.circle" : "pencil.and.outline") }
        TimelineView(.periodic(from: .now, by: 1)) { _ in
          Text(draft.backgroundTitle).fontWeight(.medium)
          if let progress = draft.progress {
            Text(progress.started.duration(to: .now).formatted(.time(pattern: .minuteSecond)))
              .monospacedDigit().foregroundStyle(.secondary)
          }
        }
        if let estimate = draft.candidate?.estimate {
          Text("≈ \(estimate.durationText)").monospacedDigit().help(estimate.details)
        }
        Text([draft.prompt?.rawValue ?? "Custom", draft.selectedOption?.title ?? draft.model.model,
          draft.model.effort.map { "\($0.title) reasoning" }].compactMap { $0 }.joined(separator: " · "))
          .foregroundStyle(.secondary).lineLimit(1)
        Spacer()
        if draft.busy {
          Button("Cancel") { model.dismissCodexAuthoring() }
            .disabled(draft.phase == .saving).accessibilityIdentifier("drawing.agent.cancel")
        } else {
          Button("Review") {
            authoring.population.pause()
            reviewing.wrappedValue = true
          }.disabled(model.isBusy || authoring.isBusy || model.isAuthoringStroke || model.editor != nil)
            .accessibilityIdentifier("drawing.agent.review")
        }
      }
      .padding(.horizontal, 20).padding(.vertical, 8)
      .background(.bar)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("drawing.agent.status")
      .sheet(isPresented: reviewing) {
        StudioDraftEditor(model: model, route: $route, hideAgent: { reviewing.wrappedValue = false })
          .padding(20).frame(width: 640, height: 570)
          .interactiveDismissDisabled()
      }
      .onChange(of: draft.phase) { _, phase in
        if phase == .preparing || phase == .generating { reviewing.wrappedValue = false }
      }
      .onDisappear { reviewing.wrappedValue = false }
      Divider()
    }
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
    if model.codexTransport != nil && !model.codexInBackground {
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
  var hideAgent: (() -> Void)? = nil
  @Environment(\.drawingPresentationPolicy) private var presentationPolicy
  @State private var panel: NSOpenPanel?

  var body: some View {
    Group {
      if let draft = model.codexDraft, (hideAgent != nil) == model.codexInBackground {
        StudioCodexAuthoringView(draft: draft, library: model.sketches.library, generate: { correcting in
          model.generateCodex(draft, correcting: correcting, route: $route)
        }, save: {
          model.saveCodex(draft, route: $route)
        }, close: { model.dismissCodexAuthoring() }, hide: hideAgent, revise: {
          model.reviseCodex(draft)
        }, compare: {
          model.saveCodexAndCompare(draft, route: $route)
        })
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
