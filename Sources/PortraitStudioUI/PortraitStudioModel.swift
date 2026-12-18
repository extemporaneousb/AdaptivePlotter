import Foundation
import Observation
import DrawingLibrary
import PortraitCore
import PortraitArtists
import PortraitLibrary
import PlotterModel
import PlotterRuntime

@Observable @MainActor
package final class PortraitCameraPreviewModel {
  package init() {}
  package var frame: DisplayedFrame?
}

/// Capture and camera lifecycle. Drawing selection belongs to the shared collection.
@Observable @MainActor
package final class PortraitStudioModel {
  package let library: DrawingLibrary
  package let sketches: PortraitSketchCollection
  package private(set) var devices: [CameraDevice] = []
  package var selectedDeviceID: CameraDeviceID?
  package private(set) var cameraIsRunning = false
  package private(set) var cameraIsStarting = false
  package private(set) var cameraStatus: String?
  package private(set) var isCapturing = false
  package private(set) var screenIlluminationActive = false
  package private(set) var capturePhase: String?
  package private(set) var captureProgress = 0.0
  package let preview = PortraitCameraPreviewModel()
  @ObservationIgnored private let camera: CameraCapture
  @ObservationIgnored private let photoAcquirer: any PortraitPhotoAcquiring
  @ObservationIgnored private let frameSource: any PortraitFrameAcquiring
  @ObservationIgnored private let captureClock: any PortraitCaptureClock
  @ObservationIgnored private let photoRetention: PortraitPhotoRetention
  @ObservationIgnored private var illuminationTask: Task<Void, Never>?
  @ObservationIgnored private var frameTask: Task<Void, Never>?
  @ObservationIgnored private var acquisitionWorker: Task<PortraitPhoto, Error>?
  @ObservationIgnored private var acquisitionRevision: UInt64 = 0
  @ObservationIgnored private var cameraGeneration: UInt64 = 0
  // A burst identifies an occurrence. The owned stream identifies the session.
  @ObservationIgnored private var captureSessionID = UUID()
  @ObservationIgnored private var runningDevice: CameraDeviceID?
  @ObservationIgnored private var isShutdown = false

  package init(camera: CameraCapture = CameraCapture(materializationPolicy:
    LiveFrameMaterializationPolicy(minimumPreviewIntervalNanoseconds: 33_333_333)),
    library: DrawingLibrary = DrawingLibrary(directoryURL: PortraitAuthoringModel.defaultDirectory),
    photoAcquirer: any PortraitPhotoAcquiring = PortraitImageAnalyzer(),
    frameSource: (any PortraitFrameAcquiring)? = nil,
    captureClock: any PortraitCaptureClock = PortraitSystemCaptureClock(),
    photoRetention: PortraitPhotoRetention = PortraitPhotoRetention()) {
    self.library = library; sketches = PortraitSketchCollection(library: library)
    self.camera = camera; self.photoAcquirer = photoAcquirer
    self.frameSource = frameSource ?? PortraitCameraFrameSource(camera: camera)
    self.captureClock = captureClock; self.photoRetention = photoRetention
  }
  package func discover(excluding plotterDeviceID: CameraDeviceID?) async {
    guard !isShutdown else { return }
    await camera.discoverDevices()
    let snapshot = await camera.snapshot()
    guard !isShutdown else { return }
    devices = snapshot.devices.filter { $0.id != plotterDeviceID }
    if !devices.contains(where: { $0.id == selectedDeviceID }) {
      // Selection is a default, not permission to acquire the camera. Keep an
      // explicit valid choice across discovery and prefer the Mac's face camera.
      selectedDeviceID = devices.first(where: { $0.name.localizedCaseInsensitiveContains("FaceTime") })?.id
        ?? (devices.count == 1 ? devices.first?.id : nil)
    }
  }

  package func startCamera() async {
    guard !isShutdown else { return }
    guard let selectedDeviceID else {
      cameraStatus = devices.isEmpty ? "No portrait camera is available. Connect a camera or import a photo." : "Choose a camera explicitly, then start Live preview."
      return
    }
    // Repeated photos share the same live session. Restarting here on every
    // capture threw away a healthy stream immediately before its short burst.
    let observedGeneration = cameraGeneration
    let current = await camera.snapshot()
    guard !isShutdown, observedGeneration == cameraGeneration,
      self.selectedDeviceID == selectedDeviceID else { return }
    if current.state == .running, current.selectedDeviceID == selectedDeviceID, runningDevice == selectedDeviceID {
      cameraIsRunning = true
      cameraStatus = current.error?.actionableDescription
      return
    }
    let generation = cameraGeneration &+ 1
    await stopCamera()
    guard generation == cameraGeneration else { return }
    cameraIsStarting = true
    cameraStatus = nil
    defer { if generation == cameraGeneration { cameraIsStarting = false } }
    do {
      try await camera.select(selectedDeviceID)
      guard generation == cameraGeneration else { return }
      let frames = await camera.frames()
      guard generation == cameraGeneration else { return }
      await camera.start()
      let snapshot = await camera.snapshot()
      guard generation == cameraGeneration else { return }
      guard self.selectedDeviceID == selectedDeviceID, snapshot.selectedDeviceID == selectedDeviceID else {
        await stopCamera()
        return
      }
      cameraIsRunning = snapshot.state == .running
      cameraStatus = snapshot.error?.actionableDescription
      if cameraIsRunning {
        runningDevice = selectedDeviceID
        frameTask = Task { [weak self] in
          for await frame in frames {
            guard !Task.isCancelled else { return }
            DrawingWorkDiagnostics.record("previewFrames")
            self?.preview.frame = frame
          }
        }
      }
    } catch {
      if generation == cameraGeneration {
        cameraStatus = (error as? CameraCaptureError)?.actionableDescription ?? error.localizedDescription
      }
    }
  }

  package func stopCamera() async {
    cameraGeneration &+= 1
    runningDevice = nil
    captureSessionID = UUID()
    if isCapturing { await cancelRendering() }
    let frames = frameTask
    frames?.cancel()
    frameTask = nil
    preview.frame = nil
    cameraIsRunning = false
    cameraIsStarting = false
    await camera.stop()
    await frames?.value
  }


  package func capturePhoto() async -> PortraitPhoto? {
    guard !isShutdown, !isCapturing, !cameraIsStarting,
      runningDevice == nil || runningDevice == selectedDeviceID else { return nil }
    let session = captureSessionID, device = selectedDeviceID
    acquisitionRevision &+= 1
    let revision = acquisitionRevision, acquirer = photoAcquirer, source = frameSource
    let clock = captureClock, retention = photoRetention
    illuminationTask?.cancel(); illuminationTask = nil; screenIlluminationActive = false
    isCapturing = true; capturePhase = "Waiting for fresh camera video…"
    captureProgress = 0
    let worker = Task.detached(priority: .userInitiated) { [weak self] () async throws -> PortraitPhoto in
      let waitingAt = await clock.now(), boundary = try await source.latestCaptureNanoseconds() ?? 0
      var ready = false
      while await clock.now() - waitingAt < 3 {
        try Task.checkCancellation()
        if let timestamp = try await source.latestCaptureNanoseconds(), timestamp > boundary { ready = true; break }
        try await clock.sleep(seconds: 0.05)
      }
      guard ready else { throw StudioPhotoError.invalid("The selected camera is not delivering fresh video. Restart Camera, then retry Capture Photo.") }
      await self?.beginIllumination(revision: revision)
      let started = await clock.now()
      try await clock.sleep(seconds: 0.25)
      var last = try await source.latestCaptureNanoseconds() ?? 0
      var seen = Set<FrameID>(), buffer = PortraitBurstBuffer(retention: retention)
      while await clock.now() - started < 0.8 {
        try Task.checkCancellation()
        let sampleStarted = await clock.now()
        if let frame = try await source.latestFrame(newerThanNanoseconds: last), frame.captureNanoseconds > last,
          seen.insert(frame.id).inserted {
          last = frame.captureNanoseconds
          let acquired = try await acquirer.acquire(frame)
          buffer.append(.init(data: acquired.data, frameID: frame.id, captureNanoseconds: frame.captureNanoseconds,
            label: "Captured frame", sourcePixelExtent: acquired.sourcePixelExtent))
        }
        let now = await clock.now()
        await self?.updateCapture(min(1, (now - started) / 0.8), revision: revision)
        let remaining = 0.8 - (now - started)
        if remaining > 0 { try await clock.sleep(seconds: min(remaining, max(0.001, 0.1 - (now - sampleStarted)))) }
      }
      try Task.checkCancellation()
      guard let sample = try PortraitBurstSelector.select(from: buffer.samples) else {
        throw StudioPhotoError.invalid("The selected camera stopped delivering fresh video during capture. Use Restart Camera, then retry Capture Photo.")
      }
      return PortraitPhoto(id: UUID(), data: sample.data, label: sample.label, capturedAt: Date(),
        frameID: sample.frameID, captureNanoseconds: sample.captureNanoseconds, pose: .front,
        sourcePixelExtent: sample.sourcePixelExtent, captureSessionID: session, selectionProvenance: sample.selectionProvenance)
    }
    acquisitionWorker = worker
    defer { if acquisitionRevision == revision {
      illuminationTask?.cancel(); illuminationTask = nil
      acquisitionWorker = nil; isCapturing = false; screenIlluminationActive = false; capturePhase = nil
    } }
    do {
      let photo = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
      guard !isShutdown, acquisitionRevision == revision, session == captureSessionID,
        device == selectedDeviceID, !Task.isCancelled else { return nil }
      cameraStatus = nil
      return photo
    } catch is CancellationError { return nil }
    catch { if acquisitionRevision == revision { cameraStatus = error.localizedDescription }; return nil }
  }
  private func beginIllumination(revision: UInt64) {
    guard !isShutdown, revision == acquisitionRevision, !Task.isCancelled else { return }
    illuminationTask?.cancel()
    screenIlluminationActive = true; capturePhase = "Capturing fresh frames…"
    illuminationTask = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(0.8)) } catch { return }
      guard let self, !Task.isCancelled, !self.isShutdown, self.acquisitionRevision == revision else { return }
      self.screenIlluminationActive = false; self.captureProgress = 1; self.illuminationTask = nil
    }
  }
  private func updateCapture(_ value: Double, revision: UInt64) {
    guard revision == acquisitionRevision else { return }; captureProgress = max(captureProgress, value)
  }
  package func cancelRendering() async {
    acquisitionRevision &+= 1; let revision = acquisitionRevision
    let worker = acquisitionWorker
    acquisitionWorker = nil
    illuminationTask?.cancel(); illuminationTask = nil
    isCapturing = false; screenIlluminationActive = false; capturePhase = nil
    worker?.cancel()
    _ = await worker?.result
    guard acquisitionRevision == revision else { return }
    isCapturing = false; screenIlluminationActive = false; capturePhase = nil
  }
  package func shutdown() async {
    guard !isShutdown else { return }
    isShutdown = true
    illuminationTask?.cancel(); illuminationTask = nil; screenIlluminationActive = false
    await cancelRendering(); await stopCamera(); await sketches.shutdown()
  }
}
