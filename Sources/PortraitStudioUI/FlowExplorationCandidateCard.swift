import SwiftUI
import PortraitLibrary

/// Historical sets remain available for editing and ranking.
struct FlowExplorationCandidateCard: View {
  let model: PortraitAuthoringModel
  let candidate: FlowPortfolioCandidate

  private var drawingTitle: String { model.drawingName(candidate) }
  private var unavailableReason: String? { model.candidateUnavailableReason(candidate) }
  private var metadata: String {
    candidate.recipe.themeTitle + " · \(candidate.strokeCount) source lines" + (candidate.excluded ? " · excluded" : "")
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      imageButton
      if let availabilityCaption = unavailableReason {
        Text(availabilityCaption).font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      secondaryActions
    }.padding(10).background(.background, in: RoundedRectangle(cornerRadius: 8))
      .overlay {
        RoundedRectangle(cornerRadius: 8).stroke(model.candidate?.id == candidate.id
          ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: 1)
      }
  }

  private var imageButton: some View {
    Button { Task { await model.browseCandidate(candidate.id, prune: true) } } label: {
      VStack(alignment: .leading, spacing: 6) {
        PortraitAuthoringImage(data: model.previews[candidate.id], identity: model.previewIdentity(candidate: candidate))
          .frame(maxWidth: .infinity).frame(height: 220)
        HStack {
          Text(drawingTitle).font(.headline)
          Spacer()
          if candidate.id == model.round?.recommendedCandidateID {
            Label(model.isPredictedFavorite(candidate) ? "Predicted favorite" : "Suggested", systemImage: "sparkle").font(.caption)
          }
        }
        Text(metadata).font(.caption).foregroundStyle(.secondary)
      }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }.buttonStyle(.plain).disabled(unavailableReason != nil || !model.canNavigateExploration)
      .accessibilityLabel("Edit " + drawingTitle)
      .accessibilityIdentifier("flowAuthoring.tile.\(candidate.slot)")
      .help(unavailableReason ?? "Open this drawing to edit its strokes.")
  }

  private var secondaryActions: some View {
    HStack {
      Button("Edit drawing") { Task { await model.browseCandidate(candidate.id, prune: true) } }
        .disabled(unavailableReason != nil)
        .help(unavailableReason ?? "Remove or restore whole lines.")
      Spacer()
      Button { Task { await model.excludeCandidate(candidate, excluded: !candidate.excluded) } } label: {
        Image(systemName: candidate.excluded ? "eye.slash" : "eye")
      }.help(candidate.excluded ? "Include in training" : "Exclude from training")
    }.disabled(model.isBusy || model.needsRecovery)
  }
}
