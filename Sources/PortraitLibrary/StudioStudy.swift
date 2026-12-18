import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore

/// One precommitted, local, within-crop adaptation experiment. There is no
/// production policy installation path from a study, even after a pass.
package enum StudioStudy {
  package struct Entry: Codable, Sendable {
    package let photo: PhotoRef
    package let round: UUID
    package let style: StrokeStyle
    package init(photo: PhotoRef, round: UUID, style: StrokeStyle) {
      self.photo = photo
      self.round = round
      self.style = style
    }
  }

  package struct Manifest: Codable, Sendable {
    package let version: Int
    package let id: UUID
    package let seed: UInt64
    package let entries: [Entry]
    package init(id: UUID, seed: UInt64, entries: [Entry]) {
      version = 1
      self.id = id
      self.seed = seed
      self.entries = entries
    }
  }

  package enum Choice: String, Codable, Sendable, CaseIterable {
    case first, second, tie, neither, skip, keep, reject
    var decisive: Bool { self == .first || self == .second }
  }

  package enum Concern: String, Codable, Sendable, CaseIterable {
    case recognized, eyes, glasses, contours, diversity
  }

  package struct Response: Codable, Sendable {
    package let choice: Choice
    package let concerns: [Concern]
    package let exposure: StudioPresentation.Exposure?
    package let orderedImages: [ExchangeDigest]
    package init(_ choice: Choice, concerns: [Concern] = [], exposure: StudioPresentation.Exposure? = nil,
      orderedImages: [ExchangeDigest] = []) {
      self.orderedImages = orderedImages
      self.exposure = exposure
      self.choice = choice
      self.concerns = concerns
    }
  }

  package struct Prompt: Sendable {
    package let comparison: StudioComparison?
    package let images: [Data]
    package let reference: Data
    package let options: [Choice]
    package let group: Int

    func validate(_ answer: Response, origin: StudioDecision.Origin) throws {
      guard options.contains(answer.choice), (1...2).contains(images.count) else { throw invalid }
      if origin == .operatorInput {
        let ordered = [images[0], reference] + images.dropFirst()
        guard ordered.map(ExchangeDigest.hash) == answer.orderedImages else { throw invalid }
      }
    }
  }

  package typealias Judge = @Sendable (Prompt) async throws -> Response
  enum Role: String, Codable { case support, broad, matched, repeatCheck }
  enum Arm: String, Codable, CaseIterable { case unscored, fixed, learned }

  struct Schedule: Codable {
    let group: ExchangeDigest
    let pool: ExchangeDigest
    let seed: UInt64
    let pairs: [[UUID]]
    let repeatIndex: Int
    let acceptance: [Arm]
    let learnedFirst: Bool
  }

  struct ProtocolPin: Codable {
    let manifest: ExchangeDigest
    let origin: StudioDecision.Origin
    let schedule: [Schedule]
    let configuration: String
    let features: String
    let renderer: String
    let evaluator: String
  }

  struct Ballot: Codable {
    let role: Role
    let event: UUID
    let digest: ExchangeDigest
    let orderedInk: [ExchangeDigest]
    let answer: Response
    let probabilities: [String: Double]
  }

  struct Result: Codable {
    let group: ExchangeDigest
    let task: ExchangeDigest
    let taskPin: ExchangeDigest
    let informative: Int
    let fallback: Bool
    let ballots: [Ballot]
    let policies: [PolicyResult]
    let acceptance: [String: Response]
    let primary: Response?
    let win: Bool
    let repeatAgrees: Bool?
  }

  static var invalid: CorpusError { .invalid("Study inputs, answers or assigned groups do not match the locked protocol.") }

  /// Reserve matched contrasts first so broad sampling cannot use them up.
  private static func schedule(_ record: PopulationRecord, group: ExchangeDigest, seed: UInt64) throws -> Schedule {
    var random = PopulationRandom(state: seed)
    var candidates = record.search.population
    guard candidates.count >= 24, record.summary.previous == nil, record.review.events.isEmpty,
      record.decisionIDs.isEmpty, !record.pool.isHistorical, record.search.steps.count == 1 else { throw invalid }
    random.shuffle(&candidates)
    var matched = [[UUID]]()
    for _ in 0..<2 {
      var found = false
      for a in candidates {
        if let b = candidates.first(where: { b in
          a.id != b.id && a.metrics.family == b.metrics.family &&
          max(a.lines.count, b.lines.count) * 10 <= min(a.lines.count, b.lines.count) * 11
        }) {
          matched.append([a.id, b.id])
          candidates.removeAll { $0.id == a.id || $0.id == b.id }
          found = true
          break
        }
      }
      guard found else { throw invalid }
    }
    var pairs = stride(from: 0, to: 20, by: 2).map { [candidates[$0].id, candidates[$0 + 1].id] } + matched
    for i in pairs.indices where random.pick(2) == 0 { pairs[i].reverse() }
    var order = Arm.allCases
    random.shuffle(&order)
    return Schedule(group: group, pool: record.poolDigest, seed: seed, pairs: pairs,
      repeatIndex: 8 + random.pick(4), acceptance: order, learnedFirst: random.pick(2) == 0)
  }

  @discardableResult
  static func save<T: Encodable>(_ value: T, to url: URL) throws -> ExchangeDigest {
    let data = try DrawingArtifactCoding.encoder().encode(value)
    try data.write(to: url, options: .withoutOverwriting)
    return .hash(data)
  }

  package static func run(in library: DrawingLibrary, manifest: Data, expected: ExchangeDigest,
    directory: URL, synthetic: Bool, judge: Judge) async throws -> Report {
    guard ExchangeDigest.hash(manifest) == expected, manifest.count < 1 << 20 else { throw invalid }
    let plan = try JSONDecoder().decode(Manifest.self, from: manifest)
    let photos = plan.entries.map(\.photo)
    guard plan.version == 1, photos.count == 20, Set(photos).count == 20 else { throw invalid }
    let inventory = try await library.photos(limit: 21)
    guard inventory.next == nil, Set(inventory.entries.map(\.reference)) == Set(photos) else {
      throw CorpusError.invalid("Use a dedicated study Library with exactly the assigned Photos.")
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    let service = StudioRankingService(library: library)
    let store = StudioPopulationStore(library: library)
    let origin: StudioDecision.Origin = synthetic ? .fixture : .operatorInput
    let ledger = StudioDecisionStore(library: library, origin: origin, trial: plan.id)
    var random = PopulationRandom(state: plan.seed)
    var entries = plan.entries
    random.shuffle(&entries)
    func load(_ entry: Entry) async throws -> PopulationRecord {
      let summary = try await store.populationSummary(id: entry.round, photo: entry.photo)
      return try await store.population(summary)
    }
    // Lock every schedule before receiving even a single answer. A failure is
    // terminal for this assignment. Never replace groups or hunt for a win.
    let reservations = try await service.reserveTrial(plan.id, photos: photos)
    guard Set(reservations.values).count == 20 else { throw invalid }
    let revision = try await library.photoMetadataRevision()
    var schedules = [Schedule]()
    for entry in entries {
      guard let group = reservations[entry.photo], try await ledger.history(for: entry.photo).events.isEmpty else {
        throw invalid
      }
      let record = try await load(entry)
      guard record.pool.fieldWidth == entry.style.nominalLineWidth else { throw invalid }
      schedules.append(try schedule(record, group: group, seed: random.next()))
    }
    try manifest.write(to: directory.appendingPathComponent("manifest.json"), options: .withoutOverwriting)
    let protocolPin = try save(ProtocolPin(manifest: expected, origin: origin, schedule: schedules,
      configuration: StudioRanking.configuration, features: StudioRanking.revision,
      renderer: CorpusPresentedGeometry.renderer, evaluator: evaluation),
      to: directory.appendingPathComponent("protocol.json"))
    try Data(protocolPin.description.utf8).write(to: directory.appendingPathComponent("protocol.sha256"),
      options: .withoutOverwriting)
    var results = [Result]()
    var pins = ["manifest.json": expected, "protocol.json": protocolPin,
      "protocol.sha256": ExchangeDigest.hash(Data(protocolPin.description.utf8))]
    for (i, entry) in entries.enumerated() {
      try Task.checkCancellation()
      let schedule = schedules[i]
      let record = try await load(entry)
      guard record.poolDigest == schedule.pool, try await library.photoMetadataRevision() == revision,
        try await ledger.history(for: entry.photo).events.isEmpty else { throw invalid }
      let result = try await evaluate(record, style: entry.style, schedule: schedule,
        trial: plan.id, origin: origin, group: i + 1, library: library, ledger: ledger,
        service: service, directory: directory, judge: judge)
      guard try await library.photoMetadataRevision() == revision else { throw invalid }
      let name = "group-\(i + 1).json"
      pins[name] = try save(result, to: directory.appendingPathComponent(name))
      pins["support-\(i + 1)/task.json"] = result.taskPin
      pins["support-\(i + 1).sha256"] = .hash(Data(result.taskPin.description.utf8))
      results.append(result)
    }
    try await service.confirmTrial(plan.id, reservations: reservations)
    guard try await library.photoMetadataRevision() == revision else { throw invalid }
    for (file, digest) in pins {
      try Task.checkCancellation()
      let url = directory.appendingPathComponent(file)
      let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
      guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
        size <= 128 << 20, try ExchangeDigest.hash(Data(contentsOf: url)) == digest else { throw invalid }
    }
    try save(pins, to: directory.appendingPathComponent("inventory.json"))
    let report = try summarize(results, pin: protocolPin, synthetic: synthetic, seed: plan.seed)
    try save(report, to: directory.appendingPathComponent("report.json"))
    return report
  }

  private static func evaluate(_ record: PopulationRecord, style: StrokeStyle, schedule: Schedule,
    trial: UUID, origin: StudioDecision.Origin, group: Int, library: DrawingLibrary, ledger: StudioDecisionStore,
    service: StudioRankingService, directory: URL, judge: Judge) async throws -> Result {
    var ballots = [Ballot](), visible = Set<ExchangeDigest>()
    var model: StudioRanking.Model?
    var task: StudioRankingTask?
    var taskPin: ExchangeDigest?
    var repeatPair: StudioComparison?
    var reference = Data()
    let population = record.search.population
    let slate = Array(schedule.pairs.suffix(4))
    for slot in 0..<13 {
      try Task.checkCancellation()
      if slot == 8 {
        let frozen = try await service.freeze(in: record, style: style, trial: trial, seed: schedule.seed,
          support: Set(ballots.map(\.event)), slate: slate, origin: origin)
        guard frozen.group == schedule.group else { throw invalid }
        let pin = try frozen.export(to: directory.appendingPathComponent("support-\(group)"))
        try Data(pin.description.utf8).write(to: directory.appendingPathComponent("support-\(group).sha256"),
          options: .withoutOverwriting)
        task = frozen
        taskPin = pin
        if frozen.informative >= 4 { model = try? frozen.trialModel(trial: trial) }
        try Task.checkCancellation()
      }
      let role: Role = slot < 8 ? .support : slot < 10 ? .broad : slot < 12 ? .matched : .repeatCheck
      let pair: StudioComparison
      var predictions = [String: Double]()
      if role == .repeatCheck {
        guard let repeatPair else { throw invalid }
        pair = repeatPair
      } else {
        let members = schedule.pairs[slot].compactMap { id in population.first { $0.id == id } }
        guard members.count == 2, members.allSatisfy({ record.index.evaluate($0.lines) == $0.metrics }) else { throw invalid }
        pair = try await .prepare(in: library, record: record, members: members, style: style, epoch: UUID())
        for ink in pair.presentation.commitments where !visible.insert(ink.preview).inserted { throw invalid }
        if role != .support {
          guard let task, task.slateAliases.indices.contains(slot - 8),
            task.slateAliases[slot - 8] == pair.presentation.commitments.map(\.preview) else { throw invalid }
          func probability(_ scores: [Double]) throws -> Double {
            guard scores.count == 2, scores.allSatisfy({ $0.isFinite }) else { throw invalid }
            return 1 / (1 + exp(scores[1] - scores[0]))
          }
          let fixed = try probability(PopulationScorer.fixed.scores(members, index: record.index))
          let learned = try model.map { try probability(PopulationScorer.learned($0).scores(members, index: record.index)) }
          predictions = ["random": 0.5, "fixed": fixed, "learned": learned ?? fixed]
        }
      }
      reference = pair.referencePNG
      let prompt = Prompt(comparison: pair, images: pair.images, reference: reference,
        options: [.first, .second, .tie, .skip], group: group)
      let answer = try await judge(prompt)
      try prompt.validate(answer, origin: origin)
      let exposure: StudioPresentation.Exposure
      if origin == .fixture {
        exposure = try pair.presentation.displayed(images: pair.images, reference: reference, epoch: pair.presentation.epoch)
      } else {
        guard let displayed = answer.exposure else { throw invalid }
        try pair.presentation.validate(exposure: displayed, epoch: pair.presentation.epoch)
        exposure = displayed
      }
      let vote: PopulationVote = answer.choice == .first ? .preferFirst : answer.choice == .second ? .preferSecond : .skip
      let receipt = try await ledger.record(pair: pair, exposure: exposure, vote: vote, predecessor: nil, id: UUID(),
        signal: role == .broad || role == .matched ? .query : .answer)
      if slot == schedule.repeatIndex { repeatPair = try pair.reversed(exposure: exposure, epoch: UUID()) }
      ballots.append(try .init(role: role, event: receipt.id, digest: receipt.digest,
        orderedInk: pair.presentation.commitments.map(\.preview), answer: answer, probabilities: predictions))
    }
    guard let task, let taskPin else { throw invalid }
    let a = ballots[schedule.repeatIndex].answer.choice, b = ballots[12].answer.choice
    var outputs = [Arm: Data](), policies = [PolicyResult]()
    for arm in Arm.allCases {
      let (policy, output) = try runPolicy(arm, model: model, record: record, schedule: schedule, visible: visible)
      policies.append(policy)
      outputs[arm] = output
    }
    var acceptance = [String: Response]()
    for arm in schedule.acceptance {
      guard let output = outputs[arm] else { continue }
      let prompt = Prompt(comparison: nil, images: [output], reference: reference, options: [.keep, .reject, .skip], group: group)
      let rating = try await judge(prompt)
      try prompt.validate(rating, origin: origin)
      acceptance[arm.rawValue] = rating
    }
    var primary: Response?
    var win = false
    if let fixed = outputs[.fixed], let learned = outputs[.learned] {
      if fixed == learned { primary = .init(.tie) }
      else {
        let prompt = Prompt(comparison: nil, images: schedule.learnedFirst ? [learned, fixed] : [fixed, learned],
          reference: reference, options: [.first, .second, .tie, .neither, .skip], group: group)
        let rating = try await judge(prompt)
        try prompt.validate(rating, origin: origin)
        primary = rating
        win = rating.choice == (schedule.learnedFirst ? .first : .second)
      }
    }
    return Result(group: schedule.group, task: task.semantic, taskPin: taskPin, informative: task.informative, fallback: model == nil,
      ballots: ballots, policies: policies, acceptance: acceptance, primary: primary, win: win,
      repeatAgrees: a.decisive && b.decisive ? a != b : nil)
  }
}
