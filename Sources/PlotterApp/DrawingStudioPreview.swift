import PlotterEpisodeRuntime
import PlotterModel
import PlotterRuntime
import PortraitStudioUI
import SwiftUI

/// Plan and source identities are available for diagnostics. Only a checked
/// schedule can provide paths to either the panel or the video overlay.
struct DrawingStudioPreview: Hashable, Sendable {
  let plan: ExecutionPlanRevision?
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
    draftFrameIDs: Set<StrokeID> = [],
    retainedWithoutActivePreparation: Bool = false, retainedWidthUnknown: Bool = false) -> Self? {
    let plan = runOwnsPlan ? retainedPlan : draftPlan
    guard plan != nil || (!runOwnsPlan && draftProgram != nil) else { return nil }
    let intent = runOwnsPlan && retainedIntent?.plan.contentHash == plan?.contentHash ? retainedIntent : nil
    let boundPlot: PlotterDrawingPreparedPlot? = retainedWithoutActivePreparation ? nil : preparation.preparedPlot.flatMap { plot in
      guard plot.preparation.capture.hasCurrentMaterialPolicy,
        plot.plan.contentHash == plan?.contentHash, plot.preparation.capture.planHash == plot.plan.contentHash,
        plot.program.contentHash == plot.plan.sourceProgramContentHash, plot.program.id == plot.plan.sourceProgramID
      else { return nil }
      if !runOwnsPlan {
        guard draftProgram?.contentHash == plot.program.contentHash, draftProgram?.id == plot.program.id,
          draftMaterial == nil || draftMaterial == plot.preparation.capture.target.material,
          draftFrameIDs == plot.frameStrokeIDs else { return nil }
      }
      if let intent, plot.preparation.capture != intent.context.deviceCapture { return nil }
      return plot
    }
    let program = runOwnsPlan ? intent?.context.program ?? boundPlot?.program : draftProgram
    let exactActiveSource = !retainedWithoutActivePreparation && program != nil
      && program?.id == draftProgram?.id && program?.contentHash == draftProgram?.contentHash
    let prepared = boundPlot?.preparation
    let refused: DrawingDevicePreparation.Refusal?
    if case .refused(let issue) = preparation { refused = issue }
    else { refused = nil }
    let capturedMaterial = intent.map { appearanceMaterial($0.context) }
    let retainedFallback: Bool
    if intent == nil && !retainedWithoutActivePreparation {
      retainedFallback = !exactActiveSource || unknownAuthoredWidth
    } else {
      retainedFallback = retainedWidthUnknown || program?.source.kind == StrokeAuthoring.producerID
    }
    return Self(plan: plan, retained: runOwnsPlan,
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
    return plan == nil ? "Awaiting placement" : "Plot unavailable"
  }

  var detail: String {
    if retained { return "Only a checked recorded schedule can supply paths. Inspect the photographs for evidence of ink." }
    if prepared != nil { return "Draw uses this preparation after checking the current controller, sheet and settled position." }
    return "The drawing stays hidden until this placement passes device preparation."
  }

  /// Bind mounted pixels to the complete capture, including pen and resolution.
  /// A different placement or policy cannot reuse a previous projection.
  struct ScheduledRenderKey: Hashable, Sendable {
    let scheduleIdentity: String
    let capture: DrawingDeviceCapture
    let unknownAuthoredWidth: Bool
    let frameIDs: Set<StrokeID>
  }

  var scheduleIdentity: String? { scheduledRenderKey?.scheduleIdentity }

  var scheduledRenderKey: ScheduledRenderKey? {
    guard refusal == nil, let plan, let recipe = capturedRecipe, let device = capturedDevice,
      device.hasCurrentMaterialPolicy, device.planHash == plan.contentHash else { return nil }
    return ScheduledRenderKey(scheduleIdentity: "\(device.revision):\(recipe.contentHash)", capture: device,
      unknownAuthoredWidth: unknownAuthoredWidth, frameIDs: frameIDs)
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
    if retained, scheduledRenderKey == nil {
      return "A verified schedule under the current device policy is unavailable for this run."
    }
    if retained, let recipe = capturedRecipe {
      if let device = capturedDevice {
        let resolution = device.target.axisResolution
        return "Captured recipe \(recipe.contentHash.description.prefix(12)) · X \(resolution.xStepsPerMM), Y \(resolution.yStepsPerMM) steps/mm."
      }
      return "Captured recipe \(recipe.contentHash.description.prefix(12)). Controller preparation was unavailable in this record."
    }
    return plan == nil ? "Place the drawing inside the working area to prepare a preview."
      : "Device preparation is unavailable for this placement."
  }

  var materialStatus: String? {
    guard let material, material.profileKey != nil else {
      if unknownAuthoredWidth {
        let label = DrawingStrokeAppearance.Source.unknown.label
        guard let width = capturedDevice?.preparationWidthMM else { return label }
        return "\(label) · \(width.formatted()) mm reference pen"
      }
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

  /// No caller can combine a schedule identity with unrelated path arrays.
  struct Schedule: Sendable {
    let key: ScheduledRenderKey
    let geometry: DrawingRenderGeometry<MachineSpace>
    let plan: ExecutionPlanRevision

    fileprivate init?(_ preview: DrawingStudioPreview) throws {
      try Task.checkCancellation()
      guard let key = preview.scheduledRenderKey, let plan = preview.plan else { return nil }
      let device: DrawingDevicePreparation
      if let prepared = preview.prepared { device = prepared }
      else if let intent = preview.intent { device = try DrawingDevicePreparation(retained: intent) }
      else { return nil }
      try Task.checkCancellation()
      self.geometry = try device.scheduledRenderGeometry(plan: plan,
        unknownAuthoredWidth: key.unknownAuthoredWidth, frameIDs: key.frameIDs)
      self.plan = plan
      self.key = key
    }

    var plane: PortraitPlanePreview { PortraitPlanePreview(self) }
  }

  struct Camera: Hashable, Sendable {
    let key: ScheduledRenderKey
    let optics: DrawingCameraGeometry
    let geometry: DrawingRenderGeometry<CameraPixelSpace>

    init(_ schedule: Schedule, optics: DrawingCameraGeometry) throws {
      self.key = schedule.key
      self.optics = optics
      self.geometry = try schedule.geometry.projected(using: optics.cameraFromMachine.applying(to:),
        widthScale: optics.maximumPixelsPerControllerUnit)
    }
  }

  func schedule() throws -> Schedule? { try Schedule(self) }
}

/// Keep at most one reconstruction in flight, even when a retained schedule
/// must finish validation before it reaches a cancellation checkpoint.
@MainActor
final class DrawingScheduledGeometryLoader<Geometry: Sendable> {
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
  @State private var scheduleLoader = DrawingScheduledGeometryLoader<DrawingStudioPreview.Schedule>()
  @State private var schedule: DrawingStudioPreview.Schedule?
  @State private var scheduleError: (key: DrawingStudioPreview.ScheduledRenderKey, detail: String)?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(preview.title).font(.headline)
        StudioHelpButton(preview.title, text: preview.detail)
        if let status = preview.preparationStatus { StudioHelpButton("Plot preparation", text: status) }
      }
      if let key = preview.scheduledRenderKey {
        if let schedule, schedule.key == key {
          canvas(schedule)
          Text("Scheduled paths start at nominal anchors. Settled position and deposited ink depend on the run.")
            .font(.caption).foregroundStyle(.secondary)
          if let status = preview.materialStatus { Text(status).font(.caption).foregroundStyle(.secondary) }
        } else if let scheduleError, scheduleError.key == key {
          Text(scheduleError.detail).foregroundStyle(.secondary)
        } else { ProgressView("Loading scheduled paths") }
      } else if let status = preview.preparationStatus {
        Text(status).font(.caption).foregroundStyle(.secondary)
      }
    }
    .task(id: preview.scheduledRenderKey) {
      guard !Task.isCancelled else { return }
      schedule = nil
      scheduleError = nil
      do {
        guard let key = preview.scheduledRenderKey else { _ = try await scheduleLoader.load(nil); return }
        let projection = try await scheduleLoader.load { try preview.schedule() }
        try Task.checkCancellation()
        guard let projection, projection.key == key else {
          throw DrawingDevicePreparation.Refusal.programPlanMismatch
        }
        schedule = projection
      } catch is CancellationError { return }
      catch {
        if !Task.isCancelled, let key = preview.scheduledRenderKey { scheduleError = (key, error.localizedDescription) }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("drawing.previewSection")
  }

  private func canvas(_ schedule: DrawingStudioPreview.Schedule) -> some View {
    PortraitPlaneProgramPreview(schedule: schedule)
      .frame(height: imageHeight)
      .accessibilityLabel(preview.title)
      .accessibilityIdentifier("drawing.planPreview")
  }
}

/// The only panel that mounts plot artwork accepts a checked device schedule.
/// A plan, path array or caller-supplied identity alone cannot provide one.
struct PortraitPlaneProgramPreview: View {
  let schedule: DrawingStudioPreview.Schedule
  @StateObject private var cache: PortraitPlanePreviewCache

  init(schedule: DrawingStudioPreview.Schedule, cache: PortraitPlanePreviewCache? = nil) {
    self.schedule = schedule
    _cache = StateObject(wrappedValue: cache ?? PortraitPlanePreviewCache())
  }

  var body: some View {
    PortraitPlaneCachedCanvas(schedule: schedule, cache: cache).equatable()
      .background(.white)
      .accessibilityLabel("Prepared plot preview")
      .accessibilityIdentifier("portrait.planePreview")
  }
}

/// Status updates reuse the display list. GeometryReader still observes viewport
/// changes, where the path cache checks the new size.
private struct PortraitPlaneCachedCanvas: View, Equatable {
  let schedule: DrawingStudioPreview.Schedule
  let cache: PortraitPlanePreviewCache

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.cache === rhs.cache && lhs.schedule.key == rhs.schedule.key
  }

  var body: some View {
    GeometryReader { geometry in
      let drawing = cache.resolve(schedule.plane, size: geometry.size)
      Canvas { context, _ in drawing?.draw(in: &context) }
    }
  }
}
