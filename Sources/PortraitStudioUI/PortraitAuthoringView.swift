import AppKit
import SwiftUI
import PlotterRuntime
import PortraitCore
import PortraitLibrary

/// Frame the loaded Photo and review generations. Saved revisions open in the shared editor.
package struct PortraitAuthoringView: View {
  @Bindable package var model: PortraitAuthoringModel
  private let showsSidebar: Bool
  private let tools: StudioDrawingTools?
  package var photoSelected: (PhotoRef?) -> Void = { _ in }
  @Environment(\.drawingPresentationPolicy) private var presentationPolicy
  package var openSavedDrawing: (PhotoRef?, DrawingRef) -> Void = { _, _ in }

  package init(model: PortraitAuthoringModel, showsSidebar: Bool = true, tools: StudioDrawingTools? = nil,
    photoSelected: @escaping (PhotoRef?) -> Void = { _ in },
    openSavedDrawing: @escaping (PhotoRef?, DrawingRef) -> Void = { _, _ in }) {
    self.openSavedDrawing = openSavedDrawing
    self.model = model
    self.tools = tools
    self.photoSelected = photoSelected
    self.showsSidebar = showsSidebar
  }

  package var body: some View {
    VStack(spacing: 0) {
      Divider()
      if showsSidebar {
        HSplitView {
          PortraitAuthoringSidebar(model: model, photoSelected: { photoSelected($0) },
            retainedSelected: { photo, entry in openSavedDrawing(photo, entry.reference) })
            .frame(minWidth: 240, idealWidth: 260, maxWidth: 310)
          drawingStages
        }
      } else { drawingStages }
      Divider()
      HStack {
        if model.isBusy { ProgressView().controlSize(.small) }
        Text(status).font(.caption).foregroundStyle(model.error == nil ? .secondary : .primary)
          .textSelection(.enabled).lineLimit(2)
        Spacer()
        if model.isBusy && model.population.working != nil { Button("Cancel") { model.cancel() }.keyboardShortcut(.escape, modifiers: presentationPolicy.modalUnavailableReason == nil ? [] : [.command]) }
      }.padding(8)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("studioNavigator.workspace")
    .task { await model.open(forFraming: true) }
    .onChange(of: presentationPolicy.modalUnavailableReason) { _, reason in
      if reason != nil { PortraitAuthoringFiles.cancelPanel() }
    }
  }

  private var status: String {
    if model.isBusy || model.needsRecovery || model.error != nil { return model.autosaveStatus }
    return model.population.selectedID == nil || model.population.editingCrop
      ? "The original photo stays unchanged."
      : "You can revisit these drawings in History. Only drawings you save appear in the sidebar."
  }

  private var drawingStages: some View {
    PopulationView(model: model, workspace: model.population, tools: tools) { photo, drawing in
      openSavedDrawing(photo, drawing)
    }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

package struct PortraitAuthoringImage: View {
  package let data: Data?
  package let identity: String
  package let maximumDimension: Int
  private struct Request: Hashable { let identity: String; let dimension: Int; let hasData: Bool }
  @State private var image: NSImage?
  @State private var loadedRequest: Request?
  package init(data: Data?, identity: String, maximumDimension: Int = 2048) {
    self.data = data; self.identity = identity; self.maximumDimension = maximumDimension
  }
  private var request: Request { .init(identity: identity, dimension: maximumDimension, hasData: data != nil) }
  package var body: some View {
    Group {
      if loadedRequest == request, let image { Image(nsImage: image).resizable().scaledToFit() }
      else { Rectangle().fill(.quaternary).overlay { Image(systemName: "photo").foregroundStyle(.secondary) } }
    }.task(id: request) {
      let captured = request
      image = nil; loadedRequest = nil
      guard let data else { return }
      let decoded = await StudioImageCache.shared.load(data: data, identity: identity,
        maximumDimension: maximumDimension)
      guard !Task.isCancelled else { return }
      image = decoded; loadedRequest = captured
    }
  }
}
