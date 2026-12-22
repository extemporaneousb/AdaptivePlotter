import CoreGraphics
import Foundation
import PlotterModel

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
      case .penOrRole: "Studio review requires drawing strokes with one pen."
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
      guard abs(size.width - size.height * program.fieldExtent.width / program.fieldExtent.height) <= 1e-8
      else { throw Refusal.scale }
    }
    try self.init(program, heightMM: size?.height, target: target, nominalPenWidthMM: units.nominalPenWidthMM)
  }

  package init(_ program: DrawingProgram, heightMM: Double? = nil, target: DrawingTarget? = nil,
    nominalPenWidthMM: Double? = nil) throws {
    try Task.checkCancellation()
    try ArtistHost.validateBudget(StrokeCompiler.decompile(program), budget: .standard, target: target)
    guard let style = program.strokes.first?.style,
      program.strokes.allSatisfy({ $0.style == style && $0.semanticRole == .drawing }) else { throw Refusal.penOrRole }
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
        abs(target.intendedSize.width - scale * program.fieldExtent.width) <= 1e-8,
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
