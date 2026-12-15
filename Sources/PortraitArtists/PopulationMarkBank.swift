import Foundation

package enum PopulationRegion: String, Codable, CaseIterable, Sendable {
  case features, face, surround
}

/// Unit-square coordinates with a top-left origin. The native Drawing adapter
/// owns the aspect ratio and changes the vertical axis exactly once.
package struct PopulationMark: Equatable, Codable, Sendable {
  package let points: [CGPoint]
  package let region: PopulationRegion
  package let salience: Double
  package let length: Double
  /// Within-region percentile. Filter rank < fraction without reordering travel.
  package let rank: Double
  /// Local index in the original Flow layer. Only dormant variants carry it.
  var continuationOf: Int? = nil

  fileprivate static func arcLength(_ points: [CGPoint]) -> Double {
    var length = 0.0
    for i in points.indices.dropFirst() {
      length += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
    }
    return length
  }
}

package struct PopulationMarkBank: Codable, Sendable {
  package let layers: [PopulationArtist: [PopulationMark]]

  package init(raster: PortraitRaster, width: Double = 0.4, study: PopulationStudy = .styles,
    extending existing: PortraitLinePool? = nil, inferred: [PopulationArtist: [[CGPoint]]] = [:],
    includeContinuations: Bool = false) throws {
    try Task.checkCancellation()
    try raster.validateAnalysisEvidence()
    guard width.isFinite, width > 0, raster.luminance.allSatisfy({ (0...1).contains($0) }),
      existing.map({ $0.raster == raster && $0.fieldWidth == width }) ?? true
    else { throw PopulationError.invalidHistory }

    let sources = PopulationArtist.sources(for: study)
    let requested = Set(sources + (includeContinuations ? [.continuation] : []))
    var result = existing?.bank.layers.filter { requested.contains($0.key) && inferred[$0.key] == nil } ?? [:]
    let needed = sources.filter { result[$0] == nil }
    if needed.isEmpty && (!includeContinuations || result[.continuation] != nil) {
      layers = result
      return
    }
    let field = try PopulationMarkField(raster, preparing: needed)
    let aspect = raster.sourceCropExtent?.aspectRatio ?? Double(raster.width) / Double(raster.height)
    for artist in needed {
      try Task.checkCancellation()
      guard artist.input != .face || raster.faceBounds != nil else { throw PopulationError.noFace }
      let raw: [[CGPoint]]
      switch artist.renderer {
      case .native(_, let kernel):
        raw = try kernel(field, artist).map(\.points)
      case .prediction:
        guard let curves = inferred[artist] else { throw PopulationError.noLines }
        raw = curves
      case .derived(let source, let transform):
        guard let basis = result[source] else { throw PopulationError.invalidHistory }
        raw = try transform(field, basis, aspect, width)
      case .alternative, .archived:
        throw PopulationError.invalidHistory
      }
      let paths = try PopulationGeometry.resolve(raw, aspect: aspect, width: width)
      let marks = try field.resolved(paths, artist: artist)
      if case .prediction = artist.renderer, marks.isEmpty { throw PopulationError.noLines }
      result[artist] = marks
    }
    if includeContinuations, result[.continuation] == nil, let base = result[.flow] {
      let variants = try field.continuations(of: base, aspect: aspect, width: width)
      result[.continuation] = variants.map { variant in
        var mark = variant.mark
        mark.continuationOf = variant.source
        return mark
      }
    }
    layers = result
  }

  // Enum-keyed Swift dictionaries otherwise encode in arbitrary traversal order.
  private struct Layer: Codable {
    let artist: PopulationArtist
    let marks: [PopulationMark]
  }

  package func encode(to encoder: Encoder) throws {
    var container = encoder.unkeyedContainer()
    for artist in PopulationArtist.allCases {
      if let marks = layers[artist] { try container.encode(Layer(artist: artist, marks: marks)) }
    }
  }

  package init(from decoder: Decoder) throws {
    var container = try decoder.unkeyedContainer()
    var decoded: [PopulationArtist: [PopulationMark]] = [:]
    while !container.isAtEnd {
      let layer = try container.decode(Layer.self)
      let artist = layer.artist
      guard decoded[artist] == nil, layer.marks.count <= artist.limit else {
        throw PortraitDrawingError.unreadableImage
      }
      for mark in layer.marks {
        guard artist == .continuation || mark.continuationOf == nil,
          mark.points.count >= 2, (0...1).contains(mark.salience), (0..<1).contains(mark.rank),
          mark.length.isFinite, mark.length > 0,
          mark.points.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }),
          abs(PopulationMark.arcLength(mark.points) - mark.length) <= mark.length * 1e-10
          else { throw PortraitDrawingError.unreadableImage }
      }
      decoded[artist] = layer.marks
    }
    guard !decoded.isEmpty else { throw PortraitDrawingError.unreadableImage }
    var seen = Set<Int>()
    for mark in decoded[.continuation] ?? [] {
      guard let source = mark.continuationOf, let base = decoded[.flow], base.indices.contains(source),
        seen.insert(source).inserted, mark.points.count > base[source].points.count,
        mark.points.starts(with: base[source].points) || mark.points.suffix(base[source].points.count).elementsEqual(base[source].points)
      else { throw PortraitDrawingError.unreadableImage }
    }
    layers = decoded
  }
}

/// Artists work in analysis pixels and rank complete observed paths before
/// the shared physical geometry pass.
struct PopulationMarkDraft {
  let path: [CGPoint]
  let region: PopulationRegion
  let salience: Double
  let priority: Double
}

struct PopulationMarkField {
  let raster: PortraitRaster
  let width: Int
  let height: Int
  let scale: Double
  let flowLayers: PortraitFlowRenderer.Layers
  let preparedPortrait: PortraitRaster?
  let portraitOptions: PortraitVectorOptions
  private let regions: [PopulationRegion]

  init(_ raster: PortraitRaster, preparing artists: [PopulationArtist] = []) throws {
    self.raster = raster
    let w = raster.width, h = raster.height
    width = w
    height = h
    let resolution = Double(max(w, h)) / 320
    scale = resolution
    // Contour and Sketch share the same Gaussian and tone transform.
    portraitOptions = PortraitVectorOptions(contourLevels: 6,
      minimumContourLength: max(2.2, 3.2 * resolution), simplificationTolerance: 0.25,
      tonalStrength: 1, smoothing: 0.7 * resolution, sketchThreshold: 0.009)
    preparedPortrait = artists.contains { $0.preparation == .portrait }
      ? try PortraitVectorizer.preparedRaster(raster, options: portraitOptions) : nil
    let labels = Self.regionMap(raster)
    regions = labels

    // Both contributions are traced together from one source and orientation
    // field. Tone never changes the image used by structural tracing.
    if artists.contains(where: { $0.preparation == .flow }), min(w, h) >= 3 {
      flowLayers = try PortraitFlowRenderer.layers(from: raster,
        options: PortraitVectorOptions(minimumContourLength: max(2.2, 3.2 * scale),
          simplificationTolerance: 0.25, hatchSpacing: max(3, Int((6 * scale).rounded())),
          tonalStrength: 1, smoothing: 1.5 * scale, sketchThreshold: 0.009))
    } else {
      flowLayers = .init(structure: [], tone: [], minimumSpacing: 0)
    }
  }

  /// Landmarks determine where to spend strokes, never where to invent lines.
  /// Without a face the whole crop belongs to surround. A box-only detection
  /// provides coarse feature zones if no landmarks survived analysis.
  private static func regionMap(_ raster: PortraitRaster) -> [PopulationRegion] {
    let w = raster.width, h = raster.height
    var labels = [PopulationRegion](repeating: .surround, count: w * h)
    guard let bounds = raster.faceBounds, bounds.width > 0, bounds.height > 0,
      bounds.intersects(CGRect(x: 0, y: 0, width: 1, height: 1)) else { return labels }
    let face = CGRect(x: bounds.minX * Double(w), y: bounds.minY * Double(h),
      width: bounds.width * Double(w), height: bounds.height * Double(h))
    var features: [CGRect] = [], jaw: [CGPoint] = []
    if let analysis = raster.faceAnalysis, let crop = raster.analysisGeometry?.crop {
      jaw = analysis.region(.faceContour).map {
        CGPoint(x: ($0.x - crop.x) * Double(w) / crop.width,
          y: ($0.y - crop.y) * Double(h) / crop.height)
      }
      let groups: [[PortraitFaceRegion]] = [
        [.leftEye, .leftEyebrow], [.rightEye, .rightEyebrow], [.outerLips], [.nose, .noseCrest]
      ]
      for group in groups {
        let points = group.flatMap(analysis.region)
        guard points.count >= 2 else { continue }
        var box = CGRect.null
        for point in points {
          let x = (point.x - crop.x) * Double(w) / crop.width
          let y = (point.y - crop.y) * Double(h) / crop.height
          box = box.union(CGRect(x: x, y: y, width: 0, height: 0))
        }
        let padding = group.contains(.nose) ? 0.025 : 0.06
        features.append(box.insetBy(dx: -padding * face.width, dy: -padding * face.height))
      }
    }
    if features.isEmpty {
      features = [
        CGRect(x: face.minX + 0.08 * face.width, y: face.minY + 0.14 * face.height,
          width: 0.84 * face.width, height: 0.27 * face.height),
        CGRect(x: face.minX + 0.28 * face.width, y: face.minY + 0.48 * face.height,
          width: 0.44 * face.width, height: 0.34 * face.height)
      ]
    }
    // Vision's box is axis aligned even when a portrait is tilted. Follow
    // the observed jaw and close it with a shallow estimated forehead arc.
    // This shape *only* assigns regions. No outline is drawn from landmarks.
    if jaw.count >= 3, let a = jaw.last, let b = jaw.first {
      let dx = b.x - a.x, dy = b.y - a.y, chin = jaw[jaw.count / 2]
      let side = dx * (chin.y - a.y) > dy * (chin.x - a.x) ? 1.0 : -1.0
      for i in 1..<12 {
        let angle = Double(i) * Double.pi / 12
        let t = 0.5 - 0.5 * cos(angle), rise = side * 0.33 * sin(angle)
        jaw.append(CGPoint(x: a.x + dx * t + dy * rise, y: a.y + dy * t - dx * rise))
      }
      jaw.append(b)
    } else { jaw = [] }
    for y in 0..<h {
      let center = Double(y) + 0.5
      let radius = face.width * 0.5 * sqrt(max(0, 1 - pow((center - face.midY) / (0.5 * face.height), 2)))
      var left = jaw.isEmpty ? face.midX - radius : Double.infinity
      var right = jaw.isEmpty ? face.midX + radius : -Double.infinity
      for (a, b) in zip(jaw, jaw.dropFirst()) where (a.y > center) != (b.y > center) {
        let x = a.x + (center - a.y) * (b.x - a.x) / (b.y - a.y)
        left = min(left, x)
        right = max(right, x)
      }
      for x in 0..<w {
        let point = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
        if features.contains(where: { box in
          let dx = (point.x - box.midX) / box.width
          let dy = (point.y - box.midY) / box.height
          return dx * dx + dy * dy < 0.33
        }) { labels[y * w + x] = .features }
        else if point.x > left && point.x < right { labels[y * w + x] = .face }
      }
    }
    return labels
  }

  func region(_ p: CGPoint) -> PopulationRegion {
    let x = min(width - 1, max(0, Int(p.x.rounded())))
    let y = min(height - 1, max(0, Int(p.y.rounded())))
    return regions[y * width + x]
  }

  func sample(_ values: [Double], _ p: CGPoint) -> Double {
    let x = min(Double(width - 1), max(0, p.x))
    let y = min(Double(height - 1), max(0, p.y))
    let l = Int(x), r = min(width - 1, l + 1)
    let top = Int(y) * width, bottom = min(height - 1, Int(y) + 1) * width
    let fx = x - Double(l), fy = y - Double(Int(y))
    let a = values[top + l] * (1 - fx) + values[top + r] * fx
    let b = values[bottom + l] * (1 - fx) + values[bottom + r] * fx
    return a * (1 - fy) + b * fy
  }

  func finish(_ drafts: [PopulationMarkDraft], limit: Int) throws -> [PopulationMark] {
    try Task.checkCancellation()
    let ordered = drafts.indices.sorted {
      drafts[$0].priority == drafts[$1].priority ? $0 < $1 : drafts[$0].priority > drafts[$1].priority
    }.prefix(limit)
    var ranks: [Int: Int] = [:], counts: [PopulationRegion: Int] = [:]
    for index in ordered {
      let region = drafts[index].region
      ranks[index] = counts[region, default: 0]
      counts[region, default: 0] += 1
    }
    let offset = raster.sourceCropExtent == nil ? 0.0 : 0.5
    let w = Double(width - 1) + 2 * offset, h = Double(height - 1) + 2 * offset
    var result: [PopulationMark] = []
    result.reserveCapacity(ordered.count)
    for (index, draft) in drafts.enumerated() {
      guard let rank = ranks[index] else { continue }
      try Task.checkCancellation()
      let points = draft.path.map {
        CGPoint(x: min(1, max(0, ($0.x + offset) / w)), y: min(1, max(0, ($0.y + offset) / h)))
      }
      let length = PopulationMark.arcLength(points)
      guard length > 0 else { continue }
      result.append(PopulationMark(points: points, region: draft.region,
        salience: min(1, max(0, draft.salience)), length: length,
        rank: Double(rank) / Double(counts[draft.region, default: 1])))
    }
    return result
  }
}
