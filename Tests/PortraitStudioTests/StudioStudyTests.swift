import CoreGraphics
import DrawingLibrary
import Foundation
import PlotterModel
@testable import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
import Testing

@Suite("Disposable ranking protocol", .serialized)
struct StudioStudyTests {
  private func entry(_ library: DrawingLibrary, _ number: Int, dimension: Int = 320) async throws -> (StudioStudy.Entry, PopulationRecord) {
    let source = FlowAuthoringFixture.image(number)
    let photo = try await StudioPhotoStore(library: library).addPhoto(data: source, title: "Generated \(number)")
    try await library.updatePhotoMetadata(photo, patch: .init(subjectID: .set("fixture-\(number)"),
      sessionID: .set("isolated-\(number)")))
    let prepared = try PortraitImageAnalyzer.prepareSource(data: source, faceAnalyzer: { image in
      PortraitFaceLandmarkAnalyzer.retain(observations: [], width: image.width, height: image.height)
    }, personMaskAnalyzer: { _ in .init(status: .notRequested, requestRevision: 0) })
    let raster = try PortraitImageAnalyzer.analyze(preparedSource: prepared,
      options: .init(cropToFace: false, removeBackground: false),
      maximumDimension: dimension)
    var paths = [[CGPoint]]()
    for i in 0..<120 {
      let x = Double(i % 12) * 0.08 + 0.02, y = Double(i / 12) * 0.09 + 0.03
      paths.append([.init(x: x, y: y), .init(x: x + 0.045, y: y + Double(i % 4 + 1) * 0.012)])
    }
    let base = try PopulationNativeFixture.record(photo: photo, raster: raster, paths: paths)
    var rng = PopulationRandom(state: UInt64(number + 1))
    var founders = [PopulationMember]()
    for n in 0..<24 {
      var indices = Array(paths.indices)
      rng.shuffle(&indices)
      let lines = indices.prefix(10 + n).sorted()
      founders.append(.init(id: UUID(), name: "Sample \(n)", lines: lines, parents: [], metrics: base.index.evaluate(lines)))
    }
    var search = PopulationSearch(seed: UInt64(number + 1), study: .styles, steps: [Array(founders.prefix(6))])
    search.additionalFounders = Array(founders.dropFirst(6))
    let record = PopulationRecord(summary: base.summary, pool: base.pool, index: base.index, poolDigest: base.poolDigest,
      search: search, decisionIDs: [], review: .init(round: base.summary.id, search: search, previous: nil))
    try await StudioPopulationStore(library: library).publishPopulation(record,
      newPool: StudioPopulationStore.populationAsset(record.pool))
    return (try .init(photo: photo, round: record.summary.id, style: StrokeStyle(nominalLineWidth: 0.4,
      penProfileID: PenProfileID())), record)
  }

  @Test("Pin a single member versus native Flow, reverse it and recover the original frozen fit offline")
  func opening() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (input, record) = try await entry(library, 4)
    let id = UUID()
    let ledger = StudioDecisionStore(library: library, origin: .fixture, trial: id)
    let service = StudioRankingService(library: library)
    _ = try await service.reserveTrial(id, photos: [input.photo])
    let pair = try await StudioComparison.prepare(in: library, record: record, member: record.search.members[0],
      style: input.style, epoch: UUID(), flowFirst: false)
    func submit(_ sample: StudioComparison, _ vote: PopulationVote, _ predecessor: UUID?) async throws -> UUID {
      let displayed = try sample.presentation.displayed(images: sample.images, reference: sample.referencePNG,
        epoch: sample.presentation.epoch)
      return try await ledger.record(pair: sample, exposure: displayed, vote: vote, predecessor: predecessor, id: UUID()).id
    }
    let first = try await submit(pair, .preferFirst, nil)
    let task = try await service.freeze(in: record, style: input.style, trial: id, support: [first])
    // A compiled but sub-pen line in a proposed slate must be rejected before
    // computing an alias or ranking it against an approved alternative.
    var builder = try StrokeDocumentBuilder(id: ProgramID(), fieldExtent: task.context.field,
      source: .init(kind: "fixture", sourceIdentifier: "short-query"))
    try builder.appendStroke([.init(x: 10, y: 10), .init(x: 10.1, y: 10)], style: input.style)
    let short = try StrokeCompiler.compile(builder.document())
    let grouping = StudioGrouping(registry: task.registry, selected: [input.photo: task.group],
      groups: task.groups, edges: task.edges)
    let proposed = [short, pair.programs[0]]
    #expect(throws: ArtistArtwork.Refusal.detail(1)) {
      try StudioRankingTask(context: task.context, grouping: grouping, events: task.events, image: task.image,
        programs: [first: pair.programs], trial: id, origin: task.origin, support: [first],
        slate: [proposed.map { $0.id.rawValue }], slatePrograms: [proposed], seed: task.seed, curation: task.curation)
    }
    let output = ProcessInfo.processInfo.environment["STUDIO_RANKING_FIXTURE_OUTPUT"].map { URL(fileURLWithPath: $0) } ?? root
    let directory = output.appendingPathComponent("task")
    let pin = try task.export(to: directory)
    try Data(pin.description.utf8).write(to: output.appendingPathComponent("pin.txt"), options: .withoutOverwriting)
    try await service.validate(task, in: record, style: input.style)
    #expect(throws: (any Error).self) { try task.operatorModel() }
    let fit = try task.trialModel(trial: id)
    try JSONEncoder().encode(fit).write(to: output.appendingPathComponent("model.json"), options: .withoutOverwriting)
    #expect(fit.informative == 1)
    let candidates = record.search.population
    let before = try PopulationScorer.learned(fit).scores(candidates, index: record.index)
    let revised = try await submit(pair.renewed(epoch: UUID()), .preferSecond, first)
    await #expect(throws: (any Error).self) { try await service.validate(task, in: record, style: input.style) }
    let correction = try await service.freeze(in: record, style: input.style, trial: id, support: [first, revised])
    let inverted = try correction.trialModel(trial: id)
    let after = try PopulationScorer.learned(inverted).scores(candidates, index: record.index)
    #expect(task.semantic != correction.semantic && after == before.map { -$0 })
    #expect(before.firstIndex(of: before.max()!) != after.firstIndex(of: after.max()!))
    #expect(try await library.corpusHistory().isEmpty)
    #expect(try await library.drawings().entries.isEmpty)
    let history = try await ledger.history(for: input.photo, verifying: true, trial: id)
    #expect(history.eligible.isEmpty && history.trialRows.map(\.id) == [revised])
    #expect(try await StudioPopulationStore(library: library).population(record.summary).review.events.isEmpty)
    await library.closeLibrary()
    let checked = try StudioRankingTask.verify(directory: directory, expected: pin)
    #expect(try checked.trialModel(trial: id) == fit)
    #expect(throws: (any Error).self) { try checked.trialModel(trial: UUID()) }
    #expect(throws: (any Error).self) { try StudioRankingTask.verify(directory: directory, expected: .hash(Data())) }
  }

  private actor Bench {
    var counts = [Int: Int]()
    func respond(_ prompt: StudioStudy.Prompt) throws -> StudioStudy.Response {
      guard let pair = prompt.comparison else {
        return .init(prompt.images.count == 1 ? .keep : .tie, concerns: [.diversity])
      }
      counts[prompt.group, default: 0] += 1
      let slot = counts[prompt.group] ?? 0
      if prompt.group == 1 && slot < 7 { return .init(.skip) }
      if prompt.group == 2 && slot == 9 { return .init(.tie) }
      return .init(pair.programs[0].strokes.count < pair.programs[1].strokes.count ? .first : .second)
    }
  }

  @Test("Engineering rehearsal uses 260 synthetic exposures and 3,600 capped attempts, never deployable",
    .enabled(if: ProcessInfo.processInfo.environment["STUDIO_SYNTHETIC_STUDY_OUTPUT"] != nil))
  func rehearsal() async throws {
    let url = try #require(ProcessInfo.processInfo.environment["STUDIO_SYNTHETIC_STUDY_OUTPUT"])
    let output = URL(fileURLWithPath: url)
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    var entries = [StudioStudy.Entry]()
    for i in 0..<20 { entries.append(try await entry(library, i, dimension: 40).0) }
    let plan = StudioStudy.Manifest(id: UUID(), seed: 123456, entries: entries)
    let bytes = try DrawingArtifactCoding.encoder().encode(plan)
    let judge = Bench()
    let report = try await StudioStudy.run(in: library, manifest: bytes, expected: .hash(bytes), directory: output,
      synthetic: true, judge: { try await judge.respond($0) })
    #expect(report.synthetic && report.outcome == "engineering only")
    #expect(report.groups == 20 && report.fits == 19 && report.wins == 0)
    #expect(report.noKeeper["fixed", default: 0] == 0)
    #expect(report.responseCounts["support.skip"] == 6)
    #expect(report.responseCounts["broad.tie"] == 1)
    #expect(report.pairedIntervals.count == 3)
    #expect(await judge.counts.values.allSatisfy { $0 == 13 })
    await library.closeLibrary()
    let cold = DrawingLibrary(directoryURL: root)
    for item in entries {
      let history = try await StudioDecisionStore(library: cold).history(for: item.photo)
      #expect(history.events.count == 13 && history.effective.isEmpty && history.eligible.isEmpty)
      #expect(history.events.filter { $0.signal == .query }.count == 4)
      #expect(history.events.filter { $0.purpose == .diagnostic }.count == 1)
      #expect(history.seenPairs.isEmpty)
    }
    #expect(try await cold.corpusHistory().isEmpty)
    await cold.closeLibrary()
  }
}
