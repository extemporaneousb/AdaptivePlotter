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
  // Older births preserved only killed IDs. A new birth can identify exactly
  // which parent action the operator intends to undo, even several turns later.
  private var inheritedRejections: [String: UUID]?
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
    var sources = [String: UUID]()
    for id in inheritedKills ?? [] { sources[id.uuidString] = previous.rejectionSource(for: id) }
    if !sources.isEmpty { inheritedRejections = sources }
    retained = previous.saves.filter { ids.contains($0.targets[0]) }
  }

  /// Only used to check a child's inherited roster from a verified ledger
  /// prefix. Sampled features are unnecessary and this copy is never encoded.
  func projectForBirth(_ additions: [PopulationDecision]) -> PopulationReview {
    var projected = self
    projected.events += additions
    return projected
  }

  func matchesInheritance(_ expected: PopulationReview) -> Bool {
    (inheritedKills ?? []) == (expected.inheritedKills ?? [])
      && (inheritedRejections ?? [:]) == (expected.inheritedRejections ?? [:])
      && (retained ?? []) == (expected.retained ?? [])
  }

  package func rejectionSource(for id: UUID) -> UUID? {
    for event in events.reversed() where event.targets.contains(id) {
      switch event.vote {
      case .reject, .neither: return event.id
      case .clear, .parent: return nil
      case .both, .preferFirst, .preferSecond, .skip, .save: continue
      }
    }
    return inheritedRejections?[id.uuidString]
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
    let inherited = Set((inheritedKills ?? []).map(\.uuidString))
    guard inheritedRejections?.keys.allSatisfy(inherited.contains) ?? true,
      offered == search.members.map(\.id),
      observed.allSatisfy({ known[$0.key]?.metrics.features == $0.value }),
      (inheritedKills ?? []).allSatisfy({ known[$0] != nil }),
      saves.allSatisfy({ known[$0.targets[0]] != nil }) else { throw PopulationError.invalidHistory }
  }

  // The frozen legacy prefix and the verified ledger projection use one
  // ordered reducer. Dates are display facts, never a commit order.
  private var roster: (labels: [UUID: PopulationVote], judged: Set<UUID>, preferences: [(winner: UUID, loser: UUID)]) {
    StudioDecisionStore.roster(events, inheritedKills: inheritedKills ?? [])
  }

  package var labels: [UUID: PopulationVote] { roster.labels }
  package var judged: Set<UUID> { roster.judged }
  package var killed: Set<UUID> { Set(labels.compactMap { $0.value == .reject ? $0.key : nil }) }
  package var preferences: [(winner: UUID, loser: UUID)] { roster.preferences }
}
