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

  func path(for member: PopulationMember) -> CGPath? {
    if let cached = paths[member.id] { return cached }
    guard let lines = try? record.index.checkedPaths(for: member) else { return nil }
    return Self.path(lines)
  }

  private static func path(_ lines: [[CGPoint]]) -> CGPath? {
    let path = CGMutablePath()
    for line in lines {
      path.move(to: line[0])
      for point in line.dropFirst() { path.addLine(to: point) }
    }
    return path.copy()
  }

  init(_ record: PopulationRecord) throws {
    self.record = record
    var previews = [UUID: CGPath]()
    for member in record.search.members {
      try Task.checkCancellation()
      let lines = try record.pool.isHistorical ? record.index.paths(for: member) : record.index.checkedPaths(for: member)
      previews[member.id] = Self.path(lines)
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
  var canContinue: Bool { sheet?.record.search.lineage != nil && !playing }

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
    if let n = summary.drawingCount { memberCounts[summary.id] = n }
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
    let migration = parent.map { record in
      let killed = record.review.killed
      return record.search.population.allSatisfy { killed.contains($0.id) }
    } ?? false
    let preference = learn && (rounds > 0 || migration) && (parent != nil || !study.paired)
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
      guard !pool.isHistorical, pool.fieldWidth == width else { throw PopulationError.archived }
      var engine = PortraitEvolution(index: index, seed: seed, preference: preference)
      (search, selected) = try engine.birth(after: parent.search, killed: parent.review.killed,
        rounds: rounds, sparseChoices: parent.review.sparseChoices(in: parent.search))
      if migration { search.breederPreference = preference }
    } else {
      let key = PortraitSourcePreparation.Key(data: data, sourcePixelExtent: nil)
      let previous = lastPool.flatMap { cached in
        cached.key == key && cached.options == options && cached.photo == photo && cached.pool.fieldWidth == width ? cached : nil
      }
      if let cached = previous, PopulationArtist.sources(for: study).allSatisfy(cached.pool.order.contains) {
        pool = cached.pool
        index = cached.index
        digest = cached.digest
      } else {
        let raster: PortraitRaster
        if let previous { raster = previous.pool.raster }
        else {
          let source = try await preparedSource(data: data)
          raster = try PortraitImageAnalyzer.analyze(preparedSource: source, options: options, maximumDimension: 320)
        }
        try Task.checkCancellation()
        let modelPaths = study == .models ? try await PopulationSwiftSketch.paths(for: raster, width: width) : nil
        pool = try PortraitLinePool(raster: raster, width: width, study: study,
          extending: previous?.pool.bank, model: modelPaths)
        index = try pool.indexed()
        let asset = try FlowPortfolioStore.populationAsset(pool)
        digest = asset.descriptor.asset.object
        newPool = asset
        poolKey = key
      }
      var engine = PortraitEvolution(index: index, seed: seed, preference: preference)
      search = try engine.initialPopulation(study: study, rounds: rounds)
    }
    let title = depth == 0 ? study.title : "Birth \(depth)"
    let summary = PopulationSummary(id: id, photo: photo, title: title, previous: parent?.summary.id,
      createdAt: Date(), options: options, depth: depth, root: parent?.summary.root,
      memberCount: search.members.count, createdCount: parent == nil ? search.population.count : 1,
      breeders: selected, automatic: automaticCount > 0,
      selectionModel: parent == nil ? nil : selected.isEmpty ? "Migration" : selected.count == 1 ? "Single survivor" : "Random mates")
    let record = PopulationRecord(summary: summary, pool: pool, index: index, poolDigest: digest, search: search,
      decisionIDs: parent?.review.events.map(\.id) ?? [],
      review: PopulationReview(round: id, search: search, previous: parent?.review))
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
    if evolving && parent == nil { return }
    let width = strokeStyle.nominalLineWidth
    let options = population.options, study = population.study, rounds = population.fixedRounds
    let worker = population.worker, learn = population.usePreference
    await runPopulation(photo: photo, clockID: clockID, status: evolving ? "Breeding a drawing…" : "Preparing the shared line pool…") {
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
      targets.allSatisfy({ id in record.search.population.contains { $0.id == id } ||
        record.search.lineage?.anchors.contains { $0.id == id } == true }) else { return }
    population.stopClock()
    let event = PopulationDecision(vote, targets)
    await perform("Saving your judgment…") {
      let next = try await store.recordDecision(event, in: record)
      if self.population.selectedID == next.round { self.population.review = next }
    }
    if error == nil, population.selectedID == record.summary.id,
       vote == .reject || vote == .neither, let review = population.review,
       record.search.population.allSatisfy({ review.killed.contains($0.id) }) {
      await generatePopulation(evolving: true)
    }
  }

  package func savePopulationMember(_ id: UUID) async -> DrawingRef? {
    guard acceptsChanges, !needsRecovery, !isBusy, let store, let record = population.current,
      stage == .explore, record.summary.photo == currentPhotoRef, let data = sourceData,
      let member = record.search.population.first(where: { $0.id == id }) else { return nil }
    population.stopClock()
    if let saved = record.review.savedDrawing(for: id) { return saved }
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
