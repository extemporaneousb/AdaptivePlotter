import Foundation
import PlotterModel

/// Authoring policy in the actual Drawing field metric, before human review.
/// Pen-relative simplification and clearance are not machine resolution claims.
package enum PopulationGeometry {
  private static let maximumPaths = 100_000
  private static let maximumPoints = 2_000_000
  private static let maximumSegments = 200_000
  private static let maximumPairChecks = 4_000_000

  package static func resolve(_ paths: [[CGPoint]], aspect: Double, width: Double) throws -> [[CGPoint]] {
    let metric = try Metric(aspect: aspect, width: width)
    try checkSize(paths)
    var index = Index(metric: metric), output: [[CGPoint]] = [], checks = 0
    for path in paths {
      try Task.checkCancellation()
      let points = try metric.clean(path)
      var fragment: [CGPoint] = []
      var local = Index(metric: metric)
      func flush() throws {
        if length(fragment) >= width {
          output.append(fragment.map(metric.normalized))
          for segment in local.segments { try index.insert(segment) }
        }
        fragment.removeAll(keepingCapacity: true)
        local = Index(metric: metric)
      }
      for pair in zip(points, points.dropFirst()) {
        let segment = Segment(pair.0, pair.1)
        var cuts: [ClosedRange<Double>] = []
        var discard = false
        for other in try neighbors(segment, global: index, local: local) {
          try spend(&checks)
          guard segment.crowded(by: other, gap: metric.gap) else { continue }
          if let interval = segment.collinearOverlap(other) { cuts.append(interval) }
          else { discard = true; break }
        }
        if discard { try flush(); continue }
        var cursor = 0.0
        var retained: [(Double, Double)] = []
        for cut in cuts.sorted(by: { $0.lowerBound < $1.lowerBound }) {
          if cut.lowerBound > cursor { retained.append((cursor, cut.lowerBound)) }
          cursor = max(cursor, cut.upperBound)
        }
        if cursor < 1 { retained.append((cursor, 1)) }
        if retained.isEmpty { try flush() }
        for (a, b) in retained {
          let start = segment.point(a), end = segment.point(b)
          guard distance(start, end) >= metric.micro else { try flush(); continue }
          if fragment.last != start { try flush(); fragment.append(start) }
          fragment.append(end)
          try local.insert(Segment(start, end))
          if b < 1 { try flush() }
        }
      }
      try flush()
    }
    if !output.isEmpty { try validate(output, aspect: aspect, width: width) }
    return output
  }

  /// Save is validation only. It never silently repairs already reviewed ink.
  package static func validate(_ paths: [[CGPoint]], aspect: Double, width: Double) throws {
    let metric = try Metric(aspect: aspect, width: width)
    try checkSize(paths)
    guard !paths.isEmpty else { throw invalid("No usable population strokes") }
    var index = Index(metric: metric), checks = 0
    for path in paths {
      try Task.checkCancellation()
      let segments = try metric.checked(path)
      for segment in segments {
        for other in try index.neighbors(segment) {
          try spend(&checks)
          guard !segment.crowded(by: other, gap: metric.gap) else {
            throw invalid("Population strokes contain repeated or crowded ink")
          }
        }
        try index.insert(segment)
      }
    }
  }

  /// Whole-gene admission for breeding. Returned indices retain the supplied order.
  /// Invalid genes are omitted; exhausting the proof budget returns the safe prefix.
  package static func compatibleIndices(_ paths: [[CGPoint]], aspect: Double, width: Double) -> [Int] {
    guard let metric = try? Metric(aspect: aspect, width: width), (try? checkSize(paths)) != nil else { return [] }
    var index = Index(metric: metric), result: [Int] = [], checks = 0
    for (id, path) in paths.enumerated() {
      guard !Task.isCancelled else { break }
      guard let segments = try? metric.checked(path) else { continue }
      var local = Index(metric: metric)
      do {
        var conflict = false
        for segment in segments {
          for other in try neighbors(segment, global: index, local: local) {
            try spend(&checks)
            if segment.crowded(by: other, gap: metric.gap) { conflict = true; break }
          }
          if conflict { break }
          try local.insert(segment)
        }
        if !conflict {
          guard index.segments.count <= maximumSegments - segments.count else { break }
          for segment in segments { try index.insert(segment) }
          result.append(id)
        }
      } catch { break }
    }
    return result
  }

  /// Precomputed incompatibility graph for a new, individually gated line pool.
  /// Each adjacency list is sorted, symmetric and indexed by the input line ID.
  package static func conflicts(_ paths: [[CGPoint]], aspect: Double, width: Double) throws -> [[Int]] {
    let metric = try Metric(aspect: aspect, width: width)
    try checkSize(paths)
    var index = Index(metric: metric), adjacency = [Set<Int>](repeating: [], count: paths.count)
    var checks = 0
    for (id, path) in paths.enumerated() {
      try Task.checkCancellation()
      let segments = try metric.checked(path)
      var local = Index(metric: metric)
      for segment in segments {
        for other in try local.neighbors(segment) {
          try spend(&checks)
          guard !segment.crowded(by: other, gap: metric.gap) else {
            throw invalid("Population pool line contains repeated or crowded ink")
          }
        }
        for neighbor in index.neighborIDs(segment) {
          try spend(&checks)
          if segment.crowded(by: index.segments[neighbor], gap: metric.gap) {
            let otherID = index.owners[neighbor]
            adjacency[id].insert(otherID)
            adjacency[otherID].insert(id)
          }
        }
        try local.insert(segment)
      }
      for segment in segments { try index.insert(segment, owner: id) }
    }
    return adjacency.map { $0.sorted() }
  }

  private struct Metric {
    let fieldWidth: Double
    let width: Double
    var gap: Double { width * 1.5 }
    // One percent of the declared field-space pen width; unrelated to GRBL.
    var micro: Double { width * 0.01 }
    let cell: Double
    init(aspect: Double, width: Double) throws {
      let field = 100 * aspect
      guard aspect.isFinite, aspect > 0, field.isFinite, field > 0,
        width.isFinite, width > 0, (width * 1.5).isFinite, width * 0.01 > 0 else {
        throw invalid("Invalid population field or pen width")
      }
      fieldWidth = field; self.width = width
      cell = max(width * 1.5, max(field, 100) / 256)
    }
    func field(_ point: CGPoint) throws -> CGPoint {
      guard point.x.isFinite, point.y.isFinite, (0...1).contains(point.x), (0...1).contains(point.y) else {
        throw invalid("Population point outside normalized field")
      }
      return CGPoint(x: point.x * fieldWidth, y: point.y * 100)
    }
    func normalized(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x / fieldWidth, y: point.y / 100) }
    func clean(_ path: [CGPoint]) throws -> [CGPoint] {
      var points: [CGPoint] = []
      for point in path {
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
    func checked(_ path: [CGPoint]) throws -> [Segment] {
      guard path.count >= 2 else { throw invalid("Population stroke needs two distinct points") }
      let points = try path.map(field)
      let strokeLength = length(points)
      guard strokeLength.isFinite, strokeLength >= width else { throw invalid("Population stroke shorter than pen width or nonfinite") }
      let segments = zip(points, points.dropFirst()).map(Segment.init)
      guard segments.allSatisfy({ $0.length >= micro }) else { throw invalid("Population stroke contains redundant microsegments") }
      return segments
    }
  }

  private struct Segment {
    let a: CGPoint
    let b: CGPoint
    let length: Double
    var ux: Double { (b.x - a.x) / length }
    var uy: Double { (b.y - a.y) / length }
    init(_ a: CGPoint, _ b: CGPoint) { self.a = a; self.b = b; length = distance(a, b) }
    func point(_ t: Double) -> CGPoint {
      if t == 0 { return a }; if t == 1 { return b }
      return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }
    func projection(_ p: CGPoint) -> (Double, Double) {
      ((p.x - a.x) * ux + (p.y - a.y) * uy, -(p.x - a.x) * uy + (p.y - a.y) * ux)
    }
    func collinearOverlap(_ other: Self) -> ClosedRange<Double>? {
      let (ax, ay) = projection(other.a), (bx, by) = projection(other.b)
      let tolerance = 1e-10 * max(1, length, other.length)
      guard max(abs(ay), abs(by)) <= tolerance else { return nil }
      let lo = max(0, min(ax, bx) / length), hi = min(1, max(ax, bx) / length)
      return hi > lo ? lo...hi : nil
    }
    // Same finite-segment analytic policy as DrawingMaterialFeasibility.Segment:
    // within 15 degrees, overlapping longitudinal extent, actual crossings excluded.
    func crowded(by other: Self, gap: Double) -> Bool {
      guard abs(ux * other.ux + uy * other.uy) >= cos(.pi / 12) else { return false }
      let (ax, ay) = projection(other.a), (bx, by) = projection(other.b)
      let tolerance = 1e-10 * max(1, length, other.length)
      guard min(length, max(ax, bx)) - max(0, min(ax, bx)) > tolerance else { return false }
      if (ay <= 0 && by >= 0 || by <= 0 && ay >= 0), ay != by,
        max(abs(ay), abs(by)) > tolerance {
        let x = ax + (-ay / (by - ay)) * (bx - ax)
        if x >= 0 && x <= length { return false }
      }
      let separation = min(pointDistance(other.a), pointDistance(other.b), other.pointDistance(a), other.pointDistance(b))
      return separation < gap
    }
    func pointDistance(_ p: CGPoint) -> Double {
      let (x, y) = projection(p)
      return hypot(x - min(length, max(0, x)), y)
    }
  }

  private struct Cell: Hashable { let x: Int; let y: Int }
  private struct Index {
    let metric: Metric
    var segments: [Segment] = []
    var owners: [Int] = []
    var cells: [Cell: [Int]] = [:]
    var entryCount = 0
    init(metric: Metric) { self.metric = metric }
    // Grid traversal visits O(length/cell) cells, never a diagonal's bounding area.
    func keys(_ segment: Segment) -> [Cell] {
      let steps = max(1, Int(ceil(max(abs(segment.b.x - segment.a.x), abs(segment.b.y - segment.a.y)) / metric.cell)))
      var keys: [Cell] = [], seen = Set<Cell>()
      for i in 0...steps {
        let p = segment.point(Double(i) / Double(steps))
        let x = Int(floor(p.x / metric.cell)), y = Int(floor(p.y / metric.cell))
        for dy in -1...1 { for dx in -1...1 {
          let key = Cell(x: x + dx, y: y + dy)
          if seen.insert(key).inserted { keys.append(key) }
        } }
      }
      return keys
    }
    mutating func insert(_ segment: Segment, owner: Int = -1) throws {
      guard segments.count < maximumSegments else { throw invalid("Population geometry segment budget") }
      let occupied = keys(segment)
      guard entryCount <= 2_000_000 - occupied.count else { throw invalid("Population geometry spatial budget") }
      let id = segments.count; segments.append(segment); owners.append(owner)
      entryCount += occupied.count
      for key in occupied { cells[key, default: []].append(id) }
    }
    func neighborIDs(_ segment: Segment) -> [Int] {
      var ids = Set<Int>()
      for key in keys(segment) { for id in cells[key] ?? [] { ids.insert(id) } }
      return ids.sorted()
    }
    func neighbors(_ segment: Segment) throws -> [Segment] {
      neighborIDs(segment).map { segments[$0] }
    }
  }
  private static func neighbors(_ segment: Segment, global: Index, local: Index) throws -> [Segment] {
    try global.neighbors(segment) + local.neighbors(segment)
  }
  private static func spend(_ count: inout Int) throws {
    guard count < maximumPairChecks else { throw invalid("Population geometry comparison budget") }
    count += 1
    if count.isMultiple(of: 1024) { try Task.checkCancellation() }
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
  private static func length(_ points: [CGPoint]) -> Double { zip(points, points.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) } }
  private static func invalid(_ message: String) -> PlotterModelError { .invalidValue(message) }
}
