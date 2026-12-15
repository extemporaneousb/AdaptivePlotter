import PortraitCore
import SwiftUI

@MainActor
struct StudioAgentComparisonView: View {
  @Bindable var model: StudioAgentComparisonModel
  let open: (Drawing) -> Void
  let close: () -> Void

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Blind comparison").font(.title2)
          Spacer()
          Button("Close", action: close)
        }
        if model.preparing { ProgressView("Preparing matched artwork…") }
        if let failure = model.failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
        if let pair = model.pair {
          Text(StudioAgentComparisonModel.question)
          Text("Sides are anonymized. You may recognize drawings seen before this comparison.").foregroundStyle(.secondary)
          HStack(spacing: 12) {
            image(pair.displayImages[0], label: "A")
            image(pair.displayImages[1], label: "B")
            image(pair.displayImages[2], label: "Prepared reference")
          }
          .task(id: pair.id) { await model.expose(pair.id) }
          humanControls
          judgeControls
          if model.humanChoice != nil {
            HStack {
              Button("Open A") { open(pair.drawings[0]) }
              Button("Open B") { open(pair.drawings[1]) }
            }
          }
        }
      }.padding()
    }
  }

  private func image(_ image: CGImage, label: String) -> some View {
    VStack {
      Text(label).font(.headline)
      Image(decorative: image, scale: 1).resizable().scaledToFit()
        .border(.secondary.opacity(0.3))
        .frame(minHeight: 180, idealHeight: 260, maxHeight: 320)
        .accessibilityLabel(label)
    }.frame(maxWidth: .infinity)
  }

  private var humanControls: some View {
    HStack {
      Text("Your judgment")
      Button("Prefer A") { Task { await model.answer(.a) } }
      Button("Prefer B") { Task { await model.answer(.b) } }
      Button("Skip") { Task { await model.answer(.abstain) } }
      if let choice = model.humanChoice {
        Text(choice == .abstain ? "Skipped" : "Chose " + choice.rawValue).foregroundStyle(.secondary)
      }
    }.disabled(!model.exposed || model.humanChoice != nil)
  }

  @ViewBuilder private var judgeControls: some View {
    if model.judgeState == .unanswered {
      Text("Ask Codex to judge the same ordered images under rubric \(StudioAgentComparisonModel.rubric). Images are processed remotely.")
        .foregroundStyle(.secondary)
      Toggle("Allow this comparison to be sent to Codex", isOn: $model.approveRemote)
      Button("Ask Codex to judge") { model.judge() }
        .disabled(!model.exposed || !model.approveRemote)
    } else if model.humanChoice == nil, model.judgeState != .waiting {
      Text("Codex judgment finished. Choose or skip to see the outcome.").foregroundStyle(.secondary)
    } else {
      switch model.judgeState {
      case .waiting: ProgressView("Awaiting Codex judgment…")
      case .chosen(let choice, let reason): Text("Codex chose " + choice.rawValue + ". " + reason)
      case .abstained(let reason): Text("Codex abstained. " + reason)
      case .failed(let reason): Text("Codex judgment failed. " + reason).foregroundStyle(.red)
      case .unanswered: EmptyView()
      }
    }
  }
}
