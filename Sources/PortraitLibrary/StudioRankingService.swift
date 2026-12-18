import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore

package struct StudioRankingStamp: Sendable {
  fileprivate let revision: DrawingLibraryRevision
  fileprivate let curation: Int64
  fileprivate let registry: ExchangeDigest
  fileprivate let head: ExchangeDigest?
  fileprivate let photo: PhotoRef
  fileprivate let round: UUID
  fileprivate let pool: ExchangeDigest
}

package struct StudioRankingPolicy: Sendable {
  package let model: StudioRanking.Model
  package let task: ExchangeDigest
  package let policy: ExchangeDigest
  package let context: StudioComparisonContext
  package let stamp: StudioRankingStamp
  package var informative: Int { model.informative }

  fileprivate init(model: StudioRanking.Model, task: ExchangeDigest, policy: ExchangeDigest,
    context: StudioComparisonContext, stamp: StudioRankingStamp) {
    self.model = model
    self.task = task
    self.policy = policy
    self.context = context
    self.stamp = stamp
  }
}

/// Explicitly requested, exact-crop learning. Only a policy produced here
/// from current ordinary evidence can be published with a live birth.
package actor StudioRankingService {
  private let library: DrawingLibrary
  private var cached: StudioRankingPolicy?
  package init(library: DrawingLibrary) { self.library = library }

  package func reserveTrial(_ trial: UUID, photos: [PhotoRef]) async throws -> [PhotoRef: ExchangeDigest] {
    try await library.open()
    let revision = try await library.recordRevision()
    let links = try await Self.links(in: library)
    return try await library.rankingGroups(links, selected: photos, trial: trial,
      reserving: true, expected: revision).selected
  }

  package func confirmTrial(_ trial: UUID, reservations: [PhotoRef: ExchangeDigest]) async throws {
    try await library.open()
    let revision = try await library.recordRevision()
    let links = try await Self.links(in: library)
    let verified = try await library.rankingGroups(links, selected: Array(reservations.keys),
      trial: trial, reserving: false, expected: revision)
    guard !reservations.isEmpty, verified.selected == reservations else { throw StudioRankingError.stale }
  }

  package func freeze(in record: PopulationRecord, style: StrokeStyle, trial: UUID? = nil, seed: UInt64 = 1,
    support: Set<UUID>? = nil, slate: [[UUID]] = [], origin: StudioDecision.Origin? = nil) async throws -> StudioRankingTask {
    try await prepare(record, style: style, trial: trial, seed: seed, support: support, slate: slate, origin: origin).0
  }

  private func prepare(_ record: PopulationRecord, style: StrokeStyle, trial: UUID?, seed: UInt64,
    support: Set<UUID>?, slate: [[UUID]], origin: StudioDecision.Origin?) async throws -> (StudioRankingTask, StudioRankingStamp) {
    try Task.checkCancellation()
    try await library.open()
    let revision = try await library.recordRevision()
    let authoritative = try await StudioPopulationStore(library: library).population(record.summary)
    guard authoritative.poolDigest == record.poolDigest, style.nominalLineWidth == authoritative.pool.fieldWidth,
      trial != nil || (support == nil && (origin == nil || origin == .operatorInput)) else {
      throw StudioRankingError.invalid
    }
    let summary = authoritative.summary
    let photo = try await library.photo(summary.photo)
    let original = try StudioPhotoStore.original(photo)
    let raster = authoritative.pool.raster
    let field = try PopulationNativeProducer.fieldExtent(for: raster)
    guard let input = try PortraitDrawingImages.input(raster: raster, field: field, data: original, photo: photo,
      identity: .init(issuer: summary.photo.issuer, revision: summary.root)) else { throw StudioRankingError.unavailable }
    let context = try StudioComparisonContext(input: input, field: field, style: style, requestedSize: nil)
    var history = try await StudioDecisionStore(library: library).history(for: summary.photo)
    let programs = try await history.verify(in: library, excluded: library.photoMetadata(summary.photo).excluded,
      trial: trial, collect: context)
    let actual = origin ?? (trial == nil ? .operatorInput : .fixture)
    let chosen = trial == nil ? history.eligible : history.trialRows
    guard trial != nil || !chosen.isEmpty else { throw StudioRankingError.unavailable }
    guard chosen.allSatisfy({ $0.origin == actual }), !history.events.contains(where: {
      $0.presentation?.context == context && history.reasons[$0.id] == .unavailable
    }) else { throw StudioRankingError.unavailable }
    var queries = [[DrawingProgram]]()
    for ids in slate {
      var pair = [DrawingProgram]()
      for id in ids {
        try Task.checkCancellation()
        guard let member = authoritative.search.population.first(where: { $0.id == id }) else {
          throw StudioRankingError.invalid
        }
        let draft = try await PopulationNativeDrawing.draft(in: library, record: authoritative,
          member: member, source: original, style: style, budget: context.budget)
        pair.append(draft.drawing.program)
      }
      queries.append(pair)
    }
    let links = try await Self.links(in: library)
    let (grouping, stamp) = try await Self.groupingAndStamp(links, for: authoritative,
      trial: trial, expected: revision, in: library)
    let task = try StudioRankingTask(context: context, grouping: grouping, events: history.events,
      image: StudioRanking.Image(raster: raster), programs: programs, trial: trial, origin: actual,
      support: support ?? [], slate: slate, slatePrograms: queries, seed: seed, curation: stamp.curation)
    try await Self.validate(stamp, in: library)
    return (task, stamp)
  }

  /// Use a clean task for offline inspection. Before using evidence live,
  /// repeat the source, grid, ledger and reservation checks against its owner.
  package func validate(_ task: StudioRankingTask, in record: PopulationRecord, style: StrokeStyle) async throws {
    let current = try await freeze(in: record, style: style, trial: task.trial, seed: task.seed,
      support: task.trial == nil ? nil : Set(task.support), slate: task.slate, origin: task.origin)
    guard try current.bytes == task.bytes else { throw StudioRankingError.stale }
  }

  package func fit(in record: PopulationRecord, style: StrokeStyle) async throws -> StudioRankingPolicy {
    if let cached, cached.stamp.round == record.summary.id, cached.context.style == style {
      do {
        try await validate(cached, in: record, style: style)
        return cached
      } catch StudioRankingError.stale {
        self.cached = nil
      }
    }
    let (task, stamp) = try await prepare(record, style: style, trial: nil, seed: 1, support: nil, slate: [], origin: nil)
    guard Self.ordinary(task) else { throw StudioRankingError.unavailable }
    let data = try task.bytes
    let pin = ExchangeDigest.hash(data)
    let model = try task.operatorModel()
    struct Policy: Codable { let semantic: ExchangeDigest; let model: StudioRanking.Model }
    let policy = try ExchangeDigest.hash(DrawingArtifactCoding.encoder().encode(Policy(semantic: task.semantic, model: model)))
    let activated = try await Self.retain(data, pin: pin, expected: stamp, record: record, in: library)
    let value = StudioRankingPolicy(model: model, task: pin, policy: policy, context: task.context, stamp: activated)
    try await validate(value, in: record, style: style)
    cached = value
    return value
  }

  private static func ordinary(_ task: StudioRankingTask) -> Bool {
    task.trial == nil && task.origin == .operatorInput && task.events.allSatisfy {
      if case .trial = $0.purpose { return false }
      return true
    }
  }

  private static func receipt(_ pin: ExchangeDigest, photo: PhotoRef) -> DrawingLibraryRecord {
    let kind = "studio.ranking-task/1"
    return .init(kind: kind, id: PortraitVectorizer.stableID("\(kind)|\(pin)"),
      payload: Data("{\"task\":\"\(pin)\"}".utf8), photos: [photo], assets: [pin])
  }

  /// The audit copy lives in the same ordinary Library as the answers.
  /// A later change to the roster or exclusion invalidates activation, but
  /// does not silently change the evidence for an already published child.
  private static func retain(_ data: Data, pin: ExchangeDigest, expected: StudioRankingStamp,
    record: PopulationRecord, in library: isolated DrawingLibrary) throws -> StudioRankingStamp {
    try library.open()
    try validate(expected, in: library)
    let row = receipt(pin, photo: record.summary.photo)
    if let old = try library.record(row.key, maximumPayloadBytes: 4096) {
      guard old == row, try library.asset(pin, maximumBytes: 128 << 20) == data else {
        throw StudioRankingError.invalid
      }
    } else {
      let asset = try ExchangeAsset(bytes: data, mediaType: "application/octet-stream", encoding: "opaque")
      try Task.checkCancellation()
      try library.commitRecords([row], assets: [.init(descriptor: .init(asset: asset), bytes: data)],
        intent: .init(id: row.id), immutableKinds: [row.kind], ifUnchanged: expected.revision)
      // A matching journal receipt proves an earlier transaction, not that
      // the row is still present after an independent removal.
      guard try library.record(row.key, maximumPayloadBytes: 4096) == row else {
        throw StudioRankingError.invalid
      }
    }
    return try stamp(for: record, in: library)
  }

  /// Audit only. Activation always requires a new live eligibility check.
  package func retainedTask(_ pin: ExchangeDigest) async throws -> StudioRankingTask {
    let data = try await library.asset(pin, maximumBytes: 128 << 20)
    let task = try StudioRankingTask.verify(data: data, expected: pin)
    let row = Self.receipt(pin, photo: task.context.photo)
    guard Self.ordinary(task), task.informative > 0,
      try await library.record(row.key, maximumPayloadBytes: 4096) == row else { throw StudioRankingError.invalid }
    return task
  }

  package func validate(_ policy: StudioRankingPolicy, in record: PopulationRecord, style: StrokeStyle) async throws {
    try await Self.validate(policy, in: library, record: record, style: style)
  }

  /// Registry writes can occur without a catalog revision change. Capture
  /// both authorities in the same Library turn as the group closure.
  private static func groupingAndStamp(_ links: StudioGroupingLinks, for record: PopulationRecord,
    trial: UUID?, expected: DrawingLibraryRevision, in library: isolated DrawingLibrary) throws
    -> (StudioGrouping, StudioRankingStamp) {
    let grouping = try library.rankingGroups(links, selected: [record.summary.photo],
      trial: trial, reserving: false, expected: expected)
    let stamp = try stamp(for: record, in: library)
    guard stamp.revision == expected else { throw StudioRankingError.stale }
    return (grouping, stamp)
  }

  private static func stamp(for record: PopulationRecord, in library: isolated DrawingLibrary) throws -> StudioRankingStamp {
    let photo = record.summary.photo
    let head = try library.record(StudioDecisionStore.key(photo), maximumPayloadBytes: 4096)
    return try .init(revision: library.recordRevision(), curation: library.photoMetadataRevision(),
      registry: library.rankingRegistryStamp(), head: head.map { .hash($0.payload) }, photo: photo,
      round: record.summary.id, pool: record.poolDigest)
  }

  package static func validate(_ stamp: StudioRankingStamp, in library: isolated DrawingLibrary) throws {
    try Task.checkCancellation()
    let head = try library.record(StudioDecisionStore.key(stamp.photo), maximumPayloadBytes: 4096)
    guard try library.recordRevision() == stamp.revision,
      try library.photoMetadataRevision() == stamp.curation,
      try library.rankingRegistryStamp() == stamp.registry,
      head.map({ ExchangeDigest.hash($0.payload) }) == stamp.head else { throw StudioRankingError.stale }
  }

  package static func validate(_ policy: StudioRankingPolicy, in library: isolated DrawingLibrary,
    record: PopulationRecord, style: StrokeStyle) throws {
    try validate(policy.stamp, in: library)
    guard policy.context.style == style, record.summary.id == policy.stamp.round,
      record.poolDigest == policy.stamp.pool, policy.context.photo == record.summary.photo else {
      throw StudioRankingError.stale
    }
  }

  package func advance(_ policy: StudioRankingPolicy, child: PopulationRecord) async throws -> StudioRankingPolicy {
    let stamp = try await Self.advance(policy, child: child, in: library)
    let next = StudioRankingPolicy(model: policy.model, task: policy.task, policy: policy.policy,
      context: policy.context, stamp: stamp)
    cached = next
    return next
  }

  private static func advance(_ policy: StudioRankingPolicy, child: PopulationRecord,
    in library: isolated DrawingLibrary) throws -> StudioRankingStamp {
    let old = policy.stamp
    let next = try stamp(for: child, in: library)
    guard child.summary.previous == old.round, child.summary.photo == old.photo,
      child.summary.task == policy.task, child.summary.policy == policy.policy, next.pool == old.pool,
      old.revision.identity == next.revision.identity, next.revision.revision == old.revision.revision + 1,
      next.curation == old.curation, next.registry == old.registry, next.head == old.head,
      let row = try library.record(.init(kind: StudioPopulationStore.populationKind, id: child.summary.id)),
      try StudioPopulationStore.manifest(row).summary == child.summary else { throw StudioRankingError.stale }
    return next
  }
}

extension StudioRankingService {
  /// A cold freeze closes the complete grouping inventory before curation.
  /// Capture sessions come from the immutable capture or collection receipt,
  /// independently of later edits to the operator's session field.
  private static func links(in library: isolated DrawingLibrary) throws -> StudioGroupingLinks {
    struct Recovered: Decodable { let captureProvenance: StudioCaptureProvenance }
    var result = StudioGroupingLinks()
    var count = 0
    for kind in [StudioPhotoReceipt.kind, StudioPopulationStore.populationKind, StudioPopulationStore.reviewKind,
      StudioDecisionStore.kind] {
      var cursor: DrawingLibraryRecordCursor?
      repeat {
        try Task.checkCancellation()
        let page = try library.records(kind: kind, limit: 16, after: cursor, maximumPayloadBytes: 16 << 20)
        for row in page.entries {
          count += 1
          guard count <= 100_000, row.photos.count == 1, let photo = row.photos.first else {
            throw StudioRankingError.unavailable
          }
          switch kind {
          case StudioPhotoReceipt.kind:
            let receipt = try JSONDecoder().decode(StudioPhotoReceipt.self, from: row.payload)
            guard try receipt.record() == row else { throw StudioRankingError.invalid }
            switch receipt.occurrence {
            case .imported: break
            case .captured(let id):
              let stored = try library.photo(photo)
              guard stored.record.original.object == receipt.original,
                let bytes = stored.assets.first(where: { $0.descriptor.asset != stored.record.original })?.bytes,
                let facts = (try? JSONDecoder().decode(StudioCaptureProvenance.self, from: bytes))
                  ?? (try? JSONDecoder().decode(Recovered.self, from: bytes).captureProvenance),
                facts.photoID == id, try ExchangeDigest.hash(facts.validatedBytes()) == receipt.facts else {
                throw StudioRankingError.invalid
              }
              result.sessions[photo, default: []].insert("capture:" + facts.captureSessionID.uuidString)
            case .collection(let collection, let entry):
              guard let asset = receipt.manifest else { throw StudioRankingError.invalid }
              let manifest = try StudioPhotoCollection.validatedManifest(library.asset(asset, maximumBytes: 4_000_000))
              guard manifest.id == collection, let selected = manifest.entries.first(where: { $0.id == entry }),
                try selected.facts == receipt.facts, selected.sha256 == receipt.original.description else {
                throw StudioRankingError.invalid
              }
              if let session = selected.sessionID { result.sessions[photo, default: []].insert(session) }
            }
          case StudioPopulationStore.populationKind:
            let manifest = try StudioPopulationStore.manifest(row)
            result.pools[photo, default: []].insert(manifest.pool)
          case StudioPopulationStore.reviewKind:
            if try !StudioPopulationStore.decodeReview(row).events.isEmpty { result.observed.insert(photo) }
          default:
            let event = try JSONDecoder().decode(StudioDecision.self, from: row.payload)
            guard event.id == row.id, event.photo == photo else { throw StudioRankingError.invalid }
            result.observed.insert(photo)
            if let presentation = event.presentation {
              try presentation.validate()
              result.pairs.append(presentation)
            }
          }
        }
        cursor = page.next
      } while cursor != nil
    }
    return result
  }
}
