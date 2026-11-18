import Foundation
import PlotterEpisodeModel
import PlotterModel
import PlotterRuntime
import PlotterUI

func controllerActionCandidates(
  _ controller: PlotterControllerSessionProjection
) -> [PlotterUIActionCandidate] {
  var candidates: [PlotterUIActionCandidate] = []
  func append(
    id: PlotterUIActionID, title: String, intent: PlotterUIIntent, unavailableReason: String? = nil
  ) {
    candidates.append(uiCandidate(
      id: id, title: title, intent: intent, unavailableReason: unavailableReason,
      owner: "PlotterControllerSessionRuntime"
    ))
  }
  append(
    id: PlotterAppUIActionID.controllerRefresh,
    title: "Refresh controllers",
    intent: .controller(controller.request(.refreshSerialDevices))
  )
  for device in controller.serialDevices {
    append(
      id: PlotterAppUIActionID.controllerDevice(device.identifier),
      title: "Select \(device.displayName)",
      intent: .controller(controller.request(.selectSerialDevice(.init(
        identifier: device.identifier,
        displayName: device.displayName,
        bsdPath: device.bsdPath,
        transport: device.transport.rawValue
      )))),
      unavailableReason: controller.selectionUnavailableReason
    )
  }
  append(
    id: PlotterAppUIActionID.controllerConnection,
    title: controller.connectionAction.title,
    intent: .controller(controller.request(.toggleConnection)),
    unavailableReason: controller.connectionUnavailableReason
  )
  append(
    id: PlotterAppUIActionID.controllerMotion,
    title: controller.motionAuthorized ? "Disable Motion" : "Enable Motion & Raise Pen",
    intent: .controller(controller.request(.toggleMotionAuthorization)),
    unavailableReason: controller.motionAuthorizationUnavailableReason
  )
  append(
    id: PlotterAppUIActionID.controllerClearAlarm,
    title: "Clear Alarm",
    intent: .controller(controller.request(.clearAlarm)),
    unavailableReason: controller.alarmClearUnavailableReason
  )
  return candidates
}

func observationActionCandidates(
  _ observation: PlotterObservationConfigurationProjection
) -> [PlotterUIActionCandidate] {
  var candidates: [PlotterUIActionCandidate] = []
  func append(
    id: PlotterUIActionID, title: String, intent: PlotterUIIntent, unavailableReason: String? = nil
  ) {
    candidates.append(uiCandidate(
      id: id, title: title, intent: intent, unavailableReason: unavailableReason,
      owner: "PlotterObservationConfigurationRuntime"
    ))
  }
  append(
    id: PlotterAppUIActionID.observationRefresh,
    title: "Refresh cameras",
    intent: .observation(observation.request(.refresh))
  )
  for role in WorkbenchCameraRole.allCases {
    append(
      id: PlotterAppUIActionID.observationCameraRole(role),
      title: role == .portrait ? "Use portrait camera" : "Show on Plotter Video",
      intent: .observation(observation.request(.selectCameraRole(role))),
      unavailableReason: observation.sourceChangeUnavailableReason
    )
  }
  append(
    id: PlotterAppUIActionID.observationSimulated,
    title: "Use simulated source",
    intent: .observation(observation.request(.selectSource(.simulated, cameraID: nil))),
    unavailableReason: observation.sourceChangeUnavailableReason
  )
  for camera in observation.cameraDevices {
    append(
      id: PlotterAppUIActionID.observationCamera(camera.id.rawValue),
      title: "Use \(camera.name)",
      intent: .observation(observation.request(.selectSource(
        .live,
        cameraID: camera.id.rawValue
      ))),
      unavailableReason: observation.sourceChangeUnavailableReason
    )
  }
  append(
    id: PlotterAppUIActionID.observationDiagnostics,
    title: "Refresh observation diagnostics",
    intent: .observation(observation.request(.requestDiagnostics))
  )
  for cadence in VisionAnalysisCadence.allCases {
    append(
      id: PlotterAppUIActionID.observationCadence(cadence),
      title: "Set analysis cadence to \(cadence.displayValue)",
      intent: .observation(observation.request(.setCadence(
        framesPerSecond: cadence.rawValue
      ))),
      unavailableReason: observation.frameMode == .live ? nil : "SIMULATED owns its cadence."
    )
  }
  for overlay in UserSceneOverlay.allCases {
    let enabled = !observation.enabledOverlays.contains(overlay)
    append(
      id: PlotterAppUIActionID.observationOverlay(overlay.rawValue, enabled: enabled),
      title: "\(enabled ? "Enable" : "Disable") \(overlay.rawValue) overlay",
      intent: .observation(observation.request(.setOverlay(
        identifier: overlay.rawValue,
        enabled: enabled
      )))
    )
  }
  return candidates
}

func drawingActionCandidates(
  _ drawing: DrawingStudioPresentation,
  targetIsVisible: Bool,
  pendingProgram: DrawingProgram?,
  pendingPlacement: PlotterDrawingDraftCameraPlacement?,
  paperAcceptanceUnavailableReason: String?
) -> [PlotterUIActionCandidate] {
  var candidates: [PlotterUIActionCandidate] = []
  let authoringUnavailableReason = drawing.authoringUnavailableReason
  func draftCandidate(
    _ intent: PlotterDrawingDraftIntent,
    title: String,
    unavailableReason: String? = nil
  ) -> PlotterUIActionCandidate {
    uiCandidate(
      id: PlotterAppUIActionID.drawingDraft(intent),
      title: title,
      intent: .drawingDraft(intent),
      unavailableReason: unavailableReason,
      owner: "PlotterDrawingDraftRuntime"
    )
  }
  candidates.append(draftCandidate(
    targetIsVisible ? .hideTarget : .showTarget,
    title: targetIsVisible ? "Hide Drawing Target" : "Show Drawing Target"
  ))
  for control in drawing.coverageControls {
    candidates.append(draftCandidate(
      control.intent, title: control.title, unavailableReason: control.unavailableReason
    ))
  }
  for id in [DrawingCatalogEntryID.metricSquare40, .metricRectangle40x20] {
    candidates.append(draftCandidate(
      .selectCatalogItem(id),
      title: DrawingProgramCatalog.entry(for: id).displayName,
      unavailableReason: authoringUnavailableReason
    ))
  }
  if let pendingProgram {
    candidates.append(draftCandidate(
      .selectProgram(pendingProgram), title: "Use Portrait",
      unavailableReason: authoringUnavailableReason
    ))
  }
  for record in drawing.residualRecords {
    candidates.append(draftCandidate(
      .selectResidualRecord(record.recordID, selected: !record.isSelected),
      title: "Select archived \(record.title)"
    ))
  }
  candidates.append(draftCandidate(
    .analyzeSelectedResiduals, title: "Analyze for Learning",
    unavailableReason: drawing.residualRecords.contains(where: \.isSelected)
      ? nil : "Select an archived drawing first."
  ))
  candidates.append(draftCandidate(
    .setDrawBorder(!drawing.drawBorder), title: "Draw frame",
    unavailableReason: authoringUnavailableReason
  ))
  candidates.append(draftCandidate(
    .fitInDrawableRegion, title: "Fit Target", unavailableReason: authoringUnavailableReason
  ))
  candidates.append(draftCandidate(
    .centerInDrawableRegion, title: "Center Target", unavailableReason: authoringUnavailableReason
  ))
  if let pendingPlacement {
    candidates.append(draftCandidate(
      .placeAtCameraPoint(pendingPlacement),
      title: "Apply exact-frame drawing placement",
      unavailableReason: drawing.canvas.placement.placementIsEnabled ? nil : drawing.runState.detail
    ))
  }
  candidates.append(draftCandidate(
    .assertPaperCoverage, title: "Assert sheet covers outline",
    unavailableReason: paperAcceptanceUnavailableReason
  ))
  let allowedScale = drawing.canvas.placement.allowedScale
  let minimumScaleStep = Int(ceil(allowedScale.lowerBound * 100))
  let maximumScaleStep = Int(floor(allowedScale.upperBound * 100))
  // A program change may clamp to a fractional bound between slider steps.
  // Preserve that exact bound in the projection instead of rounding it out
  // of the runtime's admissible range and disabling the Size control.
  var scales: Set<Double> = [allowedScale.lowerBound, allowedScale.upperBound]
  if minimumScaleStep <= maximumScaleStep {
    scales.formUnion((minimumScaleStep...maximumScaleStep).prefix(2_000).map { Double($0) / 100 })
  }
  candidates.append(contentsOf: scales.sorted().map { scale in
    draftCandidate(
      .setUniformScale(scale), title: "Set scale \(scale)",
      unavailableReason: authoringUnavailableReason
    )
  })
  candidates.append(contentsOf: (-180...180).map { degrees in
    draftCandidate(
      .setRotationDegrees(Double(degrees)), title: "Set rotation \(degrees) degrees",
      unavailableReason: authoringUnavailableReason
    )
  })
  candidates.append(contentsOf: drawing.controls.map { control in
    uiCandidate(
      id: PlotterAppUIActionID.drawingRun(control.intent),
      title: control.title,
      intent: .drawingRun(control.intent),
      unavailableReason: control.isEnabled ? nil : drawing.runState.detail,
      owner: "PlotterDrawingRunRuntime"
    )
  })
  return candidates
}

func uiCandidate(
  id: PlotterUIActionID,
  title: String,
  intent: PlotterUIIntent,
  unavailableReason: String? = nil,
  owner: String,
  reachability: PlotterUIActionReachability = .global
) -> PlotterUIActionCandidate {
  PlotterUIActionCandidate(
    id: id,
    title: title,
    intent: intent,
    reachability: reachability,
    requirements: unavailableReason.map {
      [PlotterUIRequirement(
        id: "\(id.rawValue).availability",
        isSatisfied: false,
        owner: owner,
        remedy: $0
      )]
    } ?? []
  )
}
