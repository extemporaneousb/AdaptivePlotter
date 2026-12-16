import AppKit
import SwiftUI
import PlotterRuntime
import PortraitCore
import PortraitLibrary

/// Photo authoring and recovery of work from the earlier Flow portfolio.
package struct PortraitAuthoringView: View {
  @Bindable package var model: PortraitAuthoringModel
  @Bindable package var camera: PortraitStudioModel
  package var selectCamera: () async -> String? = { nil }
  package var handoffTitle = "Export Drawing"
  package var handoff: ((Drawing) async -> String?)? = nil
  package var embedded = false
  private let showsSidebar: Bool
  package var photoSelected: (PhotoRef?) -> Void = { _ in }
  @State private var showingCamera = false
  @State private var openingArchiveDrawing = false
  @Environment(\.drawingPresentationPolicy) private var presentationPolicy
  @State private var message: String?
  package var openSavedDrawing: (PhotoRef?, DrawingRef) -> Void = { _, _ in }

  package init(model: PortraitAuthoringModel, camera: PortraitStudioModel,
    selectCamera: @escaping () async -> String? = { nil }, handoffTitle: String = "Export Drawing",
    handoff: ((Drawing) async -> String?)? = nil, embedded: Bool = false, showsSidebar: Bool = true, photoSelected: @escaping (PhotoRef?) -> Void = { _ in },
    openSavedDrawing: @escaping (PhotoRef?, DrawingRef) -> Void = { _, _ in }) {
    self.openSavedDrawing = openSavedDrawing
    self.model = model; self.camera = camera; self.selectCamera = selectCamera
    self.handoffTitle = handoffTitle; self.handoff = handoff
    self.photoSelected = photoSelected; self.embedded = embedded; self.showsSidebar = showsSidebar
  }

  package var body: some View {
    VStack(spacing: 0) {
      if !embedded { acquisitionBar.padding(12) }
      if model.document?.purpose == .validationFixture {
        Text("VALIDATION PORTFOLIO — test-created judgments, not your artistic preferences")
          .font(.caption.weight(.semibold)).foregroundStyle(.orange).padding(.bottom, 6)
      }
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
        if model.needsRecovery { Button("Recover autosave") { Task { await model.recoverAutosave() } }.disabled(model.isBusy) }
        if model.isBusy && (model.stage != .explore || model.population.working != nil) { Button("Cancel") { model.cancel() }.keyboardShortcut(.escape, modifiers: presentationPolicy.modalUnavailableReason == nil ? [] : [.command]) }
      }.padding(8)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("flowAuthoring.workspace")
    .task { await model.open(forFraming: true) }
    .onChange(of: presentationPolicy.modalUnavailableReason) { _, reason in
      if reason != nil { showingCamera = false; PortraitAuthoringFiles.cancelPanel() }
    }
    .sheet(isPresented: $showingCamera) {
      PortraitAuthoringCameraPanel(model: model, camera: camera, strokeStyle: model.strokeStyle, selectCamera: selectCamera, photoSelected: { photoSelected($0) })
    }
    .overlay(alignment: .bottom) {
      if let message { HStack { Text(message); Button("Dismiss") { self.message = nil } }.padding().background(.regularMaterial) }
    }
    .background {
      PortraitScreenIllumination(isActive: camera.screenIlluminationActive) {
        Task { await camera.cancelRendering() }
      }
    }
  }

  private var status: String {
    if model.isBusy || model.needsRecovery || model.error != nil { return model.autosaveStatus }
    if openingArchiveDrawing { return "Opening archived drawing…" }
    if model.stage != .explore { return "Open a drawing to edit a copy in the Library." }
    return model.population.selectedID == nil
      ? "Crop settings are applied when you generate."
      : "Session recorded in Evolution history. Use Save to keep a drawing."
  }

  private var acquisitionBar: some View {
    HStack(spacing: 10) {
      Text("Drawing").font(.title2.weight(.semibold))

      Button("Capture Photo", systemImage: "camera") { if permitModal() { showingCamera = true } }
        .accessibilityIdentifier("flowAuthoring.openCamera")
      Spacer()

      if model.stage == .history, model.sendUnavailableReason == nil {
        Button(handoffTitle, systemImage: "square.and.arrow.up") {
          Task {
            do {
              if let handoff { message = await handoff(try await model.retainedDrawing()) }
              else if permitModal(), let url = await PortraitAuthoringFiles.exportDrawing() { try await model.exportDrawing(to: url) }
            } catch { message = error.localizedDescription }
          }
        }.accessibilityIdentifier("flowAuthoring.exportDrawing")
      }
    }.disabled(model.isBusy || model.needsRecovery).controlSize(.regular)
  }

  private var drawingStages: some View {
    VStack(alignment: .leading, spacing: 12) {
      if model.stage == .explore {
        PopulationView(model: model, workspace: model.population) { photo, drawing in
          openSavedDrawing(photo, drawing)
        }
      } else {
        HStack {
          Text("Flow archive").font(.title2.bold())
          if let source = model.selectedSource {
            Text(model.photoName(source) + " · " + model.currentBranch)
              .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          }
          Spacer()
          Button("Crop & draw", systemImage: "crop") {
            model.population.setup(model.committedAnalysisOptions)
            model.stage = .explore
          }.accessibilityIdentifier("flowArchive.crop")
        }
        if model.roundCandidates.isEmpty {
          ContentUnavailableView("No archived drawings", systemImage: "photo.on.rectangle")
        } else {
          ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 216), spacing: 12)], spacing: 12) {
              ForEach(model.roundCandidates) { candidate in
                FlowExplorationCandidateCard(model: model, candidate: candidate) {
                  guard !openingArchiveDrawing else { return }
                  openingArchiveDrawing = true
                  let presentation = model.photoPresentationRevision
                  Task {
                    defer { openingArchiveDrawing = false }
                    guard presentation == model.photoPresentationRevision else { return }
                    do {
                      if let (photo, drawing) = try await model.openArchivedDrawing(candidate) {
                        openSavedDrawing(photo, drawing)
                      }
                    } catch is CancellationError { }
                    catch { message = error.localizedDescription }
                  }
                }
              }
            }.padding(2)
          }
        }
      }
    }
    .disabled(model.stage != .explore && (model.isBusy || model.needsRecovery || openingArchiveDrawing))
    .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func permitModal() -> Bool {
    if let reason = presentationPolicy.modalUnavailableReason { message = reason; return false }
    return true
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
      let decoded = await FlowPresentationImageCache.shared.load(data: data, identity: identity,
        maximumDimension: maximumDimension)
      guard !Task.isCancelled else { return }
      image = decoded; loadedRequest = captured
    }
  }
}
