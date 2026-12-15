import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Appearance evidence survives every projection. An unknown width can be shown
/// with a display hairline without assigning a physical width to it.
public struct DrawingStrokeAppearance: Codable, Hashable, Sendable {
  public enum Source: String, Codable, Hashable, Sendable {
    case unknown, nominal, applicableEstimate, applicableMeasured, substituted

    public var label: String {
      switch self {
      case .unknown: "Unknown width"
      case .nominal: "Nominal width"
      case .applicableEstimate: "Applicable material estimate"
      case .applicableMeasured: "Applicable material measurement"
      case .substituted: "Substituted material"
      }
    }
  }

  public let source: Source
  public let widthMM: Double?
  public let materialRevision: String?
  public let measurementEvidenceID: UUID?

  public static let unknown = Self(source: .unknown, widthMM: nil)

  public init(source: Source, widthMM: Double?, materialRevision: String? = nil,
    measurementEvidenceID: UUID? = nil) {
    let width = widthMM.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    self.source = source == .unknown || width == nil ? .unknown : source
    self.widthMM = source == .unknown ? nil : width
    self.materialRevision = materialRevision
    self.measurementEvidenceID = self.source == .unknown ? nil : measurementEvidenceID
  }

  /// The caller supplies the applicability and substitution decisions from
  /// the existing material or prepared-plot owner.
  public init(profile: DrawingMaterialProfileRevision, measurementIsApplicable: Bool,
    substituted: Bool = false) {
    let width = DrawingMaterialGeometryPolicy.selectWidth(profile: profile,
      measurementIsApplicable: measurementIsApplicable)
    self.init(selection: width, materialRevision: profile.key, substituted: substituted)
  }

  public init(selection: DrawingMaterialGeometryPolicy.WidthSelection, materialRevision: String,
    substituted: Bool = false) {
    self.init(source: Self.source(selection.source, substituted: substituted), widthMM: selection.width,
      materialRevision: materialRevision, measurementEvidenceID: selection.measurementEvidenceID)
  }

  public init(material: DrawingTarget.Material, substituted: Bool = false) {
    let width: Double?
    switch material.widthSource {
    case .independentlyMeasured, .controllerCoordinateEstimate, .recordedBound:
      width = material.applicableDepositedWidth.map { $0.upperBoundMM + $0.uncertaintyMM }
    case .nominal, .nominalFallback: width = material.nominalWidthMM
    case nil: width = nil
    }
    self.init(source: Self.source(material.widthSource, substituted: substituted),
      widthMM: width, materialRevision: material.profileKey,
      measurementEvidenceID: material.measurementEvidenceID)
  }

  public static func placed(_ style: StrokeStyle, targetMaterial: DrawingTarget.Material?,
    unknownAuthoredWidth: Bool) -> Self {
    guard let material = targetMaterial, material.profileKey != nil else {
      return unknownAuthoredWidth ? .unknown : Self(source: .nominal, widthMM: style.nominalLineWidth)
    }
    let substituted = !unknownAuthoredWidth && material.nominalWidthMM.map {
      abs($0 - style.nominalLineWidth) > 1e-9
    } == true
    return Self(material: material, substituted: substituted)
  }

  private enum CodingKeys: String, CodingKey { case source, widthMM, materialRevision, measurementEvidenceID }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    let source = try values.decode(Source.self, forKey: .source)
    let width = try values.decodeIfPresent(Double.self, forKey: .widthMM)
    let measurement = try values.decodeIfPresent(UUID.self, forKey: .measurementEvidenceID)
    guard (source == .unknown) == (width == nil),
      width.map({ $0.isFinite && $0 > 0 }) ?? true,
      source != .unknown || measurement == nil else {
      throw PlotterModelError.invalidValue("Invalid stroke appearance evidence")
    }
    self.init(source: source, widthMM: width,
      materialRevision: try values.decodeIfPresent(String.self, forKey: .materialRevision),
      measurementEvidenceID: measurement)
  }

  private static func source(
    _ selection: DrawingMaterialGeometryPolicy.WidthSelection.Source?, substituted: Bool
  ) -> Source {
    if substituted { return .substituted }
    switch selection {
    case .independentlyMeasured: return .applicableMeasured
    case .controllerCoordinateEstimate, .recordedBound: return .applicableEstimate
    case .nominal, .nominalFallback: return .nominal
    case nil: return .unknown
    }
  }
}

/// One uninterrupted path. Separate strokes remain separate, including when
/// they have identical appearance. The space parameter keeps coordinate bases
/// explicit while allowing SwiftUI, AppKit and Core Graphics to share points.
public struct DrawingRenderPath<Space>: Hashable, Sendable {
  public let id: StrokeID
  public let points: [Point2<Space>]
  public let appearance: DrawingStrokeAppearance
  public let width: Double?
  public let isFrame: Bool

  public init(id: StrokeID, points: [Point2<Space>], appearance: DrawingStrokeAppearance,
    width: Double?, isFrame: Bool = false) {
    self.id = id
    self.points = points
    self.appearance = appearance
    self.width = width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    self.isFrame = isFrame
  }

  public func replacingPoints(_ points: [Point2<Space>]) -> Self {
    Self(id: id, points: points, appearance: appearance, width: width, isFrame: isFrame)
  }
}

public struct DrawingRenderGeometry<Space>: Hashable, Sendable {
  public let paths: [DrawingRenderPath<Space>]

  public init(paths: [DrawingRenderPath<Space>]) { self.paths = paths }

  public func projected<Destination>(
    using point: (Point2<Space>) throws -> Point2<Destination>,
    widthScale: Double
  ) rethrows -> DrawingRenderGeometry<Destination> {
    try DrawingRenderGeometry<Destination>(paths: paths.map { path in
      DrawingRenderPath<Destination>(id: path.id, points: try path.points.map(point),
        appearance: path.appearance, width: path.width.map { $0 * widthScale }, isFrame: path.isFrame)
    })
  }
}

extension DrawingRenderGeometry where Space == FieldSpace {
  /// Artwork field units carry no implicit physical size. With no declared
  /// reference height, use a display hairline while retaining the appearance.
  public static func authored(_ program: DrawingProgram, physicalHeightMM: Double?,
    appearance: DrawingStrokeAppearance? = nil, excluding: Set<StrokeID> = []) -> Self {
    let unitsPerMM = physicalHeightMM.flatMap { $0 > 0 ? program.fieldExtent.height / $0 : nil }
    return Self(paths: program.strokes.compactMap { stroke in
      guard !excluding.contains(stroke.id) else { return nil }
      let ink = appearance ?? DrawingStrokeAppearance(source: .nominal, widthMM: stroke.style.nominalLineWidth)
      return DrawingRenderPath(id: stroke.id, points: stroke.path.points, appearance: ink,
        width: unitsPerMM.flatMap { scale in ink.widthMM.map { $0 * scale } })
    })
  }
}

extension DrawingRenderGeometry where Space == MachineSpace {
  public static func planned(_ plan: ExecutionPlanRevision, appearance: DrawingStrokeAppearance? = nil,
    targetMaterial: DrawingTarget.Material? = nil, unknownAuthoredWidth: Bool = false,
    frameIDs: Set<StrokeID> = [], completedStrokeCount: Int? = nil) -> Self {
    planned(strokes: plan.strokes.prefix(max(0, completedStrokeCount ?? plan.strokes.count)),
      appearance: appearance, targetMaterial: targetMaterial, unknownAuthoredWidth: unknownAuthoredWidth,
      frameIDs: frameIDs)
  }

  public static func planned(strokes: some Sequence<PlannedMachineStroke>,
    appearance: DrawingStrokeAppearance? = nil, targetMaterial: DrawingTarget.Material? = nil,
    unknownAuthoredWidth: Bool = false, frameIDs: Set<StrokeID> = []) -> Self {
    Self(paths: strokes.map { stroke in
      let ink = appearance ?? DrawingStrokeAppearance.placed(stroke.style,
        targetMaterial: targetMaterial, unknownAuthoredWidth: unknownAuthoredWidth)
      return DrawingRenderPath(id: stroke.logicalStrokeID, points: stroke.path.points, appearance: ink,
        width: ink.widthMM, isFrame: frameIDs.contains(stroke.logicalStrokeID))
    })
  }
}

/// One aspect fit, with explicit source orientation and reversible letterbox
/// mapping. Ratios are formed from normalized extents before choosing an axis.
public struct DrawingViewportTransform<Space>: Equatable, Sendable {
  public enum VerticalAxis: Hashable, Sendable { case up, down }

  public let source: AxisAlignedBounds<Space>
  public let scale: Double
  public let rect: CGRect
  public let clipRect: CGRect
  public let verticalAxis: VerticalAxis
  public let supportsInverse: Bool

  public init?(source: AxisAlignedBounds<Space>, in viewport: CGRect, verticalAxis: VerticalAxis) {
    let width = source.maxX - source.minX, height = source.maxY - source.minY
    guard width.isFinite, height.isFinite, viewport.width.isFinite, viewport.height.isFinite,
      viewport.width > 0, viewport.height > 0, viewport.minX.isFinite, viewport.minY.isFinite,
      viewport.maxX.isFinite, viewport.maxY.isFinite else { return nil }
    let extent = max(width, height)
    let relativeWidth = width / extent, relativeHeight = height / extent
    let fitWidth = viewport.width * relativeHeight <= viewport.height * relativeWidth
    let fittedWidth = fitWidth ? viewport.width : viewport.height * (width / height)
    let fittedHeight = fitWidth ? viewport.width * (height / width) : viewport.height
    let x = viewport.minX + (viewport.width - fittedWidth) / 2
    let y = viewport.minY + (viewport.height - fittedHeight) / 2
    let scale = fitWidth ? fittedWidth / width : fittedHeight / height
    guard scale.isFinite, scale > 0, fittedWidth.isFinite, fittedHeight.isFinite else { return nil }
    self.source = source; self.scale = scale; self.verticalAxis = verticalAxis
    rect = CGRect(x: x, y: y, width: fittedWidth, height: fittedHeight)
    let collapsedX = x + fittedWidth <= x, collapsedY = y + fittedHeight <= y
    supportsInverse = !collapsedX && !collapsedY
    // Preserve the visible centerline when an axis is below view-coordinate
    // precision. Its apparent thickness is clipped by the actual viewport.
    clipRect = CGRect(x: collapsedX ? viewport.minX : x, y: collapsedY ? viewport.minY : y,
      width: collapsedX ? viewport.width : fittedWidth,
      height: collapsedY ? viewport.height : fittedHeight)
  }

  public func point(_ point: Point2<Space>) -> CGPoint {
    let y = verticalAxis == .up ? source.maxY - point.y : point.y - source.minY
    return CGPoint(x: rect.minX + (point.x - source.minX) * scale, y: rect.minY + y * scale)
  }

  public func inverse(_ point: CGPoint) -> Point2<Space>? {
    guard supportsInverse, point.x >= rect.minX, point.x <= rect.maxX,
      point.y >= rect.minY, point.y <= rect.maxY else { return nil }
    let y = (point.y - rect.minY) / scale
    return try? Point2(x: min(source.maxX, source.minX + (point.x - rect.minX) / scale),
      y: verticalAxis == .up ? max(source.minY, source.maxY - y) : min(source.maxY, source.minY + y))
  }

  public func project(_ geometry: DrawingRenderGeometry<Space>) -> DrawingViewportGeometry {
    DrawingViewportGeometry(geometry, point: point, widthScale: scale, clipRect: clipRect)
  }
}

public struct DrawingViewportGeometry: Sendable {
  public struct Line: Sendable {
    public let id: StrokeID
    public let points: [CGPoint]
    public let bounds: CGRect
    public let appearance: DrawingStrokeAppearance
    public let projectedWidth: Double?
    public let isFrame: Bool

    public func paintWidth(hairline: Double = 1) -> Double { projectedWidth ?? hairline }
  }

  public let lines: [Line]
  public let clipRect: CGRect

  public init<Space>(_ geometry: DrawingRenderGeometry<Space>,
    point: (Point2<Space>) -> CGPoint, widthScale: Double, clipRect: CGRect) {
    self.clipRect = clipRect
    lines = geometry.paths.compactMap { path in
      let points = path.points.map(point)
      guard let first = points.first, points.count >= 2 else { return nil }
      var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
      for point in points {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        minX = min(minX, point.x); maxX = max(maxX, point.x)
        minY = min(minY, point.y); maxY = max(maxY, point.y)
      }
      guard minX.isFinite, maxX.isFinite, minY.isFinite, maxY.isFinite else { return nil }
      let width = path.width.map { $0 * widthScale }.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
      return Line(id: path.id, points: points, bounds: CGRect(x: minX, y: minY,
        width: maxX - minX, height: maxY - minY), appearance: path.appearance,
        projectedWidth: width, isFrame: path.isFrame)
    }
  }

  public func hit(_ point: CGPoint, excluding: Set<StrokeID> = [], tolerance: Double = 7) -> StrokeID? {
    guard tolerance.isFinite, tolerance >= 0, Self.contains(clipRect, point) else { return nil }
    var best: StrokeID?, distance = Double.infinity
    for line in lines where !line.isFrame && !excluding.contains(line.id) {
      let radius = tolerance + line.paintWidth() / 2
      guard Self.contains(line.bounds.insetBy(dx: -radius, dy: -radius), point) else { continue }
      for (a, b) in zip(line.points, line.points.dropFirst()) {
        let d = Self.distance(point, a, b)
        if d <= radius, d < distance { best = line.id; distance = d }
      }
    }
    return best
  }

  public func lasso(_ polygon: [CGPoint], excluding: Set<StrokeID> = []) -> Set<StrokeID> {
    guard polygon.count >= 3, polygon.count <= 512,
      polygon.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return [] }
    let edges = Array(zip(polygon, polygon.dropFirst() + [polygon[0]]))
    let xs = polygon.map(\.x), ys = polygon.map(\.y)
    guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max()
    else { return [] }
    let bounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
      .insetBy(dx: -0.01, dy: -0.01).intersection(clipRect)
    guard !bounds.isNull else { return [] }
    var selected = Set<StrokeID>()
    for line in lines where !line.isFrame && !excluding.contains(line.id) {
      guard line.bounds.insetBy(dx: -0.01, dy: -0.01).intersects(bounds) else { continue }
      if zip(line.points, line.points.dropFirst()).contains(where: { a, b in
        guard let (start, end) = Self.clipped(a, b, to: clipRect) else { return false }
        return Self.inside(start, edges) || Self.inside(end, edges)
          || edges.contains { c, d in Self.intersects(start, end, c, d) }
      }) {
        selected.insert(line.id)
      }
    }
    return selected
  }

  private static func contains(_ rect: CGRect, _ point: CGPoint) -> Bool {
    point.x >= rect.minX && point.x <= rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
  }

  private static func clipped(_ a: CGPoint, _ b: CGPoint, to rect: CGRect) -> (CGPoint, CGPoint)? {
    if contains(rect, a), contains(rect, b) { return (a, b) }
    let dx = b.x - a.x, dy = b.y - a.y
    var first = 0.0, last = 1.0
    for (delta, offset) in [(-dx, a.x - rect.minX), (dx, rect.maxX - a.x),
      (-dy, a.y - rect.minY), (dy, rect.maxY - a.y)] {
      if delta < 0 { first = max(first, offset / delta) }
      else if delta > 0 { last = min(last, offset / delta) }
      else if offset < 0 { return nil }
      if first > last { return nil }
    }
    return (CGPoint(x: a.x + first * dx, y: a.y + first * dy),
      CGPoint(x: a.x + last * dx, y: a.y + last * dy))
  }

  private static func distance(_ point: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
    let dx = b.x - a.x, dy = b.y - a.y, length = hypot(dx, dy)
    guard length > 0 else { return hypot(point.x - a.x, point.y - a.y) }
    let ux = dx / length, uy = dy / length
    let x = point.x - a.x, y = point.y - a.y
    let along = min(length, max(0, x * ux + y * uy))
    return hypot(x - along * ux, y - along * uy)
  }

  private static func inside(_ point: CGPoint, _ edges: [(CGPoint, CGPoint)]) -> Bool {
    var inside = false
    for (a, b) in edges {
      if distance(point, a, b) < 0.01 { return true }
      if (a.y > point.y) != (b.y > point.y),
        point.x < (b.x - a.x) * ((point.y - a.y) / (b.y - a.y)) + a.x { inside.toggle() }
    }
    return inside
  }

  private static func intersects(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
    func cross(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> Double {
      (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
    }
    let abC = cross(a, b, c), abD = cross(a, b, d), cdA = cross(c, d, a), cdB = cross(c, d, b)
    if (abC > 0) != (abD > 0), (cdA > 0) != (cdB > 0) { return true }
    return distance(a, c, d) < 0.01 || distance(b, c, d) < 0.01
      || distance(c, a, b) < 0.01 || distance(d, a, b) < 0.01
  }
}

#if canImport(CoreGraphics)
extension DrawingViewportGeometry.Line {
  public var cgPath: CGPath {
    let path = CGMutablePath()
    path.addLines(between: points)
    return path
  }

  public func stroke(in context: CGContext, hairline: Double = 1) {
    context.addPath(cgPath)
    context.setLineWidth(paintWidth(hairline: hairline))
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.strokePath()
  }
}
#endif
