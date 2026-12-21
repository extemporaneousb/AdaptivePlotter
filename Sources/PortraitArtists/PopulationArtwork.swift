import Drawing
import Foundation
import PlotterModel
import PortraitCore

/// A population member is a recipe. Only the compiled result can supply ink.
/// This proof concerns a reference size, never the destination's placed wire schedule.
package struct PopulationArtwork: Sendable {
  package let program: DrawingProgram
  package let estimate: PortraitPlotEstimate

  package enum Refusal: LocalizedError, Equatable {
    case scale, detail(Int), clearance
    package var errorDescription: String? {
      switch self {
      case .scale: "The drawing and pen do not match the requested field."
      case .detail(let n): "Stroke \(n) is too short or too small at this scale."
      case .clearance: "The strokes could not be shown to have enough clearance at this scale."
      }
    }
  }

  package init(_ program: DrawingProgram, heightMM: Double? = nil, target: DrawingTarget? = nil) throws {
    try ArtistHost.validateBudget(StrokeCompiler.decompile(program), budget: .standard, target: target)
    guard let style = program.strokes.first?.style,
      program.strokes.allSatisfy({ $0.style == style && $0.semanticRole == .drawing }),
      let policy = PortraitPlotEstimate.Policy(target: target, requestedHeightMM: heightMM,
        penWidthMM: style.nominalLineWidth),
      let estimate = PortraitPlotEstimate(program: program, policy: policy) else { throw Refusal.scale }
    if let n = estimate.firstViolation { throw Refusal.detail(n) }
    let scale = policy.heightMM / program.fieldExtent.height
    if let target {
      guard abs(target.intendedSize.width - scale * program.fieldExtent.width) <= 1e-8,
        heightMM == nil || heightMM == policy.heightMM else { throw Refusal.scale }
    }
    guard estimate.meetsMinimums else { throw Refusal.clearance }
    self.program = program
    self.estimate = estimate
  }

  package var geometry: DrawingRenderGeometry<FieldSpace> {
    PortraitDrawingPreview.referenceGeometry(program)
  }
}

extension PopulationIndex {
  /// Before a round exists the scorer has no retention receipt. The same
  /// document builder generates the same ordered field vertices in either case.
  package func artwork(for member: PopulationMember, style: StrokeStyle? = nil,
    provenance: Data = Data()) throws -> PopulationArtwork {
    guard !historical else { throw PopulationError.archived }
    let pen = try style ?? StrokeStyle(nominalLineWidth: penWidth, penProfileID: Self.referenceProfile)
    guard pen.nominalLineWidth == penWidth else { throw PopulationError.invalidHistory }
    let document = try PopulationNativeProducer.document(raster: raster, paths: strokePaths(for: member),
      style: pen, candidateID: member.id, provenance: provenance)
    return try PopulationArtwork(StrokeCompiler.compileCancellable(document))
  }

  package static let referenceProfile = PenProfileID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
}
