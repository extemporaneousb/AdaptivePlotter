import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

/// Disposable data exercises the normal operator route. No trial ballots or
/// synthetic task exports are supplied to the live policy API.
@MainActor
@Suite("Crop-specific ranking controls")
struct PopulationRankingSessionTests {
  private func sample(_ library: DrawingLibrary, _ directory: URL) async throws -> PortraitAuthoringModel {
    let model = PortraitAuthoringModel(directory: directory, library: library)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Synthetic policy control")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 42)
    return model
  }

  @Test("Explicit local fit survives only validated births and cannot follow changed curation")
  func explicitSession() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let baseline = ProcessInfo.processInfo.environment["STUDIO_BASELINE_ROOT"]
    if baseline?.isEmpty == false {
      _ = try await StudioPhotoStore(library: library).addPhoto(data: FlowAuthoringFixture.image(9), title: "Unrelated")
    }
    let model = try await sample(library, directory)
    let state = model.population
    let record = try #require(state.current)
    let source = try #require(record.search.members.first)
    let photo = record.summary.photo
    #expect(state.ranking == nil && state.fitting == nil)
    await model.fitPopulationPolicy()
    #expect(state.ranking == nil && state.rankingIssue != nil)
    let comparison = StudioComparisonSession()
    await comparison.prepare(in: library, source: .member(record, source, model.strokeStyle), flowFirst: true)
    let presented = try #require(comparison.display?.pair)
    comparison.painted(presented.presentation.id)
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while comparison.exposure == nil && comparison.issue == nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(15))
    }
    let receipt = try #require(comparison.exposure)
    await comparison.vote(.preferSecond, in: library, ticket: receipt.id)
    try #require(comparison.answer == .preferSecond)
    comparison.dismiss()

    await model.fitPopulationPolicy()
    let active = try #require(state.ranking, Comment(rawValue: state.rankingIssue ?? "Missing policy"))
    #expect(active.policy.informative == 1)
    state.fixedRounds = 0
    await model.generatePopulation(evolving: true, seed: 312)
    let first = try #require(state.current)
    #expect(first.summary.previous == record.summary.id)
    #expect(first.summary.task == active.policy.task && first.summary.policy == active.policy.policy)
    try #require(state.ranking != nil, Comment(rawValue: state.rankingIssue ?? "Reuse refused"))
    let diagnostics = DrawingLibraryDiagnostics.shared
    let beforeBirth = diagnostics.snapshot()
    await model.generatePopulation(evolving: true, seed: 313)
    if let baseline, !baseline.isEmpty {
      let counters = diagnostics.delta(since: beforeBirth)
      #expect(counters["domainQueries.studio.decision.head/1", default: 0] > 0)
      #expect(counters["domainQueries." + StudioPhotoReceipt.kind, default: 0] == 0)
      #expect(counters["domainQueries.studio.ranking-task/1", default: 0] == 0)
      #expect(counters["assetReads", default: 0] == 0)
      let folder = URL(fileURLWithPath: baseline, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try JSONEncoder().encode(counters).write(to: folder.appendingPathComponent("cached-birth.json"), options: .atomic)
    }
    let second = try #require(state.current)
    #expect(second.summary.previous == first.summary.id && second.summary.task == first.summary.task)
    #expect(try await library.corpusConsent() == nil)
    try await library.updatePhotoMetadata(photo, patch: .init(excluded: true))
    await model.generatePopulation(evolving: true, seed: 314)
    let third = try #require(state.current)
    #expect(state.ranking == nil && state.rankingIssue != nil)
    #expect(third.summary.previous == second.summary.id && third.summary.task == nil)
    #expect(third.summary.policy == .hash(Data("fixed/1".utf8)))
    #expect(!model.needsRecovery)
    #expect(await model.shutdown())
    await library.closeLibrary()

    let cold = PortraitAuthoringModel(directory: directory)
    await cold.open()
    try #require(await cold.openPopulation(first.summary.id, photo: photo))
    #expect(cold.population.current?.summary == first.summary)
    let audit = StudioRankingService(library: try #require(cold.populationStore?.library))
    let task = try await audit.retainedTask(active.policy.task)
    #expect(try task.operatorModel() == active.policy.model)
    #expect(try ExchangeDigest.hash(task.bytes) == first.summary.task)
    #expect(task.trial == nil && task.informative == 1)
    #expect(cold.population.ranking == nil && cold.population.fitting == nil)
    await cold.fitPopulationPolicy()
    #expect(cold.population.ranking == nil && cold.population.rankingIssue != nil)
    #expect(await cold.shutdown())
  }

  @Test("Study output ratings require the painted ticket and bind exact bitmap order")
  func blindOutput() async throws {
    let session = StudioStudyScreen.Session()
    let first = FlowAuthoringFixture.image(1), second = FlowAuthoringFixture.image(2)
    let original = FlowAuthoringFixture.image(3)
    var obsolete = UUID()
    for both in [false, true] {
      let images = both ? [first, second] : [first]
      let prompt = StudioStudy.Prompt(comparison: nil, images: images, reference: original,
        options: both ? [.first, .second, .tie, .neither, .skip] : [.keep, .reject, .skip], group: 1)
      let response = Task { try await session.respond(to: prompt) }
      defer { session.stop(); response.cancel() }
      let deadline = ContinuousClock.now.advanced(by: .seconds(5))
      while session.page == nil, ContinuousClock.now < deadline { await Task.yield() }
      let page = try #require(session.page)
      let choice: StudioStudy.Choice = both ? .first : .keep
      session.answer(choice, id: page.id)
      session.painted(obsolete, id: page.id)
      session.painted(page.content.ticket, id: UUID())
      #expect(!session.enabled && session.page?.id == page.id)
      session.painted(page.content.ticket, id: page.id)
      try #require(session.enabled)
      session.answer(choice, id: page.id)
      let result = try await response.value
      let expected = both ? [first, original, second] : [first, original]
      #expect(result.choice == choice && result.exposure == nil)
      #expect(result.orderedImages == expected.map(ExchangeDigest.hash))
      obsolete = page.content.ticket
    }
  }

  @Test("Cancellation retires a queued fit before its completion reaches the workspace")
  func cancelledFit() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let model = try await sample(library, directory)
    let gate = DrawingEditCommitGate()
    try await library.editGate(gate)
    let value = try DrawingEditFixture.value()
    let held = Task { try await library.retain(value, reason: "Unrelated write") }
    defer { gate.release() }
    try #require(await gate.waitUntilHeld())
    let fit = Task { await model.fitPopulationPolicy() }
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while model.population.fitting == nil, ContinuousClock.now < deadline { await Task.yield() }
    try #require(model.population.fitting != nil)
    model.cancel()
    gate.release()
    _ = try await held.value
    await fit.value
    #expect(model.population.ranking == nil && model.population.fitting == nil)
    #expect(model.population.rankingIssue == "Fit cancelled.")
    #expect(!model.needsRecovery)
    #expect(await model.shutdown())
    await library.closeLibrary()
  }
}
