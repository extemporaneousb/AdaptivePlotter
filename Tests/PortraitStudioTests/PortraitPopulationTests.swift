import DrawingLibrary
import Foundation
import PortraitCore
@testable import PortraitArtists
import PortraitLibrary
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
    #expect(Set(panel.members.map(\.metrics.family)).isSubset(of: Set(PopulationArtist.active)))
    #expect(Set(panel.members.map(\.metrics.family)).count >= 3)
    #expect(throws: PopulationError.self) { try a.evolve(parents: []) }
    let parents = Array(panel.members.prefix(2))
    let evolved = try a.evolve(parents: parents, rounds: 9)
    #expect(evolved.steps.count == 6)
    #expect(evolved.members.first?.lines == parents[0].lines)
    let crossed = try #require(evolved.steps[0].first { $0.parents.count == 2 })
    for parent in parents {
      #expect(crossed.parents.contains(parent.id))
      #expect(!Set(crossed.lines).isDisjoint(with: parent.lines))
    }
    for step in evolved.steps {
      #expect(Set(step.map(\.lines)).count == step.count)
      #expect(step.allSatisfy { $0.valid(in: index) && $0.metrics.score.isFinite })
    }
    let single = try a.evolve(parents: [parents[0]])
    #expect(single.members.allSatisfy { $0.parents == [parents[0].id] })
    #expect(single.members.dropFirst().allSatisfy { $0.lines != parents[0].lines })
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

  @Test("Votes are correctable, skips are neutral and relative choices are trainable")
  func learning() throws {
    var engine = PortraitEvolution(index: try fixture(), seed: 42)
    let members = try engine.start(study: .styles).members
    var review = PopulationReview(round: UUID(), members: members)
    let pair = Array(review.offered.prefix(2))
    try review.apply(.init(.skip, pair))
    #expect(try review.observations().isEmpty)
    try review.apply(.init(.preferFirst, pair))
    #expect(review.labels == [pair[0]: .parent])
    let preference = try PortraitPreference(review.observations())
    #expect(preference.count == 1)
    #expect(preference.adjustment(members[0].metrics) > preference.adjustment(members[1].metrics))
    try review.apply(.init(.reject, [pair[1]]))
    #expect(try review.observations().count == 2)
    try review.apply(.init(.clear, [pair[0]]))
    #expect(try review.observations().count == 1)
    try review.apply(.init(.neither, pair))
    #expect(review.labels.values.allSatisfy { $0 == .reject })
    try review.apply(.init(.both, pair))
    #expect(try review.observations().count == 2)
    #expect(review.labels.values.allSatisfy { $0 == .parent })
    #expect(throws: PopulationError.self) { try review.apply(.init(.parent, [UUID()])) }
    #expect(throws: PopulationError.self) { try review.apply(.init(.preferFirst, [pair[0], pair[0]])) }
  }

  @Test("Library reopens exact lines and judgments, shares one crop across branches and respects exclusions")
  @MainActor func crossSession() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = FlowAuthoringModel(directory: directory, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Seed photo")
    let photo = try #require(model.currentPhotoRef)
    let store = try #require(model.store)
    let options = PortraitAnalysisOptions(cropToFace: false, removeBackground: false,
      manualRegion: .init(x: 0.02, y: 0.03, width: 0.89, height: 0.94))
    model.population.options = options
    await model.generatePopulation(seed: 47)
    try #require(model.error == nil, "Generation failed \(model.error ?? "")")
    let initial = try #require(model.population.current)
    #expect(initial.review.events.isEmpty)
    #expect(model.document?.rounds.isEmpty == true)
    #expect(try await store.library.drawings(in: .photo(photo)).entries.isEmpty)
    let offered = initial.review.offered
    await model.judgePopulation(.both, targets: Array(offered.prefix(2)))
    await model.judgePopulation(.reject, targets: [offered[2]])
    #expect(try await store.populationPreference().count == 3)
    try await store.library.updatePhotoMetadata(photo, patch: .init(excluded: true))
    #expect(try await store.populationPreference().count == 0)
    try await store.library.updatePhotoMetadata(photo, patch: .init(excluded: false))
    model.population.fixedRounds = 1
    model.population.usePreference = true
    await model.generatePopulation(evolving: true, seed: 312)
    let child = try #require(model.population.current)
    #expect(child.search.preference?.count == 3)
    #expect(child.summary.previous == initial.summary.id)
    #expect(child.poolDigest == initial.poolDigest)
    #expect(child.decisionIDs.count == 2)
    #expect(child.review.events.isEmpty)
    let id = child.search.members[1].id
    let ref = try #require(await model.savePopulationMember(id), "Save failed \(model.error ?? "")")
    #expect(try await store.library.drawing(ref).program.strokes.count == child.search.members[1].lines.count)
    #expect(await model.savePopulationMember(id) == ref)
    #expect(await model.shutdown())
    let reopened = FlowAuthoringModel(directory: directory, purpose: .validationFixture)
    await reopened.open()
    #expect(reopened.population.rounds.count == 2)
    try #require(await reopened.openPopulation(child.summary.id, photo: photo), "Restore failed \(reopened.error ?? "")")
    #expect(reopened.population.members == child.search.members)
    #expect(reopened.population.review?.events.last?.drawing == ref)
    #expect(reopened.population.options == options)
    #expect(await reopened.openPopulation(initial.summary.id, photo: photo))
    #expect(reopened.population.parentIDs == Set(offered.prefix(2)))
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
  @Test("The clock breeds actual children, keeps one-parent support and never invents a vote")
  @MainActor func playback() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = FlowAuthoringModel(directory: directory, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Playback")
    let state = model.population
    state.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let start = try #require(state.current)
    let selected = try #require(state.members.max { $0.lines.count < $1.lines.count })
    try #require(selected.lines.count > 3)
    model.startEvolution()
    #expect(state.clock == nil)
    await model.judgePopulation(.parent, targets: [selected.id])
    state.seconds = 0
    model.startEvolution()
    await state.clock?.value
    let first = try #require(state.current)
    try #require(first.summary.previous == start.summary.id)
    #expect(first.summary.breeders == [selected.id])
    #expect(first.summary.automatic == false)
    #expect(first.search.members.first?.lines == selected.lines)
    #expect(state.canContinue && !state.playing && state.runStep == 1)
    #expect(first.review.events.isEmpty)
    state.seconds = 1
    state.usePreference = true
    model.startEvolution { _ in try await Task.sleep(for: .seconds(60)) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(20))
    while state.playing && state.runStep == 1 && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    let clock = try #require(state.clock)
    state.pause()
    await clock.value
    let second = try #require(state.current)
    #expect(second.summary.previous == first.summary.id)
    #expect(second.summary.automatic == true)
    #expect(second.summary.breeders?.count == 1)
    #expect(second.summary.selectionModel == "Local preference")
    #expect(second.search.breederPreference?.count == 1)
    #expect(second.search.members.allSatisfy { Set($0.lines).isStrictSubset(of: Set(selected.lines)) })
    #expect(second.review.events.isEmpty)
    #expect(state.canContinue && !state.playing && state.runStep == 2)
    await model.judgePopulation(.reject, targets: [second.search.members[0].id])
    #expect(!state.canContinue)
    #expect(await model.openPopulation(start.summary.id, photo: start.summary.photo))
    #expect(state.parentIDs == [selected.id])
    model.startEvolution()
    let pending = state.clock
    model.stage = .fit
    await pending?.value
    #expect(!state.playing && !state.canContinue && state.selectedID == start.summary.id)
    #expect(await model.shutdown())
  }

  @Test("Independent comparisons survive, corrected pairs and direct reversals supersede stale labels")
  func corrections() throws {
    var engine = PortraitEvolution(index: try fixture(), seed: 2)
    let panel = try engine.start(study: .styles).members
    var review = PopulationReview(round: UUID(), members: panel)
    let a = panel[0].id, b = panel[1].id, c = panel[2].id
    try review.apply(.init(.reject, [a]))
    try review.apply(.init(.preferFirst, [a, b]))
    #expect(try review.observations().count == 1)
    try review.apply(.init(.preferFirst, [a, c]))
    #expect(try review.observations().count == 2)
    try review.apply(.init(.preferFirst, [b, a]))
    #expect(try review.observations().count == 2)
    try review.apply(.init(.clear, [a]))
    #expect(try review.observations().isEmpty)
  }
}
