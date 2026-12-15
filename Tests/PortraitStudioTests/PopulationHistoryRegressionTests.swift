import DrawingLibrary
import Foundation
import PortraitCore
@testable import PortraitArtists
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Population feedback and saved history")
struct PopulationHistoryRegressionTests {
  private func member(_ count: Int, id: UUID = UUID()) -> PopulationMember {
    let metrics = PopulationMetrics(family: .flow, salience: 0.5, coverage: 0.5,
      featureCoverage: 0.5, faceInk: 0.5, crowding: 0, ink: 1, lifts: count, shares: [:])
    return PopulationMember(id: id, name: "Fixture", lines: Array(0..<count), parents: [], metrics: metrics)
  }

  @Test("Undoing a preference removes its structural vote, without erasing a separate label")
  func corrections() throws {
    let a = member(50), b = member(100)
    let search = PopulationSearch(seed: 1, study: .styles, steps: [[a, b]])
    var review = PopulationReview(round: UUID(), members: search.members)
    try review.apply(.init(.reject, [b.id]))
    try review.apply(.init(.preferFirst, [a.id, b.id]))
    #expect(review.sparseChoices(in: search) == 1)
    try review.apply(.init(.clear, [a.id]))
    #expect(review.sparseChoices(in: search) == 0)
    let observations = try review.observations()
    #expect(observations.count == 1)
    #expect(observations.first?.negative == b.metrics.features)
    try review.apply(.init(.preferSecond, [b.id, a.id]))
    try review.apply(.init(.reject, [a.id]))
    #expect(review.sparseChoices(in: search) == 0)
  }

  @Test("Ranking feature saturation cannot hide a 10 percent stroke difference")
  func exactCounts() throws {
    let a = member(4_500), b = member(5_000)
    let search = PopulationSearch(seed: 1, study: .styles, steps: [[a, b]])
    var review = PopulationReview(round: UUID(), members: search.members)
    try review.apply(.init(.preferSecond, [b.id, a.id]))
    #expect(review.sparseChoices(in: search) == 1)
  }

  @Test("A scored founder can still be compared with its source before the first birth")
  func scoredSource() throws {
    let a = member(10), b = member(12)
    var child = member(13)
    child.anchorIDs = [a.id]
    let search = PopulationSearch(seed: 1, study: .styles, steps: [[a, b], [child, b]])
    var review = PopulationReview(round: UUID(), members: search.members)
    #expect(search.reference(for: child)?.id == a.id)
    try review.apply(.init(.preferFirst, [a.id, child.id]), in: search)
    try review.validate(in: search)
    #expect(try review.observations().count == 1)
  }

  @Test("A refused comparison does not admit a partial sample into later feedback")
  func atomicSample() throws {
    let a = member(10), b = member(12), reserve = member(15)
    var search = PopulationSearch(seed: 1, study: .styles, steps: [[a, b]])
    search.additionalFounders = [reserve]
    var review = PopulationReview(round: UUID(), members: search.members)
    #expect(throws: PopulationError.self) {
      try review.apply(.init(.preferFirst, [reserve.id, UUID()]), in: search)
    }
    #expect(throws: PopulationError.self) { try review.apply(.init(.reject, [reserve.id])) }
    #expect(review.events.isEmpty)
  }

  @Test("Review identity is immutable across questions, snapshots and merges")
  func identity() throws {
    let a = member(10), b = member(20), changed = member(30, id: a.id)
    var first = PopulationReview(round: UUID(), members: [a, b])
    let vote = PopulationDecision(.preferFirst, [a.id, b.id])
    try first.apply(vote)
    #expect(throws: PopulationError.self) { try first.apply(vote) }
    var other = PopulationReview(round: UUID(), members: [changed, b])
    try other.apply(.init(.reject, [b.id]))
    #expect(throws: PopulationError.self) { try PopulationReview.observations(from: [first, other]) }
    var search = PopulationSearch(seed: 1, study: .styles, steps: [[a, b]])
    search.lineage = .init(slot: 0, anchors: [changed], eligibleIDs: [a.id], migrated: false, sparseChoices: 0)
    #expect(throws: PopulationError.self) { try first.validate(in: search) }
  }

  @Test("Stale displays and intent retries preserve labels, skips and photo exclusion")
  @MainActor func durableFeedback() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Concurrent feedback")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let store = try #require(model.store)
    let snapshot = try #require(model.population.current)
    let ids = snapshot.review.offered
    let first = PopulationDecision(.preferFirst, [ids[0], ids[1]])
    let skip = PopulationDecision(.skip, [ids[0], ids[2]])
    _ = try await store.recordDecision(first, in: snapshot)
    _ = try await store.recordDecision(skip, in: snapshot)
    let replay = try await store.recordDecision(first, in: snapshot)
    #expect(replay.events == [first, skip])
    #expect(try await store.population(snapshot.summary).review.events == [first, skip])
    let training = try await store.populationTraining()
    #expect(training.fit.count == 1)
    #expect(training.seen == [Set(first.targets), Set(skip.targets)])
    try await store.library.updatePhotoMetadata(snapshot.summary.photo, patch: .init(excluded: true))
    let excluded = try await store.populationTraining(for: snapshot.summary.photo)
    #expect(excluded.excluded)
    #expect(excluded.fit.count == 0)
    #expect(excluded.seen == training.seen)
    try await store.library.updatePhotoMetadata(snapshot.summary.photo, patch: .init(excluded: false))
    let reversed = PopulationDecision(.preferSecond, first.targets)
    _ = try await store.recordDecision(reversed, in: snapshot)
    let updated = try await store.populationPreference()
    #expect(updated.count == 1)
    #expect(training.fit.weights != updated.weights)
    #expect(await model.shutdown())
  }

  @Test("Mixed retained geometry reopens for review, blocks Step and Play, and regenerates only on request")
  @MainActor func retainedGeometryAfterPolicyChange() async throws {
    struct ArchivedLayer: Encodable {
      let artist: PopulationArtist
      let marks: [PopulationMark]
    }
    struct ArchivedPool: Encodable {
      let raster: PortraitRaster
      let bank: [ArchivedLayer]
      let order: [PopulationArtist]
      let fieldWidth: Double?
    }
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture)
    await model.open()
    let image = FlowAuthoringFixture.image(3)
    await model.addPhoto(data: image, title: "Prior material policy fixture")
    let photo = try #require(model.currentPhotoRef)
    let store = try #require(model.store)
    let state = model.population
    state.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let current = try #require(state.current)
    let currentCrop = current.pool.raster
    let id = UUID()
    let paths = [[CGPoint(x: 0.10, y: 0.10), CGPoint(x: 0.11, y: 0.10)],
      [CGPoint(x: 0.1098, y: 0.104), CGPoint(x: 0.1198, y: 0.105)],
      [CGPoint(x: 0.30, y: 0.40), CGPoint(x: 0.35, y: 0.40)]]
    let marks = paths.enumerated().map { ordinal, points in
      PopulationMark(points: points, region: .face, salience: 0.5,
        length: hypot(points[1].x - points[0].x, points[1].y - points[0].y), rank: Double(ordinal) / 3)
    }
    // Distinguish this exact retained crop from the current photo/options
    // cache without relying on a different face-detection result.
    var luminance = currentCrop.luminance
    luminance[0] = currentCrop.luminance[0] == 0 ? 0.01 : 0
    let raster = PortraitRaster(width: currentCrop.width, height: currentCrop.height, luminance: luminance,
      provenance: currentCrop.provenance + "|prior-policy-fixture", analysisSummary: currentCrop.analysisSummary,
      faceBounds: currentCrop.faceBounds, sourceCropExtent: currentCrop.sourceCropExtent,
      analysisGeometry: currentCrop.analysisGeometry, personMask: currentCrop.personMask, faceAnalysis: currentCrop.faceAnalysis)
    let archiveBank = [ArchivedLayer(artist: .flow, marks: marks)]
    let archived = ArchivedPool(raster: raster, bank: archiveBank, order: [.flow], fieldWidth: 0.4)
    let pool = try JSONDecoder().decode(PortraitLinePool.self, from: JSONEncoder().encode(archived))
    let asset = try FlowPortfolioStore.populationAsset(pool)
    let index = try pool.indexed()
    let visible = member(2), compatible = member(1), lazy = member(3)
    var search = PopulationSearch(seed: 1, study: .styles, steps: [[visible, compatible]])
    search.additionalFounders = [lazy]
    let summary = PopulationSummary(id: id, photo: photo, title: "Prior policy", previous: nil,
      createdAt: Date(), options: current.summary.options, memberCount: search.members.count, createdCount: search.population.count)
    let record = PopulationRecord(summary: summary, pool: pool, index: index, poolDigest: asset.descriptor.asset.object,
      search: search, decisionIDs: [], review: PopulationReview(round: id, search: search, previous: nil))
    try await store.publishPopulation(record, newPool: asset)
    model.population.remember(summary)

    try #require(await model.openPopulation(id, photo: photo))
    let sheet = try #require(state.sheet)
    #expect(try sheet.record.index.paths(for: visible) == Array(paths.prefix(2)))
    #expect(try sheet.record.index.paths(for: lazy) == paths)
    let visibleProjection = try #require(sheet.geometry(for: visible))
    let reserveProjection = try #require(sheet.geometry(for: lazy))
    #expect(reserveProjection.paths.count == paths.count)
    #expect(reserveProjection.paths.first == visibleProjection.paths.first)
    #expect(reserveProjection.paths.allSatisfy { $0.appearance.source == .nominal && $0.width == 0.4 })
    let widthless = ArchivedPool(raster: raster, bank: archiveBank, order: [.flow], fieldWidth: nil)
    let widthlessPool = try JSONDecoder().decode(PortraitLinePool.self, from: JSONEncoder().encode(widthless))
    let widthlessAsset = try FlowPortfolioStore.populationAsset(widthlessPool)
    let widthlessSheet = try PopulationSheet(PopulationRecord(summary: summary, pool: widthlessPool,
      index: widthlessPool.indexed(), poolDigest: widthlessAsset.descriptor.asset.object,
      search: search, decisionIDs: [], review: record.review))
    #expect(widthlessSheet.isReviewOnly)
    let widthlessProjection = try #require(widthlessSheet.geometry(for: lazy))
    #expect(widthlessProjection.paths.map(\.points) == reserveProjection.paths.map(\.points))
    #expect(widthlessProjection.paths.allSatisfy { $0.appearance.source == .unknown && $0.width == nil })
    #expect(throws: PopulationError.self) { try PopulationSheet(sheet.record) }
    #expect(throws: PopulationError.self) { try sheet.record.index.checkedPaths(for: visible) }
    #expect(try sheet.record.index.checkedPaths(for: compatible) == [paths[0]])
    #expect(sheet.requiresRegeneration && state.isReviewOnly)

    state.seconds = 1
    model.startEvolution(singleStep: true)
    #expect(state.clock == nil)
    model.startEvolution { _ in Issue.record("Review-only playback armed a timer") }
    #expect(state.clock == nil)
    await model.generatePopulation(evolving: true, seed: 17)
    await model.judgePopulation(.reject, targets: [visible.id])
    #expect(state.selectedID == id)
    #expect(state.runStep == 0)
    #expect(state.review?.events.isEmpty == true)
    #expect(model.error == nil)
    #expect(try await store.populationHistory().summaries.count == 2)
    #expect(await model.savePopulationMember(visible.id) == nil)
    #expect(model.error?.contains("Regenerate from this crop") == true)
    #expect(!model.needsRecovery)
    #expect(try await store.library.drawings(in: .photo(photo)).entries.isEmpty)

    let cancelled = Task { @MainActor in
      withUnsafeCurrentTask { $0?.cancel() }
      await model.regenerateRetainedPopulation(seed: 47)
    }
    await cancelled.value
    #expect(state.selectedID == id)
    #expect(try await store.populationHistory().summaries.count == 2)

    try #require(await model.openPopulation(current.summary.id, photo: photo))
    #expect(!state.isReviewOnly)
    await model.regenerateRetainedPopulation(seed: 47)
    #expect(state.selectedID == current.summary.id)
    model.startEvolution()
    let clock = try #require(state.clock)
    state.pause()
    await clock.value
    #expect(state.selectedID == current.summary.id)
    #expect(try await store.populationHistory().summaries.count == 2)

    try #require(await model.openPopulation(id, photo: photo))
    await model.regenerateRetainedPopulation(seed: 47)
    let regenerated = try #require(state.current, "Regeneration failed: \(model.error ?? "")")
    #expect(regenerated.summary.id != id)
    #expect(regenerated.summary.previous == nil)
    #expect(regenerated.summary.photo == photo)
    #expect(regenerated.pool.raster == raster)
    #expect(regenerated.poolDigest != asset.descriptor.asset.object)
    #expect(!state.isReviewOnly)
    let retained = try await store.population(summary)
    #expect(retained.poolDigest == asset.descriptor.asset.object)
    #expect(retained.search.population == search.population)
    #expect(retained.review.events.isEmpty)

    await model.generatePopulation(seed: 47)
    #expect(state.current?.pool.raster == currentCrop)
    #expect(await model.shutdown())
  }

  @Test("An earlier branch can save the same surviving member without rebinding its provenance")
  @MainActor func sharedSave() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Shared survivor")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let store = try #require(model.store)
    let root = try #require(model.population.current)
    let member = root.search.members[1]
    await model.generatePopulation(evolving: true, seed: 312)
    let branch = try #require(model.population.current)
    try #require(branch.summary.previous == root.summary.id)
    let ref = try #require(await model.savePopulationMember(member.id))
    try #require(await model.openPopulation(root.summary.id, photo: root.summary.photo))
    await #expect(throws: PopulationError.self) {
      try await store.recordDecision(.init(.save, [root.search.members[0].id], drawing: ref), in: root)
    }
    #expect(await model.savePopulationMember(member.id) == ref)
    #expect(try await store.population(root.summary).review.savedDrawing(for: member.id) == ref)
    #expect(try await store.library.drawings(in: .photo(root.summary.photo)).entries.count == 1)
    #expect(try await store.populationPreference().count == 0)
    #expect(await model.shutdown())
  }
}
