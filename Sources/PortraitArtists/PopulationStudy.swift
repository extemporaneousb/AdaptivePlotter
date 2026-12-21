import Foundation
import PortraitCore

package enum PopulationStudy: String, Codable, CaseIterable, Sendable {
  case styles, audition, flowVariants, linework, models, restraint, accents, omission
  package static var allCases: [Self] { StudioArtists.studies }
  package var paired: Bool { self == .restraint || self == .accents || self == .omission }
  package var title: String {
    switch self {
    case .styles: "Mark styles"
    case .audition: "Style auditions"
    case .flowVariants: "Flow variants"
    case .linework: "Line variations"
    case .models: "Model studies"
    case .restraint: "Facial detail"
    case .accents: "Feature lines"
    case .omission: "Implied contours"
    }
  }
  package var question: String {
    switch self {
    case .styles: "Which marks carry the likeness?"
    case .audition: "Pick a drawing to see close variations."
    case .flowVariants: "Compare structural Flow, alternate tracing, feature accents and independent scene detail."
    case .linework: "Compare softer bends, sharper corners, shifted lines and supported joins with the original strokes."
    case .models: "Compare local SwiftSketch curves with observed outlines, structural Flow and combined drawings. First inference can take minutes."
    case .restraint: "Can we leave the cheeks quiet? Compare fewer and more strokes classified as facial shading."
    case .omission: "Which drawing better preserves likeness and expression when parts of a contour disappear?"
    case .accents: "Do observed Flow lines help? Swap only the strokes tagged as facial features."
    }
  }
  package static let panelSize = 6

  package var setupDescription: String {
    if self == .audition {
      return "Start with different line styles and levels of detail."
    }
    if self == .omission { return "Compare the same Flow contours with and without deliberate gaps." }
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

  package func modelRuntime(using inference: SwiftSketchInference) async throws -> ExchangeDigest? {
    guard self == .models else { return nil }
    guard let identity = try await inference.runtimeIdentity() else {
      throw SwiftSketchError.unavailable("The Model study has no verified local runtime identity.")
    }
    return identity
  }
}

extension PortraitLinePool {
  package func matches(study: PopulationStudy, runtime: ExchangeDigest?) -> Bool {
    !isHistorical && (study != .models || hasCurrentModelBank(runtime))
      && Set(order) == Set(PopulationArtist.sources(for: study) + [.continuation])
  }

  private func hasCurrentModelBank(_ runtime: ExchangeDigest?) -> Bool {
    runtime != nil && swiftSketchReceipt?.runtimeIdentity == runtime
  }

  /// Only the registered adapters can invoke an external model. Cache hits,
  /// including downgrades from a larger study, require no new inference.
  package static func prepare(raster: PortraitRaster, width: Double, study: PopulationStudy,
    extending previous: Self?, source: Data? = nil, host: ArtistHost = .shared,
    temporaryParent: URL? = nil, inference: SwiftSketchInference = .shared,
    capture: ArtistCapture? = nil) async throws -> Self {
    try Task.checkCancellation()
    try StudioArtists.validateComponents()
    let cached = previous.flatMap { $0.fieldWidth == width && $0.raster == raster ? $0 : nil }
    // A fresh bank with no reusable model marks relies on the inference
    // service's initial and terminal checks.
    let runtime = cached?.swiftSketchReceipt?.runtimeIdentity == nil
      ? nil : try await study.modelRuntime(using: inference)
    if let cached, cached.matches(study: study, runtime: runtime) {
      await cached.recordModelReuse(source: source, capture: capture)
      return cached
    }
    let replaceModel = cached?.hasCurrentModelBank(runtime) != true
    var paths = [PopulationArtist: [[CGPoint]]]()
    var swiftSketchReceipt: SwiftSketchInference.Receipt?
    for artist in PopulationArtist.sources(for: study)
      where cached?.bank.layers[artist] == nil || (artist == .swiftSketch && replaceModel) {
      guard artist.input != .face || raster.faceBounds != nil else { throw PopulationError.noFace }
      if case .prediction(let infer) = artist.renderer {
        try Task.checkCancellation()
        let prediction = try await infer(raster, width, source, host, temporaryParent, inference, capture)
        paths[artist] = prediction.paths
        if artist == .swiftSketch {
          guard let actualRuntime = prediction.receipt.runtimeIdentity,
            runtime == nil || actualRuntime == runtime else {
            throw SwiftSketchError.unavailable("The installed SwiftSketch runtime changed while preparing the Model study. Retry the study.")
          }
          swiftSketchReceipt = prediction.receipt
        }
      }
    }
    if study == .models && !replaceModel { await cached?.recordModelReuse(source: source, capture: capture) }
    return try Self(raster: raster, width: width, study: study, extending: cached, inferred: paths,
      swiftSketchReceipt: swiftSketchReceipt)
  }

  package func recordModelReuse(source: Data?, capture: ArtistCapture?) async {
    guard let capture, let receipt = swiftSketchReceipt, let fieldWidth,
      let request = try? PopulationSwiftSketch.request(raster: raster, width: fieldWidth, source: source),
      let provenance = try? ArtistProvenance(request) else { return }
    await capture.record(.started(provenance, request.input))
    await capture.record(.reused(.retainedMarkBankReuse))
    if let bytes = try? DrawingArtifactCoding.encoder().encode(receipt) {
      await capture.record(.artifact(.modelReceipt, bytes))
    }
  }
}
