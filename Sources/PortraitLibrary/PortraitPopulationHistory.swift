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
  // Count only newly created drawings, excluding all carried-over cards.
  package let createdCount: Int?
  // Absent in older records. A clock-selected parent never creates a vote.
  package let breeders: [UUID]?
  package let automatic: Bool?
  package let selectionModel: String?
  // An old summary has neither field. A fitted birth binds both the exact
  // task bytes and its policy. Controls have only a versioned policy digest.
  package let task: ExchangeDigest?
  package let policy: ExchangeDigest?

  package init(id: UUID, photo: PhotoRef, title: String, previous: UUID?, createdAt: Date,
    options: PortraitAnalysisOptions = .init(), depth: Int = 0, root: UUID? = nil,
    memberCount: Int? = nil, createdCount: Int? = nil, breeders: [UUID]? = nil,
    automatic: Bool? = nil, selectionModel: String? = nil, task: ExchangeDigest? = nil, policy: ExchangeDigest? = nil) {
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
    self.task = task
    self.policy = policy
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
    // Absent in previously retained receipts. Never rewrite those bytes.
    let style: StrokeStyle?
    let nominalPenWidthMM: Double?
  }

  package func provenance(_ member: PopulationMember, style: StrokeStyle? = nil,
    nominalPenWidthMM: Double? = nil) throws -> Data {
    let usesModel = index.usesSwiftSketch(member)
    let inference = usesModel ? pool.swiftSketchReceipt : nil
    let evidence: Receipt.ModelEvidence?
    if !usesModel { evidence = nil }
    else if inference == nil { evidence = .unknown }
    else { evidence = summary.previous == nil ? .recordedForBank : .inheritedFromBank }
    return try DrawingArtifactCoding.encoder().encode(Receipt(round: summary, member: member, pool: poolDigest,
      seed: search.seed, study: search.study, machineRounds: search.steps.count - 1,
      swiftSketch: inference, swiftSketchEvidence: evidence, style: style, nominalPenWidthMM: nominalPenWidthMM))
  }
}

// Only load summaries for evolution history. The complete analyzed crop, exact line
// geometry and search history are verified objects in the existing Library.
struct PopulationManifest: Codable {
  let summary: PopulationSummary
  let pool: ExchangeDigest
  let search: ExchangeDigest
  let decisionIDs: [UUID]
  // Full immutable prefix blocks are shared by descendant history records.
  // The search object contains only the incomplete final block.
  let reserveBlocks: [ExchangeDigest]?
  // New generations pin their immutable starting roster. Older generations
  // bind their original review bytes when they first enter the ledger.
  let review: ExchangeDigest?
}

private struct PopulationReserveBlock: Codable {
  let ordinal: Int
  let members: [PopulationMember]
}

package actor StudioPopulationStore {
  package nonisolated let library: DrawingLibrary
  var legacyPairs = [UUID: LegacyQuestions]()

  package init(library: DrawingLibrary) { self.library = library }

  static let populationKind = "adaptiveplotter.portrait-population/1"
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

  static func manifest(_ row: DrawingLibraryRecord) throws -> PopulationManifest {
    let m = try JSONDecoder().decode(PopulationManifest.self, from: row.payload)
    let blocks = m.reserveBlocks ?? []
    guard row.kind == populationKind, row.drawings.isEmpty, row.inputs.isEmpty,
      blocks.count <= Self.maximumReserveBlocks, Set(blocks).count == blocks.count,
      m.summary.createdCount.map({ m.summary.previous == nil ? (2...Self.maximumFounders).contains($0)
        : $0 == 1 || ($0 == m.summary.memberCount && m.summary.breeders?.count == 1) }) ?? true,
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

  package func publishPopulation(_ record: PopulationRecord, newPool: DrawingLibraryClosureAsset?,
    using ranking: StudioRankingPolicy? = nil, parent: PopulationRecord? = nil) async throws {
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
    let review = try Self.reviewRow(record)
    let value = PopulationManifest(summary: summary, pool: record.poolDigest,
      search: search.descriptor.asset.object, decisionIDs: record.decisionIDs,
      reserveBlocks: blocks.isEmpty ? nil : blocks.map { $0.descriptor.asset.object }, review: .hash(review.payload))
    let row = DrawingLibraryRecord(kind: Self.populationKind, id: summary.id,
      payload: try DrawingArtifactCoding.encoder().encode(value), photos: [summary.photo],
      assets: [value.pool, value.search] + (value.reserveBlocks ?? []))
    guard newPool == nil || newPool?.descriptor.asset.object == value.pool else {
      throw PopulationError.invalidHistory
    }
    let projection = try Self.summaryRow(row)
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
    try await Self.publish(row, projection: projection, review: review,
      search: record.search, source: record.pool.raster.provenance, assets: assets, ranking: ranking, parent: parent, in: library)
  }

  // Reconcile a pending journal before comparing. The check and the write run
  // on the Library's actor even when two Studio windows use separate stores.
  private static func publish(_ row: DrawingLibraryRecord, projection: DrawingLibraryRecord,
    review: DrawingLibraryRecord, search: PopulationSearch, source: String, assets: [DrawingLibraryClosureAsset],
    ranking: StudioRankingPolicy?, parent: PopulationRecord?, in library: isolated DrawingLibrary) throws {
    try library.open()
    let basis = try library.recordRevision()
    if let existing = try library.record(row.key) {
      // Replaying a birth can never replace later decisions.
      guard existing == row, try library.record(review.key) == review else { throw PopulationError.invalidHistory }
      return
    }
    guard try library.record(review.key) == nil else { throw PopulationError.invalidHistory }
    let generation = try manifest(row)
    if let ranking {
      guard let parent, generation.summary.previous == parent.summary.id,
        generation.summary.task == ranking.task, generation.summary.policy == ranking.policy else {
        throw StudioRankingError.stale
      }
      try StudioRankingService.validate(ranking, in: library, record: parent, style: ranking.context.style)
    } else if generation.summary.task != nil {
      throw StudioRankingError.stale
    }
    let parentReview: PopulationReview?
    if let prior = generation.summary.previous {
      guard let parent = try library.record(.init(kind: populationKind, id: prior)) else {
        throw PopulationError.invalidHistory
      }
      let previous = try manifest(parent)
      guard previous.summary.photo == generation.summary.photo, previous.pool == generation.pool,
        previous.summary.options == generation.summary.options, previous.summary.root == generation.summary.root,
        previous.summary.depth + 1 == generation.summary.depth else { throw PopulationError.invalidHistory }
      try verifyIndex(parent, summary: previous.summary, in: library)
      parentReview = try StudioDecisionStore.birthParent(previous.summary, pool: previous.pool, library: library)
    } else {
      parentReview = nil
      let photo = try library.photo(generation.summary.photo)
      guard source.hasPrefix("image=\(photo.record.original.object)|") else { throw PopulationError.invalidHistory }
    }
    // Beside the parent ID, bind its entire accepted decision prefix and
    // the inherited rejection sources and save links for this child.
    let expected = PopulationReview(round: generation.summary.id, search: search, previous: parentReview)
    guard generation.decisionIDs == (parentReview?.events.map(\.id) ?? []),
      try decodeReview(review).matchesInheritance(expected) else { throw StudioDecisionError.stalePredecessor }
    try Task.checkCancellation()
    try library.commitRecords([row, review, projection], assets: assets, intent: .init(id: row.id),
      immutableKinds: [populationKind, summaryKind, reviewKind], ifUnchanged: basis)
  }

  private static func reviewRow(_ record: PopulationRecord) throws -> DrawingLibraryRecord {
    guard record.review.events.isEmpty, record.review.offered == record.search.members.map(\.id), record.summary.id == record.review.round else {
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
      Set(events.flatMap(\.targets)).count == events.count else { throw PopulationError.invalidHistory }
    return try await Self.append(events[0], to: record, keeping: Array(events.dropFirst()), panel: true, in: library)
  }

  /// A saved member may also appear in an ancestor or an already-created
  /// sibling. The original Drawing has immutable birth context. Reusing its
  /// candidate intent with a different round's provenance would conflict.
  package func reusePopulationSave(_ id: UUID, in record: PopulationRecord,
    eventID: UUID = UUID(), eventDate: Date = Date()) async throws -> PopulationReview? {
    guard let member = record.search.population.first(where: { $0.id == id }) else {
      throw PopulationError.invalidHistory
    }
    // Every selected member was retained with its UUID as the stable intent.
    // Resolve that one receipt, including pre-cutover saves on other branches.
    guard let ref = try await library.retainedDrawing(for: .init(id: id)) else { return nil }
    try Task.checkCancellation()
    let drawing = try await library.drawing(ref)
    let receipt = try JSONDecoder().decode(PopulationRecord.Receipt.self, from: drawing.producer.originalJSON)
    try await PopulationNativeProducer.verify(drawing, photo: library.photo(record.summary.photo),
      pool: record.pool, index: record.index)
    guard drawing.program.id == ProgramID(id),
      receipt.pool == record.poolDigest, receipt.round.photo == record.summary.photo,
      receipt.round.root == record.summary.root, receipt.member == member else {
      throw PopulationError.invalidHistory
    }
    return try await Self.append(.init(.save, [id], drawing: ref, id: eventID, date: eventDate), to: record, in: library)
  }

  package func retainPopulationMember(_ id: UUID, prepared: DrawingLibraryPreparedRetention,
    eventID: UUID, eventDate: Date, in record: PopulationRecord) async throws -> PopulationReview {
    do {
      try await PopulationNativeProducer.verify(prepared.drawing, photo: library.photo(record.summary.photo),
        pool: record.pool, index: record.index)
      guard prepared.token == id, prepared.drawing.program.id == ProgramID(id),
        let style = prepared.drawing.program.strokes.first?.style,
        let member = record.search.population.first(where: { $0.id == id }),
        prepared.drawing.producer.originalJSON == (try record.provenance(member, style: style,
          nominalPenWidthMM: prepared.drawing.units.nominalPenWidthMM)) else {
        throw PopulationError.invalidHistory
      }
      let event = PopulationDecision(.save, [id], drawing: prepared.reference, id: eventID, date: eventDate)
      return try await Self.append(event, to: record, prepared: prepared, in: library)
    } catch {
      await library.discardPending(prepared.token)
      throw error
    }
  }

  package func currentReview(in record: PopulationRecord) async throws -> PopulationReview {
    try await Self.project(record, in: library)
  }

  /// Reproduce the same compact search and numbered reserve blocks that were
  /// published. An ID supplied by another window cannot invent membership.
  private static func validateSearch(_ record: PopulationRecord, manifest: PopulationManifest) throws {
    var compact = record.search
    if let blocks = manifest.reserveBlocks {
      let reserve = compact.lineage?.reserve ?? []
      guard compact.lineage != nil, blocks.count == reserve.count / reserveBlockSize else {
        throw PopulationError.invalidHistory
      }
      for (ordinal, digest) in blocks.enumerated() {
        try Task.checkCancellation()
        let offset = ordinal * reserveBlockSize
        let block = PopulationReserveBlock(ordinal: ordinal, members: Array(reserve[offset..<(offset + reserveBlockSize)]))
        guard try populationAsset(block).descriptor.asset.object == digest else { throw PopulationError.invalidHistory }
      }
      compact.lineage?.reserve = Array(reserve.dropFirst(blocks.count * reserveBlockSize))
    }
    guard try populationAsset(compact).descriptor.asset.object == manifest.search else {
      throw PopulationError.invalidHistory
    }
  }

  /// Called inside the single Library turn that validates and stages a write.
  /// The old review row is read-only. A successful action writes only ledger
  /// rows and, for Save, its exact Drawing in the same journal.
  private static func project(_ record: PopulationRecord, loadedFrom original: DrawingLibraryRecord? = nil,
    in library: isolated DrawingLibrary) throws -> PopulationReview {
    let id = record.summary.id
    guard let row = try library.record(.init(kind: populationKind, id: id)),
      original == nil || original == row, let frozen = try library.record(.init(kind: reviewKind, id: id)),
      frozen.photos == [record.summary.photo], frozen.assets == [record.poolDigest] else {
      throw PopulationError.invalidHistory
    }
    let basis = try manifest(row)
    guard basis.summary == record.summary, basis.pool == record.poolDigest, basis.decisionIDs == record.decisionIDs,
      basis.review == nil || basis.review == .hash(frozen.payload) else { throw PopulationError.invalidHistory }
    try verifyIndex(row, summary: record.summary, in: library)
    if original == nil { try validateSearch(record, manifest: basis) }
    let prefix = try decodeReview(frozen)
    try prefix.validate(in: record.search)
    let review = try StudioDecisionStore.project(prefix, in: record, library: library)
    try review.validate(in: record.search)
    return review
  }

  private static func append(_ event: PopulationDecision, to record: PopulationRecord,
    prepared: DrawingLibraryPreparedRetention? = nil, keeping others: [PopulationDecision] = [], panel: Bool = false,
    in library: isolated DrawingLibrary) throws -> PopulationReview {
    try library.open()
    var current = try project(record, in: library)
    let events = [event] + others
    let offered = Set(record.search.reviewable.map(\.id))
    for item in events { try item.validate(offered: offered) }
    let records = try StudioDecisionStore.stage(events, in: record, library: library, panel: panel)
    guard !records.isEmpty else {
      if let prepared { library.discardPending(prepared.token) }
      return current
    }
    if event.vote == .save, let target = event.targets.first, let saved = current.savedDrawing(for: target) {
      guard saved == event.drawing else { throw PopulationError.invalidHistory }
      if let prepared { library.discardPending(prepared.token) }
      return current
    }
    if panel, !current.judged.isDisjoint(with: events.flatMap(\.targets)) {
      throw StudioDecisionError.stalePredecessor
    }
    if event.undoKill == true {
      let target = event.targets[0]
      guard current.killed.contains(target), record.review.killed.contains(target),
        current.rejectionSource(for: target) == record.review.rejectionSource(for: target) else {
        throw StudioDecisionError.stalePredecessor
      }
    }
    if event.vote == .parent {
      let eligible = Set(record.search.population.map(\.id)).subtracting(current.killed)
      guard events.flatMap(\.targets).allSatisfy(eligible.contains) else { throw PopulationError.invalidHistory }
    }
    for item in events { try current.apply(item, in: record.search) }
    if let prepared {
      _ = try library.commitRetentions([prepared], records: records, intent: .init(id: event.id))
    } else {
      try library.commitRecords(records, intent: .init(id: event.id))
    }
    return current
  }

  package func population(_ summary: PopulationSummary) async throws -> PopulationRecord {
    guard let row = try await library.record(.init(kind: Self.populationKind, id: summary.id))
    else { throw PopulationError.invalidHistory }
    let m = try Self.manifest(row)
    try await Self.verifyIndex(row, summary: m.summary, in: library)
    let decoder = JSONDecoder()
    guard m.summary == summary else { throw PopulationError.invalidHistory }
    let pool = try decoder.decode(PortraitLinePool.self, from: await library.asset(m.pool, maximumBytes: 32 << 20))
    let original = try await library.photo(summary.photo).record.original.object
    guard pool.raster.provenance.hasPrefix("image=\(original)|") else { throw PopulationError.invalidHistory }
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
    }) else { throw PopulationError.invalidHistory }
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
    if let source = search.lineage?.variationSource {
      guard summary.previous != nil, summary.createdCount == search.members.count, summary.breeders == [source],
        let original = search.reserve.first(where: { $0.id == source }),
        search.lineage?.anchors.first == original, search.steps.count == 1,
        search.members.allSatisfy({ $0.parents == [source] && $0.anchorIDs == [source] && $0.lines != original.lines })
      else { throw PopulationError.invalidHistory }
    } else if let n = summary.createdCount {
      guard n == (search.lineage == nil ? search.population.count : 1) else { throw PopulationError.invalidHistory }
    }
    guard summary.memberCount == nil || summary.memberCount == search.members.count else { throw PopulationError.invalidHistory }
    var record = PopulationRecord(summary: summary, pool: pool, index: index, poolDigest: m.pool,
      search: search, decisionIDs: m.decisionIDs, review: .init(round: summary.id, members: search.members))
    record.review = try await Self.project(record, loadedFrom: row, in: library)
    return record
  }
}
