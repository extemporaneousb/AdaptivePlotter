import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary

/// Only a publication error crosses into the autosave retry queue. The
/// renderer must never run inference or assign another birth ID on retry.
struct PendingPopulationPublication: Error {
  let failure: any Error
  let sheet: PopulationSheet
  let asset: DrawingLibraryClosureAsset?
  let store: StudioPopulationStore
  let corpus: PortraitCorpusCapture?
  let ranking: StudioRankingPolicy?
  let parent: PopulationRecord?

  func retry() async throws -> PopulationSheet {
    try await store.publishPopulation(sheet.record, newPool: asset, using: ranking, parent: parent)
    let latest = try await store.population(sheet.record.summary)
    let recovered = try PopulationSheet(latest, useRetainedGeometry: true, profile: sheet.style.penProfileID,
      nominalPenWidthMM: sheet.nominalPenWidthMM)
    await PopulationTrace.shared.birth(latest)
    await corpus?.finish()
    return recovered
  }
}

/// One analyzed crop. Studies with identical sources share an index. Branches
/// with different sources reuse the closest bank, never the wrong line IDs.
struct PopulationCropCache {
  struct Key: Equatable {
    let source: PortraitSourcePreparation.Key
    let options: PortraitAnalysisOptions
  }
  struct Entry {
    let pool: PortraitLinePool
    let index: PopulationIndex
    let digest: ExchangeDigest
    // The first preview may have prepared a pool that isn't in the library yet.
    var unpublished: DrawingLibraryClosureAsset?
  }
  let key: Key
  let raster: PortraitRaster
  let width: Double
  var entries: [[PopulationMarkSource]: Entry] = [:]

  func closest(to sources: [PopulationMarkSource]) -> PortraitLinePool? {
    let requested = Set(sources)
    return entries.max {
      requested.intersection($0.key).count < requested.intersection($1.key).count
    }?.value.pool
  }
}

enum StudioDrawingSet: Sendable {
  case artist(PopulationMarkSource)
  case styles(count: Int, avoiding: [[Int]])
  case variations(count: Int, source: UUID)
}

private struct OmissionComparisonLimit: LocalizedError {
  var errorDescription: String? {
    "This pair is too dense for Compare A/B. Crop closer or turn off Draw background."
  }
}

extension PortraitAuthoringRenderer {
  func preparedSource(data: Data) async throws -> PortraitSourcePreparation {
    try await preparationCache.preparedSource(data: data)
  }

  func population(photo: PhotoRef, data: Data, options: PortraitAnalysisOptions,
    study: PopulationStudy, rounds requestedRounds: Int, parent: PopulationRecord?, store: StudioPopulationStore,
    seed: UInt64, width: Double, automatic: Bool = false, visibleIDs: [UUID]? = nil,
    retainedCrop: PortraitRaster? = nil, inference: SwiftSketchInference = .shared,
    id: UUID = UUID(), corpus: PortraitCorpusCapture? = nil, ranking: PopulationRanking? = nil,
    request: StudioDrawingSet? = nil, profile: PenProfileID = PopulationIndex.referenceProfile,
    nominalPenWidthMM: Double? = nil
  ) async throws -> PopulationSheet {
    do {
      let output = try await makePopulation(photo: photo, data: data, options: options, study: study,
        rounds: requestedRounds, parent: parent, store: store, seed: seed, width: width,
        automatic: automatic, visibleIDs: visibleIDs, retainedCrop: retainedCrop, inference: inference,
        id: id, corpus: corpus, ranking: ranking, request: request,
        profile: profile, nominalPenWidthMM: nominalPenWidthMM)
      await corpus?.finish()
      return output
    } catch let pending as PendingPopulationPublication { throw pending }
    catch {
      await corpus?.finish(rejecting: error)
      throw error
    }
  }

  private func makePopulation(photo: PhotoRef, data: Data, options: PortraitAnalysisOptions,
    study: PopulationStudy, rounds requestedRounds: Int, parent: PopulationRecord?,
    store: StudioPopulationStore, seed: UInt64, width: Double, automatic: Bool, visibleIDs: [UUID]?,
    retainedCrop: PortraitRaster?, inference: SwiftSketchInference, id: UUID, corpus: PortraitCorpusCapture?,
    ranking: PopulationRanking?, request: StudioDrawingSet?,
    profile: PenProfileID, nominalPenWidthMM: Double?
  ) async throws -> PopulationSheet {
    try Task.checkCancellation()
    let capture = corpus?.sink
    let coldStart = parent == nil && (study.paired || study == .audition)
    let rounds = coldStart ? 0 : requestedRounds
    var active = ranking, fallback: String?
    let pool: PortraitLinePool, index: PopulationIndex, digest: ExchangeDigest
    let search: PopulationSearch
    var selected: [UUID] = []
    let depth = (parent?.summary.depth ?? -1) + 1
    var newPool: DrawingLibraryClosureAsset?
    var poolKey: PopulationCropCache.Key?
    if let parent {
      guard parent.summary.photo == photo, parent.summary.options == options else { throw PopulationError.invalidHistory }
      pool = parent.pool
      index = parent.index
      digest = parent.poolDigest
      guard !pool.isHistorical, pool.fieldWidth == width else { throw PopulationError.archived }
      var engine = PortraitEvolution(index: index, seed: seed)
      if case let .variations(count, source) = request {
        search = try engine.variations(of: source, count: count, after: parent.search, killed: parent.review.killed)
        selected = [source]
      } else {
        if let ranking {
          do {
            try await ranking.service.validate(ranking.policy, in: parent, style: ranking.style)
          } catch is CancellationError { throw CancellationError() }
          catch {
            if PortraitAuthoringModel.isOwnershipFailure(error) { throw error }
            active = nil
            fallback = error.localizedDescription
          }
        }
        let result: (search: PopulationSearch, breeders: [UUID])
        if let candidate = active {
          do {
            result = try engine.birth(after: parent.search, killed: parent.review.killed,
              rounds: rounds, visibleIDs: visibleIDs, scorer: .learned(candidate.policy.model))
          } catch is CancellationError { throw CancellationError() }
          catch {
            active = nil
            fallback = error.localizedDescription
            engine = PortraitEvolution(index: index, seed: seed)
            result = try engine.birth(after: parent.search, killed: parent.review.killed,
              rounds: rounds, visibleIDs: visibleIDs, scorer: .fixed)
          }
        } else {
          result = try engine.birth(after: parent.search, killed: parent.review.killed,
            rounds: rounds, visibleIDs: visibleIDs, scorer: fallback == nil ? nil : .fixed)
        }
        (search, selected) = result
      }
    } else {
      let key = PopulationCropCache.Key(source: .init(data: data, sourcePixelExtent: nil), options: options)
      let crop = retainedCrop == nil && populationCache?.key == key ? populationCache : nil
      let cache = crop?.width == width ? crop : nil
      let sources = PopulationMarkSource.sources(for: study)
      if let cached = cache?.entries[sources],
        cached.pool.matches(study: study, runtime: try await study.modelRuntime(using: inference)) {
        pool = cached.pool
        index = cached.index
        digest = cached.digest
        newPool = cached.unpublished
        poolKey = key
        await pool.recordModelReuse(source: data, capture: capture)
      } else {
        let previous = cache?.closest(to: sources)
        let raster: PortraitRaster
        if let retainedCrop { raster = retainedCrop }
        else if let crop { raster = crop.raster }
        else {
          let source = try await preparedSource(data: data)
          raster = try PortraitImageAnalyzer.analyze(preparedSource: source, options: options, maximumDimension: 320)
        }
        try Task.checkCancellation()
        pool = try await PortraitLinePool.prepare(raster: raster, width: width, study: study,
          extending: previous, source: data, inference: inference, capture: capture)
        index = try pool.indexed()
        let asset = try StudioPopulationStore.populationAsset(pool)
        digest = asset.descriptor.asset.object
        newPool = asset
        if retainedCrop == nil { poolKey = key }
      }
      var engine = PortraitEvolution(index: index, seed: seed)
      if case let .artist(artist) = request {
        search = try engine.artistRange(artist)
      } else if case let .styles(count, previous) = request {
        search = try engine.explore(count: count, avoiding: previous)
      } else {
        search = try engine.initialPopulation(study: study, rounds: rounds)
      }
    }
    let focused = search.lineage?.variationSource != nil
    let title = focused ? "Variations" : depth == 0 ? (search.selectedArtist?.title ?? study.title) : "Birth \(depth)"
    let policy = study == .audition ? "Style rotation" : "Random mates"
    let control = focused ? "selected-variations/1" : rounds == 0 && fallback == nil ? "unscored/1" : "fixed/1"
    let summary = PopulationSummary(id: id, photo: photo, title: title, previous: parent?.summary.id,
      createdAt: Date(), options: options, depth: depth, root: parent?.summary.root,
      memberCount: search.members.count, createdCount: parent == nil ? search.population.count : focused ? search.members.count : 1,
      breeders: selected, automatic: automatic,
      selectionModel: focused ? "Selected drawing" : parent == nil ? nil : selected.isEmpty ? "Migration" : selected.count == 1 ? "Single survivor" : policy,
      task: active?.policy.task, policy: active?.policy.policy ?? .hash(Data(control.utf8)))
    let record = PopulationRecord(summary: summary, pool: pool, index: index, poolDigest: digest, search: search,
      decisionIDs: parent?.review.events.map(\.id) ?? [],
      review: PopulationReview(round: id, search: search, previous: parent?.review))
    var result = try PopulationSheet(record, profile: profile, nominalPenWidthMM: nominalPenWidthMM)
    // Require both complete compiled sides before publication. Never trim
    // either program to fit a smaller comparison budget after review.
    if search.study == .omission {
      for member in search.members {
        guard let artwork = result.artwork(for: member) else { throw PopulationError.invalidHistory }
        do {
          try ArtistHost.validateBudget(StrokeCompiler.decompile(artwork.program),
            budget: StudioComparisonContext.limits, target: nil)
        } catch is ArtistDiagnostic { throw OmissionComparisonLimit() }
      }
    }
    try Task.checkCancellation()
    if let poolKey, let newPool {
      if populationCache?.key != poolKey || populationCache?.width != width {
        populationCache = PopulationCropCache(key: poolKey, raster: pool.raster, width: width)
      }
      populationCache?.entries[PopulationMarkSource.sources(for: study)] = .init(pool: pool, index: index,
        digest: digest, unpublished: newPool)
    }
    if case .artist = request { return result }
    try await publish(result, newPool: newPool, store: store, corpus: corpus, ranking: active?.policy, parent: parent)
    if var active {
      do {
        active.policy = try await active.service.advance(active.policy, child: record)
        result.nextRanking = active
      } catch {
        if PortraitAuthoringModel.isOwnershipFailure(error) {
          throw PendingPopulationPublication(failure: error, sheet: result, asset: newPool, store: store,
            corpus: corpus, ranking: active.policy, parent: parent)
        }
        fallback = error.localizedDescription
      }
    }
    result.fallback = fallback
    await PopulationTrace.shared.birth(record)
    return result
  }

  func publishArtist(_ sheet: PopulationSheet, store: StudioPopulationStore) async throws -> PopulationSheet {
    let record = sheet.record
    let cached = populationCache?.entries[PopulationMarkSource.sources(for: record.search.study)]
    let asset = try cached?.digest == record.poolDigest ? cached?.unpublished : StudioPopulationStore.populationAsset(record.pool)
    try Task.checkCancellation()
    try await publish(sheet, newPool: asset, store: store)
    await PopulationTrace.shared.birth(record)
    return sheet
  }

  private func publish(_ sheet: PopulationSheet, newPool: DrawingLibraryClosureAsset?, store: StudioPopulationStore,
    corpus: PortraitCorpusCapture? = nil, ranking: StudioRankingPolicy? = nil, parent: PopulationRecord? = nil
  ) async throws {
    let record = sheet.record
    do { try await store.publishPopulation(record, newPool: newPool, using: ranking, parent: parent) }
    catch let refusal as StudioRankingError { throw refusal }
    catch let refused as StudioDecisionError { throw refused }
    catch is CancellationError { throw CancellationError() }
    catch {
      throw PendingPopulationPublication(failure: error, sheet: sheet, asset: newPool, store: store,
        corpus: corpus, ranking: ranking, parent: ranking == nil ? nil : parent)
    }
    let sources = PopulationMarkSource.sources(for: record.search.study)
    if newPool != nil, populationCache?.entries[sources]?.digest == record.poolDigest {
      populationCache?.entries[sources]?.unpublished = nil
    }
  }

  func restore(_ summary: PopulationSummary, store: StudioPopulationStore,
    profile: PenProfileID = PopulationIndex.referenceProfile, nominalPenWidthMM: Double? = nil) async throws -> PopulationSheet {
    try await PopulationSheet(store.population(summary), useRetainedGeometry: true,
      profile: profile, nominalPenWidthMM: nominalPenWidthMM)
  }
}
