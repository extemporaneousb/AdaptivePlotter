import DrawingLibrary
import Foundation
import PlotterModel
import PortraitCore
@testable import PortraitArtists
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Population birth lifecycle")
struct PopulationLifecycleTests {
  private func fixture() throws -> PopulationIndex {
    let n = 80
    var pixels = [Double]()
    for y in 0..<n {
      for x in 0..<n {
        let radius = hypot(Double(x - 40), Double(y - 40))
        let eyes = (25...49).contains(x) && (23...28).contains(y)
        pixels.append(radius > 35 ? 1 : eyes || abs(radius - 28) < 2 ? 0.02 : 0.22 + Double(x) * 0.006)
      }
    }
    return try PortraitLinePool(raster: .init(width: n, height: n, luminance: pixels,
      provenance: "lifecycle-fixture", analysisSummary: "Synthetic lifecycle fixture",
      faceBounds: CGRect(x: 0.15, y: 0.1, width: 0.7, height: 0.8))).indexed()
  }

  private func cells(_ member: PopulationMember, index: PopulationIndex, features: Bool = false) -> Set<Int> {
    Set(member.lines.filter { !features || index.lines[$0].mark.region == .features }
      .flatMap { index.lines[$0].footprint.map(\.cell) })
  }

  private func withinFixedBounds(_ child: PopulationMember, root: PopulationMember, index: PopulationIndex) -> Bool {
    let n = root.lines.count
    guard child.lines.count >= max(1, min(n - 1, Int(ceil(Double(n) * 0.8)))),
      child.lines.count <= max(n + 1, Int(ceil(Double(n) * 1.25))),
      child.metrics.ink >= 0.8 * root.metrics.ink,
      child.metrics.ink <= 1.25 * root.metrics.ink,
      child.metrics.coverage + 1e-12 >= 0.85 * root.metrics.coverage,
      child.metrics.featureCoverage + 1e-12 >= 0.9 * root.metrics.featureCoverage else { return false }
    let original = cells(root, index: index), features = cells(root, index: index, features: true)
    return cells(child, index: index).intersection(original).count >= Int(ceil(Double(original.count) * 0.85))
      && cells(child, index: index, features: true).intersection(features).count >= Int(ceil(Double(features.count) * 0.9))
  }

  /// A stroke with a supported endpoint extension has a different bank ID.
  /// Verify the complete original centerline before counting it as inherited.
  private func inheritedMarks(_ member: PopulationMember, index: PopulationIndex) throws -> Set<Int> {
    try Set(member.lines.map { id in
      guard index.lines[id].artist == .continuation else { return id }
      let base = try #require(index.alternatives[id])
      let original = index.lines[base].mark.points, extended = index.lines[id].mark.points
      try #require(extended.count > original.count)
      try #require(extended.starts(with: original) || extended.suffix(original.count).elementsEqual(original))
      return base
    })
  }

  /// Four independent, deliberately hostile ballots. Equal total length,
  /// no edge or crowding, and distinct ink isolate the count coefficient.
  /// This control stays in the test process and never enters operator history.
  private func sparsityModel() throws -> StudioRanking.Model {
    let raster = PortraitRaster(width: 32, height: 32, luminance: Array(repeating: 1, count: 1024),
      provenance: "synthetic", analysisSummary: "Isolated stroke count")
    let field = try Size2<FieldSpace>(width: 24, height: 32)
    func marks(_ x: Double, count: Int) throws -> StudioRanking.Features {
      let lines = try (0..<count).map { index -> [Point2<FieldSpace>] in
        let start = Double(index + 1) * 5
        return try [.init(x: x, y: start), .init(x: x, y: start + 4 / Double(count))]
      }
      return try StudioRanking.features(raster: raster, paths: lines, field: field)
    }
    var ballots = [StudioRanking.Example]()
    for i in 0..<4 {
      let a = try marks(Double(i + 2), count: 1)
      let b = try marks(Double(i + 12), count: 4)
      try #require(a.values[0] < b.values[0] && a.values.dropFirst() == b.values.dropFirst())
      ballots.append(.init(first: a, second: b, preferFirst: true))
    }
    let model = try StudioRanking.fit(ballots)
    try #require(model.informative == 4 && model.weights[0] < 0)
    try #require(model.weights.dropFirst().allSatisfy { $0 == 0 })
    return model
  }

  @Test("108 learned sparse births preserve gallery, ancestry and stroke diversity", arguments: [173, 809])
  func repeatedBirths(seed: Int) throws {
    let index = try fixture()
    let scorer = PopulationScorer.learned(try sparsityModel())
    var initial = PortraitEvolution(index: index, seed: UInt64(seed))
    var search = try initial.start(study: .styles)
    let founders = search.members, founderIDs = Set(founders.map(\.id))
    let fixed = Dictionary(uniqueKeysWithValues: founders.map { ($0.id, $0) })
    var known = fixed, depth = Dictionary(uniqueKeysWithValues: founders.map { ($0.id, 0) })
    var review = PopulationReview(round: UUID(), search: search, previous: nil)
    try #require(founders.count == PopulationStudy.panelSize)
    var gallery = PopulationGallery()
    gallery.display(search, killed: [], continuing: false)
    var genuineCrosses = 0, styleCrosses = 0, contrasts = 0
    for tick in 0..<108 {
      let before = search
      let previousIDs = Set(before.population.map(\.id))
      let previousInk = Set(before.population.map(\.lines))
      if tick > 0, tick.isMultiple(of: 13) { gallery.resample() }
      let visible = gallery.panel
      let runSeed = UInt64(seed * 10_000 + tick)
      var breeder = PortraitEvolution(index: index, seed: runSeed)
      let birth = try breeder.birth(after: before, killed: review.killed, rounds: 0,
        visibleIDs: visible.map(\.id), scorer: scorer)
      search = birth.search
      // Independently replay the same proposal stream. Occurrence IDs
      // are fresh. Ordered ink, parents and the first minimum must agree.
      var replay = PortraitEvolution(index: index, seed: runSeed)
      let slate = try replay.slate(after: before, killed: review.killed, visibleIDs: visible.map(\.id))
      let counts = slate.candidates.map { $0.lines.count }
      let smallest = try #require(counts.indices.min { counts[$0] < counts[$1] })
      if Set(counts).count > 1 { contrasts += 1 }
      let expected = slate.candidates[smallest], actual = search.members[slate.slot]
      #expect(actual.lines == expected.lines && actual.parents == expected.parents)
      #expect(actual.metrics == expected.metrics && birth.breeders == slate.breeders)
      #expect(slate.attempted <= 8 * 40 && !slate.candidates.isEmpty)
      gallery.display(search, killed: review.killed, continuing: true)
      #expect(gallery.updated == actual.id && gallery.panel[slate.slot] == actual)
      #expect(Set((gallery.panel + gallery.more).map(\.id)) == Set(search.population.map(\.id)))
      for i in visible.indices where i != slate.slot { #expect(gallery.panel[i] == visible[i]) }
      let lineage = try #require(search.lineage), slot = lineage.slot
      #expect(slot == tick % founders.count)
      #expect(!lineage.migrated)
      #expect(lineage.sparseChoices == 0)
      #expect(slate.breeders.count == 2)
      #expect(Set(slate.breeders).isSubset(of: previousIDs))
      #expect(search.population.count == founders.count + tick + 1)
      #expect(Set(search.population.map(\.id)).count == search.population.count)
      #expect(previousIDs.isSubset(of: Set(search.population.map(\.id))))
      #expect(lineage.reserve.last == before.members[slot])
      #expect(try LegacyPopulationScores(search).absent)
      #expect(Set(search.population.map(\.lines)).count == search.population.count)
      #expect(Set(lineage.eligibleIDs) == Set(search.population.map(\.id)))
      #expect(!previousInk.contains(search.members[slot].lines))
      for root in lineage.anchors { #expect(fixed[root.id] == root) }
      for step in search.steps {
        for position in step.indices where position != slot { #expect(step[position] == before.members[position]) }
        let child = step[slot]
        if known[child.id] == nil {
          let anchorIDs = Set(child.anchorIDs ?? [])
          #expect(!anchorIDs.isEmpty)
          #expect(anchorIDs.isSubset(of: founderIDs))
          #expect(anchorIDs.compactMap { fixed[$0] }.contains { withinFixedBounds(child, root: $0, index: index) })
          let sources = try child.parents.map { try #require(known[$0]) }
          #expect(!sources.isEmpty)
          let ink = try inheritedMarks(child, index: index)
          let marks = try sources.map { try inheritedMarks($0, index: index) }
          for source in marks { #expect(!ink.isDisjoint(with: source)) }
          if sources.count == 2 {
            let a = marks[0], b = marks[1]
            try #require(!ink.isDisjoint(with: a.subtracting(b)))
            try #require(!ink.isDisjoint(with: b.subtracting(a)))
            genuineCrosses += 1
            let artists = Set(child.lines.map { index.lines[$0].artist })
            if sources[0].metrics.family != sources[1].metrics.family && artists.count > 1 { styleCrosses += 1 }
          }
          depth[child.id] = 1 + (child.parents.compactMap { depth[$0] }.max() ?? 0)
          known[child.id] = child
          _ = try index.checkedPaths(for: child)
        }
      }
      review = PopulationReview(round: UUID(), search: search, previous: review)
      #expect(review.events.isEmpty)
      #expect(review.preferences.isEmpty)
    }
    #expect(contrasts > 0)
    #expect(genuineCrosses > 0)
    #expect(styleCrosses > 0)
    #expect((depth.values.max() ?? 0) >= 3)
    #expect(search.population.count == founders.count + 108)
  }

  @Test("A killed individual cannot breed; killing every live member migrates exactly one position")
  func killsAndMigration() throws {
    let index = try fixture()
    var engine = PortraitEvolution(index: index, seed: 411)
    let initial = try engine.start(study: .styles)
    var review = PopulationReview(round: UUID(), search: initial, previous: nil)
    let killed = initial.members[1]
    try review.apply(.init(.reject, [killed.id]))
    let scorer = PopulationScorer.learned(try sparsityModel())
    let first = try engine.birth(after: initial, killed: review.killed, rounds: 0, scorer: scorer)
    #expect(!first.breeders.contains(killed.id))
    #expect(first.search.lineage?.eligibleIDs.contains(killed.id) == false)
    #expect(first.search.lineage?.migrated == false)
    let inherited = PopulationReview(round: UUID(), search: first.search, previous: review)
    #expect(inherited.killed.contains(killed.id))
    #expect(inherited.events.isEmpty)
    #expect(inherited.preferences.isEmpty)
    for position in initial.members.indices where position != 0 { #expect(first.search.members[position] == initial.members[position]) }

    var allRejected = PopulationReview(round: UUID(), search: initial, previous: nil)
    for member in initial.members { try allRejected.apply(.init(.reject, [member.id])) }
    let migration = try engine.birth(after: initial, killed: allRejected.killed, rounds: 1, scorer: scorer)
    let state = try #require(migration.search.lineage)
    #expect(migration.breeders.isEmpty)
    #expect(state.migrated)
    #expect(state.slot == 0)
    #expect(state.reserve == [initial.members[0]])
    #expect(state.sparseChoices == 0)
    #expect(state.anchors.first == migration.search.steps[0][0])
    #expect(state.anchors.contains(initial.members[0]))
    #expect(Set(state.eligibleIDs) == Set([migration.search.members[0].id]))
    for step in migration.search.steps {
      #expect(step[0].lines != initial.members[0].lines)
      for position in initial.members.indices where position != 0 { #expect(step[position] == initial.members[position]) }
    }
    let next = try engine.birth(after: migration.search, killed: allRejected.killed, rounds: 0, scorer: scorer)
    #expect(next.breeders == [migration.search.members[0].id])
    #expect(next.search.lineage?.migrated == false)
    #expect(next.search.lineage?.eligibleIDs.count == 2)
  }
}

extension PopulationLifecycleTests {
  /// Reconstruct the failure's sizes on synthetic strokes, with the two
  /// starting sources covering exactly 137 marks. This is not the old photo.
  private func collapseFixture(library: DrawingLibrary, source: Data) async throws -> PopulationRecord {
    let photo = try await StudioPhotoStore(library: library).addPhoto(data: source, title: "Collapse regression")
    let prepared = try PortraitImageAnalyzer.prepareSource(data: source, faceAnalyzer: { image in
      PortraitFaceLandmarkAnalyzer.retain(observations: [], width: image.width, height: image.height)
    }, personMaskAnalyzer: { _ in .init(status: .notRequested, requestRevision: 0) })
    let raster = try PortraitImageAnalyzer.analyze(preparedSource: prepared,
      options: .init(cropToFace: false, removeBackground: false), maximumDimension: 40)
    var paths = [[CGPoint]]()
    for i in 0..<137 {
      let x = 0.015 + Double(i % 16) * 0.061
      let y = 0.025 + Double(i / 16) * 0.106
      paths.append([.init(x: x, y: y), .init(x: x + 0.035, y: y + 0.008)])
    }
    let base = try PopulationNativeFixture.record(photo: photo, raster: raster, paths: paths)
    func member(_ begin: Int, _ count: Int) -> PopulationMember {
      let ids = Array(begin..<(begin + count))
      return PopulationMember(id: UUID(), name: "Founder \(begin)", lines: ids, parents: [],
        metrics: base.index.evaluate(ids))
    }
    let panel = [member(0, 82), member(23, 114), member(11, 87),
      member(33, 92), member(21, 96), member(15, 87)]
    try #require(Set(panel.prefix(2).flatMap(\.lines)).count == 137)
    for root in panel { _ = try base.index.checkedPaths(for: root) }
    let search = PopulationSearch(seed: 137, study: .styles, steps: [panel])
    return PopulationRecord(summary: base.summary, pool: base.pool, index: base.index, poolDigest: base.poolDigest,
      search: search, decisionIDs: [], review: .init(round: base.summary.id, search: search, previous: nil))
  }

  private func publishChild(_ parent: PopulationRecord, store: StudioPopulationStore, model: StudioRanking.Model)
    async throws -> PopulationRecord {
    let before = parent.summary
    var engine = PortraitEvolution(index: parent.index, seed: UInt64(137_000 + before.depth))
    let result = try engine.birth(after: parent.search, killed: parent.review.killed, rounds: 0, scorer: .learned(model))
    let summary = PopulationSummary(id: UUID(), photo: before.photo, title: "Synthetic stress",
      previous: before.id, createdAt: before.createdAt.addingTimeInterval(1), options: before.options,
      depth: before.depth + 1, root: before.root, memberCount: result.search.members.count, createdCount: 1,
      breeders: result.breeders, automatic: true, selectionModel: "Synthetic stroke count test")
    // Persist only synthetic geometry and lineage. This task has no operator
    // model, live policy, implicit answers or opt-in training corpus.
    let child = PopulationRecord(summary: summary, pool: parent.pool, index: parent.index,
      poolDigest: parent.poolDigest, search: result.search, decisionIDs: parent.review.events.map(\.id),
      review: .init(round: summary.id, search: result.search, previous: parent.review))
    try await store.publishPopulation(child, newPool: nil)
    return child
  }

  @Test("137 marks cannot collapse to three. Surviving births, reserve blocks and an unknown-width save reopen exactly.")
  func collapseHistory() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = FlowAuthoringFixture.image(3)
    let library = DrawingLibrary(directoryURL: directory)
    let store = StudioPopulationStore(library: library)
    let start = try await collapseFixture(library: library, source: source)
    let model = try sparsityModel()
    // A single mark cannot lose ink, acquire a duplicate or switch to
    // migration while the operator has left a living source.
    let exhausted = [0, 136].map { i in PopulationMember(id: UUID(), name: "One mark",
      lines: [i], parents: [], metrics: start.index.evaluate([i])) }
    let only = PopulationSearch(seed: 137, study: .styles, steps: [exhausted])
    var engine = PortraitEvolution(index: start.index, seed: 137)
    let empty = try engine.slate(after: only, killed: [exhausted[1].id])
    #expect(empty.candidates.isEmpty && empty.attempted <= 80 && empty.breeders == [exhausted[0].id])
    #expect(throws: PopulationError.noVariation) {
      try engine.birth(after: only, killed: [exhausted[1].id], rounds: 0, scorer: .learned(model))
    }
    try await store.publishPopulation(start, newPool: StudioPopulationStore.populationAsset(start.pool))
    var record = start, blocks = [ExchangeDigest]()
    let roots = Dictionary(uniqueKeysWithValues: start.search.members.map { ($0.id, $0) })
    var chain = [start.summary]
    for depth in 1...65 {
      if depth == 32 {
        let removed = record.search.members[2].id
        record.review = try await store.recordDecision(.init(.reject, [removed]), in: record)
        #expect(record.review.killed == [removed])
        record.review = try await store.recordDecision(.init(.clear, [removed], undoKill: true), in: record)
        #expect(record.review.killed.isEmpty)
      }
      let previous = record
      record = try await publishChild(previous, store: store, model: model)
      chain.append(record.summary)
      let state = try #require(record.search.lineage)
      let child = record.search.members[state.slot]
      let anchors = (child.anchorIDs ?? []).compactMap { roots[$0] }
      let occupied = cells(child, index: record.index)
      #expect(anchors.contains { root in
        let original = cells(root, index: record.index)
        return child.lines.count >= Int(ceil(0.8 * Double(root.lines.count)))
          && child.metrics.ink >= 0.8 * root.metrics.ink
          && occupied.intersection(original).count >= Int(ceil(0.85 * Double(original.count)))
      })
      #expect(record.search.members.allSatisfy { $0.lines.count >= 66 })
      #expect(Set(record.search.members.flatMap(\.lines)).count >= 66)
      #expect(Set(record.search.population.map(\.lines)).count == 6 + depth)
      #expect(state.reserve == previous.search.reserve + [previous.search.members[state.slot]])
      #expect(!state.migrated && record.review.events.isEmpty && record.review.killed.isEmpty)
      _ = try record.index.checkedPaths(for: child)
      if depth == 32 || depth == 64 || depth == 65 {
        let key = DrawingLibraryRecordKey(kind: StudioPopulationStore.populationKind, id: record.summary.id)
        let row = try #require(try await library.record(key))
        let retained = try #require(StudioPopulationStore.manifest(row).reserveBlocks)
        #expect(retained.count == depth / 32 && retained.starts(with: blocks))
        blocks = retained
      }
    }
    let saved = try #require(record.search.reserve.first)
    let draft = try await PopulationNativeDrawing.draft(in: library, record: record, member: saved, source: source,
      style: StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID()))
    let retention = try await PopulationNativeDrawing.prepare(in: library, draft: draft, title: saved.name)
    record.review = try await store.retainPopulationMember(saved.id, prepared: retention, eventID: UUID(),
      eventDate: Date(), in: record)
    await library.closeLibrary()

    let cold = DrawingLibrary(directoryURL: directory)
    try await cold.open()
    let reader = StudioPopulationStore(library: cold)
    let reopened = try await reader.population(record.summary)
    let encoder = DrawingArtifactCoding.encoder()
    #expect(try encoder.encode(reopened.search) == encoder.encode(record.search))
    #expect(try encoder.encode(reopened.review) == encoder.encode(record.review))
    #expect(reopened.review.savedDrawing(for: saved.id) == retention.reference)
    #expect(reopened.search.reserve.count == 65 && blocks.count == 2)
    let history = try await reader.populationHistory(for: start.summary.photo, limit: 100)
    #expect(history.summaries == Array(chain.reversed()) && history.unavailable == 0)
    let decisions = try await StudioDecisionStore(library: cold).history(for: start.summary.photo, verifying: true)
    #expect(decisions.events.map(\.vote) == [.reject, .clear, .save] && decisions.eligible.isEmpty)
    let drawing = try await cold.drawing(retention.reference)
    #expect(drawing.program == draft.drawing.program && drawing.units.nominalPenWidthMM == nil)
    #expect(try await cold.corpusHistory().isEmpty)
    await cold.closeLibrary()
  }
}
