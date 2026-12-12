import DrawingLibrary
import CoreGraphics
import Foundation
import Observation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary

/// An immutable vector preview. The display and native producer use exactly
/// the same ordered paths. Zooming never requests a new population.
struct PopulationSheet: @unchecked Sendable {
  let record: PopulationRecord
  let paths: [UUID: CGPath]

  init(_ record: PopulationRecord) throws {
    self.record = record
    var previews = [UUID: CGPath]()
    for member in record.search.members {
      try Task.checkCancellation()
      let path = CGMutablePath()
      let lines = try record.pool.isHistorical ? record.index.paths(for: member) : record.index.checkedPaths(for: member)
      for line in lines {
        path.move(to: line[0])
        for point in line.dropFirst() { path.addLine(to: point) }
      }
      previews[member.id] = path.copy()
    }
    paths = previews
  }
}

@MainActor @Observable
package final class PopulationWorkspace {
  package var options = FlowAuthoringRenderer.analysisOptions
  package var study = PopulationStudy.styles
  package var fixedRounds = 0
  package var usePreference = false
  package var rounds: [PopulationSummary] = []
  var historyIssue: String?
  package var memberCounts: [UUID: Int] = [:]
  var seconds = 3
  var breederCount = 0
  var runStep = 0
  static let runLimit = 12
  var clock: Task<Void, Never>?
  var clockID: UUID?
  var playing: Bool { clockID != nil }
  var canContinue: Bool { breederCount > 0 && !playing && parentIDs.isEmpty }

  func pause() {
    clockID = nil
    clock?.cancel()
    clock = nil
  }

  func stopClock() {
    pause()
    breederCount = 0
    runStep = 0
  }

  func remember(_ summary: PopulationSummary) {
    if let n = summary.memberCount { memberCounts[summary.id] = n }
    if !rounds.contains(where: { $0.id == summary.id }) { rounds.insert(summary, at: 0) }
  }
  package var retentionRevision: UInt64 = 0
  package var selectedID: UUID? { sheet?.record.summary.id }
  package var review: PopulationReview?
  package var members: [PopulationMember] { sheet?.record.search.members ?? [] }
  package let worker: FlowAuthoringRenderer
  var sheet: PopulationSheet?
  var working: Task<PopulationSheet, Error>?
  var parentIDs: Set<UUID> {
    Set(review?.labels.compactMap { $0.value == .parent ? $0.key : nil } ?? [])
  }

  init(worker: FlowAuthoringRenderer) { self.worker = worker }

  func setup(_ options: PortraitAnalysisOptions) {
    stopClock()
    sheet = nil
    review = nil
    self.options = options
  }

  func display(_ next: PopulationSheet) {
    sheet = next
    review = next.record.review
    options = next.record.summary.options
    remember(next.record.summary)
  }

  var current: PopulationRecord? {
    guard var record = sheet?.record, let review, review.round == record.summary.id else { return nil }
    record.review = review
    return record
  }
}

extension FlowAuthoringRenderer {
  func preparedSource(data: Data) async throws -> PortraitSourcePreparation {
    try await preparationCache.preparedSource(data: data)
  }

  func population(photo: PhotoRef, data: Data, options: PortraitAnalysisOptions,
    study: PopulationStudy, rounds: Int, learn: Bool, parent: PopulationRecord?, store: FlowPortfolioStore,
    seed: UInt64, width: Double, automaticCount: Int = 0) async throws -> PopulationSheet {
    try Task.checkCancellation()
    let preference = learn && (rounds > 0 || automaticCount > 0) && (parent != nil || study == .styles)
      ? try await store.populationPreference() : nil
    let pool: PortraitLinePool, index: PopulationIndex, digest: ExchangeDigest
    var search: PopulationSearch
    var selected: [UUID] = []
    let id = UUID(), depth = (parent?.summary.depth ?? -1) + 1
    var newPool: DrawingLibraryClosureAsset?
    var poolKey: PortraitSourcePreparation.Key?
    if let parent {
      guard parent.summary.photo == photo, parent.summary.options == options else { throw PopulationError.invalidHistory }
      pool = parent.pool
      index = parent.index
      digest = parent.poolDigest
      let labels = parent.review.labels
      guard !pool.isHistorical, pool.fieldWidth == width else { throw PopulationError.archived }
      let parents: [PopulationMember]
      if automaticCount > 0 {
        // Only rank descendants of the last human selection. In particular a
        // clock tick never reseeds the pool or writes a synthetic preference.
        let eligible = parent.search.members.filter {
          $0.isReference != true && labels[$0.id] != .reject && $0.lines.count > 1
        }
        parents = eligible.enumerated().sorted { a, b in
          let lhs = preference?.selectionScore(a.element.metrics) ?? a.element.metrics.score
          let rhs = preference?.selectionScore(b.element.metrics) ?? b.element.metrics.score
          if lhs != rhs { return lhs > rhs }
          if a.element.metrics.score != b.element.metrics.score { return a.element.metrics.score > b.element.metrics.score }
          return a.offset < b.offset
        }.prefix(automaticCount).map(\.element)
        guard !parents.isEmpty else { throw PopulationError.noVariation }
      } else {
        parents = parent.search.members.filter { labels[$0.id] == .parent }
      }
      selected = parents.map(\.id)
      var engine = PortraitEvolution(index: index, seed: seed, preference: preference)
      search = try engine.evolve(parents: parents, rounds: rounds)
      if automaticCount > 0 { search.breederPreference = preference }
    } else {
      let key = PortraitSourcePreparation.Key(data: data, sourcePixelExtent: nil)
      if let cached = lastPool, cached.key == key, cached.options == options, cached.photo == photo, cached.pool.fieldWidth == width {
        pool = cached.pool
        index = cached.index
        digest = cached.digest
      } else {
        let source = try await preparedSource(data: data)
        let raster = try PortraitImageAnalyzer.analyze(preparedSource: source, options: options, maximumDimension: 320)
        try Task.checkCancellation()
        pool = try PortraitLinePool(raster: raster, width: width)
        index = try pool.indexed()
        let asset = try FlowPortfolioStore.populationAsset(pool)
        digest = asset.descriptor.asset.object
        newPool = asset
        poolKey = key
      }
      var engine = PortraitEvolution(index: index, seed: seed, preference: preference)
      search = try engine.start(study: study, rounds: rounds)
    }
    let title = depth == 0 ? study.title : "Generation \(depth + 1)"
    let summary = PopulationSummary(id: id, photo: photo, title: title, previous: parent?.summary.id,
      createdAt: Date(), options: options, depth: depth, root: parent?.summary.root,
      memberCount: search.members.count, breeders: selected, automatic: automaticCount > 0,
      selectionModel: automaticCount == 0 ? nil : preference?.isTrained == true ? "Local preference" : "Fixed score")
    let record = PopulationRecord(summary: summary, pool: pool, index: index, poolDigest: digest, search: search,
      decisionIDs: parent?.review.events.map(\.id) ?? [],
      review: PopulationReview(round: id, members: search.members))
    let result = try PopulationSheet(record)
    try Task.checkCancellation()
    try await store.publishPopulation(record, newPool: newPool)
    if let newPool, let poolKey {
      lastPool = (photo, poolKey, options, pool, index, newPool.descriptor.asset.object)
    }
    return result
  }

  func restore(_ summary: PopulationSummary, store: FlowPortfolioStore) async throws -> PopulationSheet {
    try await PopulationSheet(store.population(summary))
  }
}

extension FlowAuthoringModel {
  package func newPopulation() {
    guard !isBusy, !needsRecovery else { return }
    population.setup(population.options)
    stage = .explore
  }

  package func generatePopulation(evolving: Bool = false, seed: UInt64 = .random(in: 1...UInt64.max),
    clockID: UUID? = nil, automaticCount: Int = 0) async {
    guard acceptsChanges, !isBusy, !needsRecovery, let photo = currentPhotoRef, let data = sourceData,
      let store, stage == .explore else { return }
    let parent = evolving ? population.current : nil
    if let clockID {
      guard population.clockID == clockID else { return }
    } else if automaticCount != 0 { return }
    if evolving && (parent == nil || (population.parentIDs.isEmpty && automaticCount == 0)) { return }
    let width = strokeStyle.nominalLineWidth
    let options = population.options, study = population.study, rounds = population.fixedRounds
    let worker = population.worker, learn = population.usePreference
    await runPopulation(photo: photo, clockID: clockID, status: evolving ? "Evolving the selected strokes…" : "Preparing the shared line pool…") {
      try await worker.population(photo: photo, data: data, options: options, study: study,
        rounds: rounds, learn: learn, parent: parent, store: store, seed: seed, width: width, automaticCount: automaticCount)
    }
  }

  @discardableResult package func openPopulation(_ id: UUID, photo: PhotoRef) async -> Bool {
    guard let summary = population.rounds.first(where: { $0.id == id && $0.photo == photo }),
      let store, !needsRecovery else { return false }
    if currentPhotoRef != photo || stage != .explore {
      guard await selectPhoto(photo, preservingPreviousPhotoOnFailure: true) == nil else { return false }
    }
    guard currentPhotoRef == photo, !Task.isCancelled else { return false }
    let worker = population.worker
    let published = await runPopulation(photo: photo, status: "Opening generation…") {
      try await worker.restore(summary, store: store)
    }
    return published && currentPhotoRef == photo && population.selectedID == id && error == nil && !Task.isCancelled
  }

  @discardableResult private func runPopulation(photo: PhotoRef, clockID: UUID? = nil, status: String,
    operation: @escaping @Sendable () async throws -> PopulationSheet) async -> Bool {
    var published = false
    invalidateGeneration(includingAcquisition: clockID == nil)
    let intent = generationIntentRevision, presentation = photoPresentationRevision
    let current: @MainActor () -> Bool = {
      self.acceptsChanges && self.currentPhotoRef == photo && self.generationIntentRevision == intent && self.stage == .explore
        && self.photoPresentationRevision == presentation && (clockID == nil || self.population.clockID == clockID)
    }
    await perform(status, autosave: false, isStillCurrent: current) {
      guard current() else { return }
      self.generationActive = true
      let task = Task.detached(priority: .userInitiated, operation: operation)
      self.population.working = task
      defer {
        self.population.working = nil
        self.generationActive = false
      }
      let output = try await task.value
      // Navigation can race the final Library transaction. Preserve committed
      // history, but never replace a more recent photo or crop on screen.
      self.population.remember(output.record.summary)
      guard current(), !task.isCancelled else { return }
      self.population.display(output)
      published = true
    }
    return published && current()
  }

  package func judgePopulation(_ vote: PopulationVote, targets: [UUID]) async {
    guard acceptsChanges, !needsRecovery, !isBusy, let store, let record = population.current,
      stage == .explore, record.summary.photo == currentPhotoRef, !record.pool.isHistorical, vote != .save,
      targets.allSatisfy(record.review.offered.contains) else { return }
    population.stopClock()
    let event = PopulationDecision(vote, targets)
    await perform("Saving your judgment…") {
      let next = try await store.recordDecision(event, in: record)
      if self.population.selectedID == next.round { self.population.review = next }
    }
  }

  package func savePopulationMember(_ id: UUID) async -> DrawingRef? {
    guard acceptsChanges, !needsRecovery, !isBusy, let store, let record = population.current,
      stage == .explore, record.summary.photo == currentPhotoRef, let data = sourceData,
      let member = record.search.members.first(where: { $0.id == id }) else { return nil }
    population.stopClock()
    if let saved = record.review.events.first(where: { $0.vote == .save && $0.targets == [id] }) { return saved.drawing }
    guard !record.pool.isHistorical, record.pool.fieldWidth == strokeStyle.nominalLineWidth else {
      error = PopulationError.archived.localizedDescription
      return nil
    }
    let style = strokeStyle, width = nominalPenWidthMM, intent = photoPresentationRevision
    // Recovery replays the same transaction and exact review bytes.
    let eventID = UUID(), eventDate = Date()
    var saved: DrawingRef?
    await perform("Saving drawing…", replayAfterPartialCommit: true) {
      let prepared = try await PopulationNativeDrawing.prepare(in: store.library, photo: record.summary.photo,
        source: data, raster: record.pool.raster, paths: record.index.checkedPaths(for: member),
        style: style, nominalPenWidthMM: width, title: member.name,
        provenance: record.provenance(member), candidateID: member.id, inputID: record.summary.root)
      let next = try await store.retainPopulationMember(member.id, prepared: prepared,
        eventID: eventID, eventDate: eventDate, in: record)
      self.population.retentionRevision &+= 1
      if self.population.selectedID == next.round { self.population.review = next }
      saved = prepared.reference
    }
    guard intent == photoPresentationRevision, population.selectedID == record.summary.id, acceptsChanges else { return nil }
    return saved
  }
}
