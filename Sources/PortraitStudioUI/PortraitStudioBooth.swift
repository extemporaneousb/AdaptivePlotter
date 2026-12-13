import AppKit
import SwiftUI
import PortraitArtists
import PortraitCore
import PlotterRuntime

/// Capture is opt-in. Both destinations edit the same draft and share the same crop preparation.
package struct PortraitStudioBooth: View {
  @Bindable package var model: PortraitAuthoringModel
  @Bindable package var camera: PortraitStudioModel
  package var showsSource = true
  package var showsCaptureLight = true
  package var openDrawing: () -> Void
  package var presentationIsCurrent: @MainActor () -> Bool
  package var photoSelected: (PhotoRef) -> Void
  @State private var live = false
  @State private var savingCapture = false
  @State private var cameraTask: Task<Void, Never>?
  package init(model: PortraitAuthoringModel, camera: PortraitStudioModel, showsSource: Bool = true, showsCaptureLight: Bool = true, presentationIsCurrent: @escaping @MainActor () -> Bool = { true }, photoSelected: @escaping (PhotoRef) -> Void = { _ in }, openDrawing: @escaping () -> Void) {
    self.presentationIsCurrent = presentationIsCurrent
    self.model = model; self.camera = camera; self.openDrawing = openDrawing; self.photoSelected = photoSelected; self.showsSource = showsSource; self.showsCaptureLight = showsCaptureLight
  }
  package var body: some View {
    HSplitView {
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          Text("Camera").font(.title2.bold())
          Spacer()
          Button(live ? "Stop camera" : "Live preview", systemImage: live ? "video.slash" : "video") {
            live.toggle()
            if !live { stopCamera() }
          }.accessibilityIdentifier("portraitStudio.livePreview")
        }
        if live { liveCamera }
        else {
          ContentUnavailableView("Camera off", systemImage: "camera",
            description: Text("Start a live preview to take a portrait, or import a photo from the File menu."))
        }
      }.padding(20).frame(minWidth: 410, idealWidth: 580, maxWidth: .infinity, maxHeight: .infinity)
      VStack(alignment: .leading, spacing: 16) {
        Text("Last photo").font(.title2.bold())
        if showsSource, let ref = model.currentPhotoRef {
          PopulationCropView(model: model, options: Binding(get: { model.population.options }, set: { model.population.setup($0) }),
            previous: model.population.rounds.filter { $0.photo == ref }.map(\.options))
            .disabled(model.isBusy || model.needsRecovery || savingCapture)
          Button("Draw this photo", systemImage: "pencil.and.outline") {
            model.newPopulation()
            openDrawing()
          }.buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(model.isBusy || model.needsRecovery || savingCapture)
            .accessibilityIdentifier("portraitStudio.drawPhoto")
        } else {
          ContentUnavailableView("No photo selected", systemImage: "photo",
            description: Text("After capture, choose a crop here or take another photo."))
        }
        if let error = model.error { Text(error).foregroundStyle(.red) }
        if model.needsRecovery { Button("Recover autosave") { Task { await model.recoverAutosave() } } }
      }.padding(20).frame(minWidth: 410, idealWidth: 560, maxWidth: .infinity, maxHeight: .infinity)
    }
    .onDisappear { stopCamera() }
    .background {
      if showsCaptureLight { PortraitScreenIllumination(isActive: camera.screenIlluminationActive) { Task { await camera.cancelRendering() } } }
    }
  }
  private var liveCamera: some View {
    PortraitStudioBoothCamera(camera: camera, savingCapture: savingCapture, needsRecovery: model.needsRecovery,
      selectionChanged: stopCamera, startPreview: {
        cameraTask = Task { await camera.stopCamera(); guard !Task.isCancelled else { return }; await camera.startCamera() }
      }, capture: capturePhoto)
  }
  private func capturePhoto() {
    if camera.isCapturing { Task { await camera.cancelRendering() }; return }
    guard camera.cameraIsRunning, !camera.cameraIsStarting, !savingCapture, !model.needsRecovery else { return }
    savingCapture = true
    cameraTask = Task {
      defer { savingCapture = false; cameraTask = nil }
      let result = await PortraitPhotoAcquisition.capture(model: model, isStillCurrent: presentationIsCurrent) {
        await camera.captureForPortfolio(strokeStyle: model.strokeStyle)
      }
      if result.presentationIsCurrent(), let reference = result.adopted { photoSelected(reference) }
    }
  }
  private func stopCamera() {
    model.invalidatePhotoAcquisition()
    cameraTask?.cancel(); cameraTask = nil
    Task { await camera.cancelRendering(); await camera.stopCamera() }
  }
}
