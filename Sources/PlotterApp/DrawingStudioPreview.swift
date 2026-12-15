import PlotterEpisodeRuntime
import PlotterModel
import PlotterRuntime
import PortraitStudioUI
import SwiftUI

/// Drawing preview consumes the exact placed plan and captured device facts.
/// Draft reference and retained Run data enter through distinct sources.
struct DrawingStudioPreview: Hashable, Sendable {
  private enum Geometry: Hashable, Sendable {
    case reference(DrawingProgram, heightMM: Double?)
    case planned(ExecutionPlanRevision)
  }
  private let geometry: Geometry
  var plan: ExecutionPlanRevision? {
    guard case .planned(let plan) = geometry else { return nil }
    return plan
  }
  private let retained: Bool
  let unknownAuthoredWidth: Bool
  let material: DrawingTarget.Material?
  private let preparedPlot: PlotterDrawingPreparedPlot?
  private var prepared: DrawingDevicePreparation? { preparedPlot?.preparation }
  private let intent: DrawingRunIntent?
  private let refusal: DrawingDevicePreparation.Refusal?
  let frameIDs: Set<StrokeID>

  static func resolve(draftProgram: DrawingProgram?, draftPlan: ExecutionPlanRevision?,
    retainedPlan: ExecutionPlanRevision?, runOwnsPlan: Bool,
    preparation: PlotterDrawingPreparationProjection = .unavailable, retainedIntent: DrawingRunIntent? = nil,
    draftMaterial: DrawingTarget.Material? = nil, unknownAuthoredWidth: Bool = false,
    referenceHeightMM: Double? = nil, draftFrameIDs: Set<StrokeID> = [],
    retainedWithoutActivePreparation: Bool = false, retainedWidthUnknown: Bool = false) -> Self? {
    let plan = runOwnsPlan ? retainedPlan : draftPlan
    let intent = retainedIntent.flatMap { $0.plan.contentHash == plan?.contentHash ? $0 : nil }
    let boundPlot: PlotterDrawingPreparedPlot? = retainedWithoutActivePreparation ? nil : preparation.preparedPlot.flatMap { plot in
      guard plot.plan.contentHash == plan?.contentHash else { return nil }
      if let intent, plot.preparation.capture != intent.context.deviceCapture { return nil }
      return plot
    }
    let program = runOwnsPlan ? intent?.context.program ?? boundPlot?.program : draftProgram
    let geometry: Geometry
    if let plan { geometry = .planned(plan) }
    else if let program { geometry = .reference(program, heightMM: referenceHeightMM) }
    else { return nil }
    let exactActiveSource = !retainedWithoutActivePreparation && program != nil
      && program?.id == draftProgram?.id && program?.contentHash == draftProgram?.contentHash
    let prepared = boundPlot?.preparation
    let refused: DrawingDevicePreparation.Refusal?
    if !runOwnsPlan, case .refused(let issue) = preparation { refused = issue }
    else { refused = nil }
    let capturedMaterial = intent.map { appearanceMaterial($0.context) }
    let retainedFallback: Bool
    if intent == nil && !retainedWithoutActivePreparation {
      retainedFallback = !exactActiveSource || unknownAuthoredWidth
    } else {
      retainedFallback = retainedWidthUnknown || program?.source.kind == StrokeAuthoring.producerID
    }
    return Self(geometry: geometry, retained: runOwnsPlan,
      unknownAuthoredWidth: runOwnsPlan
        ? Self.retainedAuthoredWidthIsUnknown(intent, fallback: retainedFallback) : unknownAuthoredWidth,
      material: prepared?.capture.target.material ?? capturedMaterial ?? (runOwnsPlan ? nil : draftMaterial),
      preparedPlot: boundPlot, intent: intent, refusal: refused,
      frameIDs: boundPlot?.frameStrokeIDs
        ?? (runOwnsPlan ? retainedFrameIDs(intent) : draftFrameIDs))
  }

  static func retainedAuthoredWidthIsUnknown(_ intent: DrawingRunIntent?, fallback: Bool) -> Bool {
    if let width = intent?.context.authoredWidth { return width.nominalWidthMM == nil }
    // Older attempts can bind a native Drawing without recording its width.
    // The program's abstract line style cannot fill that missing declaration.
    return intent?.context.candidate?.authoredDrawing != nil || fallback
  }

  var cameraRegistration: TipCameraRegistration? { intent?.context.registration ?? preparedPlot?.registration }

  static func retainedFrameIDs(_ intent: DrawingRunIntent?) -> Set<StrokeID> {
    guard let intent, let source = intent.context.candidate?.sourceProgram,
      source.contentHash != intent.context.program.contentHash else { return [] }
    // The decoded attempt already verified this source-to-execution mapping.
    let authored = Set(source.strokes.map(\.id))
    return Set(intent.plan.strokes.lazy.map(\.logicalStrokeID).filter { !authored.contains($0) })
  }

  static func appearanceMaterial(_ context: DrawingRunAttemptContext) -> DrawingTarget.Material {
    context.deviceCapture?.target.material ?? DrawingRunAttemptContext.targetMaterial(profile: context.materialProfile,
      applicability: context.materialApplicability, paperStock: context.paperStock, registration: context.registration,
      drawingFeed: context.drawingFeedMMPerMinute, pen: context.penActuationProfile)
  }

  var title: String {
    if retained { return "Run drawing" }
    if prepared != nil { return "Prepared plot" }
    return plan == nil ? "Reference drawing" : "Planned drawing"
  }

  var detail: String {
    if retained { return "Geometry and appearance recorded for this run. Controller settlement and observed ink have separate evidence." }
    if prepared != nil { return "Draw uses this exact preparation after checking the current controller, sheet and settled position." }
    if plan != nil { return "Intended geometry at its current placement. See device preparation below." }
    return "Authored geometry before placement. The reference fits the available view."
  }

  var scheduleIdentity: String? {
    guard prepared != nil || intent?.context.deviceCapture != nil else { return nil }
    guard let recipe = capturedRecipe, let device = capturedDevice else { return nil }
    return "\(device.revision):\(recipe.contentHash)"
  }

  /// Scheduled coordinates are determined by the recipe; paint also depends
  /// on the exact active or retained material and the frame classification.
  struct ScheduledRenderKey: Equatable {
    let scheduleIdentity: String
    let material: DrawingTarget.Material?
    let unknownAuthoredWidth: Bool
    let frameIDs: Set<StrokeID>
  }
  var scheduledRenderKey: ScheduledRenderKey? {
    scheduleIdentity.map { ScheduledRenderKey(scheduleIdentity: $0, material: material,
      unknownAuthoredWidth: unknownAuthoredWidth, frameIDs: frameIDs) }
  }

  var capturedRecipe: DrawingMotionRecipe? { prepared?.motionRecipe ?? intent?.context.motionRecipe }
  var capturedDevice: DrawingDeviceCapture? { prepared?.capture ?? intent?.context.deviceCapture }

  var preparationStatus: String? {
    if let refusal { return refusal.localizedDescription }
    if let prepared {
      let target = prepared.capture.target
      let frame = frameIDs.isEmpty ? "Artwork only." : "Includes drawing frame."
      let size = String(format: "%.2f × %.2f controller mm", target.intendedSize.width, target.intendedSize.height)
      return "\(size) · \(prepared.scheduledMotionCount) scheduled moves · \(prepared.coalescedSourceSegmentCount) coalesced source segments. \(frame)"
    }
    if retained, let recipe = capturedRecipe {
      if let device = capturedDevice {
        let resolution = device.target.axisResolution
        return "Captured recipe \(recipe.contentHash.description.prefix(12)) · X \(resolution.xStepsPerMM), Y \(resolution.yStepsPerMM) steps/mm."
      }
      return "Captured recipe \(recipe.contentHash.description.prefix(12)). Controller preparation was unavailable in this record."
    }
    if retained { return "No captured device recipe. The retained plan supplies the intended paths." }
    return plan == nil ? nil : "Device preparation is unavailable for this placement."
  }

  var materialStatus: String? {
    guard let material, material.profileKey != nil else {
      if unknownAuthoredWidth { return DrawingStrokeAppearance.Source.unknown.label }
      return retained && prepared == nil && intent == nil ? "Stored nominal stroke styles" : "Nominal stroke widths"
    }
    let substitution = !unknownAuthoredWidth && (preparedPlot?.substitutesAuthoredWidth ?? (plan?.strokes.contains {
      DrawingStrokeAppearance.placed($0.style, targetMaterial: material, unknownAuthoredWidth: false).source == .substituted
    } ?? false))
    let base = material.widthSource == .nominalFallback
      ? "Material measurement is inapplicable. Using the selected material's nominal width."
      : DrawingStrokeAppearance(material: material).source.label
    return substitution ? "Substituted material · \(base)" : base
  }

  var plane: PortraitPlanePreview { plane(scheduled: nil) }

  func plane(scheduled: DrawingRenderGeometry<MachineSpace>?) -> PortraitPlanePreview {
    switch geometry {
    case .planned(let plan):
      return .planned(plan, renderGeometry: scheduled,
        scheduleIdentity: scheduled == nil ? nil : scheduleIdentity,
        targetMaterial: material, unknownAuthoredWidth: unknownAuthoredWidth, frameIDs: frameIDs)
    case .reference(let program, let heightMM):
      return .reference(program, physicalHeightMM: heightMM, appearance: unknownAuthoredWidth ? .unknown : nil)
    }
  }

  func scheduledGeometry() throws -> DrawingRenderGeometry<MachineSpace>? {
    try Task.checkCancellation()
    guard let plan else { return nil }
    let device: DrawingDevicePreparation
    if let prepared { device = prepared }
    else if let intent { device = try DrawingDevicePreparation(retained: intent) }
    else { return nil }
    try Task.checkCancellation()
    return try device.scheduledRenderGeometry(plan: plan, unknownAuthoredWidth: unknownAuthoredWidth, frameIDs: frameIDs)
  }
}

/// Keep at most one reconstruction in flight, even when a retained schedule
/// must finish validation before it reaches a cancellation checkpoint.
@MainActor
final class DrawingScheduledGeometryLoader {
  typealias Geometry = DrawingRenderGeometry<MachineSpace>
  private var current: Task<Geometry?, Error>?
  private var generation = UUID()

  func load(_ build: (@Sendable () async throws -> Geometry?)?) async throws -> Geometry? {
    try Task.checkCancellation()
    let request = UUID()
    generation = request
    if let current {
      current.cancel()
      _ = try? await current.value
    }
    try Task.checkCancellation()
    guard request == generation else { throw CancellationError() }
    current = nil
    guard let build else { return nil }
    let projection = Task.detached(priority: .userInitiated) { try await build() }
    current = projection
    defer { if request == generation { current = nil } }
    let result = try await withTaskCancellationHandler { try await projection.value } onCancel: { projection.cancel() }
    try Task.checkCancellation()
    guard request == generation else { throw CancellationError() }
    return result
  }
}

/// The same production preview remains outside the Drawing controls' scroller.
struct DrawingStudioPlanPreviewView: View {
  let preview: DrawingStudioPreview
  let imageHeight: CGFloat
  @State private var showsSchedule = false
  @State private var scheduleLoader = DrawingScheduledGeometryLoader()
  @State private var schedule: (key: DrawingStudioPreview.ScheduledRenderKey, geometry: DrawingRenderGeometry<MachineSpace>)?
  @State private var scheduleError: (key: DrawingStudioPreview.ScheduledRenderKey, detail: String)?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(preview.title).font(.headline)
        StudioHelpButton(preview.title, text: preview.detail)
        if let status = preview.preparationStatus { StudioHelpButton("Plot preparation", text: status) }
      }
      if preview.scheduleIdentity != nil {
        Picker("Geometry", selection: $showsSchedule) {
          Text("Intended").tag(false)
          Text("Scheduled").tag(true)
        }.pickerStyle(.segmented).accessibilityIdentifier("drawing.plotGeometryMode")
      }
      if showsSchedule, let key = preview.scheduledRenderKey {
        if let schedule, schedule.key == key { canvas(preview.plane(scheduled: schedule.geometry)) }
        else if let scheduleError, scheduleError.key == key { Text(scheduleError.detail).foregroundStyle(.secondary) }
        else { ProgressView("Loading scheduled paths") }
        Text("Scheduled paths start at nominal anchors. Settled position and deposited ink depend on the run.")
          .font(.caption).foregroundStyle(.secondary)
      } else { canvas(preview.plane) }
      if let status = preview.materialStatus {
        Text(status).font(.caption).foregroundStyle(.secondary)
      }
    }
    .task(id: showsSchedule ? preview.scheduledRenderKey : nil) {
      guard !Task.isCancelled else { return }
      schedule = nil; scheduleError = nil
      let key = showsSchedule ? preview.scheduledRenderKey : nil
      do {
        guard let key else { _ = try await scheduleLoader.load(nil); return }
        let projection = try await scheduleLoader.load { try preview.scheduledGeometry() }
        try Task.checkCancellation()
        if let projection { schedule = (key, projection) }
      } catch is CancellationError { return }
      catch {
        if !Task.isCancelled, let key { scheduleError = (key, error.localizedDescription) }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("drawing.previewSection")
  }

  private func canvas(_ plane: PortraitPlanePreview) -> some View {
    PortraitPlaneProgramPreview(preview: plane)
      .frame(height: imageHeight)
      .accessibilityLabel(preview.title)
      .accessibilityIdentifier("drawing.planPreview")
  }
}
