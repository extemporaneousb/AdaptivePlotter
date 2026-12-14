import Foundation
import PortraitArtists
import PortraitCore

package enum PopulationVote: String, Codable, Sendable {
  case parent, reject, clear, preferFirst, preferSecond, both, neither, skip, save

  package var targetCount: Int {
    switch self {
    case .parent, .reject, .clear, .save: 1
    case .preferFirst, .preferSecond, .both, .neither, .skip: 2
    }
  }
}

package struct PopulationDecision: Codable, Equatable, Sendable {
  package let id: UUID
  package let date: Date
  package let vote: PopulationVote
  /// Single member for direct labels, ordered presentation for comparisons.
  package let targets: [UUID]
  package let drawing: DrawingRef?
  // Undo kill cancels just the rejection. Older clear events still mean
  // "clear feedback" and supersede every older opinion about the drawing.
  private(set) var undoKill: Bool?

  package init(_ vote: PopulationVote, _ targets: [UUID], drawing: DrawingRef? = nil,
    id: UUID = UUID(), date: Date = Date(), undoKill: Bool = false) {
    self.id = id
    self.date = date
    self.vote = vote
    self.targets = targets
    self.drawing = drawing
    self.undoKill = undoKill ? true : nil
  }

  func validate(offered: Set<UUID>) throws {
    let expected = vote.targetCount
    guard targets.count == expected, Set(targets).count == expected, Set(targets).isSubset(of: offered),
      undoKill != true || vote == .clear, (vote == .save) == (drawing != nil) else { throw PopulationError.invalidHistory }
  }
}

package struct PopulationReview: Codable, Sendable {
  package let round: UUID
  package let offered: [UUID]
  private let features: [[String: Double]]
  package private(set) var events: [PopulationDecision] = []
  // Only store extra feature vectors actually shown in sampled comparisons.
  private var sampled: [String: [String: Double]]?
  private var inheritedKills: [UUID]?
  private var retained: [PopulationDecision]?

  package init(round: UUID, members: [PopulationMember]) {
    self.round = round
    offered = members.map(\.id)
    features = members.map { $0.metrics.features }
  }

  package init(round: UUID, search: PopulationSearch, previous: PopulationReview?) {
    self.init(round: round, members: search.members)
    guard let previous else { return }
    let ids = Set(search.population.map(\.id))
    inheritedKills = previous.labels.compactMap { $0.value == .reject && ids.contains($0.key) ? $0.key : nil }
      .sorted { $0.uuidString < $1.uuidString }
    retained = previous.saves.filter { ids.contains($0.targets[0]) }
  }

  var saves: [PopulationDecision] { (retained ?? []) + events.filter { $0.vote == .save } }
  package func savedDrawing(for id: UUID) -> DrawingRef? { saves.first { $0.targets == [id] }?.drawing }
  private var observed: [UUID: [String: Double]] {
    var result = Dictionary(zip(offered, features), uniquingKeysWith: { first, _ in first })
    for (key, values) in sampled ?? [:] {
      if let id = UUID(uuidString: key) { result[id] = values }
    }
    return result
  }

  mutating func apply(_ event: PopulationDecision, in search: PopulationSearch) throws {
    var next = self
    let available = search.reviewable
    for id in event.targets where !offered.contains(id) {
      guard let member = available.first(where: { $0.id == id }) else { throw PopulationError.invalidHistory }
      if next.sampled == nil { next.sampled = [:] }
      next.sampled?[id.uuidString] = member.metrics.features
    }
    try next.apply(event)
    self = next
  }

  package mutating func apply(_ event: PopulationDecision) throws {
    guard !events.contains(where: { $0.id == event.id }) else { throw PopulationError.invalidHistory }
    try event.validate(offered: Set(observed.keys))
    events.append(event)
  }

  func validate() throws {
    let ids = Set(offered)
    guard ids.count == offered.count, (2...PopulationStudy.panelSize).contains(offered.count), features.count == offered.count,
      Set(events.map(\.id)).count == events.count else {
      throw PopulationError.invalidHistory
    }
    let all = observed
    guard all.count == ids.count + (sampled?.count ?? 0),
      all.values.allSatisfy({ !$0.isEmpty && $0.values.allSatisfy { (0...1.000001).contains($0) } }) else {
      throw PopulationError.invalidHistory
    }
    let valid = Set(all.keys)
    for event in events { try event.validate(offered: valid) }
    guard (retained ?? []).allSatisfy({ $0.vote == .save && $0.targets.count == 1 && $0.drawing != nil }) else {
      throw PopulationError.invalidHistory
    }
  }

  func validate(in search: PopulationSearch) throws {
    try validate()
    var known = [UUID: PopulationMember]()
    for member in search.reviewable {
      if let other = known.updateValue(member, forKey: member.id), other != member {
        throw PopulationError.invalidHistory
      }
    }
    guard offered == search.members.map(\.id),
      observed.allSatisfy({ known[$0.key]?.metrics.features == $0.value }),
      (inheritedKills ?? []).allSatisfy({ known[$0] != nil }),
      saves.allSatisfy({ known[$0.targets[0]] != nil }) else { throw PopulationError.invalidHistory }
  }

  /// A correction supersedes earlier labels. A relative win supplies only
  /// one comparison, never an absolute negative label for the other drawing.
  package func observations() throws -> [PortraitPreference.Observation] {
    try validate()
    return Self.observations(events: events, x: observed)
  }

  static func observations(from reviews: [PopulationReview]) throws -> [PortraitPreference.Observation] {
    var x = [UUID: [String: Double]](), events = [PopulationDecision]()
    for review in reviews where !review.events.isEmpty {
      try review.validate()
      try x.merge(review.observed) { old, new in
        guard old == new else { throw PopulationError.invalidHistory }
        return old
      }
      events += review.events
    }
    guard Set(events.map(\.id)).count == events.count else { throw PopulationError.invalidHistory }
    return observations(events: events.sorted { $0.date < $1.date }, x: x)
  }

  private static func observations(events: [PopulationDecision], x: [UUID: [String: Double]]) -> [PortraitPreference.Observation] {
    effectiveVotes(events).map { vote in
      switch vote {
      case .positive(let id): .init(positive: x[id]!)
      case .negative(let id): .init(negative: x[id]!)
      case .preference(let winner, let loser): .init(positive: x[winner]!, negative: x[loser]!)
      }
    }
  }

  private enum EffectiveVote {
    case positive(UUID), negative(UUID), preference(UUID, UUID)
  }

  /// Training and structural resets must honor exactly the same corrections.
  private static func effectiveVotes(_ events: [PopulationDecision]) -> [EffectiveVote] {
    // Correct a relation by pair, independent of side order. A second
    // comparison against a different opponent is additional evidence.
    var rows = [EffectiveVote]()
    var direct = [UUID: PopulationVote](), seen = Set<Set<UUID>>(), relabeled = Set<UUID>()
    var undo = Set<UUID>()
    for event in events.reversed() {
      let ids = event.targets
      switch event.vote {
      case .skip, .save: continue
      case .parent, .reject, .clear:
        let id = ids[0]
        if event.undoKill == true { undo.insert(id); continue }
        if event.vote == .reject && undo.remove(id) != nil { continue }
        guard direct[id] == nil, !relabeled.contains(id) else { continue }
        direct[id] = event.vote
        if event.vote == .parent { rows.append(.positive(id)) }
        if event.vote == .reject { rows.append(.negative(id)) }
      case .both, .neither, .preferFirst, .preferSecond:
        guard seen.insert(Set(ids)).inserted else { continue }
        if event.vote == .both || event.vote == .neither {
          for id in ids where direct[id] == nil && !relabeled.contains(id) {
            if event.vote == .neither && undo.remove(id) != nil { continue }
            let positive = event.vote == .both
            direct[id] = positive ? .parent : .reject
            rows.append(positive ? .positive(id) : .negative(id))
          }
        } else {
          let winner = event.vote == .preferFirst ? 0 : 1
          let positive = ids[winner], negative = ids[1 - winner]
          guard direct[positive] == nil || direct[positive] == .parent,
            direct[negative] == nil || direct[negative] == .reject else { continue }
          relabeled.formUnion(ids)
          rows.append(.preference(positive, negative))
        }
      }
    }
    return rows
  }

  /// Current explicit feedback. Clearing or revising a vote never erases
  /// its provenance. No inference is made from browsing or a missing label.
  package var labels: [UUID: PopulationVote] {
    var result = [UUID: PopulationVote]()
    for id in inheritedKills ?? [] { result[id] = .reject }
    for event in events {
      switch event.vote {
      case .parent, .reject:
        result[event.targets[0]] = event.vote
      case .clear:
        result[event.targets[0]] = nil
      case .preferFirst, .preferSecond, .both, .neither:
        let pair = event.targets
        if event.vote == .neither {
          for id in pair { result[id] = .reject }
          continue
        }
        if result[pair[0]] != .reject { result[pair[0]] = event.vote == .preferSecond ? nil : .parent }
        if result[pair[1]] != .reject { result[pair[1]] = event.vote == .preferFirst ? nil : .parent }
      case .skip, .save: break
      }
    }
    return result
  }

  /// A bulk confirmation may only add fresh evidence. A comparison loser
  /// can still be on screen with no direct label. Marking it positive would
  /// silently supersede the explicit preference.
  package var judged: Set<UUID> {
    var result = Set(labels.keys)
    for vote in Self.effectiveVotes(events) {
      if case let .preference(winner, loser) = vote { result.formUnion([winner, loser]) }
    }
    return result
  }

  package var killed: Set<UUID> { Set(labels.compactMap { $0.value == .reject ? $0.key : nil }) }

  /// At most one vote toward a lower structural baseline per human-reviewed
  /// turn. Require a material difference, and reset on conflicting evidence.
  package func sparseChoices(in search: PopulationSearch) -> Int {
    let previous = search.lineage?.sparseChoices ?? 0
    guard events.contains(where: { $0.vote != .save && $0.vote != .skip }) else { return previous }
    // The ranker's normalized lift feature saturates at 4,000. Baseline changes
    // use the exact marks, including large drawings and exact 10% boundaries.
    let counts = Dictionary(search.reviewable.map {
      ($0.id, $0.lines.count)
    }, uniquingKeysWith: { first, _ in first })
    var lighter = false
    for case let .preference(winner, loser) in Self.effectiveVotes(events) {
      guard let win = counts[winner], let loss = counts[loser] else { continue }
      if win >= loss { return 0 }
      if win * 10 <= loss * 9 { lighter = true }
    }
    let dead = killed
    let fresh = Set(events.filter { $0.vote == .reject }.flatMap(\.targets)).intersection(dead)
    if fresh.count >= 2 {
      let live = search.population.filter { !dead.contains($0.id) }
      if let maximum = live.map({ $0.lines.count }).max(),
        let minimum = search.population.filter({ fresh.contains($0.id) }).map({ $0.lines.count }).min() {
        if maximum * 10 > minimum * 9 { return 0 }
        lighter = true
      }
    }
    return lighter ? previous + 1 : previous
  }
}
