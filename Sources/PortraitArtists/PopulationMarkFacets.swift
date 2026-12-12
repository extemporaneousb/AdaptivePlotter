import Foundation

extension PopulationMarkField {
  /// A coarse triangular mesh of sampled tone. Cut two planes through it
  /// and join by mesh-edge identity. These angular shadow boundaries come
  /// directly from tone, independently of the Flow ridge tracker.
  func facets() throws -> [PopulationMark] {
    let pitch = max(1.4, scale * 5.8)
    let cols = max(1, Int(Double(width - 1) / pitch))
    let rows = max(1, Int(Double(height - 1) / pitch))
    var vertices: [CGPoint] = [], values: [Double] = []
    for y in 0...rows {
      try Task.checkCancellation()
      for x in 0...cols {
        let p = CGPoint(x: Double(x * (width - 1)) / Double(cols),
          y: Double(y * (height - 1)) / Double(rows))
        vertices.append(p)
        let r = 0.3 * pitch
        let neighborhood = sample(tone, CGPoint(x: p.x + r, y: p.y))
          + sample(tone, CGPoint(x: p.x - r, y: p.y))
          + sample(tone, CGPoint(x: p.x, y: p.y + r))
          + sample(tone, CGPoint(x: p.x, y: p.y - r))
        values.append((neighborhood + 2 * sample(tone, p)) / 6)
      }
    }
    var drafts: [PopulationMarkDraft] = []
    for level in [0.32, 0.62] {
      var graph = PopulationFacetGraph(vertices: vertices, values: values, level: level)
      for row in 0..<rows {
        try Task.checkCancellation()
        for col in 0..<cols {
          let a = row * (cols + 1) + col, b = a + 1
          let d = a + cols + 1, c = d + 1
          // Put the diagonal along the more homogeneous part of the cell.
          if abs(values[a] - values[c]) < abs(values[b] - values[d]) {
            graph.cut(a, b, c)
            graph.cut(c, d, a)
          } else {
            graph.cut(a, b, d)
            graph.cut(b, c, d)
          }
        }
      }
      for path in graph.paths() where path.count > 1 {
        try Task.checkCancellation()
        var length = 0.0, features = 0, skin = 0
        for i in path.indices.dropFirst() {
          length += hypot(path[i].x - path[i - 1].x, path[i].y - path[i - 1].y)
          switch region(path[i]) {
          case .features: features += 1
          case .face: skin += 1
          case .surround: break
          }
        }
        let label: PopulationRegion = features * 4 >= path.count ? .features
          : (features + skin) * 2 >= path.count ? .face : .surround
        guard length >= pitch * (label == .features ? 1.3 : 3.1) else { continue }
        let salience = min(1, sqrt(length / (pitch * 16))) * (level == 0.62 ? 1 : 0.83)
        drafts.append(.init(path: path, region: label, salience: salience,
          priority: salience * (label == .features ? 1.4 : 1)))
      }
    }
    return try finish(drafts, limit: PopulationArtist.facets.limit)
  }
}

private struct PopulationFacetGraph {
  let vertices: [CGPoint]
  let values: [Double]
  let level: Double
  var crossings: [Int: CGPoint] = [:]
  var neighbors: [Int: [Int]] = [:]

  mutating func cut(_ a: Int, _ b: Int, _ c: Int) {
    let i = values[a] >= level, j = values[b] >= level, k = values[c] >= level
    guard i != j || j != k else { return }
    let isolated = i == j ? c : j == k ? a : b
    let first = crossing(isolated, isolated == a ? b : a)
    let second = crossing(isolated, isolated == c ? b : c)
    neighbors[first, default: []].append(second)
    neighbors[second, default: []].append(first)
  }

  private mutating func crossing(_ a: Int, _ b: Int) -> Int {
    let id = min(a, b) * vertices.count + max(a, b)
    if crossings[id] == nil {
      let t = (level - values[a]) / (values[b] - values[a])
      let p = vertices[a], q = vertices[b]
      crossings[id] = CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)
    }
    return id
  }

  func paths() -> [[CGPoint]] {
    let keys = neighbors.keys.sorted()
    let ends = keys.filter { neighbors[$0]?.count == 1 }
    var visited: Set<Int> = [], result: [[CGPoint]] = []
    for start in ends + keys where !visited.contains(start) {
      var path: [CGPoint] = []
      var current = start, previous: Int?
      while let p = crossings[current] {
        if p != path.last { path.append(p) }
        guard visited.insert(current).inserted,
          let next = neighbors[current]?.first(where: { $0 != previous }) else { break }
        previous = current
        current = next
      }
      result.append(path)
    }
    return result
  }
}
