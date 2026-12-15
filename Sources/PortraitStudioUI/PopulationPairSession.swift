import Foundation
import Observation
import PortraitArtists
import PortraitLibrary

/// One question has a presentation identity in addition to its two drawing
/// IDs. A click or timer from a retired presentation cannot answer the next.
@MainActor @Observable
final class PopulationPairSession {
  struct Question: Identifiable {
    let id = UUID()
    let round: UUID
    let a, b: PopulationMember
    let controlled: Bool
    var choice: PopulationVote? = nil
    var targets: [UUID] { [a.id, b.id] }

    func survives(in record: PopulationRecord) -> Bool {
      let killed = record.review.killed
      let roster = record.search.population
      return targets.allSatisfy { id in !killed.contains(id) && roster.contains { $0.id == id } }
    }
  }

  private(set) var shown: Question?
  private(set) var previous: Question?
  private(set) var pending = true
  private(set) var revision = 0
  private(set) var remaining = 0
  private(set) var failure: String?
  var held = false
  var seconds = 10
  var evolve = false
  private var deferred = Set<Set<UUID>>()
  private var request: UUID?
  // Only an explicit submission or an opted-in timeout can authorize a
  // birth. Entering review, retrying and opening help are read-only.
  private enum Advance { case none, timeout, submission }
  private var advance = Advance.none
  private var presented = 0
  var seeksMatch: Bool { presented % 3 == 2 }

  func canRecall(_ model: PortraitAuthoringModel) -> Bool {
    guard let previous, let current = model.population.current else { return false }
    return previous.survives(in: current)
  }

  func dismiss(_ model: PortraitAuthoringModel) {
    request = nil
    shown = nil
    previous = nil
    pending = true
    advance = .none
    model.population.pause()
  }

  func retry() {
    pending = true
    revision += 1
  }

  func sample(_ model: PortraitAuthoringModel, round: UUID) async {
    let state = model.population
    guard !Task.isCancelled, model.acceptsChanges, model.stage == .explore, !state.guidePresented,
      !state.isReviewOnly, let store = model.store, let current = state.current, current.summary.id == round,
      current.summary.photo == model.currentPhotoRef else { return }
    if let previous, !previous.survives(in: current) { self.previous = nil; advance = .none }
    if let shown, shown.round == round, !shown.survives(in: current) { self.shown = nil; advance = .none }
    if !pending && shown?.round == round { return }
    let token = UUID()
    request = token
    pending = true
    failure = nil
    defer { if request == token { pending = false } }
    func valid() -> Bool {
      !Task.isCancelled && request == token && model.acceptsChanges && model.stage == .explore
        && !state.guidePresented && !state.isReviewOnly && state.selectedID == round && state.review?.killed == current.review.killed
    }

    let action = advance
    advance = .none
    if action == .timeout, !held, evolve, !model.isBusy, state.runStep < state.runLimit {
      await breed(model)
      guard valid() else { return }
    }
    if state.runStep >= state.runLimit { evolve = false }
    if state.training == nil || state.trainingPhoto != current.summary.photo {
      await state.refreshTraining(from: store, photo: current.summary.photo)
    }
    guard valid() else { return }
    if let issue = state.trainingIssue { shown = nil; failure = issue; return }
    let fit = state.training
    let killed = current.review.killed
    let survivors = current.search.population.filter { !killed.contains($0.id) }
    let history = state.reviewedPairs
    let audition = current.search.study == .audition && current.summary.previous == nil
    let controls = current.search.study.paired ? current.search.members : []
    let skipped = deferred
    let last = previous.map { Set($0.targets) }
    // Count presentations, not excluded pairs. The latter changes when
    // survivors die, on history reload and when unanswered questions cycle.
    let seekMatch = seeksMatch
    let seekDensity = audition && presented % 3 == 1
    let sample = await Task.detached(priority: .userInitiated) {
      let live = Set(survivors.map(\.id))
      let committed = history.filter { $0.isSubset(of: live) }
      let choices = PopulationPairSampler(survivors: survivors, controls: controls, preference: fit, seekMatch: seekMatch, seekDensity: seekDensity)
      if let next = choices.next(excluding: committed.union(skipped)) { return Selection.fresh(next) }
      if !skipped.isEmpty {
        // Timeout is not Skip. Revisit unanswered questions only after all
        // others have been shown, without immediately repeating a pair.
        if let other = choices.next(excluding: last.map { committed.union([$0]) } ?? committed) {
          return Selection.recycled(other)
        }
        if let last, last.isSubset(of: live), !committed.contains(last) { return Selection.hold }
      }
      return Selection.exhausted(reviewed: !committed.isEmpty)
    }.value
    guard valid() else { return }
    switch sample {
    case .fresh(let next), .recycled(let next):
      if case .recycled = sample { deferred = last.map { [$0] } ?? [] }
      presented += 1
      remaining = seconds
      shown = Question(round: round, a: next.a, b: next.b, controlled: next.controlled)
    case .hold:
      restorePrevious(model)
      return
    case .exhausted(let reviewed):
      shown = nil
      // Only a fully judged roster can request a birth by itself. A failed
      // birth, a time limit or an explicit Hold always takes precedence.
      if action == .submission, !audition || evolve, !held, state.runStep < state.runLimit,
        survivors.count >= 2, reviewed, !model.isBusy {
        await breed(model)
      }
      return
    }
    if let shown {
      Task { await PopulationTrace.shared.question([shown.a, shown.b], round: round, timedOut: false) }
    }
  }

  private enum Selection: Sendable {
    case fresh(PopulationPairSampler.Pair), recycled(PopulationPairSampler.Pair)
    case hold, exhausted(reviewed: Bool)
  }

  private func breed(_ model: PortraitAuthoringModel) async {
    model.startEvolution(singleStep: true, scheduled: true)
    await model.population.clock?.value
    if model.error != nil { evolve = false }
  }

  func countdown(_ model: PortraitAuthoringModel, ticket: UUID,
    wait: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }) async {
    let duration = seconds
    guard duration > 0 else { return }
    for value in (1...duration).reversed() {
      guard !Task.isCancelled, shown?.id == ticket, !held, !pending else { return }
      remaining = value
      do { try await wait() } catch { return }
    }
    guard !Task.isCancelled, let pair = shown, pair.id == ticket, let current = model.population.current,
      pair.round == current.summary.id, pair.survives(in: current),
      !held, !pending, !model.isBusy, !model.needsRecovery, model.acceptsChanges,
      model.stage == .explore, !model.population.isReviewOnly, !model.population.guidePresented,
      seconds == duration else { return }
    Task { await PopulationTrace.shared.question([pair.a, pair.b], round: pair.round, timedOut: true) }
    previous = pair
    deferred.insert(Set(pair.targets))
    advance = evolve ? .timeout : .none
    retry()
  }

  func hold(_ model: PortraitAuthoringModel) {
    held = true
    advance = .none
    model.population.pause()
    if pending, let pair = shown, pair.round == model.population.selectedID, previous?.id == pair.id {
      request = nil
      deferred.remove(Set(pair.targets))
      previous = nil
      pending = false
    }
  }

  func restorePrevious(_ model: PortraitAuthoringModel) {
    guard let previous, let current = model.population.current, previous.survives(in: current) else { return }
    hold(model)
    request = nil
    deferred.remove(Set(previous.targets))
    shown = Question(round: current.summary.id, a: previous.a, b: previous.b, controlled: previous.controlled,
      choice: previous.choice)
    Task { await PopulationTrace.shared.question([previous.a, previous.b], round: current.summary.id, timedOut: false) }
    self.previous = nil
    pending = false
    failure = nil
  }

  func answer(_ vote: PopulationVote, ticket: UUID, model: PortraitAuthoringModel) async {
    guard !Task.isCancelled, !pending, !model.isBusy, !model.population.guidePresented,
      let pair = shown, pair.id == ticket, let current = model.population.current,
      pair.round == current.summary.id, pair.survives(in: current) else { return }
    let before = model.population.review?.events.last?.id
    pending = true
    await model.judgePopulation(vote, targets: pair.targets)
    guard shown?.id == pair.id else { return }
    guard model.population.selectedID == pair.round, let last = model.population.review?.events.last,
      last.id != before, last.targets == pair.targets, last.vote == vote else {
      pending = false
      return
    }
    var answered = pair
    // Skipping a recalled question leaves its earlier preference intact.
    if vote != .skip || answered.choice == nil { answered.choice = vote }
    previous = answered
    shown = nil
    held = false
    advance = .submission
    retry()
  }
}

struct PopulationPairSampler: Sendable {
  typealias Pair = PopulationComparison.Question
  let survivors: [PopulationMember]
  let controls: [PopulationMember]
  let preference: PortraitPreference?
  var seekMatch = false
  var seekDensity = false

  func next(excluding seen: Set<Set<UUID>>) -> Pair? {
    PopulationComparison.question(from: survivors, controls: controls, excluding: seen,
      preference: preference, seed: .random(in: 1...UInt64.max), seekMatch: seekMatch, seekDensity: seekDensity)
  }
}
