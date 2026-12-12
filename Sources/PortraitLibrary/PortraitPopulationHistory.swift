import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore

package struct PopulationSummary: Identifiable, Codable, Equatable, Sendable {
  package let id: UUID
  package let photo: PhotoRef
  package let title: String
  package let previous: UUID?
  package let createdAt: Date
  package let options: PortraitAnalysisOptions
  package let root: UUID
  package let depth: Int
  package let memberCount: Int?
  // Absent in older records. A clock-selected parent never creates a vote.
  package let breeders: [UUID]?
  package let automatic: Bool?
  package let selectionModel: String?

  package init(id: UUID, photo: PhotoRef, title: String, previous: UUID?, createdAt: Date,
    options: PortraitAnalysisOptions = .init(), depth: Int = 0, root: UUID? = nil,
    memberCount: Int? = nil, breeders: [UUID]? = nil, automatic: Bool? = nil, selectionModel: String? = nil) {
    self.id = id
    self.photo = photo
    self.title = title
    self.previous = previous
    self.createdAt = createdAt
    self.options = options
    self.depth = depth
    self.memberCount = memberCount
    self.breeders = breeders
    self.automatic = automatic
    self.selectionModel = selectionModel
    self.root = root ?? id
  }
}

package enum PopulationVote: String, Codable, Sendable {
  case parent, reject, clear, preferFirst, preferSecond, both, neither, skip, save
}

package struct PopulationDecision: Codable, Equatable, Sendable {
  package let id: UUID
  package let date: Date
  package let vote: PopulationVote
  /// Single member for direct labels, ordered presentation for comparisons.
  package let targets: [UUID]
  package let drawing: DrawingRef?

  package init(_ vote: PopulationVote, _ targets: [UUID], drawing: DrawingRef? = nil,
    id: UUID = UUID(), date: Date = Date()) {
    self.id = id
    self.date = date
    self.vote = vote
    self.targets = targets
    self.drawing = drawing
  }

  func validate(offered: Set<UUID>) throws {
    let expected: Int
    switch vote {
    case .parent, .reject, .clear, .save: expected = 1
    default: expected = 2
    }
    guard targets.count == expected, Set(targets).count == expected, Set(targets).isSubset(of: offered),
      (vote == .save) == (drawing != nil) else { throw PopulationError.invalidHistory }
  }
}

package struct PopulationReview: Codable, Sendable {
  package let round: UUID
  package let offered: [UUID]
  let features: [[String: Double]]
  package private(set) var events: [PopulationDecision] = []

  package init(round: UUID, members: [PopulationMember]) {
    self.round = round
    offered = members.map(\.id)
    features = members.map { $0.metrics.features }
  }

  package mutating func apply(_ event: PopulationDecision) throws {
    try event.validate(offered: Set(offered))
    events.append(event)
  }

  func validate() throws {
    let ids = Set(offered)
    guard ids.count == offered.count, (2...6).contains(offered.count), features.count == offered.count,
      features.allSatisfy({ $0.values.allSatisfy { (0...1.000001).contains($0) } }) else {
      throw PopulationError.invalidHistory
    }
    for event in events { try event.validate(offered: ids) }
  }

  /// A correction supersedes earlier labels. A relative win supplies only
  /// one comparison, never an absolute negative label for the other drawing.
  package func observations() throws -> [PortraitPreference.Observation] {
    try validate()
    let x = Dictionary(uniqueKeysWithValues: zip(offered, features))
    // Correct a relation by pair, independent of side order. A second
    // comparison against a different opponent is additional evidence.
    var rows = [PortraitPreference.Observation]()
    var direct = [UUID: PopulationVote](), seen = Set<Set<UUID>>(), relabeled = Set<UUID>()
    for event in events.reversed() {
      let ids = event.targets
      switch event.vote {
      case .skip, .save: continue
      case .parent, .reject, .clear:
        let id = ids[0]
        guard direct[id] == nil, !relabeled.contains(id) else { continue }
        direct[id] = event.vote
        if event.vote == .parent { rows.append(.init(positive: x[id]!)) }
        if event.vote == .reject { rows.append(.init(negative: x[id]!)) }
      case .both, .neither, .preferFirst, .preferSecond:
        guard seen.insert(Set(ids)).inserted else { continue }
        if event.vote == .both || event.vote == .neither {
          for id in ids where direct[id] == nil && !relabeled.contains(id) {
            let positive = event.vote == .both
            direct[id] = positive ? .parent : .reject
            rows.append(positive ? .init(positive: x[id]!) : .init(negative: x[id]!))
          }
        } else {
          relabeled.formUnion(ids)
          let winner = event.vote == .preferFirst ? 0 : 1
          let positive = ids[winner], negative = ids[1 - winner]
          guard direct[positive] == nil || direct[positive] == .parent,
            direct[negative] == nil || direct[negative] == .reject else { continue }
          rows.append(.init(positive: x[positive]!, negative: x[negative]!))
        }
      }
    }
    return rows
  }

  /// Current explicit feedback. Clearing or revising a vote never erases
  /// its provenance. No inference is made from browsing or a missing label.
  package var labels: [UUID: PopulationVote] {
    var result = [UUID: PopulationVote]()
    for event in events {
      switch event.vote {
      case .parent, .reject: result[event.targets[0]] = event.vote
      case .clear: result[event.targets[0]] = nil
      case .preferFirst, .preferSecond, .both, .neither:
        let pair = event.targets
        result[pair[0]] = event.vote == .neither ? .reject : (event.vote == .preferSecond ? nil : .parent)
        result[pair[1]] = event.vote == .neither ? .reject : (event.vote == .preferFirst ? nil : .parent)
      case .skip, .save: break
      }
    }
    return result
  }
}

package struct PopulationRecord: Sendable {
  package let summary: PopulationSummary
  package let pool: PortraitLinePool
  package let index: PopulationIndex
  package let poolDigest: ExchangeDigest
  package let search: PopulationSearch
  package let decisionIDs: [UUID]
  package var review: PopulationReview

  package init(summary: PopulationSummary, pool: PortraitLinePool, index: PopulationIndex,
    poolDigest: ExchangeDigest, search: PopulationSearch, decisionIDs: [UUID], review: PopulationReview) {
    self.summary = summary
    self.pool = pool
    self.index = index
    self.poolDigest = poolDigest
    self.search = search
    self.decisionIDs = decisionIDs
    self.review = review
  }

  package func provenance(_ member: PopulationMember) throws -> Data {
    struct Receipt: Codable {
      let round: PopulationSummary
      let member: PopulationMember
      let pool: ExchangeDigest
      let seed: UInt64
      let study: PopulationStudy
      let machineRounds: Int
    }
    return try DrawingArtifactCoding.encoder().encode(Receipt(round: summary, member: member, pool: poolDigest,
      seed: search.seed, study: search.study, machineRounds: search.steps.count - 1))
  }
}

// Keep the main sidebar query small. The complete analyzed crop, exact line
// geometry and search history are verified objects in the existing Library.
private struct PopulationManifest: Codable {
  let summary: PopulationSummary
  let pool: ExchangeDigest
  let search: ExchangeDigest
  let decisionIDs: [UUID]
}

extension FlowPortfolioStore {
  private static let populationKind = "adaptiveplotter.portrait-population/1"
  private static let reviewKind = "adaptiveplotter.portrait-review/1"

  /// The Library is the sole owner of labels and training exclusions. Training
  /// reads lightweight reviewed features, never the photographs or line pools.
  package func populationPreference() async throws -> PortraitPreference {
    let rows = try await library.records(kind: Self.reviewKind)
    let photos = Array(Set(rows.flatMap(\.photos)))
    let metadata = try await library.photoMetadata(photos)
    var samples = [PortraitPreference.Observation]()
    for row in rows {
      try Task.checkCancellation()
      guard row.photos.count == 1, let photo = row.photos.first else { throw PopulationError.invalidHistory }
      if metadata[photo]?.excluded == true { continue }
      let review = try JSONDecoder().decode(PopulationReview.self, from: row.payload)
      guard row.id == review.round else { throw PopulationError.invalidHistory }
      samples += try review.observations()
    }
    return try PortraitPreference(samples)
  }

  package func populationHistory() async throws -> (summaries: [PopulationSummary], counts: [UUID: Int], unavailable: Int) {
    let rows = try await library.records(kind: Self.populationKind)
    let summaries = rows.compactMap { try? manifest($0).summary }.sorted { $0.createdAt > $1.createdAt }
    var counts = [UUID: Int]()
    for item in summaries {
      if let n = item.memberCount { counts[item.id] = n }
      else if let legacy = try await library.record(.init(kind: Self.reviewKind, id: item.id)),
        let review = try? JSONDecoder().decode(PopulationReview.self, from: legacy.payload),
        review.round == item.id, legacy.photos == [item.photo] {
        counts[item.id] = review.offered.count
      }
    }
    return (summaries, counts, rows.count - summaries.count)
  }

  private func manifest(_ row: DrawingLibraryRecord) throws -> PopulationManifest {
    let m = try JSONDecoder().decode(PopulationManifest.self, from: row.payload)
    guard row.id == m.summary.id, row.photos == [m.summary.photo], row.assets == [m.pool, m.search],
      m.summary.memberCount.map({ (2...6).contains($0) }) ?? true, m.summary.depth >= 0, m.summary.depth < 1_000_000, m.summary.previous != row.id
    else { throw PopulationError.invalidHistory }
    return m
  }

  package static func populationAsset<T: Encodable>(_ value: T) throws -> DrawingLibraryClosureAsset {
    let bytes = try DrawingArtifactCoding.encoder().encode(value)
    guard bytes.count <= 32 * 1_024 * 1_024 else { throw DrawingExchangeError.limit("Population size") }
    let asset = try ExchangeAsset(bytes: bytes, mediaType: "application/octet-stream", encoding: "opaque")
    return .init(descriptor: .init(asset: asset), bytes: bytes)
  }

  package func publishPopulation(_ record: PopulationRecord, newPool: DrawingLibraryClosureAsset?) async throws {
    let summary = record.summary
    let search = try Self.populationAsset(record.search)
    let value = PopulationManifest(summary: summary, pool: record.poolDigest,
      search: search.descriptor.asset.object, decisionIDs: record.decisionIDs)
    let row = DrawingLibraryRecord(kind: Self.populationKind, id: summary.id,
      payload: try DrawingArtifactCoding.encoder().encode(value), photos: [summary.photo], assets: [value.pool, value.search])
    let assets = [search] + (newPool.map { [$0] } ?? [])
    try Task.checkCancellation()
    try await library.commitRecords([row, try reviewRow(record)], assets: assets, intent: .init(id: summary.id))
  }

  private func reviewRow(_ record: PopulationRecord) throws -> DrawingLibraryRecord {
    guard record.review.offered == record.search.members.map(\.id), record.summary.id == record.review.round else {
      throw PopulationError.invalidHistory
    }
    return .init(kind: Self.reviewKind, id: record.summary.id,
      payload: try DrawingArtifactCoding.encoder().encode(record.review),
      drawings: record.review.events.compactMap(\.drawing), photos: [record.summary.photo], assets: [record.poolDigest])
  }

  package func recordDecision(_ event: PopulationDecision, in record: PopulationRecord) async throws -> PopulationReview {
    var next = record
    try next.review.apply(event)
    try await library.commitRecords([try reviewRow(next)], intent: .init(id: event.id))
    return next.review
  }

  package func retainPopulationMember(_ id: UUID, prepared: DrawingLibraryPreparedRetention,
    eventID: UUID, eventDate: Date, in record: PopulationRecord) async throws -> PopulationReview {
    guard prepared.token == id, prepared.drawing.program.id == ProgramID(id),
      prepared.drawing.producer.id == "adaptiveplotter.population",
      let member = record.search.members.first(where: { $0.id == id }),
      prepared.drawing.producer.originalJSON == (try record.provenance(member)) else {
      await library.discardPending(prepared.token)
      throw PopulationError.invalidHistory
    }
    do {
      var next = record
      let event = PopulationDecision(.save, [id], drawing: prepared.reference, id: eventID, date: eventDate)
      try next.review.apply(event)
      _ = try await library.commitRetentions([prepared], records: [try reviewRow(next)], intent: .init(id: event.id))
      return next.review
    } catch {
      await library.discardPending(id)
      throw error
    }
  }

  package func population(_ summary: PopulationSummary) async throws -> PopulationRecord {
    guard let row = try await library.record(.init(kind: Self.populationKind, id: summary.id)),
      let votes = try await library.record(.init(kind: Self.reviewKind, id: summary.id))
    else { throw PopulationError.invalidHistory }
    let m = try manifest(row)
    let decoder = JSONDecoder()
    let review = try decoder.decode(PopulationReview.self, from: votes.payload)
    guard m.summary == summary, review.round == summary.id, votes.photos == [summary.photo],
      votes.assets == [m.pool], votes.drawings == review.events.compactMap(\.drawing)
    else { throw PopulationError.invalidHistory }
    let pool = try decoder.decode(PortraitLinePool.self, from: await library.asset(m.pool, maximumBytes: 32 << 20))
    let index = try pool.indexed()
    try Task.checkCancellation()
    let search = try decoder.decode(PopulationSearch.self, from: await library.asset(m.search, maximumBytes: 32 << 20))
    guard (1...6).contains(search.steps.count), search.steps.allSatisfy({ step in
      (2...6).contains(step.count) && Set(step.map(\.id)).count == step.count && step.allSatisfy { $0.valid(in: index) }
    }), review.offered == search.members.map(\.id),
      let source = state.sources.first(where: { $0.photo == summary.photo }),
      pool.raster.provenance.hasPrefix("image=\(source.image.sha256)|")
    else { throw PopulationError.invalidHistory }
    try review.validate()
    guard summary.memberCount == nil || summary.memberCount == search.members.count else { throw PopulationError.invalidHistory }
    guard review.features == search.members.map({ $0.metrics.features }) else { throw PopulationError.invalidHistory }
    return .init(summary: summary, pool: pool, index: index, poolDigest: m.pool,
      search: search, decisionIDs: m.decisionIDs, review: review)
  }
}
