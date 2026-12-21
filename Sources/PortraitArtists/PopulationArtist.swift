import Foundation
import PortraitCore

/// One registration owns its archive key, guide entry, study membership,
/// preparation requirements and implementation. Append new keys in StudioArtists.components.
/// A retired key remains decodable but can never be used to generate strokes.
package struct PopulationArtist: Hashable, CaseIterable, Codable, Sendable, Identifiable {
  enum Preparation: Sendable { case crop, flow, portrait }
  enum Renderer: Sendable {
    case native(Preparation, Kernel)
    case prediction(Inference)
    indirect case derived(PopulationArtist, Transform)
    case alternative
    case archived
  }
  package enum Input: String, Sendable {
    case crop = "Any crop"
    case face = "Face crop only"
  }
  typealias Inference = @Sendable (PortraitRaster, Double, Data?, ArtistHost, URL?, SwiftSketchInference, ArtistCapture?) async throws
    -> (paths: [[CGPoint]], receipt: SwiftSketchInference.Receipt)
  typealias Transform = @Sendable (PopulationMarkField, [PopulationMark], Double, Double) throws -> [[CGPoint]]
  typealias Kernel = @Sendable (PopulationMarkField, PopulationArtist) throws -> [PopulationMark]

  package let rawValue: String
  package var id: String { rawValue }
  package let title: String
  package let method: String
  package let input: Input
  package let requirements: String
  package let studies: [PopulationStudy]
  let renderer: Renderer
  let limit: Int
  var preparation: Preparation {
    if case .native(let preparation, _) = renderer { return preparation }
    return .crop
  }
  package var isAlternative: Bool {
    if case .alternative = renderer { return true }
    return false
  }
  private let fractions: (Double, Double, Double)

  init(_ id: String, _ title: String, _ method: String, studies: [PopulationStudy] = PopulationStudy.allCases.filter { $0 != .omission },
    input: Input = .crop, requirements: String = "Built in", limit: Int = 900,
    fractions: (Double, Double, Double) = (1, 1, 1), renderer: Renderer) {
    rawValue = id
    self.title = title
    self.method = method
    self.studies = studies
    self.renderer = renderer
    self.input = input
    self.requirements = requirements
    self.limit = limit
    self.fractions = fractions
  }

  package static let flow = Self("flow", "Flow structure",
    "Traces ridges and edges. Favors continuous outlines and preserves small marks near the eyes and mouth.",
    studies: PopulationStudy.allCases, fractions: (0.97, 0.31, 0.42), renderer: .native(.flow) { field, artist in
      try field.selectiveFlow(limit: artist.limit)
    })
  package static let tone = Self("tone", "Flow tone",
    "Adds curves that follow the direction of shadows. Shares the orientation field with Flow structure.",
    fractions: (0.80, 0.50, 0.65), renderer: .native(.flow) { field, artist in
      try field.finish(field.describe(field.flowLayers.tone, tonal: true), limit: artist.limit)
    })
  package static let contour = Self("contour", "Contour",
    "Follows boundaries between levels of brightness. Useful for silhouettes and large shapes.",
    limit: 1_200, fractions: (0.94, 0.58, 0.65), renderer: .native(.portrait) { field, artist in
      try field.portraitPaths(style: .contours, artist: artist)
    })
  package static let sketch = Self("sketch", "Sketch",
    "Compares two levels of blur to trace centerlines. Emphasizes narrow marks and texture.",
    limit: 1_200, fractions: (0.98, 0.55, 0.68), renderer: .native(.portrait) { field, artist in
      try field.portraitPaths(style: .sketch, artist: artist)
    })
  package static let fineFlow = Self("fineFlow", "Fine Flow",
    "Sharpens local contrast before tracing. Picks up faint edges and can preserve skin texture.",
    studies: [.flowVariants, .models, .audition], fractions: (1, 0.18, 0.35), renderer: .native(.crop) { field, artist in
      try field.alternateFlow(fine: true, limit: artist.limit)
    })
  package static let broadFlow = Self("broadFlow", "Broad Flow",
    "Smooths the crop and lifts shadows to favor longer outlines over small changes in tone.",
    studies: [.flowVariants, .models, .audition], fractions: (0.87, 0.45, 0.70), renderer: .native(.crop) { field, artist in
      try field.alternateFlow(fine: false, limit: artist.limit)
    })
  package static let swiftSketch = Self("swiftSketch", "SwiftSketch",
    "Predicts open curves from the whole crop. Curves that leave the crop are discarded. First inference can take minutes.",
    studies: [.models], requirements: "Verified local SwiftSketch CPU runtime",
    renderer: .prediction { raster, width, source, host, temporaryParent, inference, capture in
      let artist = PopulationSwiftSketch(raster: raster, temporaryParent: temporaryParent, inference: inference)
      let request = try PopulationSwiftSketch.request(raster: raster, width: width, source: source, capture: capture)
      let document = try await host.prepare(artist, request: request)
      guard let receipt = await artist.receipt else { throw SwiftSketchError.invalid("Model study has no inference receipt.") }
      let extent = document.fieldExtent
      let paths = document.strokes.map { stroke in
        stroke.path.points.map { CGPoint(x: $0.x / extent.width, y: 1 - $0.y / extent.height) }
      }
      return (paths, receipt)
    })
  package static let continuation = Self("continuation", "Flow extension",
    "Extends a stroke at one end when the image supports it. The original path remains available.",
    studies: PopulationStudy.allCases, limit: 32, renderer: .alternative)

  private static func variation(_ id: String, _ name: String, _ method: String,
    _ operation: PopulationMarkField.Variation) -> Self {
    Self(id, name, method, studies: [.linework, .audition], renderer: .derived(.flow) { field, marks, aspect, width in
      try field.variedPaths(marks, variation: operation, aspect: aspect, width: width)
    })
  }

  static let smooth = variation("smooth", "Softer curves",
    "Moves bends toward their local chord, keeping the endpoints fixed.", .smooth)
  static let angular = variation("angular", "Sharper corners",
    "Accentuates existing bends without adding random jitter.", .angular)
  static let shifted = variation("shifted", "Local alignment",
    "Shifts curves toward stronger nearby edges and ridges.", .shifted)
  static let joined = variation("joined", "Connected contours",
    "Joins nearby aligned strokes only where the image supports the gap.", .joined)

  static let sweep = Self("sweep", "Swept ink",
    "Draws curved bands through observed shadows. Darker areas admit progressively closer lines.",
    studies: [.audition], limit: 850, renderer: .native(.crop) { field, artist in
      try field.sweptInk(limit: artist.limit)
    })
  static let planes = Self("planes", "Cut planes",
    "Reduces brightness contours to long chords and sharp turns. Uses a finer tolerance for facial features.",
    studies: [.audition], renderer: .derived(.contour) { _, marks, aspect, width in
      try marks.map { mark in
        let scale = mark.region == .features ? 0.9 : 2.2
        let points = mark.points.map { CGPoint(x: $0.x * aspect, y: $0.y) }
        return try PortraitVectorizer.simplify(points, tolerance: width * scale / 100)
          .map { CGPoint(x: $0.x / aspect, y: $0.y) }
      }
    })

  // The original "hatch" archive key describes the retired Engraving artist.
  // These run the fixed portrait kernels on the same crop as Contour and Sketch.
  private static func traditional(_ id: String, _ name: String, _ method: String, _ style: PortraitStyle) -> Self {
    Self(id, name, method, studies: [.audition], limit: 1_200, fractions: (0.95, 0.70, 0.75),
      renderer: .native(.portrait) { field, artist in
        try field.portraitPaths(style: style, artist: artist)
      })
  }

  package static let parallelHatch = traditional("parallelHatch", "Hatch",
    "Builds shadows with parallel horizontal lines. The lightest planes stay bare.", .hatch)
  package static let crosshatch = traditional("crosshatch", "Crosshatch",
    "Adds a second direction of hatching only in the darkest shadows.", .crosshatch)
  package static let sketchHatch = traditional("sketchHatch", "Sketch + Hatch",
    "Combines fine Sketch centerlines with horizontal bands of tone.", .sketchHatch)

  package static let rightAngleFlow = Self("rightAngleFlow", "Right-angle Flow",
    "Follows Flow contours in horizontal and vertical steps, with finer turns near facial features.",
    studies: [.audition], fractions: (0.97, 0.45, 0.55), renderer: .derived(.flow) { field, marks, aspect, width in
      try field.rightAngleFlow(marks, aspect: aspect, width: width)
    })
  package static let lostEdges = Self("lostEdges", "Lost Edges",
    "Lets contours disappear in weak light-side transitions. Keeps turns and facial accents to suggest the missing line.",
    studies: [.audition, .omission], limit: 1_800, fractions: (0.97, 0.31, 0.42),
    renderer: .derived(.flow) { field, marks, aspect, width in
      try field.lostEdges(marks, aspect: aspect, width: width)
    })

  package static let stipple = Self("stipple", "Stipple", "", studies: [], limit: 5_100, renderer: .archived)
  package static let hatch = Self("hatch", "Engraving", "", studies: [], limit: 1_150, renderer: .archived)
  package static let ribbon = Self("ribbon", "Wave print", "", studies: [], limit: 760, renderer: .archived)
  package static let facets = Self("facets", "Facets", "", studies: [], limit: 430, renderer: .archived)

  package static var allCases: [Self] { StudioArtists.components }
  package static let active = sources(for: .styles)
  package static let catalog = allCases.filter {
    if case .archived = $0.renderer { return false }
    return true
  }
  package static func sources(for study: PopulationStudy) -> [Self] {
    catalog.filter { !$0.isAlternative && $0.studies.contains(study) }
  }

  var ranksByDarkness: Bool { self == .tone || self == .sweep || self == .parallelHatch || self == .crosshatch }

  // Shape variants share a source vocabulary for mutation, while the ranker
  // sees independent features for each treatment.
  var sourceFamily: Self {
    // Mixing original lines back in would draw diagonals or close the intended gaps.
    if self == .rightAngleFlow || self == .lostEdges { return self }
    if case .derived(let source, _) = renderer { return source }
    return family
  }
  package var family: Self { self == .continuation ? .flow : self }
  package var usesFlowSupport: Bool { self == .tone || self == .sweep || self == .continuation }

  func fraction(in region: PopulationRegion) -> Double {
    switch region {
    case .features: fractions.0
    case .face: fractions.1
    case .surround: fractions.2
    }
  }

  package static func == (lhs: Self, rhs: Self) -> Bool { lhs.rawValue == rhs.rawValue }
  package func hash(into hasher: inout Hasher) { hasher.combine(rawValue) }
  package func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
  package init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let id = try container.decode(String.self)
    guard let artist = Self.allCases.first(where: { $0.rawValue == id }) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown portrait artist \(id)")
    }
    self = artist
  }
}

extension StudioArtists {
  // The order of existing keys is part of the persisted line pool format.
  package static let components: [PopulationArtist] = [
    .flow, .stipple, .hatch, .ribbon, .facets, .tone, .contour, .sketch,
    .fineFlow, .broadFlow, .swiftSketch, .continuation, .smooth, .angular, .shifted, .joined,
    .sweep, .planes, .parallelHatch, .crosshatch, .sketchHatch, .rightAngleFlow, .lostEdges
  ]
  package static let studies: [PopulationStudy] = [
    .styles, .audition, .flowVariants, .linework, .models, .restraint, .accents, .omission
  ]

  package static func validateComponents() throws {
    try validate(components: components, studies: studies)
  }

  static func validate(components: [PopulationArtist], studies: [PopulationStudy]) throws {
    let supported = Set(studies)
    guard !studies.isEmpty, supported.count == studies.count,
      Set(components).count == components.count, Set(components.map(\.title)).count == components.count else {
      throw RegistrationError.duplicate
    }
    var earlier = [PopulationArtist: PopulationArtist]()
    var covered = Set<PopulationStudy>()
    for artist in components {
      let contexts = Set(artist.studies)
      if case .archived = artist.renderer {
        guard contexts.isEmpty else { throw RegistrationError.invalid(artist.id) }
        continue
      }
      guard !contexts.isEmpty, contexts.count == artist.studies.count, contexts.isSubset(of: supported),
        artist.limit > 0, artist.input != .face || contexts.allSatisfy(\.paired),
        [artist.id, artist.title, artist.method, artist.requirements].allSatisfy({
          !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.contains("\n")
        }), PopulationRegion.allCases.allSatisfy({ (0...1).contains(artist.fraction(in: $0)) })
      else { throw RegistrationError.invalid(artist.id) }
      // Requiring a prior live source for every edge rejects cycles as well as
      // missing, archived or context-incompatible upstream registrations.
      let upstream: PopulationArtist?
      switch artist.renderer {
      case .derived(let source, _): upstream = source
      case .alternative: upstream = .flow
      default: upstream = nil
      }
      if let upstream {
        guard let source = earlier[upstream], contexts.isSubset(of: source.studies),
          source.input == .crop || artist.input == .face, !source.isAlternative else {
          throw RegistrationError.invalid(artist.id)
        }
      }
      earlier[artist] = artist
      if !artist.isAlternative { covered.formUnion(contexts) }
    }
    guard covered == supported else { throw RegistrationError.invalid("Missing study source") }
  }

  private enum RegistrationError: LocalizedError {
    case duplicate, invalid(String)
    var errorDescription: String? {
      switch self {
      case .duplicate: "Duplicate artist identifier, title or study."
      case .invalid(let id): "Incomplete registration for artist \(id)."
      }
    }
  }
}
