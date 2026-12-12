import Foundation

extension FlowAuthoringModel {
  /// A run begins with explicit choices. Continuation only ranks the last
  /// displayed offspring, with the same number of breeding slots. No vote
  /// is inferred from waiting, inspecting, pausing or leaving this screen.
  func startEvolution(singleStep: Bool = false, wait: @escaping @Sendable (Int) async throws -> Void = {
    try await Task.sleep(for: .seconds($0))
  }) {
    let state = population
    guard acceptsChanges, !isBusy, !needsRecovery, stage == .explore, !state.playing,
      let current = state.current, current.summary.photo == currentPhotoRef,
      !current.pool.isHistorical, !state.parentIDs.isEmpty || state.canContinue else { return }
    let count = state.parentIDs.count
    if count > 0 {
      invalidateGeneration()
      state.breederCount = count
    }
    if state.runStep >= PopulationWorkspace.runLimit { state.runStep = 0 }
    let token = UUID()
    state.clockID = token
    state.clock = Task { @MainActor [weak self] in
      defer { if state.clockID == token { state.clockID = nil; state.clock = nil } }
      var human = count > 0
      while !Task.isCancelled, state.clockID == token, let self, self.acceptsChanges,
        self.stage == .explore, self.currentPhotoRef == current.summary.photo {
        let before = state.selectedID
        await self.generatePopulation(evolving: true, clockID: token,
          automaticCount: human ? 0 : state.breederCount)
        guard !Task.isCancelled, state.clockID == token, state.selectedID != before, self.error == nil else { return }
        human = false
        state.runStep += 1
        guard !singleStep, state.seconds > 0, state.runStep < PopulationWorkspace.runLimit else { return }
        do { try await wait(state.seconds) } catch { return }
        guard state.seconds > 0 else { return }
      }
    }
  }
}
