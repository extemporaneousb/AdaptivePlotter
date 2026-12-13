import SwiftUI
import PortraitLibrary

struct PopulationPlaybackControls: View {
  let model: PortraitAuthoringModel
  @Bindable var workspace: PopulationWorkspace
  let train: () -> Void
  let browse: (_ removed: Bool) -> Void

  var body: some View {
    let gallery = workspace.gallery
    let survivors = gallery.count
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        if survivors == 0 {
          Label(model.isBusy ? "All killed · migrating" : "All killed · migration due", systemImage: "arrow.triangle.branch")
        } else {
          Text("Showing \(gallery.panel.count) of \(survivors) \(survivors == 1 ? "survivor" : "survivors")")
            .monospacedDigit()
          if workspace.sheet?.record.search.lineage?.migrated == true { Text("Migrated") }
        }
        Spacer()
        if !gallery.more.isEmpty {
          Button("Resample", systemImage: "shuffle") { workspace.resample() }
            .help("Rotate other survivors into view without breeding or voting.")
            .accessibilityIdentifier("population.resample")
          Button("More drawings (\(gallery.more.count))", systemImage: "square.stack") { browse(false) }
            .accessibilityIdentifier("population.reserve")
        }
        if !gallery.removed.isEmpty {
          Button("Removed (\(gallery.removed.count))", systemImage: "arrow.uturn.backward") { browse(true) }
            .accessibilityIdentifier("population.removed")
        }
      }.font(.callout).foregroundStyle(.secondary).controlSize(.small).disabled(model.isBusy)
      HStack(spacing: 10) {
        Button("Train A/B", systemImage: "rectangle.split.2x1", action: train)
          .disabled(model.isBusy || survivors < 2).accessibilityIdentifier("population.compare")
        if model.isBusy && workspace.playing { ProgressView().controlSize(.small) }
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
