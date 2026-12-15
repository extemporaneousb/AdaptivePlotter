import DrawingLibrary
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
  func keepAudition(_ ids: [UUID], admission: CorpusAdmission? = nil) async {
    let state = population
    guard !ids.isEmpty, acceptsChanges, !isBusy, !needsRecovery, !state.playing,
      let store, stage == .explore, let record = state.current, let sheet = state.sheet, !state.isReviewOnly,
      record.summary.photo == currentPhotoRef, record.summary.previous == nil,
      record.search.study == .audition, state.unconfirmedPanel == ids else { return }
    let exposure = populationExposure(for: state.gallery.panel, sheet: sheet,
      prompt: state.gallery.more.isEmpty ? "Keep panel" : "Keep & next",
      conditions: ["surface": "Style auditions", "mode": "approve only unjudged survivors"], admission: admission)
    let events = ids.map { PopulationDecision(.parent, [$0]) }
    let opening = state.openRevision
    await perform("Keeping selected drawings…", replayAfterPartialCommit: true) {
      let next = try await store.keepPanel(events, in: record)
      if state.selectedID == next.round { state.review = next }
      for event in events { await exposure?.record(event) }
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
