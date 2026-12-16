import SwiftUI
import PortraitCore
import PortraitLibrary

/// Show the last recorded mask. Browsing the archive never records a preference.
struct FlowExplorationCandidateCard: View {
  let model: PortraitAuthoringModel
  let candidate: FlowPortfolioCandidate
  let open: () -> Void

  var body: some View {
    let revision = model.presentationIndex?.latestPrunes[candidate.id]
    let removed = revision?.removedIndices.count ?? 0
    let retained = revision?.drawing != nil || (removed == 0 && candidate.drawing != nil)
    let reason = model.candidateUnavailableReason(candidate)
    VStack(alignment: .leading, spacing: 6) {
      PortraitAuthoringImage(data: model.previews[candidate.id], identity: model.previewIdentity(candidate: candidate))
        .frame(maxWidth: .infinity).frame(height: 200)
      Text(model.drawingName(candidate)).font(.headline).lineLimit(1)
      Text("\(candidate.recipe.themeTitle) · \(candidate.strokeCount - removed) strokes")
        .font(.caption).foregroundStyle(.secondary)
      if removed >= candidate.strokeCount {
        Text("No strokes left in this revision.").font(.caption).foregroundStyle(.secondary)
      } else if let reason {
        Text(reason).font(.caption).foregroundStyle(.secondary)
        Button("Retry") { Task { await model.retryCandidateLoad() } }
      } else {
        Button(retained ? "Open drawing" : "Save & open", action: open)
          .accessibilityIdentifier("flowArchive.open.\(candidate.slot)")
          .help(retained ? "Open this saved revision." : "Save this revision to the Library and open it.")
      }
    }
    .padding(10).background(.background, in: RoundedRectangle(cornerRadius: 8))
    .overlay { RoundedRectangle(cornerRadius: 8).stroke(.secondary.opacity(0.3), lineWidth: 1) }
  }
}

extension PortraitAuthoringModel {
  /// Only an explicit request promotes an archived candidate. Never substitute
  /// another photo, drawing or removal mask if the selection changes mid-load.
  func openArchivedDrawing(_ archived: FlowPortfolioCandidate) async throws -> (PhotoRef?, DrawingRef)? {
    guard stage == .history, !Task.isCancelled, acceptsChanges, !needsRecovery, !isBusy,
      let photo = currentPhotoRef, selectedSource?.id == archived.sourceID,
      round?.id == archived.roundID, roundCandidates.contains(archived),
      candidateUnavailableReason(archived) == nil else { return nil }
    let mask = presentationIndex?.latestPrunes[archived.id]
    guard (mask?.removedIndices.count ?? 0) < archived.strokeCount else { return nil }
    let presentation = photoPresentationRevision &+ 1
    func isCurrent() -> Bool {
      !Task.isCancelled && acceptsChanges && photoPresentationRevision == presentation
        && stage == .history && currentPhotoRef == photo && round?.id == archived.roundID
        && candidate?.id == archived.id && prune?.id == mask?.id
    }
    await browseCandidate(archived.id)
    guard isCurrent(), error == nil, let selection = FlowArchiveSelection(model: self) else { return nil }
    let drawing = try await retainedDrawing()
    population.retentionRevision &+= 1
    guard isCurrent(), selection.isCurrent(in: self), let reference = drawing.reference else { return nil }
    // A historical preview can belong to a photo even when the original
    // input transforms were never recorded. Open that Drawing unscoped.
    if case .present = drawing.input { return (photo, reference) }
    return (nil, reference)
  }
}
