import Foundation
import Observation

/// One playback owns both its timer and its pending Kill writes. A write
/// can overlap a timer or a birth, but the next birth always waits for it.
@MainActor @Observable
final class PopulationPlayback {
  let id = UUID()
  let singleStep: Bool
  let limit: Int
  private(set) var pending = Set<UUID>()
  @ObservationIgnored private var settled: CheckedContinuation<Void, Never>?
  @ObservationIgnored private var delay: Task<Void, Error>?
  @ObservationIgnored private var vacancies = [Int]()

  init(singleStep: Bool, limit: Int) {
    self.singleStep = singleStep
    self.limit = limit
  }

  func beginKill(_ id: UUID) -> Bool { pending.insert(id).inserted }

  func finishKill(_ id: UUID, vacancy: Int?) {
    if let vacancy {
      vacancies.append(vacancy)
      delay?.cancel()
    }
    pending.remove(id)
    if pending.isEmpty { releaseClock() }
  }

  func nextVacancy() -> Int? { vacancies.popLast() }

  func waitForKills() async {
    while !pending.isEmpty, !Task.isCancelled {
      await withCheckedContinuation { settled = $0 }
    }
  }

  /// No reserve left. Advance the next tick now, counting it against this
  /// run's existing budget, then return to the operator's chosen interval.
  func waitForTick(seconds: Int, wait: @escaping @Sendable (Int) async throws -> Void) async throws {
    guard vacancies.isEmpty else { return }
    let sleeper = Task { try await wait(seconds) }
    delay = sleeper
    defer { delay = nil }
    do { try await sleeper.value }
    catch is CancellationError where !vacancies.isEmpty { return }
  }

  func cancel() {
    delay?.cancel()
    releaseClock()
  }

  private func releaseClock() {
    settled?.resume()
    settled = nil
  }
}

extension PortraitAuthoringModel {
  /// Only the owner of the active token may publish to the viewport. Manual
  /// Step remains a manual birth even after reopening a population.
  func startEvolution(singleStep: Bool = false, scheduled: Bool = false,
    wait: @escaping @Sendable (Int) async throws -> Void = {
      try await Task.sleep(for: .seconds($0))
    }) {
    let state = population
    guard !Task.isCancelled, acceptsChanges, !isBusy, !needsRecovery, stage == .explore,
      !state.playing, !state.isReviewOnly, let current = state.current,
      current.summary.photo == currentPhotoRef, !current.search.members.isEmpty else { return }
    let photo = current.summary.photo
    if !state.canContinue || state.runStep >= state.runLimit { state.runStep = 0 }
    let run = PopulationPlayback(singleStep: singleStep || state.seconds == 0, limit: state.runLimit)
    state.playback = run
    var automatic = scheduled || (!run.singleStep && current.search.lineage != nil)
    state.clock = Task { @MainActor [weak self] in
      defer { if state.playback === run { state.playback = nil; state.clock = nil } }
      while !Task.isCancelled {
        await run.waitForKills()
        guard !Task.isCancelled, state.playback === run, let self, self.acceptsChanges, !self.needsRecovery,
          self.stage == .explore, self.currentPhotoRef == photo, !state.isReviewOnly, state.runStep < state.runLimit,
          run.singleStep || state.seconds > 0 else { return }
        let before = state.selectedID
        await self.generatePopulation(evolving: true, clockID: run.id, automatic: automatic)
        guard !Task.isCancelled, state.playback === run, state.selectedID != before, self.error == nil else { return }
        state.runStep += 1
        guard !run.singleStep, state.seconds > 0, state.runStep < state.runLimit else { return }
        do { try await run.waitForTick(seconds: state.seconds, wait: wait) } catch { return }
        automatic = true
      }
    }
  }
}
