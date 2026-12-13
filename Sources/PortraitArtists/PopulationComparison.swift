import Foundation

/// Chooses questions for explicit human judgments. Showing a question is not
/// itself an observation and this selector never updates learned weights.
package enum PopulationComparison {
  package static func matched(_ a: PopulationMember, _ b: PopulationMember) -> Bool {
    let lower = min(a.lines.count, b.lines.count), upper = max(a.lines.count, b.lines.count)
    return a.metrics.family == b.metrics.family && upper * 10 <= lower * 11
  }

  private struct Pair: Hashable {
    let a, b: Int
    init(_ x: Int, _ y: Int) { a = min(x, y); b = max(x, y) }
  }

  package static func pair(from candidates: [PopulationMember], excluding seen: Set<Set<UUID>>,
    preference: PortraitPreference?, seed: UInt64, seekMatch: Bool = false) -> [PopulationMember] {
    var members = [PopulationMember](), representative = [[Int]: Int](), occurrence = [UUID: Int]()
    for member in candidates where !member.lines.isEmpty && occurrence[member.id] == nil {
      if let existing = representative[member.lines] { occurrence[member.id] = existing }
      else {
        representative[member.lines] = members.count
        occurrence[member.id] = members.count
        members.append(member)
      }
    }
    let n = members.count
    guard n > 1 else { return [] }
    // Different occurrence IDs of identical ink must not recycle the same
    // comparison. Resolve all currently known aliases before counting usage.
    var used = Set<Pair>(), degree = [Int](repeating: 0, count: n)
    for ids in seen where ids.count == 2 {
      let live = ids.compactMap { occurrence[$0] }
      if live.count == 2, live[0] != live[1] {
        let pair = Pair(live[0], live[1])
        if used.insert(pair).inserted { degree[pair.a] += 1; degree[pair.b] += 1 }
      }
    }
    guard degree.contains(where: { $0 < n - 1 }) else { return [] }
    var random = PopulationRandom(state: seed)
    let explore = random.pick(5) == 0
    let model = preference.flatMap { $0.isTrained ? $0 : nil }
    let features = members.map { $0.metrics.features }
    let scores = features.map { vector -> Double in
      let score = model?.utility(features: vector) ?? 0
      return score.isFinite ? score : 0
    }
    let ordered = model == nil || explore ? [] : members.indices.sorted {
      scores[$0] == scores[$1] ? $0 < $1 : scores[$0] < scores[$1]
    }
    var questions = [Pair](), sampled = Set<Pair>()
    for attempt in 0..<192 {
      let a: Int, b: Int
      if !ordered.isEmpty, attempt % 3 == 0 {
        let position = random.pick(n)
        a = ordered[position]
        let distance = 1 + random.pick(min(16, n - 1))
        let neighbor = (position + (random.pick(2) == 0 ? distance : -distance) + n) % n
        b = ordered[neighbor]
      } else {
        a = random.pick(n)
        let offset = random.pick(n - 1)
        b = offset >= a ? offset + 1 : offset
      }
      let pair = Pair(a, b)
      if !used.contains(pair), sampled.insert(pair).inserted { questions.append(pair) }
    }
    if seekMatch {
      // Broad contrasts alone can teach the model to separate style families
      // while telling it very little about small changes within a family.
      var similar = questions.filter { matched(members[$0.a], members[$0.b]) }
      if similar.isEmpty {
        // Neighbors in count order find rare same-family pairs without
        // constructing the full cross-product of a growing population.
        let ordered = members.indices.sorted { i, j in
          let a = members[i], b = members[j]
          if a.metrics.family != b.metrics.family { return a.metrics.family.rawValue < b.metrics.family.rawValue }
          if a.lines.count != b.lines.count { return a.lines.count < b.lines.count }
          return i < j
        }
        let start = random.pick(n)
        for offset in 0..<n where similar.count < 48 {
          let position = (start + offset) % n
          // Skip *all* already answered neighbors. A fixed-width window
          // misses the last unseen contrast in a heavily reviewed family.
          // Each scan spends at most one miss, previously seen pairs and
          // the remaining sample budget, so this is O(n + seen.count).
          for candidate in (position + 1)..<n {
            let pair = Pair(ordered[position], ordered[candidate])
            guard matched(members[pair.a], members[pair.b]) else { break }
            if !used.contains(pair) {
              similar.append(pair)
              if similar.count == 48 { break }
            }
          }
        }
      }
      if !similar.isEmpty { questions = similar }
    }
    if questions.isEmpty {
      // An unseen pair can be rare near exhaustion. Degrees identify a member
      // with an available partner, avoiding enumeration of every roster pair.
      let start = random.pick(n)
      for offset in 0..<n {
        let a = (start + offset) % n
        guard degree[a] < n - 1 else { continue }
        let partnerStart = random.pick(n)
        for step in 0..<n {
          let b = (partnerStart + step) % n
          let pair = Pair(a, b)
          if a != b, !used.contains(pair) { questions.append(pair); break }
        }
        break
      }
    }
    func value(_ pair: Pair) -> Double {
      let a = features[pair.a], b = features[pair.b]
      let keys = Set(a.keys).union(b.keys)
      let distance = sqrt(keys.sorted().reduce(0.0) { result, key in
        let delta = a[key, default: 0] - b[key, default: 0]
        return result + delta * delta
      })
      let contrast = min(2, distance)
      // For Bradley–Terry, p(1-p) is largest when learned utilities are close.
      let gap = min(40, abs(scores[pair.a] - scores[pair.b]))
      let p = 1 / (1 + exp(-gap))
      let uncertainty = model != nil ? 4 * p * (1 - p) : 1
      let information = explore ? contrast : uncertainty * (0.05 + contrast)
      return information / sqrt(1 + Double(degree[pair.a] + degree[pair.b]))
    }
    guard var best = questions.first else { return [] }
    var bestValue = value(best)
    for question in questions.dropFirst() {
      let score = value(question)
      if score > bestValue { best = question; bestValue = score }
    }
    let result = [members[best.a], members[best.b]]
    return random.pick(2) == 0 ? result : Array(result.reversed())
  }
}
