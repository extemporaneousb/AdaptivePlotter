import SwiftUI
import PortraitLibrary

struct PopulationPlaybackControls: View {
  let model: PortraitAuthoringModel
  @Bindable var workspace: PopulationWorkspace
  let train: () -> Void
  let more: () -> Void

  var body: some View {
    let reserve = workspace.sheet?.record.search.reserve ?? []
    let killed = workspace.review?.killed ?? []
    let survivors = (workspace.members + reserve).filter { !killed.contains($0.id) }.count
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        if survivors == 0 {
          Label(model.isBusy ? "All killed · migrating" : "All killed · migration due", systemImage: "arrow.triangle.branch")
        } else if workspace.sheet?.record.search.lineage?.migrated == true {
          Text("Migrated · \(survivors) survivors")
        } else {
          Text("\(survivors) \(survivors == 1 ? "survivor" : "survivors") · growing mating pool")
        }
        Spacer()
        if model.isBusy && workspace.playing {
          ProgressView().controlSize(.small)
          Text("Replacing one drawing…")
        } else if let lineage = workspace.sheet?.record.search.lineage, !workspace.members.isEmpty {
          Text("Updated \(lineage.slot + 1) · next \((lineage.slot + 1) % workspace.members.count + 1)")
        } else {
          Text("Next position 1")
        }
      }.font(.caption).foregroundStyle(.secondary)
      HStack(spacing: 10) {
        Button("Train A/B", systemImage: "rectangle.split.2x1", action: train)
          .disabled(model.isBusy || survivors < 2).accessibilityIdentifier("population.compare")
        Button("More drawings (\(reserve.count))", systemImage: "square.stack", action: more)
          .disabled(model.isBusy || reserve.isEmpty).accessibilityIdentifier("population.reserve")
        Spacer(minLength: 0)
        PopulationScoring(workspace: workspace).disabled(model.isBusy || workspace.playing)
      }
      HStack(spacing: 10) {
        Text("One new drawing per step").font(.caption).foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Picker("Interval", selection: $workspace.seconds) {
          Text("Manual").tag(0)
          ForEach([1, 3, 6, 10], id: \.self) { seconds in
            Text("Every \(seconds)s").tag(seconds)
          }
        }.labelsHidden().fixedSize().accessibilityIdentifier("population.interval")
          .help("Replace one position at a time, in order, then wrap. Pause after \(workspace.runLimit) replacements.")
          .onChange(of: workspace.seconds) { _, delay in
            if delay == 0 { workspace.pause() }
          }
        Button("Step", systemImage: "forward.frame.fill") { model.startEvolution(singleStep: true) }
          .disabled(model.isBusy || workspace.playing).accessibilityIdentifier("population.step")
          .help("Replace exactly one drawing and remain paused.")
        Button {
          if workspace.playing { workspace.pause() }
          else { model.startEvolution() }
        } label: {
          Label(workspace.playing ? "Pause" : workspace.canContinue ? "Resume" : "Evolve",
            systemImage: workspace.playing ? "pause.fill" : "play.fill").frame(width: 88)
        }.buttonStyle(.borderedProminent).controlSize(.large)
          .disabled(!workspace.playing && (model.isBusy || workspace.seconds == 0))
          .accessibilityIdentifier(workspace.playing ? "population.pause" : "population.evolve")
          .help(workspace.seconds == 0 ? "Choose an interval to start playback, or use Step." :
            "Replace one drawing per tick using random survivors. Pause after \(workspace.runLimit) replacements.")
      }
    }
  }
}
