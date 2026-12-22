import CoreGraphics
import Foundation
import PlotterModel

extension Size2 where Space == FieldSpace {
  /// Both dimensions use a single scale. Compare scales relatively so tiny
  /// inputs cannot pass by falling below an absolute millimetre tolerance.
  package func preservesAspect<Units>(at size: Size2<Units>) -> Bool {
    let x = size.width / width, y = size.height / height
    return x.isFinite && y.isFinite && min(x, y) > 0 && abs(x - y) <= 1e-10 * max(x, y)
  }
}

extension Drawing {
  /// Loading an archive is independent of using its geometry as current artwork.
  /// The plotter receives only the program when preparing a placement. Refuse
  /// contradictory pen metadata before that projection can lose information.
  package func requireConsistentUnits() throws {
    if let size = units.intendedPhysicalFieldMM, !program.fieldExtent.preservesAspect(at: size) {
      throw ArtistArtwork.Refusal.scale
    }
    if let width = units.nominalPenWidthMM, program.strokes.contains(where: { $0.style.nominalLineWidth != width }) {
      throw ArtistArtwork.Refusal.penOrRole
    }
  }

  package func requireArtworkContract() throws {
    try capabilities.requireArtworkReview()
    try requireConsistentUnits()
    _ = try program.artworkStyle()
  }
}

private extension DrawingProgram {
  func artworkStyle() throws -> StrokeStyle {
    guard let pen = strokes.first?.style,
      strokes.allSatisfy({ $0.style == pen && $0.semanticRole == .drawing })
    else { throw ArtistArtwork.Refusal.penOrRole }
    return pen
  }
}

extension DrawingCapabilities {
  package var supportsArtworkReview: Bool { supported.isSuperset(of: [.preview, .plot]) }

  package func requireArtworkReview() throws {
    try require(.preview)
    try require(.plot)
  }
}

/// Single-pen Studio artwork eligible for review at its reference or requested size.
/// This proof concerns a reference size, never the destination's placed wire schedule.
package struct ArtistArtwork: Sendable {
  package let program: DrawingProgram
  package let estimate: PortraitPlotEstimate
  private let widthInField: Double

  package enum Refusal: LocalizedError, Equatable {
    case penOrRole, scale, detail(Int), clearance
    package var errorDescription: String? {
      switch self {
      case .penOrRole: "Drawing strokes must use one pen and match any declared width."
      case .scale: "The drawing and pen do not match the requested field."
      case .detail(let n): "Stroke \(n) is too short or too small at this scale."
      case .clearance: "The strokes could not be shown to have enough clearance at this scale."
      }
    }
  }

  /// Evaluate exactly the visible program. Membership changes must go back
  /// through StrokeCompiler before the remaining paths are admitted.
  package init(drawing: Drawing, target: DrawingTarget? = nil, removed: Set<Int> = []) throws {
    try drawing.capabilities.requireArtworkReview()
    let original = drawing.program
    let program: DrawingProgram
    if removed.isEmpty {
      program = original
    } else {
      try drawing.requireArtworkContract()
      guard removed.allSatisfy(original.strokes.indices.contains) else { throw DrawingExchangeError.unknownStroke }
      program = try ArtistHost.compileForReview(.init(id: original.id, fieldExtent: original.fieldExtent,
        strokes: original.strokes.enumerated().compactMap { removed.contains($0.offset) ? nil : $0.element },
        source: original.source), target: target)
    }
    try self.init(program, units: drawing.units, target: target)
  }

  package init(_ program: DrawingProgram, units: DrawingUnits, target: DrawingTarget? = nil) throws {
    let size = units.intendedPhysicalFieldMM
    if let size {
      guard program.fieldExtent.preservesAspect(at: size)
      else { throw Refusal.scale }
    }
    try self.init(program, heightMM: size?.height, target: target, nominalPenWidthMM: units.nominalPenWidthMM)
  }

  package init(_ program: DrawingProgram, heightMM: Double? = nil, target: DrawingTarget? = nil,
    nominalPenWidthMM: Double? = nil) throws {
    try Task.checkCancellation()
    try ArtistHost.validateBudget(StrokeCompiler.decompile(program), budget: .standard, target: target)
    let style = try program.artworkStyle()
    if let nominalPenWidthMM, nominalPenWidthMM != style.nominalLineWidth { throw Refusal.penOrRole }
    guard let policy = PortraitPlotEstimate.Policy(target: target, requestedHeightMM: heightMM,
        penWidthMM: nominalPenWidthMM, referencePenWidthMM: style.nominalLineWidth),
      let estimate = PortraitPlotEstimate(program: program, policy: policy) else { throw Refusal.scale }
    try Task.checkCancellation()
    let scale = policy.heightMM / program.fieldExtent.height
    widthInField = policy.penWidthMM * (program.fieldExtent.height / policy.heightMM)
    guard scale.isFinite, scale > 0, widthInField.isFinite, widthInField > 0
    else { throw Refusal.scale }
    if let target {
      guard target.field == program.fieldExtent,
        program.fieldExtent.preservesAspect(at: target.intendedSize),
        heightMM == nil || heightMM == policy.heightMM else { throw Refusal.scale }
    }
    if let n = estimate.firstViolation { throw Refusal.detail(n) }
    guard estimate.meetsMinimums else { throw Refusal.clearance }
    self.program = program
    self.estimate = estimate
  }

  package func referencePNG() throws -> Data { try PortraitDrawingPreview.png(referenceImage()) }

  package func referenceImage() throws -> CGImage {
    let extent = program.fieldExtent
    let bounds = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0, maxX: extent.width, maxY: extent.height)
    return try PortraitDrawingPreview.referenceImage(field: bounds, geometry: geometry)
  }

  /// Project the same physical width that passed clearance. The reference
  /// depiction never claims a measurement of actual ink on the page.
  package var geometry: DrawingRenderGeometry<FieldSpace> {
    .init(paths: program.strokes.map {
      .init(id: $0.id, points: $0.path.points, appearance: .unknown, width: widthInField)
    })
  }
}
