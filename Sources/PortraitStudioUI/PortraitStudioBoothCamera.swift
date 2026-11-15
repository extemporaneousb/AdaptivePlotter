import SwiftUI
import PlotterModel
import PlotterRuntime

/// The preview gives up height before either the camera controls or the shutter.
/// Keep the status and full-width hit target in a reserved footer, outside video.
package struct PortraitStudioBoothCamera: View {
  @Bindable package var camera: PortraitStudioModel
  package var savingCapture: Bool
  package var needsRecovery: Bool
  package var selectionChanged: () -> Void
  package var startPreview: () -> Void
  package var capture: () -> Void

  package init(camera: PortraitStudioModel, savingCapture: Bool, needsRecovery: Bool,
    selectionChanged: @escaping () -> Void, startPreview: @escaping () -> Void, capture: @escaping () -> Void) {
    self.camera = camera; self.savingCapture = savingCapture; self.needsRecovery = needsRecovery
    self.selectionChanged = selectionChanged; self.startPreview = startPreview; self.capture = capture
  }

  package var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 8) {
        Picker("Camera", selection: $camera.selectedDeviceID) {
          Text("Choose camera").tag(Optional<CameraDeviceID>.none)
          ForEach(camera.devices) { Text($0.name).tag(Optional($0.id)) }
        }.disabled(camera.isCapturing || camera.cameraIsStarting || savingCapture)
          .accessibilityIdentifier("portraitStudio.cameraSelector")
          .onChange(of: camera.selectedDeviceID) { _, _ in selectionChanged() }
        HStack(spacing: 8) {
          Button("Refresh cameras", systemImage: "arrow.clockwise") { Task { await camera.discover(excluding: nil) } }
            .disabled(camera.isCapturing || camera.cameraIsStarting || savingCapture)
            .accessibilityIdentifier("portraitStudio.refreshCameras")
          Button(camera.cameraIsRunning ? "Restart preview" : "Start preview", systemImage: "video") {
            startPreview()
          }
          .disabled(camera.selectedDeviceID == nil || camera.isCapturing || camera.cameraIsStarting || savingCapture)
          .accessibilityIdentifier("portraitStudio.startPreview")
        }
      }.fixedSize(horizontal: false, vertical: true)
      PortraitCameraPreview(model: camera.preview).environment(\.colorScheme, .dark)
        .frame(minHeight: 0, maxHeight: .infinity)
        .background(.black.opacity(0.9), ignoresSafeAreaEdges: [])
        .accessibilityIdentifier("portraitStudio.cameraPreview")
    }
    .safeAreaInset(edge: .bottom, spacing: 12) {
      VStack(alignment: .leading, spacing: 10) {
        Text(camera.capturePhase ?? camera.cameraStatus ?? cameraInstructions)
          .font(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("portraitStudio.cameraStatus")
        Button(action: capture) {
          Label(camera.isCapturing ? "Cancel capture" : "Capture photo", systemImage: camera.isCapturing ? "xmark" : "camera.fill")
            .font(.title3.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
        .keyboardShortcut(camera.isCapturing ? nil : KeyboardShortcut(" ", modifiers: []))
        .disabled(!camera.isCapturing && (!camera.cameraIsRunning || camera.cameraIsStarting || savingCapture || needsRecovery))
        .accessibilityIdentifier("portraitStudio.capture")
        Text("Space to take a photo").font(.caption).foregroundStyle(.secondary)
      }
      .fixedSize(horizontal: false, vertical: true)
      .background(.background)
    }
    .task { await camera.discover(excluding: nil) }
  }
  private var cameraInstructions: String {
    if savingCapture { return "Saving photo…" }
    if camera.cameraIsStarting { return "Starting camera preview…" }
    if camera.cameraIsRunning { return "Frame your face, then click Capture photo or press Space. The camera stays ready for your next photo." }
    if camera.devices.isEmpty { return "No camera is available. Refresh cameras or import a photo from File." }
    return camera.selectedDeviceID == nil ? "Choose a camera, then start the preview." : "Start the preview to take photos."
  }
}
