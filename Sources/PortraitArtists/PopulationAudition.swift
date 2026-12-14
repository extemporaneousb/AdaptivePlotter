import Foundation

extension PopulationMarkField {
  /// Four interleaved passes encode tone by line spacing. All curves use
  /// the same warp so neighboring tracks cannot cut across one another.
  func sweptInk(limit: Int) throws -> [PopulationMark] {
    guard width > 2, height > 2 else { return [] }
    let levels = raster.luminance.sorted()
    let black = levels[levels.count / 10], white = levels[levels.count * 9 / 10]
    guard white - black > 0.04 else { return [] }
    let step = max(1.2, Double(height) * 0.009)
    let h = Double(height - 1), w = Double(width - 1)
    let thresholds = [0.78, 0.20, 0.52, 0.34]
    let extra = Int(ceil((0.25 * w + 0.1 * h) / step)) + 2
    var paths = [[CGPoint]]()
    for track in -extra...(Int(ceil(h / step)) + extra) {
      try Task.checkCancellation()
      let threshold = black + thresholds[track & 3] * (white - black)
      var run = [CGPoint]()
      func finishRun() throws {
        if run.count >= 3 {
          paths.append(try PortraitVectorizer.simplify(run, tolerance: max(0.12, scale * 0.25)))
        }
        run.removeAll(keepingCapacity: true)
      }
      for x in 0..<width {
        let u = Double(x) / w
        let y = Double(track) * step - 0.25 * (Double(x) - w / 2) + 0.068 * h * sin(u * 5.6)
        let point = CGPoint(x: Double(x), y: y)
        if y >= 0 && y <= h && sample(raster.luminance, point) <= threshold { run.append(point) }
        else if !run.isEmpty { try finishRun() }
      }
      try finishRun()
    }
    return try finish(describe(paths, tonal: true), limit: limit)
  }
}

extension PortraitEvolution {
  /// A style trial costs one shared bank. Vary admission within each region
  /// and treatment instead of optimizing every starting card with the old fit.
  mutating func audition() throws -> PopulationSearch {
    let groups = Dictionary(grouping: index.lines.indices) { index.lines[$0].artist }
    let flow = groups[.flow] ?? []
    let skeleton = flow.filter {
      let mark = index.lines[$0].mark
      return mark.rank < (mark.region == .features ? 0.9 : 0.16)
    }
    let opening: [PopulationArtist] = [.flow, .planes, .sweep, .smooth, .sketch, .tone]
    var others = PopulationArtist.sources(for: .audition).filter { !opening.contains($0) }
    random.shuffle(&others)
    let artists = (opening + others).filter { groups[$0] != nil }
    var candidates = [PopulationMember](), seen = Set<[Int]>()
    let levels = ["Light", "Natural", "Rich"]
    for pass in 0..<3 {
      for (i, artist) in artists.enumerated() {
        try Task.checkCancellation()
        let level = (i + 1 + pass) % levels.count
        let amount = [0.21, 0.50, 0.91][level] * random.value(0.84, 1.08)
        let marks = (groups[artist] ?? []).filter { id in
          let mark = index.lines[id].mark
          let threshold = mark.region == .features ? 0.58 + 0.45 * amount : amount
          return mark.rank < threshold
        }
        let supplement: [Int]
        if artist == .sweep || artist == .tone { supplement = skeleton }
        else if artist.sourceFamily == .flow, artist != .flow { supplement = flow.filter { index.lines[$0].mark.rank < 0.2 } }
        else { supplement = [] }
        let ids = index.compatible(artist == .sweep || artist == .tone ? supplement + marks : marks + supplement)
        guard ids.count >= 3, ids.contains(where: { index.lines[$0].artist == artist }),
          seen.insert(ids).inserted else { continue }
        let candidate = PopulationMember(id: UUID(), name: artist.title + " · " + levels[level],
          lines: ids, parents: [], metrics: index.evaluate(ids))
        _ = try index.checkedPaths(for: candidate)
        candidates.append(candidate)
      }
    }
    guard candidates.count >= 2 else { throw PopulationError.noLines }
    let size = PopulationStudy.panelSize
    var search = PopulationSearch(seed: seed, study: .audition, steps: [Array(candidates.prefix(size))])
    search.additionalFounders = Array(candidates.dropFirst(size))
    return search
  }
}

extension PopulationMember {
  /// Two artists can assign disjoint IDs to nearly identical outlines.
  /// Compare the distribution and total length of ink as well. The existing
  /// 6×6 map keeps this independent of the raster and the size of the bank.
  package func visualDistance(to other: Self) -> Double {
    let a = metrics, b = other.metrics
    var shared = 0.0, union = 0.0
    for i in 0..<36 {
      let key = "ink.\(i)"
      let x = a.shares[key, default: 0], y = b.shares[key, default: 0]
      shared += min(x, y)
      union += max(x, y)
    }
    let exact = inkDistance(to: other)
    guard union > 0 else { return exact }
    let amount = abs(a.ink - b.ink) / max(0.001, a.ink, b.ink)
    return 0.5 * (1 - shared / union) + 0.3 * amount + 0.2 * exact
  }

  /// Jaccard distance on sorted stroke IDs from a single frozen line pool.
  package func inkDistance(to other: Self) -> Double {
    var i = 0, j = 0, shared = 0
    while i < lines.count && j < other.lines.count {
      let a = lines[i], b = other.lines[j]
      if a == b { shared += 1 }
      if a <= b { i += 1 }
      if b <= a { j += 1 }
    }
    let union = lines.count + other.lines.count - shared
    return union > 0 ? 1 - Double(shared) / Double(union) : 0
  }
}
