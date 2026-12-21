import DrawingLibrary
import Foundation
import PortraitCore
@testable import PortraitArtists
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Stroke population and interactive evolution")
struct PortraitPopulationTests {
  private func fixture() throws -> PopulationIndex {
    let n = 128
    var values = [Double]()
    for y in 0..<n {
      for x in 0..<n {
        let d = hypot(Double(x - 65), Double(y - 64))
        let stripe = (30...80).contains(x) && (40...44).contains(y)
        values.append(d > 58 ? 1 : (stripe || abs(d - 43) < 2 ? 0.02 : 0.28 + Double(x) / 260))
      }
    }
    return try PortraitLinePool(raster: .init(width: n, height: n, luminance: values,
      provenance: "fixture", analysisSummary: "Synthetic",
      faceBounds: CGRect(x: 0.16, y: 0.14, width: 0.68, height: 0.76))).indexed()
  }

  @Test("Seeded panels, whole-line crossover, bounded scoring and human elitism")
  func evolution() throws {
    let index = try fixture()
    var a = PortraitEvolution(index: index, seed: 17)
    var b = PortraitEvolution(index: index, seed: 17)
    let panel = try a.start(study: .styles)
    #expect(panel.members.count == 6)
    #expect(Set(panel.members.map(\.lines)).count == 6)
    #expect(try b.start(study: .styles).members.map(\.lines) == panel.members.map(\.lines))
    #expect(Set(panel.members.map(\.metrics.family)).isSubset(of: Set(PopulationMarkSource.active)))
    #expect(Set(panel.members.map(\.metrics.family)).count >= 3)
    #expect(throws: PopulationError.self) { try a.evolve(parents: [], incumbents: panel.members) }
    let parents = Array(panel.members.prefix(2)), slot = panel.members.count - 1
    let evolved = try a.evolve(parents: parents, rounds: 9, incumbents: panel.members, slot: slot, anchors: parents)
    #expect(evolved.steps.count == 6)
    #expect(evolved.steps[0][slot].lines != panel.members[slot].lines)
    let crossed = evolved.steps[0][slot]
    #expect(!crossed.parents.isEmpty)
    #expect(Set(crossed.parents).isSubset(of: Set(parents.map(\.id))))
    for id in crossed.parents {
      let parent = try #require(parents.first { $0.id == id })
      let inherited = Set(parent.lines + parent.lines.compactMap { index.alternatives[$0] })
      #expect(!Set(crossed.lines).isDisjoint(with: inherited))
    }
    for step in evolved.steps {
      #expect(Set(step.map(\.lines)).count == step.count)
      #expect(step.allSatisfy { $0.valid(in: index) && $0.metrics.score.isFinite })
      for i in step.indices where i != slot { #expect(step[i] == panel.members[i]) }
      _ = try index.checkedPaths(for: step[slot])
    }
    let single = try a.evolve(parents: [parents[0]], incumbents: panel.members, slot: slot, anchors: [parents[0]])
    #expect(single.members[slot].parents == [parents[0].id])
    #expect(single.members[slot].lines != parents[0].lines)

  }

  @Test("Paired controls change only the specified stroke class and never run hidden machine rounds")
  func controls() throws {
    let index = try fixture()
    for study in [PopulationStudy.restraint, .accents] {
      var engine = PortraitEvolution(index: index, seed: 73)
      let search = try engine.start(study: study, rounds: 5)
      #expect(search.steps.count == 1)
      let region: PopulationRegion = study == .restraint ? .face : .features
      for offset in stride(from: 0, to: search.members.count, by: 2) {
        let lhs = search.members[offset], rhs = search.members[offset + 1]
        let changed = Set(lhs.lines).symmetricDifference(rhs.lines)
        #expect(!changed.isEmpty)
        #expect(changed.allSatisfy { index.lines[$0].mark.region == region })
        if study == .accents {
          #expect(changed.contains { index.lines[$0].artist != .flow })
          #expect(changed.contains { index.lines[$0].artist == .flow })
        }
      }
    }
  }

  @Test("Roster corrections distinguish judgments, skips and direct rejections")
  func learning() throws {
    var engine = PortraitEvolution(index: try fixture(), seed: 42)
    let members = try engine.start(study: .styles).members
    var review = PopulationReview(round: UUID(), members: members)
    let pair = Array(review.offered.prefix(2))
    try review.apply(.init(.skip, pair))
    #expect(review.preferences.isEmpty)
    try review.apply(.init(.preferFirst, pair))
    #expect(review.labels == [pair[0]: .parent])
    #expect(review.preferences.count == 1 && review.preferences.first?.winner == pair[0])
    #expect(review.killed.isEmpty && review.judged == Set(pair))
    try review.apply(.init(.reject, [pair[1]]))
    #expect(review.killed == [pair[1]])
    try review.apply(.init(.clear, [pair[0]]))
    #expect(review.preferences.isEmpty && review.killed == [pair[1]])
    try review.apply(.init(.neither, pair))
    #expect(review.labels.values.allSatisfy { $0 == .reject })
    try review.apply(.init(.both, pair))
    #expect(review.preferences.isEmpty)
    #expect(review.killed == Set(pair))
    try review.apply(.init(.preferFirst, pair))
    var restored = try JSONDecoder().decode(PopulationReview.self, from: JSONEncoder().encode(review))
    #expect(restored.killed == Set(pair))
    try restored.apply(.init(.clear, [pair[0]]))
    #expect(restored.killed == Set([pair[1]]))
    #expect(throws: PopulationError.self) { try review.apply(.init(.parent, [UUID()])) }
    #expect(throws: PopulationError.self) { try review.apply(.init(.preferFirst, [pair[0], pair[0]])) }
  }

  @Test("Library reopens exact lines and judgments, shares one crop across branches and respects exclusions")
  @MainActor func crossSession() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Seed photo")
    let photo = try #require(model.currentPhotoRef)
    let store = try #require(model.populationStore)
    let options = PortraitAnalysisOptions(cropToFace: false, removeBackground: false,
      manualRegion: .init(x: 0.02, y: 0.03, width: 0.89, height: 0.94))
    model.population.options = options
    await model.generatePopulation(seed: 47)
    try #require(model.error == nil, "Generation failed \(model.error ?? "")")
    let initial = try #require(model.population.current)
    #expect(initial.review.events.isEmpty)
    #expect(model.population.rounds == [initial.summary])
    #expect(try await store.library.drawings(in: .photo(photo)).entries.isEmpty)
    let offered = initial.review.offered
    await model.judgePopulation(.both, targets: Array(offered.prefix(2)))
    await model.judgePopulation(.reject, targets: [offered[2]])
    #expect(try await store.currentReview(in: initial).judged == Set(offered.prefix(3)))
    try await store.library.updatePhotoMetadata(photo, patch: .init(excluded: true))
    #expect(try await store.currentReview(in: initial).judged == Set(offered.prefix(3)))
    try await store.library.updatePhotoMetadata(photo, patch: .init(excluded: false))
    model.population.fixedRounds = 1
    await model.generatePopulation(evolving: true, seed: 312)
    let child = try #require(model.population.current)
    #expect(try LegacyPopulationScores(child.search).absent)
    #expect(child.search.steps.count == 2 && child.search.lineage?.sparseChoices == 0)
    #expect(child.summary.previous == initial.summary.id)
    #expect(child.poolDigest == initial.poolDigest)
    #expect(child.decisionIDs.count == 2)
    #expect(child.review.events.isEmpty)
    let id = child.search.members[1].id
    let ref = try #require(await model.savePopulationMember(id), "Save failed \(model.error ?? "")")
    #expect(try await store.library.drawing(ref).program.strokes.count == child.search.members[1].lines.count)
    #expect(await model.savePopulationMember(id) == ref)
    #expect(await model.shutdown())
    let reopened = PortraitAuthoringModel(directory: directory)
    await reopened.open()
    #expect(reopened.population.rounds.count == 2)
    try #require(await reopened.openPopulation(child.summary.id, photo: photo), "Restore failed \(reopened.error ?? "")")
    #expect(reopened.population.members == child.search.members)
    #expect(reopened.population.review?.events.last?.drawing == ref)
    #expect(reopened.population.options == options)
    #expect(await reopened.openPopulation(initial.summary.id, photo: photo))
    let restored = try #require(reopened.population.review)
    #expect(Set(restored.labels.compactMap { $0.value == .parent ? $0.key : nil }) == Set(offered.prefix(2)))
    await reopened.generatePopulation(evolving: true, seed: 991)
    #expect(reopened.population.rounds.filter { $0.previous == initial.summary.id }.count == 2)
    await reopened.addPhoto(data: FlowAuthoringFixture.image(6), title: "Other")
    #expect(reopened.population.selectedID == nil)
    #expect(reopened.population.options != options)
    let other = try #require(reopened.currentPhotoRef)
    #expect(!(await reopened.openPopulation(initial.summary.id, photo: other)))
    #expect(await reopened.shutdown())
  }
}

extension PortraitPopulationTests {
  @Test("Clock ticks replace one slot and preserve survivors without creating votes or saved Drawings")
  @MainActor func playback() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Playback")
    let state = model.population
    state.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let start = try #require(state.current)
    let store = try #require(model.populationStore)
    state.seconds = 0
    model.startEvolution()
    await state.clock?.value
    let first = try #require(state.current)
    try #require(first.summary.previous == start.summary.id)
    #expect(first.summary.automatic == false)
    #expect(first.summary.selectionModel == "Random mates")
    #expect(first.search.lineage?.slot == 0)
    #expect(first.search.lineage?.reserve == [start.search.members[0]])
    #expect(first.search.lineage?.eligibleIDs.count == start.search.members.count + 1)
    #expect(first.search.members[0].id != start.search.members[0].id)
    #expect(Array(first.search.members.dropFirst()) == Array(start.search.members.dropFirst()))
    #expect(first.search.members[0].lines.count > 1)
    #expect(first.summary.breeders?.count == 2)
    #expect(Set(first.summary.breeders ?? []).isSubset(of: Set(start.search.members.map(\.id))))
    #expect(first.review.events.isEmpty)
    #expect(state.canContinue && !state.playing && state.runStep == 1)

    state.seconds = 1
    model.startEvolution { _ in try await Task.sleep(for: .seconds(60)) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(20))
    while state.playing && state.runStep == 1 && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    let clock = try #require(state.clock)
    state.pause()
    await clock.value
    let second = try #require(state.current)
    try #require(second.summary.previous == first.summary.id)
    #expect(second.summary.automatic == true)
    #expect(second.summary.selectionModel == "Random mates")
    #expect(second.search.lineage?.slot == 1)
    #expect(second.search.members[0] == first.search.members[0])
    #expect(second.search.members[1].id != first.search.members[1].id)
    #expect(Array(second.search.members.dropFirst(2)) == Array(first.search.members.dropFirst(2)))
    #expect(second.search.members[1].lines.count > 1)
    #expect(Set(second.summary.breeders ?? []).isSubset(of: Set(first.search.lineage?.eligibleIDs ?? [])))
    #expect(second.search.lineage?.reserve == Array(start.search.members.prefix(2)))
    #expect(second.search.lineage?.eligibleIDs.count == start.search.members.count + 2)
    #expect(second.review.events.isEmpty)
    #expect(state.canContinue && !state.playing && state.runStep == 2)
    #expect(try await store.reviewedPairs(for: start.summary.photo).isEmpty)

    let photo = start.summary.photo
    #expect(try await store.populationHistory(for: photo).summaries.count == 3)
    #expect(try await store.library.drawingCountsByPhoto([photo])[photo] == 0)
    #expect(try await store.library.drawings(in: .photo(photo)).entries.isEmpty)

    let killed = second.search.members[4].id
    await model.judgePopulation(.reject, targets: [killed])
    #expect(!state.playing)
    #expect(state.current?.search.lineage?.slot == 1)
    state.seconds = 0
    model.startEvolution()
    await state.clock?.value
    let third = try #require(state.current)
    #expect(third.search.lineage?.slot == 2)
    #expect(third.search.members[2].id != second.search.members[2].id)
    #expect(third.search.members.enumerated().allSatisfy { slot, member in
      slot == 2 || member == second.search.members[slot]
    })
    #expect(!(third.summary.breeders ?? []).contains(killed))
    #expect(third.review.events.isEmpty)
    #expect(try await store.currentReview(in: second).killed == [killed])
    await model.judgePopulation(.clear, targets: [killed])
    #expect(state.review?.labels[killed] == nil)
    #expect(state.current?.search.lineage?.slot == 2)
    #expect(try await store.library.drawingCountsByPhoto([photo])[photo] == 0)
    #expect(await model.shutdown())
  }

  @Test("Restored three-drawing history wraps in order and keeps untouched saved links")
  @MainActor func restoredPlayback() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Three slots")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let source = try #require(model.population.current)
    let store = try #require(model.populationStore)
    let fixture = try await threeMemberHistory(source, store: store)
    model.population.remember(fixture.summary)
    try #require(await model.openPopulation(fixture.summary.id, photo: fixture.summary.photo))
    let savedID = fixture.search.members[2].id
    let saved = try #require(await model.savePopulationMember(savedID))
    let photo = source.summary.photo
    #expect(try await store.library.drawingCountsByPhoto([photo])[photo] == 1)
    model.population.seconds = 0
    model.startEvolution()
    await model.population.clock?.value
    let first = try #require(model.population.current)
    #expect(first.search.lineage?.slot == 0)
    #expect(first.review.events.isEmpty)
    #expect(await model.savePopulationMember(savedID) == saved)
    #expect(try await store.reviewedPairs(for: photo).isEmpty)
    #expect(await model.shutdown())

    let reopened = PortraitAuthoringModel(directory: directory)
    await reopened.open()
    try #require(await reopened.openPopulation(first.summary.id, photo: first.summary.photo))
    #expect(reopened.population.members == first.search.members)
    #expect(reopened.population.current?.search.lineage?.slot == 0)
    #expect(reopened.population.current?.search.lineage?.reserve == [fixture.search.members[0]])
    #expect(await reopened.savePopulationMember(savedID) == saved)
    reopened.population.seconds = 0
    var previous = first
    for (turn, slot) in [1, 2, 0].enumerated() {
      reopened.startEvolution(singleStep: true, scheduled: true)
      await reopened.population.clock?.value
      let next = try #require(reopened.population.current)
      try #require(next.summary.previous == previous.summary.id)
      #expect(next.summary.automatic == true)
      #expect(next.search.members.count == 3)
      #expect(next.search.lineage?.slot == slot)
      #expect(next.search.lineage?.reserve.count == turn + 2)
      #expect(next.search.lineage?.eligibleIDs.count == turn + 5)
      #expect(Set(next.summary.breeders ?? []).isSubset(of: Set(previous.search.lineage?.eligibleIDs ?? [])))
      #expect(next.search.members[slot].id != previous.search.members[slot].id)
      #expect(next.search.members[slot].lines.count > 1)
      #expect(next.search.members.enumerated().allSatisfy { offset, member in
        offset == slot || member == previous.search.members[offset]
      })
      #expect(next.review.events.isEmpty)
      if slot == 1 { #expect(await reopened.savePopulationMember(savedID) == saved) }
      previous = next
    }
    let restoredStore = try #require(reopened.populationStore)
    #expect(try await restoredStore.reviewedPairs(for: photo).isEmpty)
    #expect(try await restoredStore.library.drawingCountsByPhoto([photo])[photo] == 1)
    #expect(try await restoredStore.library.drawings(in: .photo(photo)).entries.map(\.reference) == [saved])
    #expect(await reopened.shutdown())
  }

  @Test("One survivor breeds alone and remains comparable after its slot is replaced")
  @MainActor func loneSurvivorComparison() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    var model = PortraitAuthoringModel(directory: directory)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Survivor")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let initial = try #require(model.population.current)
    let anchor = initial.search.members[0]
    for member in initial.search.members.dropFirst() {
      await model.judgePopulation(.reject, targets: [member.id])
    }
    model.population.seconds = 0
    model.startEvolution()
    await model.population.clock?.value
    let child = try #require(model.population.current)
    #expect(child.summary.selectionModel == "Single survivor")
    #expect(child.summary.breeders == [anchor.id])
    #expect(child.search.lineage?.anchors.first == anchor)
    #expect(!child.search.members.contains { $0.id == anchor.id })
    #expect(child.search.steps[0][0].parents == [anchor.id])
    #expect(child.search.members[0].anchorIDs == [anchor.id])
    let childLine = Set([anchor.id] + child.search.steps.map { $0[0].id })
    #expect(child.search.steps.allSatisfy { step in
      !step[0].parents.isEmpty && Set(step[0].parents).isSubset(of: childLine)
    })
    #expect(child.search.members[0].lines.count > 1)
    #expect(child.review.events.isEmpty)
    #expect(child.search.lineage?.reserve == [anchor])
    await model.judgePopulation(.reject, targets: [child.search.members[0].id])
    #expect(model.population.selectedID == child.summary.id)
    #expect(await model.shutdown())
    model = PortraitAuthoringModel(directory: directory)
    await model.open()
    try #require(await model.openPopulation(child.summary.id, photo: child.summary.photo))
    model.population.seconds = 0
    model.startEvolution()
    await model.population.clock?.value
    let next = try #require(model.population.current)
    #expect(next.search.lineage?.slot == 1)
    #expect(next.summary.selectionModel == "Single survivor")
    #expect(next.summary.breeders == [anchor.id])
    #expect(next.search.steps[0][1].parents == [anchor.id])
    #expect(next.search.members[1].anchorIDs == [anchor.id])
    let nextLine = Set([anchor.id] + next.search.steps.map { $0[1].id })
    #expect(next.search.steps.allSatisfy { step in
      !step[1].parents.isEmpty && Set(step[1].parents).isSubset(of: nextLine)
    })
    #expect(next.search.lineage?.reserve == [anchor, initial.search.members[1]])
    #expect(next.review.killed.contains(initial.search.members[1].id))
    #expect(next.search.lineage?.eligibleIDs.contains(initial.search.members[1].id) == false)
    #expect(next.review.events.isEmpty)
    await model.judgePopulation(.preferFirst, targets: [anchor.id, next.search.members[1].id])
    #expect(model.population.review?.events.last?.targets == [anchor.id, next.search.members[1].id])
    #expect(model.population.review?.events.last?.vote == .preferFirst)
    let store = try #require(model.populationStore)
    #expect(try await store.reviewedPairs(for: initial.summary.photo) == [Set([anchor.id, next.search.members[1].id])])
    #expect(await model.shutdown())
  }

  @Test("Exhausted saved history migrates one slot and killing the last migrant immediately restarts it")
  @MainActor func migration() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Migration")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let source = try #require(model.population.current)
    let store = try #require(model.populationStore)
    let fixture = try await threeMemberHistory(source, store: store, rejectingAll: true)
    model.population.remember(fixture.summary)
    try #require(await model.openPopulation(fixture.summary.id, photo: fixture.summary.photo))
    model.population.seconds = 0
    model.startEvolution()
    await model.population.clock?.value
    let first = try #require(model.population.current)
    try #require(first.summary.id != fixture.summary.id)
    #expect(first.search.lineage?.slot == 0)
    #expect(first.search.lineage?.migrated == true)
    #expect(first.summary.selectionModel == "Migration")
    let arrival = first.search.steps[0][0]
    #expect(arrival.parents.isEmpty)
    #expect(first.search.members[0].anchorIDs == [arrival.id])
    #expect(first.search.lineage?.anchors.first == arrival)
    #expect(first.search.members[0].lines.count > 1)
    #expect(Array(first.search.members.dropFirst()) == Array(fixture.search.members.dropFirst()))
    #expect(first.search.lineage?.eligibleIDs == [first.search.members[0].id])
    #expect(first.review.events.isEmpty)
    #expect(try await store.currentReview(in: fixture).killed == Set(fixture.review.offered))

    await model.judgePopulation(.reject, targets: [first.search.members[0].id])
    let migrant = try #require(model.population.current)
    try #require(migrant.summary.previous == first.summary.id)
    #expect(migrant.search.lineage?.slot == 1)
    #expect(migrant.search.lineage?.migrated == true)
    #expect(migrant.search.lineage?.eligibleIDs == [migrant.search.members[1].id])
    #expect(migrant.search.members[0] == first.search.members[0])
    #expect(migrant.search.members[2] == first.search.members[2])
    #expect(migrant.review.events.isEmpty)
    #expect(!model.population.playing)
    #expect(try await store.currentReview(in: first).killed.contains(first.search.members[0].id))
    model.startEvolution()
    await model.population.clock?.value
    let next = try #require(model.population.current)
    #expect(next.search.lineage?.slot == 2)
    #expect(next.summary.selectionModel == "Single survivor")
    #expect(next.summary.breeders == [migrant.search.members[1].id])
    #expect(next.search.members[2].lines.count > 1)
    #expect(next.review.events.isEmpty)
    #expect(try await store.currentReview(in: first).killed.contains(first.search.members[0].id))
    #expect(await model.shutdown())
  }

  @Test("Growing history shares full reserve blocks and restores the exact ordered roster")
  @MainActor func sharedReserveHistory() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Shared roster")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let source = try #require(model.population.current)
    let store = try #require(model.populationStore)
    let members = Array(source.search.members.prefix(3))
    var reserve = (0..<65).map { ordinal in
      let template = members[ordinal % members.count]
      return PopulationMember(id: UUID(), name: "Reserve \(ordinal)", lines: template.lines,
        parents: [template.id], metrics: template.metrics)
    }
    func rosterRecord(_ roster: [PopulationMember], previous: PopulationRecord) -> PopulationRecord {
      let id = UUID()
      let summary = PopulationSummary(id: id, photo: source.summary.photo, title: "Growing roster",
        previous: previous.summary.id, createdAt: Date(), options: source.summary.options,
        depth: previous.summary.depth + 1, root: source.summary.root, memberCount: members.count)
      var search = PopulationSearch(seed: 47, study: source.search.study, steps: [members])
      search.lineage = .init(slot: 0, anchors: [members[0]], eligibleIDs: (members + roster).map(\.id),
        migrated: false, sparseChoices: 0, reserve: roster)
      return PopulationRecord(summary: summary, pool: source.pool, index: source.index,
        poolDigest: source.poolDigest, search: search, decisionIDs: [],
        review: PopulationReview(round: id, search: search, previous: nil))
    }
    let first = rosterRecord(reserve, previous: source)
    try await store.publishPopulation(first, newPool: nil)
    // Replaying a completed publication must survive verified-asset reuse.
    try await store.publishPopulation(first, newPool: nil)
    let firstRow = try #require(try await store.library.record(
      .init(kind: "adaptiveplotter.portrait-population/1", id: first.summary.id)))
    #expect(firstRow.assets.count == 4)
    let firstCompact = try JSONDecoder().decode(PopulationSearch.self,
      from: await store.library.asset(firstRow.assets[1]))
    #expect(firstCompact.lineage?.reserve == Array(reserve.suffix(1)))
    #expect(try await store.population(first.summary).search.lineage?.reserve == reserve)

    reserve.append(PopulationMember(id: UUID(), name: "Reserve 65", lines: members[0].lines,
      parents: [members[0].id], metrics: members[0].metrics))
    let second = rosterRecord(reserve, previous: first)
    let beforeReuse = await store.library.assetReuseStatistics()
    try await store.publishPopulation(second, newPool: nil)
    let afterReuse = await store.library.assetReuseStatistics()
    #expect(afterReuse.cacheHits + afterReuse.verificationPasses
      >= beforeReuse.cacheHits + beforeReuse.verificationPasses + 2)
    let secondRow = try #require(try await store.library.record(
      .init(kind: "adaptiveplotter.portrait-population/1", id: second.summary.id)))
    #expect(Array(secondRow.assets.dropFirst(2)) == Array(firstRow.assets.dropFirst(2)))
    #expect(try await store.population(second.summary).search.lineage?.reserve == reserve)

    // Exercise the storage boundary with a malformed block ordinal, keeping
    // the content digest and Library references valid for the altered bytes.
    struct Block: Codable { let ordinal: Int; let members: [PopulationMember] }
    struct Manifest: Codable {
      let summary: PopulationSummary
      let pool: ExchangeDigest
      let search: ExchangeDigest
      let decisionIDs: [UUID]
      let reserveBlocks: [ExchangeDigest]
    }
    let manifest = try JSONDecoder().decode(Manifest.self, from: secondRow.payload)
    let badBlock = try StudioPopulationStore.populationAsset(Block(ordinal: 1, members: Array(reserve.prefix(32))))
    let badDigests = [badBlock.descriptor.asset.object] + Array(manifest.reserveBlocks.dropFirst())
    let badManifest = Manifest(summary: manifest.summary, pool: manifest.pool, search: manifest.search,
      decisionIDs: manifest.decisionIDs, reserveBlocks: badDigests)
    let badRow = DrawingLibraryRecord(kind: secondRow.kind, id: secondRow.id,
      payload: try JSONEncoder().encode(badManifest), photos: secondRow.photos,
      assets: [manifest.pool, manifest.search] + badDigests)
    try await store.library.commitRecords([badRow], assets: [badBlock])
    await #expect(throws: PopulationError.self) { try await store.population(second.summary) }
    // Updating the projection too bypasses its digest guard, so the
    // underlying block ordinal must independently reject these bytes.
    try await store.library.commitRecords([StudioPopulationStore.summaryRow(badRow)])
    await #expect(throws: PopulationError.self) { try await store.population(second.summary) }
    try await store.library.commitRecords([secondRow, StudioPopulationStore.summaryRow(secondRow)])
    #expect(try await store.population(second.summary).search.reserve == reserve)

    var duplicate = reserve
    duplicate[64] = duplicate[0]
    let invalid = rosterRecord(duplicate, previous: second)
    try await store.publishPopulation(invalid, newPool: nil)
    await #expect(throws: PopulationError.self) { try await store.population(invalid.summary) }
    #expect(await model.shutdown())

    let reopened = PortraitAuthoringModel(directory: directory)
    await reopened.open()
    try #require(await reopened.openPopulation(second.summary.id, photo: second.summary.photo))
    #expect(reopened.population.current?.search.lineage?.reserve == reserve)
    #expect(reopened.population.current?.search.population == members + reserve)
    #expect(reopened.population.review?.events.isEmpty == true)
    #expect(await reopened.shutdown())
  }

  @MainActor private func threeMemberHistory(_ source: PopulationRecord, store: StudioPopulationStore,
    rejectingAll: Bool = false) async throws -> PopulationRecord {
    let members = Array(source.search.members.prefix(3))
    let id = UUID()
    let summary = PopulationSummary(id: id, photo: source.summary.photo, title: "Three-slot history",
      previous: source.summary.id, createdAt: Date(), options: source.summary.options,
      depth: source.summary.depth + 1, root: source.summary.root, memberCount: members.count)
    let search = PopulationSearch(seed: source.search.seed, study: source.search.study, steps: [members])
    var record = PopulationRecord(summary: summary, pool: source.pool, index: source.index,
      poolDigest: source.poolDigest, search: search, decisionIDs: [], review: .init(round: id, members: members))
    try await store.publishPopulation(record, newPool: nil)
    if rejectingAll {
      for member in members {
        record.review = try await store.recordDecision(.init(.reject, [member.id]), in: record)
      }
    }
    return record
  }

  @Test("Independent comparisons survive, corrected pairs and direct reversals supersede stale labels")
  func corrections() throws {
    var engine = PortraitEvolution(index: try fixture(), seed: 2)
    let panel = try engine.start(study: .styles).members
    var review = PopulationReview(round: UUID(), members: panel)
    let a = panel[0].id, b = panel[1].id, c = panel[2].id
    try review.apply(.init(.reject, [a]))
    try review.apply(.init(.preferFirst, [a, b]))
    #expect(review.preferences.count == 1)
    try review.apply(.init(.preferFirst, [a, c]))
    #expect(review.preferences.count == 2)
    try review.apply(.init(.preferFirst, [b, a]))
    #expect(review.preferences.count == 2)
    try review.apply(.init(.clear, [a]))
    #expect(review.preferences.isEmpty)
  }
}
