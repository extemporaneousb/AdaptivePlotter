import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore

package enum StudioRankingError: LocalizedError {
  case stale, unavailable, invalid
  package var errorDescription: String? {
    switch self {
    case .stale: "The source, decisions or grouping changed. Use fixed scoring until a fresh fit is ready."
    case .unavailable: "No usable comparison proof is available for this crop and policy."
    case .invalid: "The frozen ranking task differs from its evidence, purpose or reservation."
    }
  }
}

/// A portable ranking task contains the exact feature grid, displayed stroke
/// programs and the complete photo-local event prefix. The pin is supplied
/// separately. No original, raw reply, instruction or registry key is copied.
package struct StudioRankingTask: Codable, Sendable {
  package struct Row: Codable, Equatable, Sendable {
    package let id: UUID
    package let digest: ExchangeDigest
    package let reason: String
    package let first: [Double]?
    package let second: [Double]?
    package let preferFirst: Bool?
    let programs: [DrawingProgram]?
  }

  package let version: Int
  package let trial: UUID?
  package let origin: StudioDecision.Origin
  package let registry: ExchangeDigest
  package let group: ExchangeDigest
  package let groups: [CorpusSnapshotGroup]
  package let edges: [StudioGroupingEdge]
  package let context: StudioComparisonContext
  package let support: [UUID]
  package let slate: [[UUID]]
  package let slateAliases: [[ExchangeDigest]]
  package let slatePrograms: [[DrawingProgram]]
  package let seed: UInt64
  package let cutoff: Int
  package let curation: Int64
  package let configuration: String
  package let featureRevision: String
  package let rubric: String
  package let evaluator: String
  package let events: [StudioDecision]
  package let rows: [Row]
  let image: StudioRanking.Image
  package let semantic: ExchangeDigest
  package var informative: Int {
    rows.filter { row in
      guard let first = row.first, let second = row.second else { return false }
      return first.prefix(5) != second.prefix(5)
    }.count
  }

  private static let evaluation = "crop-local/1|probability=logistic|tie=slate-order|aliases=rendered-png"
  private static let question = "studio-crop-likeness/1"
  private struct Sample: Encodable {
    let id: UUID
    let order: Int
    let answer: PopulationVote
    let exposure: ExchangeDigest?
    let reason: String
    let first: [Double]?
    let second: [Double]?
  }
  private struct Semantic: Encodable {
    let context: StudioComparisonContext
    let registry: ExchangeDigest
    let group: ExchangeDigest
    let trial: UUID?
    let origin: StudioDecision.Origin
    let featureRevision: String
    let configuration: String
    let evaluator: String
    let rubric: String
    let seed: UInt64
    let slate: [[UUID]]
    let support: [UUID]
    let image: StudioRanking.Image
    let samples: [Sample]
  }

  init(context: StudioComparisonContext, grouping: StudioGrouping, events: [StudioDecision],
    image: StudioRanking.Image, programs: [UUID: [DrawingProgram]], trial: UUID?, origin: StudioDecision.Origin,
    support: Set<UUID>, slate: [[UUID]], slatePrograms: [[DrawingProgram]], seed: UInt64, curation: Int64) throws {
    guard let selected = grouping.selected[context.photo], grouping.selected.count == 1,
      let node = grouping.groups.first(where: { $0.id == selected }),
      node.reservations == [trial == nil ? .training : .heldOut],
      trial != nil ? (origin == .fixture || origin == .operatorInput) : origin == .operatorInput,
      events.count <= 32_768, slate.count <= 8_192 else { throw StudioRankingError.invalid }
    try StudioGrouping.verifyCombined([grouping])
    version = 1
    self.context = context
    registry = grouping.registry
    group = selected
    groups = grouping.groups
    edges = grouping.edges
    self.trial = trial
    self.origin = origin
    self.support = support.sorted { $0.uuidString < $1.uuidString }
    self.slate = slate
    self.slatePrograms = slatePrograms
    guard slatePrograms.map({ $0.map { $0.id.rawValue } }) == slate else { throw StudioRankingError.invalid }
    slateAliases = try slatePrograms.map { pair in
      try pair.map { program in
        guard program.fieldExtent == context.field, program.strokes.count <= context.budget.maximumStrokes,
          program.strokes.reduce(0, { $0 + $1.path.points.count }) <= context.budget.maximumPoints,
          program.strokes.allSatisfy({ $0.style == context.style }) else { throw StudioRankingError.invalid }
        return try ExchangeDigest.hash(StudioPresentation.geometry(program, context: context).render())
      }
    }
    self.seed = seed
    self.curation = curation
    self.image = image
    cutoff = events.count
    self.events = events
    configuration = StudioRanking.configuration
    featureRevision = StudioRanking.revision
    rubric = Self.question
    evaluator = Self.evaluation

    var history = StudioDecisionHistory()
    var answers = Set<UUID>(), supportIDs = Set<UUID>()
    for event in events {
      try Task.checkCancellation()
      guard event.photo == context.photo else { throw StudioRankingError.invalid }
      let data = try DrawingArtifactCoding.encoder().encode(event)
      try history.append(event, digest: .hash(data), bytes: data.count)
      if let trial, event.purpose == .trial(trial), event.signal == .answer {
        guard event.origin == origin, event.actor == .human, event.presentation?.context == context
        else { throw StudioRankingError.invalid }
        answers.insert(event.id)
        supportIDs.formUnion(event.targets)
      }
    }
    guard support == answers else { throw StudioRankingError.invalid }
    if trial != nil {
      let proposed = slate.flatMap { $0 }
      let ink = slateAliases.flatMap { $0 }
      let shown = Set(events.filter { support.contains($0.id) }.flatMap { $0.presentation?.commitments.map(\.preview) ?? [] })
      guard Set(ink).count == ink.count, shown.isDisjoint(with: ink) else { throw StudioRankingError.invalid }
      guard slate.allSatisfy({ $0.count == 2 }), Set(proposed).count == proposed.count,
        supportIDs.isDisjoint(with: proposed) else { throw StudioRankingError.invalid }
    }
    var rows = [Row](), samples = [Sample]()
    for event in events {
      let decision = history.reasons[event.id]
      let matches = trial == nil ? event.ordinary : support.contains(event.id)
      let reason: String
      var example: StudioRanking.Example?
      if decision != .unverified { reason = decision?.rawValue ?? "unavailable" }
      else if !matches { reason = "outsidePurpose" }
      else if event.presentation?.context != context { reason = "outsideScope" }
      else {
        guard let proof = event.presentation, let pair = programs[event.id], event.signal == .answer,
          proof.rubric == Self.question, !proof.aliases, event.winner != nil, pair.count == 2
        else { throw StudioRankingError.unavailable }
        let features = try zip(pair, proof.commitments).map { program, binding in
          let geometry = try StudioPresentation.geometry(program, context: context)
          guard program.fieldExtent == context.field, program.strokes.count == binding.strokes,
            program.strokes.reduce(0, { $0 + $1.path.points.count }) == binding.points,
            program.strokes.allSatisfy({ $0.style == context.style }),
            ExchangeDigest(program.contentHash) == binding.program,
            try ExchangeDigest.hash(DrawingArtifactCoding.encoder().encode(geometry)) == binding.geometry,
            try ExchangeDigest.hash(geometry.render()) == binding.preview else { throw StudioRankingError.invalid }
          return try StudioRanking.features(image: image, paths: program.strokes.map(\.path.points), field: context.field)
        }
        example = .init(first: features[0], second: features[1], preferFirst: event.vote == .preferFirst)
        reason = "included"
      }
      let first = example?.first.values, second = example?.second.values
      rows.append(try Row(id: event.id, digest: event.digest, reason: reason, first: first, second: second,
        preferFirst: example?.preferFirst, programs: example == nil ? nil : programs[event.id]))
      samples.append(.init(id: event.id, order: event.order, answer: event.vote, exposure: event.presentation?.digest,
        reason: reason, first: first, second: second))
    }
    self.rows = rows
    semantic = try .hash(DrawingArtifactCoding.encoder().encode(Semantic(context: context, registry: registry,
      group: group, trial: trial, origin: origin, featureRevision: featureRevision, configuration: configuration,
      evaluator: evaluator, rubric: rubric, seed: seed, slate: slate, support: self.support, image: image, samples: samples)))
  }

  private var grouping: StudioGrouping {
    .init(registry: registry, selected: [context.photo: group], groups: groups, edges: edges)
  }
  var bytes: Data {
    get throws {
      let value = try DrawingArtifactCoding.encoder().encode(self)
      guard value.count <= 128 << 20 else { throw StudioRankingError.invalid }
      return value
    }
  }

  private func model(includeLandmarks: Bool) throws -> StudioRanking.Model {
    let examples = try rows.compactMap { row -> StudioRanking.Example? in
      guard let a = row.first, let b = row.second, let first = row.preferFirst else { return nil }
      return try .init(first: .init(values: a), second: .init(values: b), preferFirst: first)
    }
    return try StudioRanking.fit(examples, includeLandmarks: includeLandmarks)
  }

  func operatorModel() throws -> StudioRanking.Model {
    guard trial == nil, origin == .operatorInput, informative > 0 else { throw StudioRankingError.unavailable }
    return try model(includeLandmarks: false)
  }

  package func trialModel(trial id: UUID, includeLandmarks: Bool = false) throws -> StudioRanking.Model {
    guard trial == id else { throw StudioRankingError.invalid }
    return try model(includeLandmarks: includeLandmarks)
  }

  package func export(to directory: URL) throws -> ExchangeDigest {
    let data = try bytes
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    try data.write(to: directory.appendingPathComponent("task.json"), options: .withoutOverwriting)
    return .hash(data)
  }

  package static func verify(directory: URL, expected: ExchangeDigest) throws -> Self {
    try verify(data: StudioGrouping.taskBytes(at: directory), expected: expected)
  }

  static func verify(data: Data, expected: ExchangeDigest) throws -> Self {
    guard ExchangeDigest.hash(data) == expected else { throw StudioRankingError.invalid }
    let decoded = try JSONDecoder().decode(Self.self, from: data)
    var programs = [UUID: [DrawingProgram]]()
    for row in decoded.rows { programs[row.id] = row.programs }
    let task = try Self(context: decoded.context, grouping: decoded.grouping, events: decoded.events,
      image: decoded.image, programs: programs, trial: decoded.trial, origin: decoded.origin,
      support: Set(decoded.support), slate: decoded.slate, slatePrograms: decoded.slatePrograms, seed: decoded.seed, curation: decoded.curation)
    guard try task.bytes == data else { throw StudioRankingError.invalid }
    return task
  }

  package static func verifyCombined(_ tasks: [Self]) throws {
    let roots = try StudioGrouping.verifyCombined(tasks.map(\.grouping))
    var seen = Set<UUID>(), studies = [UUID: Set<String>]()
    for task in tasks {
      guard let root = roots[task.group] else { throw StudioRankingError.invalid }
      if let trial = task.trial, !studies[trial, default: []].insert(root).inserted {
        throw StudioRankingError.invalid
      }
      for row in task.rows where row.reason == "included" {
        guard seen.insert(row.id).inserted else { throw StudioRankingError.invalid }
      }
    }
  }
}
