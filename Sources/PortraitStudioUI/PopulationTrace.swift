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
    let learned: Double?
    let parents: [UUID]

    init(_ member: PopulationMember, fit: PortraitPreference?) {
      id = member.id
      parents = member.parents
      family = member.metrics.family.id
      strokes = member.lines.count
      coverage = member.metrics.coverage
      featureCoverage = member.metrics.featureCoverage
      ink = member.metrics.ink
      fixed = member.metrics.score
      learned = fit?.isTrained == true ? fit?.utility(member.metrics) : nil
    }
  }

  struct Event: Codable {
    let version: Int
    let date: Date
    let kind: String
    let round: UUID
    var previous, root: UUID?
    var study, seed, vote: String?
    var depth, position, rounds, eligible, distinctStrokes, observations, comparisons, recommendedRounds: Int?
    var automatic, migrated, matched, resampled: Bool?
    var targets: [UUID]?
    var drawings: [Specimen]?
    var weights: [String: Double]?

    init(_ kind: String, round: UUID, fit: PortraitPreference? = nil) {
      version = 1
      date = Date()
      self.kind = kind
      self.round = round
      observations = fit?.count
      comparisons = fit?.comparisonCount
      recommendedRounds = fit?.recommendedRounds
    }
  }

  func birth(_ record: PopulationRecord) {
    guard url != nil, !failed else { return }
    let summary = record.summary, search = record.search
    let fit = search.preference ?? search.breederPreference
    var event = Event(summary.previous == nil ? "founders" : "birth", round: summary.id, fit: fit)
    event.previous = summary.previous
    event.root = summary.root
    event.study = search.study.rawValue
    event.seed = String(search.seed) // Preserve UInt64 in JavaScript consumers.
    event.depth = summary.depth
    event.rounds = search.steps.count - 1
    event.position = search.lineage?.slot
    event.automatic = summary.automatic
    event.migrated = search.lineage?.migrated
    event.targets = summary.breeders
    event.eligible = search.lineage?.eligibleIDs.count ?? search.population.count
    event.distinctStrokes = Set(search.members.flatMap(\.lines)).count
    event.drawings = search.members.map { Specimen($0, fit: fit) }
    append(event)
  }

  func panel(_ members: [PopulationMember], round: UUID, resampled: Bool = false) {
    guard url != nil, !failed else { return }
    var event = Event("panel", round: round)
    event.targets = members.map(\.id)
    event.resampled = resampled
    event.drawings = members.map { Specimen($0, fit: nil) }
    event.distinctStrokes = Set(members.flatMap(\.lines)).count
    append(event)
  }

  func vote(_ decision: PopulationDecision, round: UUID, fit: PortraitPreference?) {
    guard url != nil, !failed else { return }
    var event = Event("decision", round: round, fit: fit)
    event.vote = decision.vote.rawValue
    event.targets = decision.targets
    event.weights = fit?.weights
    append(event)
  }

  func question(_ members: [PopulationMember], round: UUID, timedOut: Bool) {
    guard url != nil, !failed, members.count == 2 else { return }
    var event = Event(timedOut ? "timeout" : "question", round: round)
    event.targets = members.map(\.id)
    event.matched = PopulationComparison.matched(members[0], members[1])
    event.drawings = members.map { Specimen($0, fit: nil) }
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
