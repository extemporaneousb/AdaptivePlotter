import Foundation
import PortraitArtists
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Opt-in population diagnostics")
struct PopulationTraceTests {
  @Test("Trace follows a real adaptive run without turning timeouts into votes or retaining artwork")
  @MainActor func trajectory() async throws {
    let root = DrawingEditFixture.root(), files = FileManager.default
    defer { try? files.removeItem(at: root) }
    let logs = root.appendingPathComponent("trace")
    try files.createDirectory(at: logs, withIntermediateDirectories: true)
    let model = PortraitAuthoringModel(directory: root.appendingPathComponent("library"), purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Private photo title")
    let state = model.population
    state.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let founders = try #require(state.current)
    let members = founders.search.members, round = founders.summary.id
    try #require(members.count >= 4)

    let trace = PopulationTrace(directory: logs.path)
    await trace.question([members[0]], round: round, timedOut: false)
    #expect(try files.contentsOfDirectory(atPath: logs.path).isEmpty)
    await trace.birth(founders)
    let unanswered = [members[2], members[3]]
    await trace.question(unanswered, round: round, timedOut: false)
    await trace.question(unanswered, round: round, timedOut: true)

    for (i, j) in [(0, 1), (0, 2), (0, 3), (1, 2)] {
      await model.judgePopulation(.preferFirst, targets: [members[i].id, members[j].id])
      let decision = try #require(state.review?.events.last)
      await trace.vote(decision, round: round, fit: state.training)
    }
    let trained = try #require(state.training)
    #expect(trained.comparisonCount == 4 && trained.recommendedRounds == 2)
    var births = [PopulationRecord]()
    for seed in [UInt64(312), UInt64.max] {
      await model.generatePopulation(evolving: true, seed: seed)
      let record = try #require(state.current)
      try #require(record.search.seed == seed)
      births.append(record)
      await trace.birth(record)
    }
    #expect(await model.shutdown())

    let outputs = try files.contentsOfDirectory(at: logs, includingPropertiesForKeys: nil)
    try #require(outputs.count == 1)
    let path = outputs[0]
    #expect(path.pathExtension == "jsonl")
    #expect(try files.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int == 0o600)
    let bytes = try Data(contentsOf: path)
    #expect(bytes.last == 0x0A)
    #expect(!String(decoding: bytes, as: UTF8.self).contains("Private photo title"))
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let events = try bytes.split(separator: 0x0A).map { line in
      try checkMetadata(Data(line))
      return try decoder.decode(PopulationTrace.Event.self, from: Data(line))
    }
    try #require(events.map(\.kind) == ["founders", "question", "timeout",
      "decision", "decision", "decision", "decision", "birth", "birth"])
    #expect(events.allSatisfy { $0.version == 1 })
    #expect(events.prefix(7).allSatisfy { $0.round == round })
    #expect(events[0].drawings?.map(\.id) == members.map(\.id))
    #expect(events[2].targets == unanswered.map(\.id))
    #expect(events.compactMap(\.vote) == Array(repeating: "preferFirst", count: 4))
    #expect(events[3...6].compactMap(\.comparisons) == [1, 2, 3, 4])
    #expect(events[6].weights == trained.weights)
    for (event, record) in zip(events.suffix(2), births) {
      #expect(event.root == round && event.previous == record.summary.previous && event.round == record.summary.id)
      #expect(event.seed == String(record.search.seed))
      #expect(event.position == record.search.lineage?.slot)
      #expect(event.rounds == trained.recommendedRounds && event.rounds == record.search.steps.count - 1)
      #expect(event.observations == 4 && event.comparisons == 4)
      #expect(event.eligible == record.search.population.count)
      #expect(event.distinctStrokes == Set(record.search.members.flatMap(\.lines)).count)
      #expect(event.drawings?.map(\.strokes) == record.search.members.map { $0.lines.count })
      #expect(event.drawings?.compactMap(\.learned) == record.search.members.map { trained.utility($0.metrics) })
    }
  }

  // Codable ignores unknown keys. Check the actual wire format as well, so
  // adding a photo, raw stroke or point array fails this privacy check.
  private func checkMetadata(_ data: Data) throws {
    let row = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(row.keys).isSubset(of: ["version", "date", "kind", "round", "previous", "root",
      "study", "seed", "vote", "depth", "position", "rounds", "eligible", "distinctStrokes",
      "observations", "comparisons", "recommendedRounds", "automatic", "migrated", "matched",
      "targets", "drawings", "weights"]))
    for drawing in row["drawings"] as? [[String: Any]] ?? [] {
      #expect(Set(drawing.keys).isSubset(of: ["id", "family", "strokes", "coverage",
        "featureCoverage", "ink", "fixed", "learned", "parents"]))
    }
  }
}
