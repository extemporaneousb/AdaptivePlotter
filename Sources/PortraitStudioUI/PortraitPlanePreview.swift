import PortraitArtists
import Foundation
import PlotterModel
import SwiftUI

package struct PortraitPlaneRenderGeometry {
  package let regionRect: CGRect
  package let regionOutline: [CGPoint]?
  package let viewport: DrawingViewportGeometry
  package let screenScale: Double

  package var paths: [[CGPoint]] { viewport.lines.map(\.points) }
  package var lineWidth: Double { viewport.lines.first?.paintWidth() ?? 1 }
}

/// A presentation of exact planned machine points, or an explicitly normalized
/// reference drawing. It neither plans nor changes a drawing placement.
package struct PortraitPlanePreview {
  package let program: DrawingProgram?
  package let evidence: PortraitDisplayEvidence?
  package let plannedStrokes: [PlannedMachineStroke]?

  private let savedPresentation: PortraitPresentationContext?
  private let referenceHeightMM: Double
  private let appearance: DrawingStrokeAppearance?
  private let renderGeometry: DrawingRenderGeometry<MachineSpace>?
  private let scheduleIdentity: String?
  private let targetMaterial: DrawingTarget.Material?
  private let unknownAuthoredWidth: Bool
  private let frameIDs: Set<StrokeID>

  fileprivate struct GeometryKey: Equatable {
    let programHash: Digest?
    let evidence: PortraitDisplayEvidence?
    let plannedStrokeCount: Int?
    let presentation: PortraitPresentationContext?
    let referenceHeightMM: Double
    let appearance: DrawingStrokeAppearance?
    let scheduleIdentity: String?
    let targetMaterial: DrawingTarget.Material?
    let unknownAuthoredWidth: Bool
    let renderGeometry: DrawingRenderGeometry<MachineSpace>?
    let frameIDs: Set<StrokeID>
  }

  fileprivate var geometryKey: GeometryKey {
    // Mounted scheduled previews reuse the same immutable path storage. Keep
    // that exact value in the bounded key without regenerating appearance arrays.
    .init(programHash: program?.contentHash, evidence: evidence,
      plannedStrokeCount: plannedStrokes?.count, presentation: savedPresentation,
      referenceHeightMM: referenceHeightMM, appearance: appearance, scheduleIdentity: scheduleIdentity,
      targetMaterial: targetMaterial, unknownAuthoredWidth: unknownAuthoredWidth,
      renderGeometry: renderGeometry, frameIDs: frameIDs)
  }

  private init(program: DrawingProgram?, evidence: PortraitDisplayEvidence?,
    plannedStrokes: [PlannedMachineStroke]? = nil, savedPresentation: PortraitPresentationContext? = nil,
    referenceHeightMM: Double = 100, appearance: DrawingStrokeAppearance? = nil,
    renderGeometry: DrawingRenderGeometry<MachineSpace>? = nil, scheduleIdentity: String? = nil,
    targetMaterial: DrawingTarget.Material? = nil, unknownAuthoredWidth: Bool = false,
    frameIDs: Set<StrokeID> = []) {
    self.program = program
    self.evidence = evidence
    self.plannedStrokes = plannedStrokes
    self.savedPresentation = savedPresentation
    self.referenceHeightMM = referenceHeightMM
    self.appearance = appearance
    self.renderGeometry = renderGeometry
    self.scheduleIdentity = scheduleIdentity
    self.targetMaterial = targetMaterial
    self.unknownAuthoredWidth = unknownAuthoredWidth
    self.frameIDs = frameIDs
  }

  package static func reference(_ program: DrawingProgram, physicalHeightMM: Double? = nil,
    appearance: DrawingStrokeAppearance? = nil) -> Self {
    let evidence = try? PortraitDisplayEvidence(mode: .reference,
      programContentHash: program.contentHash.description, widthSource: widthSource(for: appearance))
    return Self(program: program, evidence: evidence, referenceHeightMM: physicalHeightMM ?? 100,
      appearance: appearance)
  }

  /// A sealed plan or its exact prepared schedule supplies the machine paths.
  package static func planned(_ plan: ExecutionPlanRevision, completedStrokeCount: Int? = nil,
    renderGeometry: DrawingRenderGeometry<MachineSpace>? = nil, scheduleIdentity: String? = nil,
    appearance: DrawingStrokeAppearance? = nil, targetMaterial: DrawingTarget.Material? = nil,
    unknownAuthoredWidth: Bool = false, frameIDs: Set<StrokeID> = []) -> Self {
    let firstAppearance = renderGeometry?.paths.first?.appearance ?? appearance ?? plan.strokes.first.map {
      DrawingStrokeAppearance.placed($0.style, targetMaterial: targetMaterial, unknownAuthoredWidth: unknownAuthoredWidth)
    }
    let evidence = try? PortraitDisplayEvidence(mode: .planned,
      programContentHash: plan.sourceProgramContentHash.description,
      region: plan.drawableRegion, placement: plan.placement,
      planContentHash: plan.contentHash.description, widthSource: widthSource(for: firstAppearance))
    return Self(program: nil, evidence: evidence,
      plannedStrokes: completedStrokeCount.map { Array(plan.strokes.prefix(max(0, $0))) } ?? plan.strokes,
      appearance: appearance, renderGeometry: renderGeometry, scheduleIdentity: scheduleIdentity,
      targetMaterial: targetMaterial, unknownAuthoredWidth: unknownAuthoredWidth, frameIDs: frameIDs)
  }

  private static func widthSource(for appearance: DrawingStrokeAppearance?) -> PortraitDisplayEvidence.WidthSource {
    if appearance?.source == .unknown { return .unknown }
    return appearance?.materialRevision == nil ? .nominalProgram : .applicableMaterial
  }

  package var actualDrawingHeightMM: Double? {
    guard evidence?.mode == .planned, let program, let placement = evidence?.placement else { return nil }
    return try? placement.controllerEdgeLengths(for: program.fieldExtent).height
  }

  private var cameraRegion: [Point2<CameraPixelSpace>]? {
    guard let camera = evidence?.placement?.cameraGeometry?.cameraFromMachine,
      let bounds = evidence?.region?.effectiveBounds else { return nil }
    return try? bounds.corners.map { try camera.applying(to: $0) }
  }
  package var inkDescription: String {
    if evidence?.widthSource == .unknown { return "Ink width unknown · display hairline" }
    if let savedPresentation, savedPresentation.rendererRevision != PortraitPresentationContext.sharedPlaneRendererRevision,
      let width = savedPresentation.inkWidthMM {
      let source = savedPresentation.inkWidthIsMeasured ? "measured" : "estimated"
      let label = evidence?.widthSource == .applicableMaterial ? "Saved material width" : "Saved nominal width"
      return String(format: "%@ %.2f mm · %@", label, width, source)
    }
    if let appearance, let width = appearance.widthMM {
      return String(format: "%@ %.2f mm", appearance.source.label, width)
    }
    guard let program, let width = program.strokes.first?.style.nominalLineWidth else {
      return "Stroke appearance unavailable"
    }
    if program.strokes.contains(where: { $0.style.nominalLineWidth != width }) { return "Per-stroke nominal widths" }
    return String(format: "Nominal width %.2f mm", width)
  }

  package var presentationContext: PortraitPresentationContext? {
    guard let evidence, let program else { return nil }
    if let savedPresentation { return savedPresentation }
    let width = if let appearance { appearance.widthMM } else { program.strokes.first?.style.nominalLineWidth }
    guard let context = try? PortraitPresentationContext(drawingHeightMM: referenceHeightMM,
      inkWidthMM: width, inkWidthIsMeasured: appearance?.source == .applicableMeasured,
      materialRevision: appearance?.materialRevision, displayEvidence: evidence,
      usesSharedPlane: true, strokeAppearance: appearance),
      (try? context.validateDisplayEvidence(program: program)) != nil else { return nil }
    return context
  }

  package static func historical(program: DrawingProgram, presentation: PortraitPresentationContext) -> Self {
    let evidence = presentation.displayEvidence.flatMap { value -> PortraitDisplayEvidence? in
      guard (try? presentation.validateDisplayEvidence(program: program)) != nil else { return nil }
      return value
    }
    return Self(program: evidence == nil ? nil : program, evidence: evidence, savedPresentation: presentation,
      referenceHeightMM: presentation.drawingHeightMM, appearance: presentation.strokeAppearance)
  }

  package func geometry(in size: CGSize) -> PortraitPlaneRenderGeometry? {
    guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
    let viewport = CGRect(origin: .zero, size: size)
    let ink = savedPresentation.flatMap { presentation -> DrawingStrokeAppearance? in
      guard presentation.rendererRevision != PortraitPresentationContext.sharedPlaneRendererRevision else { return nil }
      return DrawingStrokeAppearance(source: presentation.inkWidthIsMeasured ? .applicableMeasured : .nominal,
        widthMM: presentation.inkWidthMM, materialRevision: presentation.materialRevision)
    } ?? appearance
    if evidence?.mode == .planned, let bounds = evidence?.region?.effectiveBounds,
      let placement = evidence?.placement {
      let strokes = renderGeometry ?? plannedStrokes.map {
        DrawingRenderGeometry.planned(strokes: $0, appearance: ink, targetMaterial: targetMaterial,
          unknownAuthoredWidth: unknownAuthoredWidth, frameIDs: frameIDs)
      } ?? program.flatMap { program in
        try? DrawingRenderGeometry.authored(program, physicalHeightMM: program.fieldExtent.height, appearance: ink)
          .projected(using: placement.applying(to:), widthScale: 1)
      }
      guard let strokes else { return nil }
      if let camera = placement.cameraGeometry, let corners = cameraRegion,
        let minX = corners.map(\.x).min(), let maxX = corners.map(\.x).max(),
        let minY = corners.map(\.y).min(), let maxY = corners.map(\.y).max(),
        let cameraBounds = try? AxisAlignedBounds<CameraPixelSpace>(minX: minX,
          minY: minY, maxX: maxX, maxY: maxY),
        let transform = DrawingViewportTransform(source: cameraBounds, in: viewport, verticalAxis: .down),
        let projected = try? strokes.projected(using: camera.cameraFromMachine.applying(to:),
          widthScale: camera.maximumPixelsPerControllerUnit) {
        return .init(regionRect: transform.rect, regionOutline: corners.map(transform.point),
          viewport: transform.project(projected), screenScale: transform.scale)
      }
      guard placement.cameraGeometry == nil,
        let transform = DrawingViewportTransform(source: bounds, in: viewport, verticalAxis: .up)
      else { return nil }
      return .init(regionRect: transform.rect, regionOutline: nil,
        viewport: transform.project(strokes), screenScale: transform.scale)
    }
    guard let program, let field = try? AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0,
      maxX: program.fieldExtent.width, maxY: program.fieldExtent.height) else { return nil }
    let frame = evidence?.region.flatMap { DrawingViewportTransform(source: $0.effectiveBounds,
      in: viewport, verticalAxis: .up)?.rect }
      ?? DrawingViewportTransform(source: field, in: viewport, verticalAxis: .up)?.rect
    guard let frame else { return nil }
    // Fit inside the reference page. An extreme aspect can make that page's
    // thin axis unrepresentable, so keep a centered centerline in the viewport.
    let inset = frame.insetBy(dx: frame.width * 0.05, dy: frame.height * 0.05)
    let available = inset.width > 0 && inset.height > 0 ? inset
      : viewport.insetBy(dx: viewport.width * 0.05, dy: viewport.height * 0.05)
    guard let transform = DrawingViewportTransform(source: field, in: available, verticalAxis: .up) else { return nil }
    let authored = DrawingRenderGeometry.authored(program, physicalHeightMM: referenceHeightMM, appearance: ink)
    let projected = DrawingViewportGeometry(authored, point: transform.point, widthScale: transform.scale,
      clipRect: frame.width > 0 && frame.height > 0 && frame.maxX > frame.minX && frame.maxY > frame.minY
        ? frame : viewport)
    return .init(regionRect: frame, regionOutline: nil, viewport: projected, screenScale: transform.scale)
  }
}

/// Screen-space commands shared by the cached and uncached SwiftUI preview.
package struct PortraitPlaneDrawing {
  package let outline: Path
  package var paths: [Path] { artwork.paths }
  package var lineWidth: Double { artwork.widths.first ?? 1 }
  package let pointCount: Int
  private let artwork: DrawingViewportPaint

  package init?(preview: PortraitPlanePreview, size: CGSize) {
    guard let geometry = preview.geometry(in: size) else { return nil }
    let region = geometry.regionOutline.map { points in
      Path { path in
        path.addLines(points)
        path.closeSubpath()
      }
    }
    outline = region ?? Path(geometry.regionRect)
    artwork = DrawingViewportPaint(geometry.viewport, clippingPath: region)
    pointCount = geometry.viewport.lines.reduce(0) { $0 + $1.points.count }
  }

  package func draw(in context: inout GraphicsContext) {
    artwork.draw(in: context)
    context.stroke(outline, with: .color(.gray.opacity(0.5)), lineWidth: 1)
  }
}

/// One viewport-sized entry per mounted preview. Mutable cache state is confined
/// to the view's main actor; Canvas receives only immutable drawing commands.
@MainActor
package final class PortraitPlanePreviewCache: ObservableObject {
  package static let maximumPoints = 200_000
  package static let maximumStrokes = 10_000
  private var key: PortraitPlanePreview.GeometryKey?
  private var size: CGSize?
  private var drawing: PortraitPlaneDrawing?
  package private(set) var buildCount = 0
  package private(set) var hitCount = 0
  package var retainedPointCount: Int { drawing?.pointCount ?? 0 }

  package func resolve(_ preview: PortraitPlanePreview, size: CGSize) -> PortraitPlaneDrawing? {
    let next = preview.geometryKey
    if key == next, self.size == size {
      hitCount += 1
      return drawing
    }
    buildCount += 1
    let result = PortraitPlaneDrawing(preview: preview, size: size)
    // Oversized drawings still paint in full, but never become retained buffers.
    if let result, result.pointCount <= Self.maximumPoints,
      result.paths.count <= Self.maximumStrokes {
      key = next
      self.size = size
      drawing = result
    } else {
      key = nil
      self.size = nil
      drawing = nil
    }
    return result
  }
}

package struct PortraitPlaneProgramPreview: View {
  package let preview: PortraitPlanePreview
  @StateObject private var cache: PortraitPlanePreviewCache

  package init(preview: PortraitPlanePreview, cache: PortraitPlanePreviewCache? = nil) {
    self.preview = preview
    _cache = StateObject(wrappedValue: cache ?? PortraitPlanePreviewCache())
  }

  package var body: some View {
    PortraitPlaneCachedCanvas(preview: preview, cache: cache).equatable()
      .background(.white)
      .accessibilityLabel("Portrait drawing plane preview")
      .accessibilityIdentifier("portrait.planePreview")
  }
}

/// Status-only parent updates do not invalidate the Canvas display list. Viewport
/// changes still reach GeometryReader, where the path cache checks the new size.
private struct PortraitPlaneCachedCanvas: View, Equatable {
  let preview: PortraitPlanePreview
  let cache: PortraitPlanePreviewCache

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.cache === rhs.cache && lhs.preview.geometryKey == rhs.preview.geometryKey
  }

  var body: some View {
    GeometryReader { geometry in
      let drawing = cache.resolve(preview, size: geometry.size)
      Canvas { context, _ in drawing?.draw(in: &context) }
    }
  }
}


