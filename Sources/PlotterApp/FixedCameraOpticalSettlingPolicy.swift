import PlotterModel
import PlotterRuntime

enum FixedCameraOpticalSettlingPolicy {
  // Image-pair ink alignment has its own policy. Cap acquisition below keeps
  // exact identities and observed spread, with no numerical spread veto.
  // Controller settlement remains independently authoritative.
  static let alignmentSearchRadiusPixels = 3
  static let maximumAlignmentShiftPixels = 2
  static let requiredCentroidFrameCount = 3
  static let maximumBackgroundMeanAbsoluteDifference: Double = 4

  static func newestCompatibleCapSample(
    _ samples: [StableWorkflowCapInspection]
  ) throws -> StableWorkflowCapInspection {
    guard samples.count == requiredCentroidFrameCount else {
      throw LearningPathOperationError.requiredState(
        "Pen-cap settlement requires exactly \(requiredCentroidFrameCount) exact frames."
      )
    }
    for sample in samples {
      guard
        sample.inspection.measurement.frameID
          == sample.inspection.displayedFrame.frame.id,
        sample.inspection.measurement.cameraConfigurationID
          == sample.inspection.displayedFrame.frame.cameraConfigurationID,
        sample.inspection.measurement.frameSHA256
          == sample.inspection.displayedFrame.frame.contentSHA256
      else {
        throw LearningPathOperationError.requiredState(
          "Pen-cap settlement result did not belong to its exact displayed frame."
        )
      }
    }
    for (previous, current) in zip(samples, samples.dropFirst()) {
      guard
        previous.inspection.displayedFrame.source == current.inspection.displayedFrame.source,
        previous.inspection.displayedFrame.frame.cameraConfigurationID
          == current.inspection.displayedFrame.frame.cameraConfigurationID
      else {
        throw LearningPathOperationError.requiredState(
          "Camera source or configuration changed during cap settlement."
        )
      }
      guard
        current.inspection.displayedFrame.frame.captureNanoseconds
          > previous.inspection.displayedFrame.frame.captureNanoseconds
      else {
        throw LearningPathOperationError.freshFrameUnavailable
      }
    }
    let maximumSpread =
      samples.enumerated().flatMap { leftIndex, left in
        samples.dropFirst(leftIndex + 1).map {
          left.cap.trackingPoint.distance(to: $0.cap.trackingPoint)
        }
      }.max() ?? 0
    let newest = samples[samples.index(before: samples.endIndex)]
    return StableWorkflowCapInspection(
      inspection: newest.inspection,
      cap: newest.cap,
      centroidSpreadPixels: maximumSpread
    )
  }
}

struct LiveSceneInspection: Sendable {
  let displayedFrame: DisplayedFrame
  let measurement: PlotterSceneMeasurement
}

struct StableWorkflowCapInspection: Sendable {
  let inspection: LiveSceneInspection
  let cap: PenCapMeasurement
  let centroidSpreadPixels: Double

  init(inspection: LiveSceneInspection, cap: PenCapMeasurement,
    centroidSpreadPixels: Double = 0) {
    self.inspection = inspection
    self.cap = cap
    self.centroidSpreadPixels = centroidSpreadPixels
  }
}

struct StableWorkflowCapCaptureRequest: Sendable {
  let newerThanNanoseconds: UInt64
  var searchCenter: Point2<CameraPixelSpace>? = nil
  var diagnosticContext: TrackingAcquisitionContext? = nil
}

protocol StableWorkflowCapCapturePort: Sendable {
  func captureStableWorkflowCap(
    _ request: StableWorkflowCapCaptureRequest
  ) async throws -> StableWorkflowCapInspection
}
