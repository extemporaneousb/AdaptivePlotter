import Drawing
import Foundation
import PlotterModel

/// Authoring policy in the actual Drawing field metric, before human review.
package enum PopulationGeometry {
  private static let maximumPaths = 100_000
  private static let maximumPoints = 2_000_000

  package struct Limits {
    let segments: Int
    let pairs: Int
    let spatial: Int
    let entries: Int

    package init(segments: Int = 200_000, pairs: Int = 4_000_000,
      spatial: Int = 16_000_000, entries: Int = 2_000_000) {
      self.segments = segments
      self.pairs = pairs
      self.spatial = spatial
      self.entries = entries
    }
  }

  package struct Compatibility {
    package let indices: [Int]
    package let analysisIsComplete: Bool
  }

  package static func resolve(_ paths: [[CGPoint]], aspect: Double, width: Double,
    limits: Limits = Limits()) throws -> [[CGPoint]] {
    try resolve(paths, metric: Metric(aspect: aspect, width: width, limits: limits))
  }

  /// Select from an artist's proposed marks in physical units. Never apply
  /// selection to a compiled program or to a previously reviewed drawing.
  static func resolve(_ paths: [[CGPoint]], aspect: Double, policy: PortraitPlotEstimate.Policy) throws -> [[CGPoint]] {
    try resolve(paths, metric: Metric(aspect: aspect, width: policy.penWidthMM, limits: Limits(), policy: policy))
  }

  private static func resolve(_ paths: [[CGPoint]], metric: Metric) throws -> [[CGPoint]] {
    try checkSize(paths)
    let width = metric.width
    var index = metric.makeIndex(), work = metric.makeWork(), output: [[CGPoint]] = []
    for path in paths {
      try Task.checkCancellation()
      let cleaned = try metric.clean(path)
      // Keep exact proposed vertices when no cleanup was necessary. Historical
      // population generation retains its original coordinate round trip.
      let points = metric.policy != nil && cleaned.count == path.count ? path : cleaned.map(metric.normalized)
      var fragment: [CGPoint] = []
      var fragmentLength = 0.0
      var local = metric.makeIndex()
      func flush() throws {
        if fragmentLength >= metric.usefulLength && metric.resolvable(fragment) {
          output.append(fragment)
          for segment in local.segments { try index.insert(segment) }
        }
        fragment.removeAll(keepingCapacity: true)
        fragmentLength = 0
        local = metric.makeIndex()
      }
      func proposal(from start: CGPoint, to end: CGPoint, willFlush: Bool) throws -> DrawingMaterialPathSegment {
        let geometry = DrawingMaterialSegment(try metric.field(start), try metric.field(end))
        guard geometry.length.isFinite else { throw invalid("Population geometry overflows field metric") }
        return DrawingMaterialPathSegment(geometry, strokeIndex: output.count, ordinal: local.segments.count,
          closesStroke: willFlush && fragment.first == end)
      }
      func keep(_ segment: DrawingMaterialPathSegment, from start: CGPoint, to end: CGPoint) throws {
        if fragment.isEmpty { fragment.append(start) }
        fragment.append(end)
        fragmentLength += segment.geometry.length
        try local.insert(segment)
      }
      for (ordinal, pair) in zip(points, points.dropFirst()).enumerated() {
        if let last = fragment.last, last != pair.0 { try flush() }
        let lastInPath = ordinal == points.count - 2
        let segment = try proposal(from: pair.0, to: pair.1, willFlush: lastInPath)
        guard segment.geometry.length >= metric.micro else { try flush(); continue }
        var cuts: [ClosedRange<Double>] = []
        func cutRetrace(_ other: DrawingMaterialPathSegment, _ crowding: DrawingMaterialCrowding) -> Bool {
          guard crowding == .retrace, let interval = segment.geometry.retracedInterval(by: other.geometry) else { return true }
          cuts.append(interval)
          return false
        }
        if try index.visitConflicts(with: segment, work: &work, capDiameter: width, cutRetrace)
          || local.visitConflicts(with: segment, work: &work, cutRetrace) {
          try flush()
          continue
        }
        if cuts.isEmpty {
          try keep(segment, from: pair.0, to: pair.1)
          continue
        }
        var cursor = 0.0
        var retained: [(Double, Double)] = []
        for cut in cuts.sorted(by: { $0.lowerBound < $1.lowerBound }) {
          if cut.lowerBound > cursor { retained.append((cursor, cut.lowerBound)) }
          cursor = max(cursor, cut.upperBound)
        }
        if cursor < 1 { retained.append((cursor, 1)) }
        if retained.isEmpty { try flush() }
        for (a, b) in retained {
          let start = a == 0 ? pair.0 : metric.normalized(segment.geometry.point(at: a))
          let end = b == 1 ? pair.1 : metric.normalized(segment.geometry.point(at: b))
          if let last = fragment.last, last != start { try flush() }
          // Trimming can remove a true crossing or a previously shared joint.
          // Prove the exact emitted piece again against the surviving geometry.
          let clipped = try proposal(from: start, to: end, willFlush: lastInPath || b < 1)
          guard clipped.geometry.length >= metric.micro,
            try !index.visitConflicts(with: clipped, work: &work, capDiameter: width, { _, _ in true }),
            try !local.visitConflicts(with: clipped, work: &work, { _, _ in true })
          else { try flush(); continue }
          try keep(clipped, from: start, to: end)
          if b < 1 { try flush() }
        }
      }
      try flush()
    }
    if !output.isEmpty { try validate(output, metric: metric) }
    return output
  }

  /// Finished output requires a complete proof. Save never repairs reviewed ink.
  package static func validate(_ paths: [[CGPoint]], aspect: Double, width: Double,
    limits: Limits = Limits()) throws {
    try validate(paths, metric: Metric(aspect: aspect, width: width, limits: limits))
  }

  private static func validate(_ paths: [[CGPoint]], metric: Metric) throws {
    try checkSize(paths)
    guard !paths.isEmpty else { throw invalid("No usable population strokes") }
    var index = metric.makeIndex(), work = metric.makeWork()
    for (id, path) in paths.enumerated() {
      try Task.checkCancellation()
      for segment in try metric.checked(path, strokeIndex: id) {
        if try index.visitConflicts(with: segment, work: &work, { _, _ in true }) {
          throw invalid("Population strokes contain repeated or crowded ink")
        }
        try index.insert(segment)
      }
    }
  }

  /// Whole-gene admission for breeding. Proven genes retain input order.
  /// Budget exhaustion halts admission before retaining the unfinished gene.
  package static func compatibleSelection(_ paths: [[CGPoint]], aspect: Double, width: Double,
    limits: Limits = Limits()) -> Compatibility {
    guard let metric = try? Metric(aspect: aspect, width: width, limits: limits),
      (try? checkSize(paths)) != nil else { return Compatibility(indices: [], analysisIsComplete: false) }
    var index = metric.makeIndex(), work = metric.makeWork(), result: [Int] = []
    do {
      pathLoop: for (id, path) in paths.enumerated() {
        try Task.checkCancellation()
        let segments: [DrawingMaterialPathSegment]
        do {
          segments = try metric.checked(path, strokeIndex: id)
        } catch is PlotterModelError {
          continue
        }
        var local = metric.makeIndex()
        for segment in segments {
          if try index.visitConflicts(with: segment, work: &work, capDiameter: width, { _, _ in true })
            || local.visitConflicts(with: segment, work: &work, { _, _ in true }) {
            continue pathLoop
          }
          try local.insert(segment)
        }
        for segment in segments { try index.insert(segment) }
        result.append(id)
      }
      try Task.checkCancellation()
      return Compatibility(indices: result, analysisIsComplete: true)
    } catch {
      return Compatibility(indices: result, analysisIsComplete: false)
    }
  }

  /// Precomputed incompatibility graph for a new, individually gated line pool.
  /// Each adjacency list is sorted, symmetric and indexed by the input line ID.
  package static func conflicts(_ paths: [[CGPoint]], aspect: Double, width: Double,
    limits: Limits = Limits()) throws -> [[Int]] {
    let metric = try Metric(aspect: aspect, width: width, limits: limits)
    try checkSize(paths)
    var index = metric.makeIndex(), work = metric.makeWork()
    var adjacency = [Set<Int>](repeating: [], count: paths.count)
    for (id, path) in paths.enumerated() {
      try Task.checkCancellation()
      let segments = try metric.checked(path, strokeIndex: id)
      var local = metric.makeIndex()
      for segment in segments {
        if try local.visitConflicts(with: segment, work: &work, { _, _ in true }) {
          throw invalid("Population pool line contains repeated or crowded ink")
        }
        _ = try index.visitConflicts(with: segment, work: &work, capDiameter: width) { other, _ in
          let otherID = other.strokeIndex
          adjacency[id].insert(otherID)
          adjacency[otherID].insert(id)
          return false
        }
        try local.insert(segment)
      }
      for segment in segments { try index.insert(segment) }
    }
    return adjacency.map { $0.sorted() }
  }

  private struct Metric {
    let fieldWidth: Double
    let fieldHeight: Double
    let width: Double
    let spacing: Double
    let limits: Limits
    let policy: PortraitPlotEstimate.Policy?
    var usefulLength: Double { policy?.minimumLengthMM ?? DrawingMaterialGeometryPolicy.minimumUsefulLength(width: width) }
    // One percent of the declared field-space pen width.
    var micro: Double { width * 0.01 }

    init(aspect: Double, width: Double, limits: Limits, policy: PortraitPlotEstimate.Policy? = nil) throws {
      self.policy = policy
      let height = policy?.heightMM ?? 100
      let field = height * aspect
      let spacing = policy?.minimumSpacingMM ?? DrawingMaterialGeometryPolicy.minimumCenterlineSpacing(width: width)
      guard aspect.isFinite, aspect > 0, field.isFinite, field > 0, width.isFinite,
        width > 0, spacing.isFinite, width * 0.01 > 0 else {
        throw invalid("Invalid population field or pen width")
      }
      guard limits.segments > 0, limits.pairs >= 0, limits.spatial >= 0, limits.entries >= 0 else {
        throw invalid("Invalid population geometry work budget")
      }
      fieldWidth = field
      fieldHeight = height
      self.width = width
      self.spacing = spacing
      self.limits = limits
    }

    func makeIndex() -> DrawingMaterialSegmentIndex {
      DrawingMaterialSegmentIndex(spacing: spacing, span: max(fieldWidth, fieldHeight),
        maximumSegments: limits.segments, maximumEntries: limits.entries)
    }

    func makeWork() -> DrawingMaterialGeometryWork {
      DrawingMaterialGeometryWork(maximumPairs: limits.pairs, maximumSpatial: limits.spatial)
    }

    func field(_ point: CGPoint) throws -> CGPoint {
      guard point.x.isFinite, point.y.isFinite, (0...1).contains(point.x), (0...1).contains(point.y) else {
        throw invalid("Population point outside normalized field")
      }
      return CGPoint(x: point.x * fieldWidth, y: point.y * fieldHeight)
    }

    func normalized(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x / fieldWidth, y: point.y / fieldHeight) }

    func resolvable(_ points: [CGPoint]) -> Bool {
      guard let policy else { return true }
      guard let first = points.first else { return false }
      var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
      for point in points.dropFirst() {
        minX = min(minX, point.x); maxX = max(maxX, point.x)
        minY = min(minY, point.y); maxY = max(maxY, point.y)
        if (maxX - minX) * fieldWidth >= policy.minimumXSpanMM
          || (maxY - minY) * fieldHeight >= policy.minimumYSpanMM { return true }
      }
      return false
    }

    func clean(_ path: [CGPoint]) throws -> [CGPoint] {
      var points: [CGPoint] = []
      for (index, point) in path.enumerated() {
        if index.isMultiple(of: 1024) { try Task.checkCancellation() }
        let p = try field(point)
        if let last = points.last, distance(last, p) < micro { continue }
        points.append(p)
      }
      // Keep the authored endpoint, including closed curves, without a tiny tail.
      if let last = path.last, let p = points.last {
        let endpoint = try field(last)
        if p != endpoint {
          if points.count > 1 { points.removeLast() }
          if let prior = points.last, distance(prior, endpoint) >= micro { points.append(endpoint) }
        }
      }
      return points
    }

    func checked(_ path: [CGPoint], strokeIndex: Int) throws -> [DrawingMaterialPathSegment] {
      guard let first = path.first, path.count >= 2 else { throw invalid("Population stroke needs two distinct points") }
      guard path.count - 1 <= limits.segments else { throw DrawingMaterialGeometryBudgetError.indexSegments }
      let closed = first == path.last
      var start = try field(first)
      var segments: [DrawingMaterialPathSegment] = []
      var strokeLength = 0.0
      for (ordinal, point) in path.dropFirst().enumerated() {
        if ordinal.isMultiple(of: 1024) { try Task.checkCancellation() }
        let end = try field(point)
        let geometry = DrawingMaterialSegment(start, end)
        guard geometry.length >= micro else { throw invalid("Population stroke contains redundant microsegments") }
        segments.append(DrawingMaterialPathSegment(geometry, strokeIndex: strokeIndex, ordinal: ordinal,
          closesStroke: closed && ordinal == path.count - 2))
        strokeLength += geometry.length
        start = end
      }
      guard strokeLength.isFinite, strokeLength >= usefulLength else {
        throw invalid("Population stroke shorter than pen width or nonfinite")
      }
      return segments
    }
  }

  private static func checkSize(_ paths: [[CGPoint]]) throws {
    guard paths.count <= maximumPaths else { throw invalid("Population stroke limit") }
    var count = 0
    for path in paths {
      guard path.count <= maximumPoints - count else { throw invalid("Population point limit") }
      count += path.count
    }
  }
  private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(b.x - a.x, b.y - a.y) }
  private static func invalid(_ message: String) -> PlotterModelError { .invalidValue(message) }
}
