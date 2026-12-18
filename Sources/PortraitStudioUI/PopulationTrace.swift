import Foundation
import OSLog
import PortraitArtists
import PortraitLibrary

/// Optional JSON Lines stream for replay analysis. One file per process,
/// separate from the library. Never serialize a Photo, path or raw review.
actor PopulationTrace {
  static let shared = PopulationTrace(directory: ProcessInfo.processInfo.environment["PORTRAIT_TRACE_DIRECTORY"])
  private let url: URL?
  private var output: FileHandle?
  private var failed = false

  init(directory: String?) {
    url = directory.flatMap { path in
      guard path.hasPrefix("/") else { return nil }
      return URL(fileURLWithPath: path, isDirectory: true)
        .appendingPathComponent("population-\(UUID().uuidString).jsonl")
    }
  }

  struct Specimen: Codable {
    let id: UUID
    let family: String
    let strokes: Int
    let coverage, featureCoverage, ink, fixed: Double
    let parents: [UUID]

    init(_ member: PopulationMember) {
      id = member.id
      parents = member.parents
      family = member.metrics.family.id
      strokes = member.lines.count
      coverage = member.metrics.coverage
      featureCoverage = member.metrics.featureCoverage
      ink = member.metrics.ink
      fixed = member.metrics.score
    }
  }

  struct Event: Codable {
    let version: Int
    let date: Date
    let kind: String
    let round: UUID
    var previous, root: UUID?
    var study, seed, vote, birthTask, birthPolicy: String?
    var depth, position, rounds, eligible, distinctStrokes: Int?
    var automatic, migrated, matched, resampled: Bool?
    var targets: [UUID]?
    var drawings: [Specimen]?

    init(_ kind: String, round: UUID) {
      version = 1
      date = Date()
      self.kind = kind
      self.round = round
    }
  }

  func birth(_ record: PopulationRecord) {
    guard url != nil, !failed else { return }
    let summary = record.summary, search = record.search
    var event = Event(summary.previous == nil ? "founders" : "birth", round: summary.id)
    event.previous = summary.previous
    event.root = summary.root
    event.study = search.study.rawValue
    event.seed = String(search.seed) // Preserve UInt64 in JavaScript consumers.
    event.birthTask = summary.task?.description
    event.birthPolicy = summary.policy?.description
    event.depth = summary.depth
    event.rounds = search.steps.count - 1
    event.position = search.lineage?.slot
    event.automatic = summary.automatic
    event.migrated = search.lineage?.migrated
    event.targets = summary.breeders
    event.eligible = search.lineage?.eligibleIDs.count ?? search.population.count
    event.distinctStrokes = Set(search.members.flatMap(\.lines)).count
    event.drawings = search.members.map { Specimen($0) }
    append(event)
  }

  func panel(_ members: [PopulationMember], round: UUID, resampled: Bool = false) {
    guard url != nil, !failed else { return }
    var event = Event("panel", round: round)
    event.targets = members.map(\.id)
    event.resampled = resampled
    event.drawings = members.map { Specimen($0) }
    event.distinctStrokes = Set(members.flatMap(\.lines)).count
    append(event)
  }

  func vote(_ decision: PopulationDecision, round: UUID) {
    guard url != nil, !failed else { return }
    var event = Event("decision", round: round)
    event.vote = decision.vote.rawValue
    event.targets = decision.targets
    append(event)
  }

  func question(_ members: [PopulationMember], round: UUID, timedOut: Bool) {
    guard url != nil, !failed, members.count == 2 else { return }
    var event = Event(timedOut ? "timeout" : "question", round: round)
    event.targets = members.map(\.id)
    event.matched = PopulationComparison.matched(members[0], members[1])
    event.drawings = members.map { Specimen($0) }
    append(event)
  }

  private func append(_ event: Event) {
    guard let url else { return }
    do {
      if output == nil {
        guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
          throw CocoaError(.fileWriteUnknown)
        }
        output = try FileHandle(forWritingTo: url)
      }
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      encoder.outputFormatting = .sortedKeys
      var data = try encoder.encode(event)
      data.append(0x0A)
      try output?.write(contentsOf: data)
    } catch {
      failed = true
      Logger(subsystem: "com.bullard.PortraitStudio", category: "Population")
        .error("Disabled population trace after write failure: \(error.localizedDescription)")
    }
  }
}
