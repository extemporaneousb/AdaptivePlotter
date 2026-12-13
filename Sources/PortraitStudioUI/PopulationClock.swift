import Foundation

extension FlowAuthoringModel {
  /// Each tick replaces one position. Pausing preserves the cursor; starting
  /// without a continuation begins at position one. Playback records no votes.
  func startEvolution(singleStep: Bool = false, wait: @escaping @Sendable (Int) async throws -> Void = {
    try await Task.sleep(for: .seconds($0))
  }) {
    let state = population
    guard acceptsChanges, !isBusy, !needsRecovery, stage == .explore, !state.playing,
      let current = state.current, current.summary.photo == currentPhotoRef,
      !current.pool.isHistorical, !current.search.members.isEmpty else { return }
    let continuing = state.canContinue
    if !continuing {
      invalidateGeneration()
      state.breederCount = 1
      state.runStep = 0
    }
    if state.runStep >= PopulationWorkspace.runLimit { state.runStep = 0 }
    let token = UUID()
    state.clockID = token
    state.clock = Task { @MainActor [weak self] in
      defer { if state.clockID == token { state.clockID = nil; state.clock = nil } }
      var first = !continuing
      while !Task.isCancelled, state.clockID == token, let self, self.acceptsChanges,
        self.stage == .explore, self.currentPhotoRef == current.summary.photo {
        let before = state.selectedID
        await self.generatePopulation(evolving: true, clockID: token,
          automaticCount: first ? 0 : max(1, state.breederCount))
        guard !Task.isCancelled, state.clockID == token, state.selectedID != before, self.error == nil else { return }
        first = false
        state.runStep += 1
        guard !singleStep, state.seconds > 0, state.runStep < PopulationWorkspace.runLimit else { return }
        do { try await wait(state.seconds) } catch { return }
        guard state.seconds > 0 else { return }
      }
    }
  }
}
