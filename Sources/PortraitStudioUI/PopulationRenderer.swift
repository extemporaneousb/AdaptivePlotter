import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary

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
  }
  let key: Key
  let raster: PortraitRaster
  let width: Double
  var entries: [[PopulationArtist]: Entry] = [:]

  func closest(to sources: [PopulationArtist]) -> PortraitLinePool? {
    let requested = Set(sources)
    return entries.max {
      requested.intersection($0.key).count < requested.intersection($1.key).count
    }?.value.pool
  }
}

extension PortraitAuthoringRenderer {
  func preparedSource(data: Data) async throws -> PortraitSourcePreparation {
    try await preparationCache.preparedSource(data: data)
  }

  func population(photo: PhotoRef, data: Data, options: PortraitAnalysisOptions,
    study: PopulationStudy, rounds requestedRounds: Int?, learn: Bool, parent: PopulationRecord?, store: FlowPortfolioStore,
    seed: UInt64, width: Double, automatic: Bool = false, visibleIDs: [UUID]? = nil,
    retainedCrop: PortraitRaster? = nil, inference: SwiftSketchInference = .shared,
    id: UUID = UUID(), corpus: PortraitCorpusCapture? = nil
  ) async throws -> PopulationSheet {
    do {
      let output = try await makePopulation(photo: photo, data: data, options: options, study: study,
        rounds: requestedRounds, learn: learn, parent: parent, store: store, seed: seed, width: width,
        automatic: automatic, visibleIDs: visibleIDs, retainedCrop: retainedCrop, inference: inference,
        id: id, capture: corpus?.sink)
      await corpus?.finish()
      return output
    } catch {
      await corpus?.finish(rejecting: error)
      throw error
    }
  }

  private func makePopulation(photo: PhotoRef, data: Data, options: PortraitAnalysisOptions,
    study: PopulationStudy, rounds requestedRounds: Int?, learn: Bool, parent: PopulationRecord?,
    store: FlowPortfolioStore, seed: UInt64, width: Double, automatic: Bool, visibleIDs: [UUID]?,
    retainedCrop: PortraitRaster?, inference: SwiftSketchInference, id: UUID, capture: ArtistCapture?
  ) async throws -> PopulationSheet {
    try Task.checkCancellation()
    let migration = parent.map { record in
      let killed = record.review.killed
      return record.search.population.allSatisfy { killed.contains($0.id) }
    } ?? false
    let coldStart = parent == nil && (study.paired || study == .audition)
    let preference = learn && (requestedRounds != 0 || migration) && !coldStart
      ? try await store.populationTraining(for: photo).fit : nil
    let rounds = coldStart ? 0 : requestedRounds ?? preference?.recommendedRounds ?? 0
    let pool: PortraitLinePool, index: PopulationIndex, digest: ExchangeDigest
    var search: PopulationSearch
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
      var engine = PortraitEvolution(index: index, seed: seed, preference: preference)
      (search, selected) = try engine.birth(after: parent.search, killed: parent.review.killed,
        rounds: rounds, sparseChoices: parent.review.sparseChoices(in: parent.search), visibleIDs: visibleIDs)
      if migration { search.breederPreference = preference }
    } else {
      let key = PopulationCropCache.Key(source: .init(data: data, sourcePixelExtent: nil), options: options)
      let crop = retainedCrop == nil && populationCache?.key == key ? populationCache : nil
      let cache = crop?.width == width ? crop : nil
      let sources = PopulationArtist.sources(for: study)
      if let cached = cache?.entries[sources],
        cached.pool.matches(study: study, runtime: try await study.modelRuntime(using: inference)) {
        pool = cached.pool
        index = cached.index
        digest = cached.digest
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
        let asset = try FlowPortfolioStore.populationAsset(pool)
        digest = asset.descriptor.asset.object
        newPool = asset
        if retainedCrop == nil { poolKey = key }
      }
      var engine = PortraitEvolution(index: index, seed: seed, preference: preference)
      search = try engine.initialPopulation(study: study, rounds: rounds)
    }
    let title = depth == 0 ? study.title : "Birth \(depth)"
    let policy = preference?.isTrained == true ? "Fitness + variety" : study == .audition ? "Style rotation" : "Random mates"
    let summary = PopulationSummary(id: id, photo: photo, title: title, previous: parent?.summary.id,
      createdAt: Date(), options: options, depth: depth, root: parent?.summary.root,
      memberCount: search.members.count, createdCount: parent == nil ? search.population.count : 1,
      breeders: selected, automatic: automatic,
      selectionModel: parent == nil ? nil : selected.isEmpty ? "Migration" : selected.count == 1 ? "Single survivor" : policy)
    let record = PopulationRecord(summary: summary, pool: pool, index: index, poolDigest: digest, search: search,
      decisionIDs: parent?.review.events.map(\.id) ?? [],
      review: PopulationReview(round: id, search: search, previous: parent?.review))
    let result = try PopulationSheet(record)
    try Task.checkCancellation()
    try await store.publishPopulation(record, newPool: newPool)
    await PopulationTrace.shared.birth(record)
    if let newPool, let poolKey, !Task.isCancelled {
      if populationCache?.key != poolKey || populationCache?.width != width {
        populationCache = PopulationCropCache(key: poolKey, raster: pool.raster, width: width)
      }
      populationCache?.entries[PopulationArtist.sources(for: study)] = .init(pool: pool, index: index,
        digest: newPool.descriptor.asset.object)
    }
    return result
  }

  func restore(_ summary: PopulationSummary, store: FlowPortfolioStore) async throws -> PopulationSheet {
    try await PopulationSheet(store.population(summary), useRetainedGeometry: true)
  }
}
