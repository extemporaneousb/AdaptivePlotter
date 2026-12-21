import DrawingLibrary
import Foundation
import Observation
import os
import PortraitArtists
import PortraitLibrary

/// One question has a presentation identity in addition to its two drawing
/// IDs. A click or timer from a retired presentation cannot answer the next.
@MainActor @Observable
final class PopulationPairSession {
  struct Question: Identifiable {
    let display: StudioComparisonSession.Display
    var id: UUID { display.pair.presentation.id }
    let round: UUID
    let a, b: PopulationMember
    let controlled: Bool
    let hidesTreatment: Bool
    let admission: CorpusAdmission
    var choice: PopulationVote? = nil
    var effectiveDecision: UUID? = nil
    var recalledFrom: UUID? = nil
    var targets: [UUID] { [a.id, b.id] }

    static func label(_ member: PopulationMember) -> String {
      member.parents.isEmpty ? member.name : member.metrics.family.title
    }

    func explanation(study: PopulationStudy) -> String {
      if let choice {
        if choice == .skip { return "Previously skipped · Choose A or B to add a preference" }
        let side = choice == .preferFirst ? "A" : "B"
        return "You chose \(side) · A or B replaces your choice, Skip keeps it"
      }
      let kind: String
      if controlled { kind = "Controlled pair" }
      else if study.paired { kind = "Free comparison" }
      else if PopulationComparison.matched(a, b) { kind = "Similar style and stroke count" }
      else if a.metrics.family == b.metrics.family { kind = "Same style · different detail" }
      else { kind = "Different styles" }
      return kind + " · A / B to choose, Space to skip, H to hold"
    }

    func survives(in record: PopulationRecord) -> Bool {
      let killed = record.review.killed
      let roster = record.search.reviewable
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
  private(set) var exposure: StudioPresentation.Exposure?
  @ObservationIgnored private var mirror: StudioPopulationExposure?
  @ObservationIgnored private var exposureTicket: UUID?
  private let fixed: [PopulationMember]?
  @ObservationIgnored private var revoke: (@Sendable () -> Void)?

  init(fixed: [PopulationMember]? = nil) { self.fixed = fixed }

  /// A queued response can be retired up to the Library's atomic write
  /// boundary. Beyond that point retries reconcile the admitted operation.
  private func admission() -> @Sendable () -> Bool {
    enum State { case pending, granted, revoked }
    let permit = OSAllocatedUnfairLock(initialState: State.pending)
    revoke = { permit.withLock { if $0 == .pending { $0 = .revoked } } }
    return {
      permit.withLock {
        guard $0 != .revoked else { return false }
        $0 = .granted
        return true
      }
    }
  }

  private func retireExposure() {
    revoke?()
    revoke = nil
    exposure = nil
    mirror = nil
    exposureTicket = nil
  }

  var seeksMatch: Bool { presented % 3 == 2 }

  func canRecall(_ model: PortraitAuthoringModel) -> Bool {
    guard let previous, let current = model.population.current else { return false }
    return previous.survives(in: current)
  }

  func dismiss(_ model: PortraitAuthoringModel) {
    request = nil
    retireExposure()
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
    guard !Task.isCancelled, model.acceptsChanges, !state.guidePresented,
      !state.isReviewOnly, let store = model.populationStore, let current = state.current, current.summary.id == round,
      current.summary.photo == model.currentPhotoRef else { return }
    if let previous, !previous.survives(in: current) { self.previous = nil; advance = .none }
    if let shown, shown.round == round, !shown.survives(in: current) { self.shown = nil; advance = .none }
    if !pending && shown?.round == round { return }
    if held, let previous, previous.id == shown?.id {
      await restorePrevious(model)
      return
    }
    retireExposure()
    shown = nil
    let token = UUID()
    request = token
    pending = true
    failure = nil
    defer { if request == token { pending = false } }
    func valid() -> Bool {
      !Task.isCancelled && request == token && model.acceptsChanges
        && !state.guidePresented && !state.isReviewOnly && state.selectedID == round && state.review?.killed == current.review.killed
    }

    if let fixed {
      guard fixed.count == 2 else { return }
      await install(model, record: current, a: fixed[0], b: fixed[1], controlled: true, token: token)
      return
    }
    let action = advance
    advance = .none
    if action == .timeout, !held, evolve, !model.isBusy, state.runStep < state.runLimit {
      await breed(model)
      guard valid() else { return }
    }
    if state.runStep >= state.runLimit { evolve = false }
    let history: Set<Set<UUID>>
    do { history = try await store.reviewedPairs(for: current.summary.photo) }
    catch {
      model.blockOnOwnershipFailure(error)
      guard valid() else { return }
      shown = nil
      failure = error.localizedDescription
      return
    }
    guard valid() else { return }
    let killed = current.review.killed
    let survivors = current.search.population.filter { !killed.contains($0.id) }
    let needsOptIn = (current.search.study == .audition && current.summary.previous == nil)
      || current.search.study == .omission
    let controls = current.search.study.paired ? current.search.members : []
    let skipped = deferred
    let last = previous.map { Set($0.targets) }
    // Count presentations, not excluded pairs. The latter changes when
    // survivors die, on history reload and when unanswered questions cycle.
    let seekMatch = seeksMatch
    let sample = await Task.detached(priority: .userInitiated) {
      let live = Set(survivors.map(\.id))
      let committed = history.filter { $0.isSubset(of: live) }
      let choices = PopulationPairSampler(survivors: survivors, controls: controls, seekMatch: seekMatch)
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
      await install(model, record: current, a: next.a, b: next.b, controlled: next.controlled, token: token)
      if valid(), shown != nil { presented += 1 }
    case .hold:
      await restorePrevious(model)
      return
    case .exhausted(let reviewed):
      shown = nil
      // Only a fully judged roster can request a birth by itself. A failed
      // birth, a time limit or an explicit Hold always takes precedence.
      if action == .submission, !needsOptIn || evolve, !held, state.runStep < state.runLimit,
        survivors.count >= 2, reviewed, !model.isBusy {
        await breed(model)
      }
      return
    }
  }

  private func install(_ model: PortraitAuthoringModel, record: PopulationRecord, a: PopulationMember,
    b: PopulationMember, controlled: Bool, token: UUID, recalling old: Question? = nil) async {
    guard let library = model.populationStore?.library else { return }
    let admission = library.corpusAdmissionSnapshot()
    let opening = model.population.openRevision
    func current() -> Bool {
      !Task.isCancelled && request == token && model.acceptsChanges && !model.needsRecovery
        && model.population.openRevision == opening && !model.population.guidePresented
        && model.population.selectedID == record.summary.id && model.population.review?.killed == record.review.killed
    }
    do {
      let pair = try await StudioComparison.prepare(in: library, record: record, members: [a, b],
        style: model.strokeStyle, epoch: token)
      guard current() else { return }
      let prior = try await StudioDecisionStore(library: library).predecessor(for: pair)
      guard current() else { return }
      if let old, prior != old.effectiveDecision { throw StudioDecisionError.stalePredecessor }
      let display = try await Task.detached(priority: .userInitiated) { try StudioComparisonSession.Display(pair) }.value
      guard current() else { return }
      remaining = seconds
      shown = Question(display: display, round: record.summary.id, a: a, b: b, controlled: controlled,
        // Descendants keep this pool even when a first birth changes the study.
        hidesTreatment: old?.hidesTreatment ?? (fixed == nil && record.pool.matches(study: .omission, runtime: nil)),
        admission: admission, choice: old?.choice, effectiveDecision: prior, recalledFrom: old?.id)
    } catch {
      guard current() else { return }
      model.blockOnOwnershipFailure(error)
      failure = error.localizedDescription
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
    guard fixed == nil, duration > 0, exposure?.presentation == ticket else { return }
    for value in (1...duration).reversed() {
      guard !Task.isCancelled, shown?.id == ticket, !held, !pending else { return }
      remaining = value
      do { try await wait() } catch { return }
    }
    guard !Task.isCancelled, let pair = shown, pair.id == ticket, let current = model.population.current,
      pair.round == current.summary.id, pair.survives(in: current),
      !held, !pending, !model.isBusy, !model.needsRecovery, model.acceptsChanges,
      !model.population.isReviewOnly, !model.population.guidePresented,
      seconds == duration, let receipt = exposure, receipt.presentation == ticket else { return }
    // Timeout retires the ticket but never means explicit Skip or a vote.
    pending = true
    retireExposure()
    let timed = await model.recordPopulationPair(pair.display.pair, exposure: receipt, vote: .skip,
      predecessor: nil, mirror: nil, signal: .timeout, admit: admission())
    guard shown?.id == ticket, model.population.selectedID == pair.round else { return }
    if model.needsRecovery { dismiss(model); return }
    guard timed != nil else { failed(model); return }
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
  }

  func restorePrevious(_ model: PortraitAuthoringModel) async {
    guard !model.isBusy, let previous, let current = model.population.current,
      previous.survives(in: current) else { return }
    hold(model)
    retireExposure()
    deferred.remove(Set(previous.targets))
    let token = UUID()
    request = token
    pending = true
    shown = nil
    failure = nil
    await install(model, record: current, a: previous.a, b: previous.b, controlled: previous.controlled,
      token: token, recalling: previous)
    guard request == token else { return }
    self.previous = nil
    pending = false
  }

  /// Called by the canvas paint callback, never by a click or a timer.
  func expose(_ model: PortraitAuthoringModel, sheet: PopulationSheet, ticket: UUID) async {
    guard let pair = shown, pair.id == ticket, pair.round == sheet.record.summary.id,
      let current = model.population.current, current.summary.id == pair.round, pair.survives(in: current),
      exposureTicket != ticket, let library = model.populationStore?.library else { return }
    exposureTicket = ticket
    let value = pair.display.pair
    let receipt: StudioPresentation.Exposure
    do {
      receipt = try await Task.detached(priority: .userInitiated) {
        try value.presentation.displayed(images: value.images, reference: value.referencePNG, epoch: value.presentation.epoch)
      }.value
    } catch {
      if shown?.id == ticket { failure = error.localizedDescription }
      return
    }
    guard exposureTicket == ticket, shown?.id == ticket, request == receipt.epoch else { return }
    Task { await PopulationTrace.shared.question([pair.a, pair.b], round: pair.round, timedOut: false) }
    var conditions = [
      "surface": "Population A/B",
      "sides": "A, B",
      "questionHelp": fixed == nil ? pair.explanation(study: sheet.record.search.study) : "Source and variant",
      "controlled": String(pair.controlled),
      "matched": String(PopulationComparison.matched(pair.a, pair.b)),
      "questionSelection": fixed == nil ? "independent sampler" : "chosen source and variant",
      "heldAtExposure": String(held),
      "evolveOnTimeout": String(evolve)
    ]
    if pair.hidesTreatment {
      conditions["treatmentLabels"] = "hidden"
    } else {
      conditions["A.artistLabel"] = Question.label(pair.a)
      conditions["A.strokeCount"] = String(pair.a.lines.count)
      conditions["B.artistLabel"] = Question.label(pair.b)
      conditions["B.strokeCount"] = String(pair.b.lines.count)
    }
    conditions["birthPolicy"] = sheet.record.summary.policy?.description
    conditions["birthTask"] = sheet.record.summary.task?.description
    if fixed == nil { conditions["timeLimitSeconds"] = String(seconds) }
    if let recalledFrom = pair.recalledFrom { conditions["recalledFrom"] = recalledFrom.uuidString.lowercased() }
    if !value.presentation.aliases, let writer = StudioCorpusWriter.begin(library, status: model.corpusCaptureStatus,
      admission: pair.admission) {
      let privateCopy = StudioPopulationExposure(pair: value, round: pair.round, conditions: conditions, writer: writer)
      await privateCopy.settle()
      guard exposureTicket == ticket, shown?.id == ticket, request == receipt.epoch else { return }
      mirror = privateCopy
    }
    exposure = receipt
  }

  private func failed(_ model: PortraitAuthoringModel) {
    shown = nil
    failure = model.error ?? "The question changed. Choose another pair."
    pending = false
  }

  @discardableResult
  func answer(_ vote: PopulationVote, ticket: UUID, model: PortraitAuthoringModel) async -> Bool {
    guard !Task.isCancelled, !pending, !model.isBusy, !model.population.guidePresented,
      let pair = shown, pair.id == ticket, let current = model.population.current,
      pair.round == current.summary.id, pair.survives(in: current),
      let receipt = exposure, receipt.presentation == ticket, receipt.epoch == request,
      vote == .skip || (!pair.display.pair.presentation.aliases &&
        (vote == .preferFirst || vote == .preferSecond || (fixed != nil && vote == .both)))
    else { return false }
    pending = true
    let copy = mirror
    retireExposure()
    let recorded = await model.recordPopulationPair(pair.display.pair, exposure: receipt, vote: vote,
      predecessor: vote == .skip ? nil : pair.effectiveDecision, mirror: copy, admit: admission())
    guard shown?.id == pair.id else { return false }
    if model.needsRecovery { dismiss(model); return false }
    guard model.population.selectedID == pair.round, let recorded else {
      failed(model)
      return false
    }
    if fixed != nil {
      shown = nil
      return true
    }
    var answered = pair
    // Skipping a recalled question leaves its earlier preference intact.
    if vote != .skip {
      answered.choice = vote
      answered.effectiveDecision = recorded.id
    } else if answered.choice == nil { answered.choice = vote }
    previous = answered
    shown = nil
    held = false
    advance = .submission
    retry()
    return true
  }
}

struct PopulationPairSampler: Sendable {
  typealias Pair = PopulationComparison.Question
  let survivors: [PopulationMember]
  let controls: [PopulationMember]
  var seekMatch = false

  func next(excluding seen: Set<Set<UUID>>) -> Pair? {
    PopulationComparison.question(from: survivors, controls: controls, excluding: seen,
      seed: .random(in: 1...UInt64.max), seekMatch: seekMatch)
  }
}
