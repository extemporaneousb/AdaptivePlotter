import SwiftUI

/// Preferences contain the user's choice only. Reload capabilities each
/// time the sheet opens. Never restore a prompt, image or approval.
struct StudioModelPicker: View {
  let draft: StudioCodexDraft
  @AppStorage("PortraitStudio.drawingModel.v1") private var saved = Data()
  @State private var retry = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let option = draft.selectedOption {
        HStack(spacing: 18) {
          Picker("Model", selection: Binding(get: { draft.model.model }, set: {
            draft.selectModel($0)
            remember()
          })) {
            ForEach(draft.models) { item in
              Text(item.title).tag(item.id)
            }
          }
          .accessibilityIdentifier("drawing.agent.model")
          if let effort = draft.model.effort {
            Picker("Reasoning", selection: Binding(get: { effort }, set: {
              draft.selectEffort($0)
              remember()
            })) {
              ForEach(option.efforts, id: \.self) { value in
                Text(value.title).tag(value)
              }
            }
            .frame(maxWidth: 234)
            .accessibilityIdentifier("drawing.agent.effort")
          }
        }.pickerStyle(.menu)
        if let notice = draft.modelNotice {
          Text(notice).font(.callout).foregroundStyle(.secondary)
        }
      } else if let error = draft.modelError {
        HStack {
          Text(error).fixedSize(horizontal: false, vertical: true).foregroundStyle(.red)
          Spacer()
          Button("Retry") { retry += 1 }
        }
      } else {
        HStack {
          ProgressView().controlSize(.small)
          Text("Checking \(draft.providerName) models…").foregroundStyle(.secondary)
        }
      }
    }
    .task(id: retry) {
      let preferred = try? JSONDecoder().decode(StudioCodexDraft.Preference.self, from: saved)
      await draft.loadModels(preferred: preferred)
    }
  }

  private func remember() {
    if let data = try? JSONEncoder().encode(draft.preference) { saved = data }
  }
}
