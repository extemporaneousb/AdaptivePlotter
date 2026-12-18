import DrawingLibrary
import Foundation
import PlotterModel
import PortraitLibrary
import SwiftUI

/// Valid only for the explicitly selected Studio session. A reopened birth
/// has an audit trail but never re-activates a policy.
struct PopulationRanking: Sendable {
  let service: StudioRankingService
  let style: PlotterModel.StrokeStyle
  var policy: StudioRankingPolicy
}

extension PopulationWorkspace {
  func endRanking(_ reason: String? = nil) {
    rankingRequest = UUID()
    fitting?.cancel()
    fitting = nil
    if reason != nil { fixedRounds = max(1, fixedRounds) }
    ranking = nil
    rankingIssue = reason
  }

  func invalidateRanking(_ reason: String) {
    guard fitting != nil || ranking != nil else { return }
    endRanking(reason)
  }
}

extension PortraitAuthoringModel {
  func fitPopulationPolicy() async {
    guard !Task.isCancelled, acceptsChanges, !needsRecovery, !isBusy,
      !population.playing, !population.isReviewOnly, let parent = population.current,
      let store = populationStore, parent.summary.photo == currentPhotoRef else { return }
    let style = strokeStyle
    population.endRanking()
    let request = population.rankingRequest
    let service = StudioRankingService(library: store.library)
    let task = Task {
      let policy = try await service.fit(in: parent, style: style)
      try Task.checkCancellation()
      try await service.validate(policy, in: parent, style: style)
      return policy
    }
    population.fitting = task
    population.rankingJobs[request] = task
    defer { population.rankingJobs[request] = nil }
    do {
      let policy = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
      guard request == population.rankingRequest else { return }
      guard !Task.isCancelled, acceptsChanges, !isBusy, !needsRecovery,
        !population.playing, population.selectedID == parent.summary.id, currentPhotoRef == parent.summary.photo,
        strokeStyle == style else { throw StudioRankingError.stale }
      population.fitting = nil
      population.ranking = PopulationRanking(service: service, style: style, policy: policy)
    } catch {
      if acceptsChanges { blockOnOwnershipFailure(error) }
      if request == population.rankingRequest { population.endRanking(error.localizedDescription) }
    }
  }

  func checkPopulationPolicy() async {
    guard let active = population.ranking, let current = population.current else { return }
    let request = population.rankingRequest
    do { try await active.service.validate(active.policy, in: current, style: strokeStyle) }
    catch {
      if acceptsChanges { blockOnOwnershipFailure(error) }
      if request == population.rankingRequest, population.selectedID == current.summary.id {
        population.endRanking(error.localizedDescription)
      }
    }
  }
}

struct PopulationRankingControls: View {
  let model: PortraitAuthoringModel
  private var state: PopulationWorkspace { model.population }

  var body: some View {
    HStack {
      if let active = state.ranking {
        Label("Experimental · \(active.policy.informative) informative pairs · This photo and crop", systemImage: "scope")
          .accessibilityIdentifier("population.experimentalScoring")
        Button("Use fixed") { state.endRanking(); state.fixedRounds = max(1, state.fixedRounds) }
          .disabled(model.isBusy || state.playing)
          .accessibilityIdentifier("population.useFixed")
      } else if state.fitting != nil {
        ProgressView().controlSize(.small)
        Text("Checking local answers for this photo and crop…")
        Button("Cancel") { state.endRanking("Fit cancelled.") }
      } else {
        let mode = state.fixedRounds == 0 ? "Unscored" : "Fixed scoring"
        Label(state.rankingIssue.map { "\(mode) · \($0)" } ?? "\(mode) · Choices saved locally",
          systemImage: state.rankingIssue == nil ? "internaldrive" : "exclamationmark.triangle")
          .accessibilityIdentifier("population.fixedScoring")
        if state.sheet != nil {
          Button("Try local ranking") { Task { await model.fitPopulationPolicy() } }
            .help("Experimental. Fit this photo and crop for the current session. Only future births can change.")
            .disabled(model.isBusy || state.playing)
            .accessibilityIdentifier("population.tryRanking")
        }
      }
    }.font(.callout).foregroundStyle(.secondary).controlSize(.small)
  }
}
