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

  struct Receipt: Codable {
    enum ModelEvidence: String, Codable {
      case recordedForBank, inheritedFromBank, unknown
    }
    let round: PopulationSummary
    let member: PopulationMember
    let pool: ExchangeDigest
    let seed: UInt64
    let study: PopulationStudy
    let machineRounds: Int
    let swiftSketch: SwiftSketchInference.Receipt?
    let swiftSketchEvidence: ModelEvidence?
  }

  package func provenance(_ member: PopulationMember) throws -> Data {
    let usesModel = index.usesSwiftSketch(member)
    let inference = usesModel ? pool.swiftSketchReceipt : nil
    let evidence: Receipt.ModelEvidence?
    if !usesModel { evidence = nil }
    else if inference == nil { evidence = .unknown }
    else { evidence = summary.previous == nil ? .recordedForBank : .inheritedFromBank }
    return try DrawingArtifactCoding.encoder().encode(Receipt(round: summary, member: member, pool: poolDigest,
      seed: search.seed, study: search.study, machineRounds: search.steps.count - 1,
      swiftSketch: inference, swiftSketchEvidence: evidence))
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
  static let reviewKind = "adaptiveplotter.portrait-review/1"
  // Storage ceilings are independent of the number of registered artists.
  private static let maximumFounders = 1_024
  private static let reserveBlockSize = 32
  private static let maximumReserveBlocks = 1_024
  private static let maximumReserveBytes = 256 << 20

  static func decodeReview(_ row: DrawingLibraryRecord) throws -> PopulationReview {
    let review = try JSONDecoder().decode(PopulationReview.self, from: row.payload)
    guard row.id == review.round, row.photos.count == 1, row.assets.count == 1,
      row.drawings == review.saves.compactMap(\.drawing), row.inputs.isEmpty else {
      throw PopulationError.invalidHistory
    }
    try review.validate()
    return review
  }

  package func populationHistory() async throws -> (summaries: [PopulationSummary], counts: [UUID: Int], unavailable: Int) {
    let rows = try await library.records(kind: Self.populationKind)
    let summaries = rows.compactMap { try? manifest($0).summary }.sorted { $0.createdAt > $1.createdAt }
    var counts = [UUID: Int]()
    for item in summaries {
      if let n = item.drawingCount { counts[item.id] = n }
      else if let legacy = try await library.record(.init(kind: Self.reviewKind, id: item.id)),
        let review = try? Self.decodeReview(legacy), legacy.photos == [item.photo] {
        counts[item.id] = review.offered.count
      }
    }
    return (summaries, counts, rows.count - summaries.count)
  }

  private func manifest(_ row: DrawingLibraryRecord) throws -> PopulationManifest {
    let m = try JSONDecoder().decode(PopulationManifest.self, from: row.payload)
    let blocks = m.reserveBlocks ?? []
    guard blocks.count <= Self.maximumReserveBlocks, Set(blocks).count == blocks.count,
      m.summary.createdCount.map({ m.summary.previous == nil ? (2...Self.maximumFounders).contains($0) : $0 == 1 }) ?? true,
      row.id == m.summary.id, row.photos == [m.summary.photo], row.assets == [m.pool, m.search] + blocks,
      m.summary.memberCount.map({ (2...PopulationStudy.panelSize).contains($0) }) ?? true, m.summary.depth >= 0, m.summary.depth < 1_000_000, m.summary.previous != row.id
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
    try await library.commitRecords([row, try Self.reviewRow(record)], assets: assets, intent: .init(id: summary.id))
  }

  private static func reviewRow(_ record: PopulationRecord) throws -> DrawingLibraryRecord {
    guard record.review.offered == record.search.members.map(\.id), record.summary.id == record.review.round else {
      throw PopulationError.invalidHistory
    }
    return .init(kind: Self.reviewKind, id: record.summary.id,
      payload: try DrawingArtifactCoding.encoder().encode(record.review),
      drawings: record.review.saves.compactMap(\.drawing), photos: [record.summary.photo], assets: [record.poolDigest])
  }

  package func recordDecision(_ event: PopulationDecision, in record: PopulationRecord) async throws -> PopulationReview {
    guard event.vote != .save else { throw PopulationError.invalidHistory }
    return try await Self.append(event, to: record, in: library)
  }

  /// One explicit confirmation of the currently displayed survivors. Use
  /// a single record transaction and a stable intent for autosave replay.
  package func keepPanel(_ events: [PopulationDecision], in record: PopulationRecord) async throws -> PopulationReview {
    guard !events.isEmpty, events.count <= PopulationStudy.panelSize,
      events.allSatisfy({ $0.vote == .parent && $0.targets.count == 1 }),
      record.review.judged.isDisjoint(with: events.flatMap(\.targets)),
      Set(events.flatMap(\.targets)).count == events.count else { throw PopulationError.invalidHistory }
    return try await Self.append(events[0], to: record, keeping: Array(events.dropFirst()), in: library)
  }

  /// A saved member may also appear in an ancestor or an already-created
  /// sibling. The original Drawing has immutable birth context. Reusing its
  /// candidate intent with a different round's provenance would conflict.
  package func reusePopulationSave(_ id: UUID, in record: PopulationRecord) async throws -> PopulationReview? {
    guard let member = record.search.population.first(where: { $0.id == id }) else {
      throw PopulationError.invalidHistory
    }
    for row in try await library.records(kind: Self.reviewKind)
    where !row.drawings.isEmpty && row.photos == [record.summary.photo] && row.assets == [record.poolDigest] {
      try Task.checkCancellation()
      let review = try Self.decodeReview(row)
      guard let ref = review.savedDrawing(for: id) else { continue }
      let drawing = try await library.drawing(ref)
      let receipt = try JSONDecoder().decode(PopulationRecord.Receipt.self, from: drawing.producer.originalJSON)
      guard drawing.program.id == ProgramID(id), drawing.producer.id == "adaptiveplotter.population",
        receipt.pool == record.poolDigest, receipt.round.photo == record.summary.photo,
        receipt.round.root == record.summary.root, receipt.member == member else {
        throw PopulationError.invalidHistory
      }
      return try await Self.append(.init(.save, [id], drawing: ref), to: record, in: library)
    }
    return nil
  }

  package func retainPopulationMember(_ id: UUID, prepared: DrawingLibraryPreparedRetention,
    eventID: UUID, eventDate: Date, in record: PopulationRecord) async throws -> PopulationReview {
    do {
      guard prepared.token == id, prepared.drawing.program.id == ProgramID(id),
        prepared.drawing.producer.id == "adaptiveplotter.population",
        let member = record.search.population.first(where: { $0.id == id }),
        prepared.drawing.producer.originalJSON == (try record.provenance(member)) else {
        throw PopulationError.invalidHistory
      }
      let event = PopulationDecision(.save, [id], drawing: prepared.reference, id: eventID, date: eventDate)
      return try await Self.append(event, to: record, prepared: prepared, in: library)
    } catch {
      await library.discardPending(prepared.token)
      throw error
    }
  }

  /// The caller's snapshot may predate another judgment or a save. Read and
  /// append in one Library actor turn so concurrent edits cannot lose events.
  private static func append(_ event: PopulationDecision, to record: PopulationRecord,
    prepared: DrawingLibraryPreparedRetention? = nil, keeping others: [PopulationDecision] = [],
    in library: isolated DrawingLibrary) throws -> PopulationReview {
    guard let row = try library.record(.init(kind: reviewKind, id: record.summary.id)),
      row.photos == [record.summary.photo], row.assets == [record.poolDigest] else {
      throw PopulationError.invalidHistory
    }
    var next = record
    next.review = try decodeReview(row)
    try next.review.validate(in: record.search)
    if let prior = next.review.events.first(where: { $0.id == event.id }) {
      guard prior == event, others.allSatisfy(next.review.events.contains) else { throw PopulationError.invalidHistory }
      if let prepared { library.discardPending(prepared.token) }
      return next.review
    }
    if event.vote == .save, let target = event.targets.first, let saved = next.review.savedDrawing(for: target) {
      guard saved == event.drawing else { throw PopulationError.invalidHistory }
      if let prepared { library.discardPending(prepared.token) }
      return next.review
    }
    if event.vote == .parent {
      let eligible = Set(next.search.population.map(\.id)).subtracting(next.review.killed)
      guard ([event] + others).flatMap(\.targets).allSatisfy(eligible.contains) else {
        throw PopulationError.invalidHistory
      }
    }
    for item in [event] + others { try next.review.apply(item, in: next.search) }
    let records = [try reviewRow(next)]
    if let prepared {
      _ = try library.commitRetentions([prepared], records: records, intent: .init(id: event.id))
    } else {
      try library.commitRecords(records, intent: .init(id: event.id))
    }
    return next.review
  }

  package func population(_ summary: PopulationSummary) async throws -> PopulationRecord {
    guard let row = try await library.record(.init(kind: Self.populationKind, id: summary.id)),
      let votes = try await library.record(.init(kind: Self.reviewKind, id: summary.id))
    else { throw PopulationError.invalidHistory }
    let m = try manifest(row)
    let decoder = JSONDecoder()
    let review = try Self.decodeReview(votes)
    guard m.summary == summary, votes.photos == [summary.photo], votes.assets == [m.pool]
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
      (2...PopulationStudy.panelSize).contains(step.count) && Set(step.map(\.id)).count == step.count && step.allSatisfy { $0.valid(in: index) }
    }),
      let source = state.sources.first(where: { $0.photo == summary.photo }),
      pool.raster.provenance.hasPrefix("image=\(source.image.sha256)|")
    else { throw PopulationError.invalidHistory }
    if let extras = search.additionalFounders {
      guard search.lineage == nil, search.population.count <= Self.maximumFounders,
        Set(search.population.map(\.id)).count == search.population.count,
        extras.allSatisfy({ $0.valid(in: index) }) else { throw PopulationError.invalidHistory }
    }
    if let lineage = search.lineage {
      let ids = Set(search.population.map(\.id))
      guard search.members.indices.contains(lineage.slot), ids.count == search.population.count,
        (0...2).contains(lineage.sparseChoices), Set(lineage.eligibleIDs).count == lineage.eligibleIDs.count,
        Set(lineage.eligibleIDs).isSubset(of: ids),
        (lineage.reserve + lineage.anchors).allSatisfy({ $0.valid(in: index) }) else { throw PopulationError.invalidHistory }
    }
    try review.validate(in: search)
    if let n = summary.createdCount {
      guard n == (search.lineage == nil ? search.population.count : 1) else { throw PopulationError.invalidHistory }
    }
    guard summary.memberCount == nil || summary.memberCount == search.members.count else { throw PopulationError.invalidHistory }
    return .init(summary: summary, pool: pool, index: index, poolDigest: m.pool,
      search: search, decisionIDs: m.decisionIDs, review: review)
  }
}
