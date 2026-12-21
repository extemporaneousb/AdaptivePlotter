import Foundation
import PlotterModel

/// Single-pen Studio artwork eligible for review at its reference or requested size.
/// This proof concerns a reference size, never the destination's placed wire schedule.
package struct ArtistArtwork: Sendable {
  package let program: DrawingProgram
  package let estimate: PortraitPlotEstimate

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

  package init(_ program: DrawingProgram, heightMM: Double? = nil, target: DrawingTarget? = nil) throws {
    try ArtistHost.validateBudget(StrokeCompiler.decompile(program), budget: .standard, target: target)
    guard let style = program.strokes.first?.style,
      program.strokes.allSatisfy({ $0.style == style && $0.semanticRole == .drawing }) else { throw Refusal.penOrRole }
    guard let policy = PortraitPlotEstimate.Policy(target: target, requestedHeightMM: heightMM,
        referencePenWidthMM: style.nominalLineWidth),
      let estimate = PortraitPlotEstimate(program: program, policy: policy) else { throw Refusal.scale }
    if let n = estimate.firstViolation { throw Refusal.detail(n) }
    let scale = policy.heightMM / program.fieldExtent.height
    if let target {
      guard target.field == program.fieldExtent else { throw Refusal.scale }
      guard abs(target.intendedSize.width - scale * program.fieldExtent.width) <= 1e-8,
        heightMM == nil || heightMM == policy.heightMM else { throw Refusal.scale }
    }
    guard estimate.meetsMinimums else { throw Refusal.clearance }
    self.program = program
    self.estimate = estimate
  }

  package func referencePNG() throws -> Data { try PortraitDrawingPreview.referencePNG(program) }

  package var geometry: DrawingRenderGeometry<FieldSpace> {
    PortraitDrawingPreview.referenceGeometry(program)
  }
}
