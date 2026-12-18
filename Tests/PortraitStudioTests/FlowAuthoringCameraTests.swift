import Foundation
import DrawingLibrary
import PlotterModel
import PlotterRuntime
import PortraitArtists
import PortraitCore
import PortraitLibrary
import PortraitStudioUI
import Testing

@Suite("Studio camera readiness and reuse", .serialized)
@MainActor
struct FlowAuthoringCameraTests {
  @Test("Delayed first frames and a second portfolio capture reuse one camera session and save distinct originals")
  func repeatedCapture() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let driver = AuthoringCameraDriver()
    let capture = CameraCapture(driver: driver)
    let camera = PortraitStudioModel(camera: capture, library: DrawingLibrary(directoryURL: directory.appendingPathComponent("camera")), photoAcquirer: AuthoringPhotoAcquirer())
    let authoring = PortraitAuthoringModel(directory: directory.appendingPathComponent("portfolio"))
    do {
      await camera.discover(excluding: nil)
      #expect(camera.selectedDeviceID == camera.devices.first?.id && !camera.cameraIsRunning)
      #expect(await driver.starts == 0)
      camera.selectedDeviceID = try #require(camera.devices.first?.id)
      await camera.startCamera()
      let first = try #require(await camera.capturePhoto())
      await authoring.open(); await authoring.addCapturedPhoto(first, title: authoring.nextPhotoTitle(capturedAt: first.capturedAt))
      let firstID = try #require(authoring.currentPhotoRef)
      let second = try #require(await camera.capturePhoto())
      await authoring.addCapturedPhoto(second, title: authoring.nextPhotoTitle(capturedAt: second.capturedAt))
      await camera.discover(excluding: nil)
      await camera.startCamera() // Idempotent start and discovery also preserve the stream.
      #expect(camera.selectedDeviceID == camera.devices.first?.id)
      #expect(await driver.starts == 1)
      #expect(camera.cameraIsRunning && camera.preview.frame != nil)
      #expect(second.captureNanoseconds! > first.captureNanoseconds!)
      #expect(second.id != first.id && second.data != first.data)
      #expect(first.captureSessionID == second.captureSessionID)
      let secondID = try #require(authoring.currentPhotoRef)
      #expect(firstID != secondID)
      let store = try #require(authoring.photoStore)
      let proof = try await store.library.photo(firstID)
      let facts = try #require(proof.assets.first { $0.descriptor.asset != proof.record.original })
      #expect(try JSONDecoder().decode(StudioCaptureProvenance.self, from: facts.bytes) == StudioCaptureProvenance(photo: first))
      #expect(try await store.load(firstID).data == first.data)
      #expect(try await store.load(secondID).data == second.data)
      #expect(try await store.library.photoMetadata(firstID).sessionID == store.library.photoMetadata(secondID).sessionID)
      let before = await capture.snapshot().diagnostics
      for _ in 0..<20 { _ = await capture.latestCaptureNanoseconds() }
      let after = await capture.snapshot().diagnostics
      #expect(after.returnOnlyExactRequestCount == before.returnOnlyExactRequestCount)
      #expect(after.exactContentHashComputationCount == before.exactContentHashComputationCount)
      await camera.stopCamera()
      #expect(!camera.cameraIsRunning && camera.preview.frame == nil && !camera.screenIlluminationActive)
      await camera.shutdown(); await authoring.shutdown()
    } catch { await camera.shutdown(); await authoring.shutdown(); throw error }
  }

  @Test("Stream reuse preserves capture grouping until restart or device change")
  func sessionBoundaries() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = CameraDevice(id: .init(rawValue: "a"), name: "First")
    let other = CameraDevice(id: .init(rawValue: "b"), name: "Second")
    let driver = AuthoringCameraDriver(devices: [first, other])
    let model = PortraitStudioModel(camera: CameraCapture(driver: driver), library: DrawingLibrary(directoryURL: root),
      photoAcquirer: AuthoringPhotoAcquirer(), frameSource: AuthoringMetadataFrames(stalled: false),
      captureClock: AuthoringAdvancingClock())
    await model.discover(excluding: nil)
    model.selectedDeviceID = first.id
    await model.startCamera()
    let a = try #require(await model.capturePhoto())
    await model.startCamera()
    let b = try #require(await model.capturePhoto())
    #expect(a.id != b.id && a.captureSessionID == b.captureSessionID)
    await model.stopCamera()
    await model.startCamera()
    let c = try #require(await model.capturePhoto())
    #expect(b.captureSessionID != c.captureSessionID)
    model.selectedDeviceID = other.id
    #expect(await model.capturePhoto() == nil)
    await model.startCamera()
    let d = try #require(await model.capturePhoto())
    #expect(c.captureSessionID != d.captureSessionID)
    #expect(await driver.starts == 3)
    await model.shutdown()
  }

  @Test("FaceTime is preferred without acquisition; refresh preserves a valid explicit selection and excludes the plotter")
  func preferredCamera() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let external = CameraDevice(id: .init(rawValue: "external"), name: "External camera")
    let faceTime = CameraDevice(id: .init(rawValue: "face"), name: "FaceTime HD Camera")
    let other = CameraDevice(id: .init(rawValue: "other"), name: "USB camera")
    let driver = AuthoringCameraDriver(devices: [external, faceTime, other])
    let camera = PortraitStudioModel(camera: CameraCapture(driver: driver), library: DrawingLibrary(directoryURL: directory))
    await camera.discover(excluding: nil)
    #expect(camera.selectedDeviceID == faceTime.id && !camera.cameraIsRunning)
    #expect(await driver.starts == 0)
    camera.selectedDeviceID = external.id
    await camera.discover(excluding: nil)
    #expect(camera.selectedDeviceID == external.id)
    await camera.discover(excluding: external.id)
    #expect(camera.selectedDeviceID == faceTime.id)
    await camera.discover(excluding: faceTime.id)
    #expect(camera.selectedDeviceID == nil, "Multiple non-FaceTime cameras require a choice.")
    await driver.setDevices([other])
    await camera.discover(excluding: nil)
    #expect(camera.selectedDeviceID == other.id)
    await driver.setDevices([])
    await camera.discover(excluding: nil)
    #expect(camera.selectedDeviceID == nil && camera.devices.isEmpty)
    #expect(await driver.starts == 0)
    await camera.shutdown()
  }

  @Test("A stalled stream times out before illumination and cancellation can be retried")
  func stalledAndCancelled() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let clock = AuthoringAdvancingClock(), frames = AuthoringMetadataFrames(stalled: true)
    let camera = PortraitStudioModel(library: DrawingLibrary(directoryURL: directory), photoAcquirer: AuthoringPhotoAcquirer(), frameSource: frames, captureClock: clock)
    #expect(await camera.capturePhoto() == nil)
    #expect(camera.cameraStatus?.contains("fresh video") == true)
    #expect(!camera.screenIlluminationActive && !camera.isCapturing)
    #expect(await frames.materializations == 0)
    await frames.resume()
    #expect(await camera.capturePhoto() != nil)
    #expect(camera.cameraStatus == nil)
    await camera.shutdown()

    let afterReady = AuthoringMetadataFrames(stalled: false, stallAfterReadiness: true)
    let interrupted = PortraitStudioModel(library: DrawingLibrary(directoryURL: directory.appendingPathComponent("interrupted")), photoAcquirer: AuthoringPhotoAcquirer(), frameSource: afterReady, captureClock: AuthoringAdvancingClock())
    #expect(await interrupted.capturePhoto() == nil)
    #expect(interrupted.cameraStatus?.contains("Restart Camera") == true)
    #expect(interrupted.cameraStatus?.contains("after the face video appears") != true)
    await interrupted.shutdown()

    let waiting = PortraitStudioModel(library: DrawingLibrary(directoryURL: directory.appendingPathComponent("cancelled")), frameSource: AuthoringMetadataFrames(stalled: true))
    let task = Task { await waiting.capturePhoto() }
    try await Task.sleep(for: .milliseconds(80))
    #expect(waiting.isCapturing && !waiting.screenIlluminationActive)
    await waiting.cancelRendering()
    #expect(await task.value == nil)
    #expect(!waiting.isCapturing && waiting.capturePhase == nil)
    await waiting.shutdown()
  }

  @Test("Exposure boundaries never materialize pixels and held encoding cannot extend illumination")
  func cheapBoundaryAndBoundedLight() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let frames = AuthoringMetadataFrames(stalled: false), acquirer = AuthoringHeldAcquirer()
    let camera = PortraitStudioModel(library: DrawingLibrary(directoryURL: directory), photoAcquirer: acquirer, frameSource: frames)
    let task = Task { await camera.capturePhoto() }
    for _ in 0..<100 {
      if await acquirer.entered { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(await acquirer.entered)
    #expect(await frames.zeroBoundaryMaterializations == 0)
    try await Task.sleep(for: .milliseconds(850))
    #expect(camera.isCapturing && !camera.screenIlluminationActive)
    await acquirer.release()
    #expect(await task.value != nil)
    #expect(!camera.screenIlluminationActive)
    await camera.shutdown()
  }
}

private actor AuthoringCameraDriver: CameraCaptureDriver {
  private(set) var starts = 0
  private var frames: Task<Void, Never>?
  private var devices: [CameraDevice]
  init(devices: [CameraDevice] = [.init(id: .init(rawValue: "authoring-camera"), name: "Delayed test camera")]) { self.devices = devices }
  func setDevices(_ devices: [CameraDevice]) { self.devices = devices }
  func authorizationState() async -> CameraAuthorizationState { .authorized }
  func requestAccess() async -> Bool { true }
  func discoverDevices() async -> [CameraDevice] { devices }
  func start(deviceID: CameraDeviceID, maximumFramesPerSecond: Double?, eventHandler: @escaping @Sendable (CameraDriverEvent) -> Void) async throws -> CameraCaptureDriverStartResult {
    starts += 1
    frames = Task {
      do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
      var stamp: UInt64 = 1
      while !Task.isCancelled {
        eventHandler(.frame(.init(width: 2, height: 2, rowBytes: 8,
          bytes: Data(repeating: UInt8(stamp % 255), count: 16), captureNanoseconds: stamp)))
        stamp += 1
        do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
      }
    }
    return .init(appliedMaximumFramesPerSecond: maximumFramesPerSecond)
  }
  func stop() async { let old = frames; frames = nil; old?.cancel(); await old?.value }
}
private actor AuthoringPhotoAcquirer: PortraitPhotoAcquiring {
  func acquire(_ frame: StampedFrame) async throws -> PortraitAcquiredPhoto {
    return .init(data: FlowAuthoringFixture.image(Int(frame.captureNanoseconds % 250)), sourcePixelExtent: nil)
  }
}
private actor AuthoringAdvancingClock: PortraitCaptureClock {
  var time = 0.0
  func now() -> TimeInterval { time }
  func sleep(seconds: TimeInterval) async throws { try Task.checkCancellation(); time = max(time.nextUp, time + seconds); await Task.yield() }
}
private actor AuthoringMetadataFrames: PortraitFrameAcquiring {
  var stalled: Bool
  var timestamp: UInt64 = 1
  private(set) var materializations = 0
  private(set) var zeroBoundaryMaterializations = 0
  private let stallAfterReadiness: Bool
  private var metadataReads = 0
  init(stalled: Bool, stallAfterReadiness: Bool = false) { self.stalled = stalled; self.stallAfterReadiness = stallAfterReadiness }
  func resume() { stalled = false }
  func latestCaptureNanoseconds() -> UInt64? {
    metadataReads += 1
    if stallAfterReadiness && metadataReads >= 3 { stalled = true }
    if !stalled { timestamp += 1 }
    return timestamp
  }
  func latestFrame(newerThanNanoseconds boundary: UInt64) throws -> StampedFrame? {
    materializations += 1
    if boundary == 0 { zeroBoundaryMaterializations += 1 }
    guard !stalled else { return nil }
    timestamp = max(timestamp + 1, boundary + 1)
    return try StampedFrame(sequence: timestamp, captureNanoseconds: timestamp,
      cameraConfigurationID: CameraConfigurationID(), width: 2, height: 2, rowBytes: 8,
      pixelFormat: .bgra8, bytes: OwnedFrameBytes(copying: Data(repeating: UInt8(timestamp % 255), count: 16)))
  }
}
private actor AuthoringHeldAcquirer: PortraitPhotoAcquiring {
  private(set) var entered = false
  private var continuation: CheckedContinuation<Void, Never>?
  func acquire(_ frame: StampedFrame) async throws -> PortraitAcquiredPhoto {
    entered = true
    await withCheckedContinuation { continuation = $0 }
    return .init(data: FlowAuthoringFixture.image(7), sourcePixelExtent: nil)
  }
  func release() { continuation?.resume(); continuation = nil }
}
