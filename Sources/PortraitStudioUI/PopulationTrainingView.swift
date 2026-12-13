import SwiftUI
import PortraitArtists

/// Current training evidence is independent of the frozen score on a specimen.
struct PopulationTrainingView: View {
  let workspace: PopulationWorkspace
  let excluded: Bool

  var body: some View {
    HStack(spacing: 10) {
      if let issue = workspace.trainingIssue {
        Label("Training unavailable", systemImage: "exclamationmark.triangle").help(issue)
      } else if let fit = workspace.training {
        Label(fit.count == 1 ? "1 example" : "\(fit.count) examples", systemImage: "chart.bar")
          .fontWeight(.medium)
          .help("Current eligible labels and comparisons in this library, after corrections. Automatic steps, timeouts and saves add none.")
        Text(fit.comparisonCount == 1 ? "1 informative pair" : "\(fit.comparisonCount) informative pairs")
          .help("Pairs that differ in measured features. This count measures training exposure, not accuracy.")
        if excluded {
          Label("Photo excluded", systemImage: "eye.slash")
            .help("Choices on this photo are saved but do not train the model.")
        } else if let density = fit.directions?["lifts"] {
          Text("Denser preference \(density.mean.formatted(.percent.precision(.fractionLength(0))))")
            .help("Smoothed estimate of preference for the denser drawing across \(density.observations) materially different pairs. Other differences can affect the choice.")
        }
        Spacer(minLength: 0)
        if workspace.adaptive, fit.recommendedRounds > 0, let next = fit.nextRoundThreshold,
          workspace.sheet != nil || !workspace.study.paired {
          Text("Extra round at \(next) pairs")
            .help("At \(next) informative pairs, Adaptive adds one scoring round per birth.")
        }
        Text(policy(fit)).foregroundStyle(.primary)
          .help("Scoring for the next birth. Adaptive increases the number of scored rounds and the playback limit as informative judgments accumulate.")
      } else {
        Text("Loading training history…")
      }
    }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("population.training")
  }

  private func policy(_ fit: PortraitPreference) -> String {
    if workspace.sheet == nil && workspace.study.paired { return "Unscored start" }
    let n = workspace.displayedRounds
    guard n > 0 else { return "Next · unscored" }
    let learned = (workspace.adaptive || workspace.usePreference) && fit.isTrained
    return (learned ? "Next · learned" : "Next · fixed") + " ×\(n)"
  }
}

struct PopulationScoring: View {
  @Bindable var workspace: PopulationWorkspace
  var body: some View {
    Toggle("Adaptive", isOn: $workspace.adaptive)
      .accessibilityIdentifier("population.adaptive")
      .help("Apply learned scores as soon as useful votes exist, with up to five rounds per birth. Turn off to set the number of rounds yourself.")
    if !workspace.adaptive {
      Stepper(value: $workspace.fixedRounds, in: 0...5) {
        Text("Rounds \(workspace.fixedRounds)").monospacedDigit()
      }.fixedSize()
      Toggle("Learn", isOn: $workspace.usePreference)
        .help("Use eligible votes for scoring and migration. Uncheck for fixed scoring.")
    }
  }
}
