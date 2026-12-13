import Foundation

extension PortraitAuthoringModel {
  /// Only the owner of the active token may publish to the viewport. Manual
  /// Step remains a manual birth even after reopening a population.
  func startEvolution(singleStep: Bool = false, scheduled: Bool = false,
    wait: @escaping @Sendable (Int) async throws -> Void = {
      try await Task.sleep(for: .seconds($0))
    }) {
    let state = population
    guard acceptsChanges, !isBusy, !needsRecovery, stage == .explore, !state.playing,
      let current = state.current, current.summary.photo == currentPhotoRef,
      !current.pool.isHistorical, !current.search.members.isEmpty else { return }
    let photo = current.summary.photo
    if !state.canContinue || state.runStep >= state.runLimit { state.runStep = 0 }
    let token = UUID()
    state.clockID = token
    let manual = singleStep || state.seconds == 0
    var automatic = scheduled || (!manual && state.current?.search.lineage != nil)
    state.clock = Task { @MainActor [weak self] in
      defer { if state.clockID == token { state.clockID = nil; state.clock = nil } }
      while !Task.isCancelled, state.clockID == token, let self, self.acceptsChanges,
        self.stage == .explore, self.currentPhotoRef == photo {
        let before = state.selectedID
        await self.generatePopulation(evolving: true, clockID: token, automatic: automatic)
        guard !Task.isCancelled, state.clockID == token, state.selectedID != before, self.error == nil else { return }
        state.runStep += 1
        guard !manual, state.seconds > 0, state.runStep < state.runLimit else { return }
        do { try await wait(state.seconds) } catch { return }
        guard state.seconds > 0 else { return }
        automatic = true
      }
    }
  }
}
