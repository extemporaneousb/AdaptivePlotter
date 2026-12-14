import SwiftUI
import PortraitArtists

/// Current training evidence is independent of the frozen score on a specimen.
struct PopulationTrainingView: View {
  let workspace: PopulationWorkspace
  let excluded: Bool
  @State private var showingFitness = false

  var body: some View {
    HStack(spacing: 10) {
      if let issue = workspace.trainingIssue {
        Label("Training unavailable", systemImage: "exclamationmark.triangle").help(issue)
      } else if let fit = workspace.training {
        Label(fit.count == 1 ? "1 example" : "\(fit.count) examples", systemImage: "chart.bar")
          .fontWeight(.medium)
          .help("Current eligible labels and comparisons for this photo, after corrections. Automatic steps, timeouts and saves add none.")
        Text(fit.comparisonCount == 1 ? "1 pair" : "\(fit.comparisonCount) pairs")
          .help("Pairs that differ in measured features. This count measures training exposure, not accuracy.")
        if excluded {
          Label("Photo excluded", systemImage: "eye.slash")
            .help("Choices on this photo are saved but do not train the model.")
        } else if let density = fit.directions?["lifts"] {
          Text("Denser preference \(density.mean.formatted(.percent.precision(.fractionLength(0))))")
            .help("Smoothed estimate of preference for the denser drawing across \(density.observations) materially different pairs. Other differences can affect the choice.")
        }
        Spacer(minLength: 0)
        Button("Fitness", systemImage: "chart.xyaxis.line") { showingFitness = true }
          .controlSize(.small)
          .accessibilityIdentifier("population.fitness")
          .popover(isPresented: $showingFitness) {
            PopulationFitnessPlot(fit: fit, members: workspace.gallery.panel,
              active: (workspace.adaptive || workspace.usePreference) && workspace.displayedRounds > 0)
          }
        Text(policy(fit)).foregroundStyle(.primary)
          .help("Scoring for the next birth. Adaptive increases the number of scored rounds and the playback limit as informative judgments accumulate.")
      } else {
        Text("Loading training history…")
      }
    }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("population.training")
  }

  private func policy(_ fit: PortraitPreference) -> String {
    if workspace.sheet == nil && (workspace.study.paired || workspace.study == .audition) { return "Unscored start" }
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
