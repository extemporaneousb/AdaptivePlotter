import Foundation
import PortraitArtists
import PortraitLibrary

extension PopulationWorkspace {
  var unconfirmedPanel: [UUID] {
    let judged = review?.judged ?? []
    return gallery.panel.map(\.id).filter { !judged.contains($0) }
  }
}

extension PortraitAuthoringModel {
  /// Silence, browsing and a timer never create a positive judgment. Confirm
  /// only the surviving cards actually shown at the time of the click.
  func keepAudition(_ ids: [UUID]) async {
    let state = population
    guard !ids.isEmpty, acceptsChanges, !isBusy, !needsRecovery, !state.playing,
      let store, stage == .explore, let record = state.current, !record.pool.isHistorical,
      record.summary.photo == currentPhotoRef, record.summary.previous == nil,
      record.search.study == .audition, state.unconfirmedPanel == ids else { return }
    let events = ids.map { PopulationDecision(.parent, [$0]) }
    let opening = state.openRevision
    await perform("Keeping selected drawings…", replayAfterPartialCommit: true) {
      let next = try await store.keepPanel(events, in: record)
      if state.selectedID == next.round { state.review = next }
      await state.refreshTraining(from: store, photo: self.currentPhotoRef)
      for event in events {
        await PopulationTrace.shared.vote(event, round: next.round, fit: state.training)
      }
    }
    if error == nil, state.selectedID == record.summary.id, opening == state.openRevision {
      state.resample()
    }
  }
}
