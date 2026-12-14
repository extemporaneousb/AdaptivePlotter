import Foundation

package enum PopulationStudy: String, Codable, CaseIterable, Sendable {
  case styles, audition, flowVariants, linework, models, restraint, accents
  package var paired: Bool { self == .restraint || self == .accents }
  package var title: String {
    switch self {
    case .styles: "Mark styles"
    case .audition: "Style auditions"
    case .flowVariants: "Flow variants"
    case .linework: "Line variations"
    case .models: "Model studies"
    case .restraint: "Facial detail"
    case .accents: "Feature lines"
    }
  }
  package var question: String {
    switch self {
    case .styles: "Which marks carry the likeness?"
    case .audition: "Kill weak drawings, then keep the panel or compare pairs before evolving."
    case .flowVariants: "Compare structural Flow, alternate tracing, feature accents and independent scene detail."
    case .linework: "Compare softer bends, sharper corners, shifted lines and supported joins with the original strokes."
    case .models: "Compare local SwiftSketch curves with observed outlines, structural Flow and combined drawings. First inference can take minutes."
    case .restraint: "Can we leave the cheeks quiet? Compare fewer and more strokes classified as facial shading."
    case .accents: "Do observed Flow lines help? Swap only the strokes tagged as facial features."
    }
  }
  package static let panelSize = 6

  package var setupDescription: String {
    if self == .audition {
      return "Start with different line styles and levels of detail. Kill weak drawings, keep the rest or pick favorites in Train A/B. Start evolution when ready."
    }
    if paired { return "\(question) Requires a visible face." }
    guard self == .styles else { return question }
    let names = PopulationArtist.active.map(\.title).formatted(.list(type: .and))
    return "\(names), plus two combinations that fill gaps in line coverage."
  }

  var supportingStudies: [Self] {
    switch self {
    case .models: [.styles, .flowVariants]
    case .flowVariants, .linework: [.styles]
    default: []
    }
  }
}

extension PortraitLinePool {
  package func matches(study: PopulationStudy) -> Bool {
    !isHistorical && Set(order) == Set(PopulationArtist.sources(for: study) + [.continuation])
  }

  /// Only the registered adapters can invoke an external model. Cache hits,
  /// including downgrades from a larger study, require no new inference.
  package static func prepare(raster: PortraitRaster, width: Double, study: PopulationStudy,
    extending previous: Self?) async throws -> Self {
    try Task.checkCancellation()
    let cached = previous.flatMap { $0.fieldWidth == width && $0.raster == raster ? $0 : nil }
    if let cached, cached.matches(study: study) { return cached }
    var paths = [PopulationArtist: [[CGPoint]]]()
    for artist in PopulationArtist.sources(for: study) where cached?.bank.layers[artist] == nil {
      guard artist.input != .face || raster.faceBounds != nil else { throw PopulationError.noFace }
      if case .prediction(let infer) = artist.renderer {
        try Task.checkCancellation()
        paths[artist] = try await infer(raster, width)
      }
    }
    return try Self(raster: raster, width: width, study: study, extending: cached, inferred: paths)
  }
}
