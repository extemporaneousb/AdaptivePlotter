import Foundation

enum PortraitMarkRegion: Sendable {
  case features, face, surround
}

/// Unit-square coordinates, top-left origin. The Stroke author applies the
/// crop aspect and changes the vertical axis once, before compilation.
struct PortraitMark: Sendable {
  let points: [CGPoint]
  let region: PortraitMarkRegion
  /// Within-region contrast percentile, used to open quiet edges.
  let rank: Double
}

/// Sources work in analysis pixels and rank complete observed paths before
/// the shared physical geometry pass.
struct PortraitMarkDraft {
  let path: [CGPoint]
  let region: PortraitMarkRegion
  let priority: Double
}

struct PortraitMarkField {
  let raster: PortraitRaster
  let width: Int
  let height: Int
  let scale: Double
  let flowLayers: PortraitFlowRenderer.Layers
  let preparedPortrait: PortraitRaster?
  let portraitOptions: PortraitVectorOptions
  private let regions: [PortraitMarkRegion]

  enum Preparation: Sendable { case crop, flow, portrait }

  init(_ raster: PortraitRaster, preparing preparation: Preparation = .crop) throws {
    try Task.checkCancellation()
    try raster.validateAnalysisEvidence()
    guard min(raster.width, raster.height) >= 2, raster.luminance.allSatisfy({ (0...1).contains($0) })
    else { throw PortraitDrawingError.unreadableImage }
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
    preparedPortrait = preparation == .portrait
      ? try PortraitVectorizer.preparedRaster(raster, options: portraitOptions) : nil
    let labels = Self.regionMap(raster)
    regions = labels

    // Both contributions are traced together from one source and orientation
    // field. Tone never changes the image used by structural tracing.
    if preparation == .flow, min(w, h) >= 3 {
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
  private static func regionMap(_ raster: PortraitRaster) -> [PortraitMarkRegion] {
    let w = raster.width, h = raster.height
    var labels = [PortraitMarkRegion](repeating: .surround, count: w * h)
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

  func region(_ p: CGPoint) -> PortraitMarkRegion {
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

  func finish(_ drafts: [PortraitMarkDraft], limit: Int) throws -> [PortraitMark] {
    try Task.checkCancellation()
    let ordered = drafts.indices.sorted {
      drafts[$0].priority == drafts[$1].priority ? $0 < $1 : drafts[$0].priority > drafts[$1].priority
    }.prefix(limit)
    var ranks: [Int: Int] = [:], counts: [PortraitMarkRegion: Int] = [:]
    for index in ordered {
      let region = drafts[index].region
      ranks[index] = counts[region, default: 0]
      counts[region, default: 0] += 1
    }
    let offset = raster.sourceCropExtent == nil ? 0.0 : 0.5
    let w = Double(width - 1) + 2 * offset, h = Double(height - 1) + 2 * offset
    var result: [PortraitMark] = []
    result.reserveCapacity(ordered.count)
    for (index, draft) in drafts.enumerated() {
      guard let rank = ranks[index] else { continue }
      try Task.checkCancellation()
      let points = draft.path.map {
        CGPoint(x: min(1, max(0, ($0.x + offset) / w)), y: min(1, max(0, ($0.y + offset) / h)))
      }
      guard let first = points.first, points.contains(where: { $0 != first }) else { continue }
      result.append(PortraitMark(points: points, region: draft.region,
        rank: Double(rank) / Double(counts[draft.region, default: 1])))
    }
    return result
  }
}
