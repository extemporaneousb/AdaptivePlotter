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
  // A snapshot repeats the other visible slots. Count each birth only once.
  package let createdCount: Int?
  package var drawingCount: Int? { createdCount ?? memberCount }
  // Absent in older records. A clock-selected parent never creates a vote.
  package let breeders: [UUID]?
  package let automatic: Bool?
  package let selectionModel: String?

  package init(id: UUID, photo: PhotoRef, title: String, previous: UUID?, createdAt: Date,
    options: PortraitAnalysisOptions = .init(), depth: Int = 0, root: UUID? = nil,
    memberCount: Int? = nil, createdCount: Int? = nil, breeders: [UUID]? = nil,
    automatic: Bool? = nil, selectionModel: String? = nil) {
    self.id = id
    self.photo = photo
    self.title = title
    self.previous = previous
    self.createdAt = createdAt
    self.options = options
    self.depth = depth
    self.memberCount = memberCount
    self.createdCount = createdCount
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
    var result = Dictionary(uniqueKeysWithValues: zip(offered, features))
    for (key, values) in sampled ?? [:] {
      if let id = UUID(uuidString: key) { result[id] = values }
    }
    return result
  }

  mutating func apply(_ event: PopulationDecision, in search: PopulationSearch) throws {
    let available = search.population + (search.lineage?.anchors ?? [])
    for id in event.targets where !offered.contains(id) {
      guard let member = available.first(where: { $0.id == id }) else { throw PopulationError.invalidHistory }
      if sampled == nil { sampled = [:] }
      sampled?[id.uuidString] = member.metrics.features
    }
    try apply(event)
  }

  package mutating func apply(_ event: PopulationDecision) throws {
    try event.validate(offered: Set(observed.keys))
    events.append(event)
  }

  func validate() throws {
    let ids = Set(offered)
    guard ids.count == offered.count, (2...6).contains(offered.count), features.count == offered.count,
      features.allSatisfy({ $0.values.allSatisfy { (0...1.000001).contains($0) } }) else {
      throw PopulationError.invalidHistory
    }
    let all = observed
    guard all.count == ids.count + (sampled?.count ?? 0),
      all.values.allSatisfy({ $0.values.allSatisfy { (0...1.000001).contains($0) } }) else {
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
    var known = [UUID: [String: Double]]()
    for m in search.population + (search.lineage?.anchors ?? []) { known[m.id] = m.metrics.features }
    guard observed.allSatisfy({ known[$0.key] == $0.value }),
      (inheritedKills ?? []).allSatisfy({ known[$0] != nil }),
      saves.allSatisfy({ known[$0.targets[0]] != nil }) else { throw PopulationError.invalidHistory }
  }

  /// A correction supersedes earlier labels. A relative win supplies only
  /// one comparison, never an absolute negative label for the other drawing.
  package func observations() throws -> [PortraitPreference.Observation] {
    try validate()
    let x = observed
    return Self.observations(events: events, x: x)
  }

  static func observations(from reviews: [PopulationReview]) throws -> [PortraitPreference.Observation] {
    var x = [UUID: [String: Double]](), events = [PopulationDecision]()
    for review in reviews where !review.events.isEmpty {
      try review.validate()
      x.merge(review.observed) { old, _ in old }
      events += review.events
    }
    return observations(events: events.sorted { $0.date < $1.date }, x: x)
  }

  private static func observations(events: [PopulationDecision], x: [UUID: [String: Double]]) -> [PortraitPreference.Observation] {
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
    var killed = Set(inheritedKills ?? [])
    for id in killed { result[id] = .reject }
    for event in events {
      switch event.vote {
      case .parent, .reject:
        if event.vote == .reject { killed.insert(event.targets[0]) }
        result[event.targets[0]] = event.vote
      case .clear:
        killed.remove(event.targets[0])
        result[event.targets[0]] = nil
      case .preferFirst, .preferSecond, .both, .neither:
        let pair = event.targets
        if event.vote == .neither {
          killed.formUnion(pair)
          for id in pair { result[id] = .reject }
          continue
        }
        if !killed.contains(pair[0]) { result[pair[0]] = event.vote == .preferSecond ? nil : .parent }
        if !killed.contains(pair[1]) { result[pair[1]] = event.vote == .preferFirst ? nil : .parent }
      case .skip, .save: break
      }
    }
    return result
  }

  package var killed: Set<UUID> { Set(labels.compactMap { $0.value == .reject ? $0.key : nil }) }

  /// At most one vote toward a lower structural baseline per human-reviewed
  /// turn. Require a material difference, and reset on conflicting evidence.
  package func sparseChoices(in search: PopulationSearch) -> Int {
    let previous = search.lineage?.sparseChoices ?? 0
    let counts = observed.compactMapValues { $0["lifts"] }
    var lighter = false
    var seen = Set<Set<UUID>>()
    for event in events.reversed() {
      guard event.targets.count == 2, event.vote != .skip, seen.insert(Set(event.targets)).inserted,
        event.vote == .preferFirst || event.vote == .preferSecond else { continue }
      let index = event.vote == .preferFirst ? 0 : 1
      guard let win = counts[event.targets[index]], let loss = counts[event.targets[1 - index]] else { continue }
      if win >= loss { return 0 }
      if win <= 0.9 * loss { lighter = true }
    }
    let dead = killed
    let fresh = Set(events.filter { $0.vote == .reject }.flatMap(\.targets)).intersection(dead)
    if fresh.count >= 2 {
      let live = search.population.filter { !dead.contains($0.id) }
      if let maximum = live.map({ Double($0.lines.count) }).max(),
        let minimum = search.population.filter({ fresh.contains($0.id) }).map({ Double($0.lines.count) }).min() {
        if maximum > minimum * 0.9 { return 0 }
        lighter = true
      }
    }
    return lighter ? previous + 1 : previous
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
  // Full immutable prefix blocks are shared by descendant history records.
  // The search object contains only the incomplete final block.
  let reserveBlocks: [ExchangeDigest]?
}

private struct PopulationReserveBlock: Codable {
  let ordinal: Int
  let members: [PopulationMember]
}

extension FlowPortfolioStore {
  private static let populationKind = "adaptiveplotter.portrait-population/1"
  private static let reviewKind = "adaptiveplotter.portrait-review/1"
  private static let reserveBlockSize = 32
  private static let maximumReserveBlocks = 1_024
  private static let maximumReserveBytes = 256 << 20

  /// The Library is the sole owner of labels and training exclusions. Training
  /// reads lightweight reviewed features, never the photographs or line pools.
  package func populationPreference() async throws -> PortraitPreference {
    let rows = try await library.records(kind: Self.reviewKind)
    let photos = Array(Set(rows.flatMap(\.photos)))
    let metadata = try await library.photoMetadata(photos)
    var included = [PopulationReview]()
    for row in rows {
      try Task.checkCancellation()
      guard row.photos.count == 1, let photo = row.photos.first else { throw PopulationError.invalidHistory }
      if metadata[photo]?.excluded == true { continue }
      let review = try JSONDecoder().decode(PopulationReview.self, from: row.payload)
      guard row.id == review.round else { throw PopulationError.invalidHistory }
      included.append(review)
    }
    return try PortraitPreference(PopulationReview.observations(from: included))
  }

  package func populationHistory() async throws -> (summaries: [PopulationSummary], counts: [UUID: Int], unavailable: Int) {
    let rows = try await library.records(kind: Self.populationKind)
    let summaries = rows.compactMap { try? manifest($0).summary }.sorted { $0.createdAt > $1.createdAt }
    var counts = [UUID: Int]()
    for item in summaries {
      if let n = item.drawingCount { counts[item.id] = n }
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
    let blocks = m.reserveBlocks ?? []
    guard blocks.count <= Self.maximumReserveBlocks, Set(blocks).count == blocks.count,
      m.summary.createdCount.map({ m.summary.previous == nil ? (2...18).contains($0) : $0 == 1 }) ?? true,
      row.id == m.summary.id, row.photos == [m.summary.photo], row.assets == [m.pool, m.search] + blocks,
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
    var compact = record.search
    let reserve = compact.lineage?.reserve ?? []
    let blockCount = reserve.count / Self.reserveBlockSize
    guard blockCount <= Self.maximumReserveBlocks else { throw DrawingExchangeError.limit("Population reserve count") }
    var blocks = [DrawingLibraryClosureAsset]()
    var blockBytes = 0
    for ordinal in 0..<blockCount {
      try Task.checkCancellation()
      let offset = ordinal * Self.reserveBlockSize
      let block = try Self.populationAsset(PopulationReserveBlock(ordinal: ordinal,
        members: Array(reserve[offset..<(offset + Self.reserveBlockSize)])))
      guard block.bytes.count <= Self.maximumReserveBytes - blockBytes else {
        throw DrawingExchangeError.limit("Population reserve bytes")
      }
      blockBytes += block.bytes.count
      blocks.append(block)
    }
    compact.lineage?.reserve = Array(reserve.dropFirst(blockCount * Self.reserveBlockSize))
    let search = try Self.populationAsset(compact)
    let value = PopulationManifest(summary: summary, pool: record.poolDigest,
      search: search.descriptor.asset.object, decisionIDs: record.decisionIDs,
      reserveBlocks: blocks.isEmpty ? nil : blocks.map { $0.descriptor.asset.object })
    let row = DrawingLibraryRecord(kind: Self.populationKind, id: summary.id,
      payload: try DrawingArtifactCoding.encoder().encode(value), photos: [summary.photo],
      assets: [value.pool, value.search] + (value.reserveBlocks ?? []))
    // Asset reuse changes the publication input once the first commit exists.
    // Replay the immutable generation without replacing a subsequently edited
    // review or asking the Library to accept a different request for its intent.
    if let existing = try await library.record(row.key) {
      guard existing.payload == row.payload, existing.photos == row.photos, existing.assets == row.assets,
        existing.drawings == row.drawings, existing.inputs == row.inputs else { throw PopulationError.invalidHistory }
      return
    }
    var existing = Set<ExchangeDigest>()
    // Eight maximum-size blocks fit the Library's verified-reuse byte budget.
    for offset in stride(from: 0, to: blocks.count, by: 8) {
      try Task.checkCancellation()
      let end = min(blocks.count, offset + 8)
      existing.formUnion(try await library.existingVerifiedAssets(blocks[offset..<end].map(\.descriptor)))
    }
    let assets = [search] + (newPool.map { [$0] } ?? [])
      + blocks.filter { !existing.contains($0.descriptor.asset.object) }
    try Task.checkCancellation()
    try await library.commitRecords([row, try reviewRow(record)], assets: assets, intent: .init(id: summary.id))
  }

  private func reviewRow(_ record: PopulationRecord) throws -> DrawingLibraryRecord {
    guard record.review.offered == record.search.members.map(\.id), record.summary.id == record.review.round else {
      throw PopulationError.invalidHistory
    }
    return .init(kind: Self.reviewKind, id: record.summary.id,
      payload: try DrawingArtifactCoding.encoder().encode(record.review),
      drawings: record.review.saves.compactMap(\.drawing), photos: [record.summary.photo], assets: [record.poolDigest])
  }

  package func recordDecision(_ event: PopulationDecision, in record: PopulationRecord) async throws -> PopulationReview {
    var next = record
    try next.review.apply(event, in: next.search)
    try await library.commitRecords([try reviewRow(next)], intent: .init(id: event.id))
    return next.review
  }

  package func retainPopulationMember(_ id: UUID, prepared: DrawingLibraryPreparedRetention,
    eventID: UUID, eventDate: Date, in record: PopulationRecord) async throws -> PopulationReview {
    guard prepared.token == id, prepared.drawing.program.id == ProgramID(id),
      prepared.drawing.producer.id == "adaptiveplotter.population",
      let member = record.search.population.first(where: { $0.id == id }),
      prepared.drawing.producer.originalJSON == (try record.provenance(member)) else {
      await library.discardPending(prepared.token)
      throw PopulationError.invalidHistory
    }
    do {
      var next = record
      let event = PopulationDecision(.save, [id], drawing: prepared.reference, id: eventID, date: eventDate)
      try next.review.apply(event, in: next.search)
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
      votes.assets == [m.pool], votes.drawings == review.saves.compactMap(\.drawing)
    else { throw PopulationError.invalidHistory }
    let pool = try decoder.decode(PortraitLinePool.self, from: await library.asset(m.pool, maximumBytes: 32 << 20))
    let index = try pool.indexed()
    try Task.checkCancellation()
    var search = try decoder.decode(PopulationSearch.self, from: await library.asset(m.search, maximumBytes: 32 << 20))
    if let blocks = m.reserveBlocks {
      guard let lineage = search.lineage, lineage.reserve.count < Self.reserveBlockSize else {
        throw PopulationError.invalidHistory
      }
      var reserve = [PopulationMember]()
      var bytes = 0
      for (ordinal, digest) in blocks.enumerated() {
        try Task.checkCancellation()
        let data = try await library.asset(digest, maximumBytes: min(32 << 20, Self.maximumReserveBytes - bytes))
        bytes += data.count
        let block = try decoder.decode(PopulationReserveBlock.self, from: data)
        guard block.ordinal == ordinal, block.members.count == Self.reserveBlockSize else {
          throw PopulationError.invalidHistory
        }
        reserve += block.members
      }
      reserve += lineage.reserve
      search.lineage?.reserve = reserve
    }
    guard (search.lineage?.reserve.count ?? 0) < (Self.maximumReserveBlocks + 1) * Self.reserveBlockSize else {
      throw DrawingExchangeError.limit("Population reserve count")
    }
    guard (1...6).contains(search.steps.count), search.steps.allSatisfy({ step in
      (2...6).contains(step.count) && Set(step.map(\.id)).count == step.count && step.allSatisfy { $0.valid(in: index) }
    }), review.offered == search.members.map(\.id),
      let source = state.sources.first(where: { $0.photo == summary.photo }),
      pool.raster.provenance.hasPrefix("image=\(source.image.sha256)|")
    else { throw PopulationError.invalidHistory }
    if let extras = search.additionalFounders {
      guard search.lineage == nil, extras.count <= 12,
        Set(search.population.map(\.id)).count == search.population.count,
        extras.allSatisfy({ $0.valid(in: index) }) else { throw PopulationError.invalidHistory }
    }
    if let lineage = search.lineage {
      guard search.members.indices.contains(lineage.slot), Set(search.population.map(\.id)).count == search.population.count,
        (lineage.reserve + lineage.anchors).allSatisfy({ $0.valid(in: index) }) else { throw PopulationError.invalidHistory }
    }
    try review.validate(in: search)
    if let n = summary.createdCount {
      guard n == (search.lineage == nil ? search.population.count : 1) else { throw PopulationError.invalidHistory }
    }
    guard summary.memberCount == nil || summary.memberCount == search.members.count else { throw PopulationError.invalidHistory }
    guard review.features == search.members.map({ $0.metrics.features }) else { throw PopulationError.invalidHistory }
    return .init(summary: summary, pool: pool, index: index, poolDigest: m.pool,
      search: search, decisionIDs: m.decisionIDs, review: review)
  }
}
