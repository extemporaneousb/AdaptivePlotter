import DrawingLibrary
import PortraitLibrary
import PortraitCore
import SwiftUI

@MainActor
struct StudioCodexAuthoringView: View {
  @Bindable var draft: StudioCodexDraft
  let library: DrawingLibrary
  let generate: (Bool) -> Void
  let save: () -> Void
  let close: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Prompt Agent").font(.title2.bold())
      if draft.catalog != nil, draft.phase == .ready {
        StudioModelPicker(draft: draft)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if draft.phase == .ready { inputForm }
          if let message = draft.message { Text(message).foregroundStyle(.red).textSelection(.enabled) }
          ForEach(Array(draft.diagnostics.enumerated()), id: \.offset) { item in
            Text(item.element.detail).foregroundStyle(.red).textSelection(.enabled)
          }
          if let candidate = draft.candidate, draft.phase == .compiled || draft.phase == .saving {
            candidatePreview(candidate)
          }
        }.padding(.horizontal, 4)
      }
      if draft.phase == .ready || draft.canCorrect { consent }
      Divider()
      controls.buttonStyle(.bordered).controlSize(.large)
    }
  }

  private var inputForm: some View {
    VStack(alignment: .leading, spacing: 12) {
      TextField("Drawing instructions", text: Binding(get: { draft.instruction }, set: {
        draft.instruction = $0; draft.approval = false
      }), axis: .vertical)
        .lineLimit(3...8)
        .accessibilityIdentifier("drawing.codex.instructions")
      Picker("Input", selection: Binding(get: { draft.usePhoto }, set: {
        draft.usePhoto = $0; draft.approval = false
      })) {
        Text("Blank field").tag(false)
        if let ref = draft.photoReference {
          Text(draft.crop == nil ? "Prepared photo variant \(ref.revision.uuidString.prefix(8))" : "Current crop").tag(true)
        }
      }.pickerStyle(.radioGroup)
        .accessibilityIdentifier("drawing.codex.input")
      if let ref = draft.photoReference {
        if draft.usePhoto {
          Group {
            if let crop = draft.crop {
              PortraitAuthoringImage(data: crop.png, identity: ref.digest.description, maximumDimension: 320)
            } else {
              DrawingLibraryThumbnail(library: library, source: .input(ref), maximumDimension: 320)
            }
          }.frame(width: 158, height: 158).accessibilityLabel("Selected prepared raster")
        }
      } else {
        Text("Choose a photo in Drawing to use its current crop, or choose a saved variant in Photos.").foregroundStyle(.secondary)
      }
      if let observation = draft.observation { targetOption(observation) }
      if !draft.useTarget {
        LabeledContent("Intended height (mm)") {
          TextField("Optional", text: Binding(get: { draft.requestedHeight }, set: {
            draft.requestedHeight = $0; draft.approval = false
          })).textFieldStyle(.roundedBorder).frame(maxWidth: 120)
            .accessibilityLabel("Intended height in millimeters")
        }.frame(maxWidth: 320)
      }
    }
  }

  private func targetOption(_ observation: DrawingDestinationAuthoringTarget) -> some View {
    let size = observation.target.intendedSize
    let field = observation.target.field
    let ref = observation.drawing.revision.uuidString.prefix(8)
    let basis = "Captured for Drawing \(ref) · Field \(field.width.formatted()) × \(field.height.formatted())"
    let physical = "\(size.width.formatted()) × \(size.height.formatted()) mm"
    return VStack(alignment: .leading) {
      Toggle("Use target from Prepare (\(observation.evidenceLabel))", isOn: Binding(get: { draft.useTarget }, set: {
        draft.useTarget = $0; draft.approval = false
      })).accessibilityIdentifier("drawing.codex.target")
      Text("\(basis) · \(physical)").font(.caption).foregroundStyle(.secondary)
    }
  }

  private var consent: some View {
    let source = draft.usePhoto ? "the selected prepared raster" : "the blank field constraints"
    return VStack(alignment: .leading) {
      if draft.catalog == nil || draft.canCorrect {
        Text(draft.model.effort.map { "\(draft.model.model) · \($0.title) reasoning" } ?? draft.model.model)
          .font(.subheadline)
      }
      Text("\(draft.providerName) sends instructions, \(source), and any selected target constraints for remote processing. Private corpus retention is controlled separately.")
        .foregroundStyle(.secondary)
      if draft.canCorrect {
        Text("Correction also sends the exact refused Stroke and its mechanical diagnostics.")
          .foregroundStyle(.secondary)
      }
      Toggle("Allow this submission to \(draft.providerName)", isOn: $draft.approval)
        .disabled(!draft.modelReady)
        .accessibilityIdentifier("drawing.codex.transmission")
    }
  }

  private func candidatePreview(_ candidate: StudioCodexDraft.Candidate) -> some View {
    let value = candidate.value
    let drawing = value.drawing
    let preview = PortraitPlanePreview.reference(drawing.program,
      physicalHeightMM: value.requestedSize?.height, appearance: value.appearance)
    return VStack(alignment: .leading) {
      PortraitPlaneProgramPreview(preview: preview).frame(height: 300)
      if let selected = draft.selectedOption {
        Text([selected.title, draft.model.effort.map { "\($0.title) reasoning" }].compactMap { $0 }.joined(separator: " · "))
          .foregroundStyle(.secondary)
      }
      if candidate.corrected { Text("First pass refused · Correction compiled").foregroundStyle(.secondary) }
      Text("\(drawing.cachedSummary.strokeCount) strokes · Passed Stroke compilation").foregroundStyle(.secondary)
    }
  }

  private var controls: some View {
    HStack {
      if draft.busy {
        ProgressView().controlSize(.small)
        Text(draft.phase == .preparing ? "Loading the input…" : draft.phase == .saving ? "Saving Drawing…" : "Waiting for \(draft.providerName)…")
      }
      Spacer()
      Button(draft.busy ? "Cancel" : "Close", action: close)
        .accessibilityIdentifier("drawing.codex.cancel")
      if draft.canEditFailedRequest {
        Button("Edit Request") { draft.editFailedRequest() }
          .accessibilityIdentifier("drawing.agent.edit")
      }
      if draft.phase == .ready {
        Button("Draw") { generate(false) }.disabled(!draft.canGenerate)
          .accessibilityIdentifier("drawing.codex.generate")
      }
      if draft.canCorrect {
        Button("Correct Once") { generate(true) }.disabled(!draft.approval)
          .accessibilityIdentifier("drawing.codex.correct")
      }
      if draft.phase == .compiled || draft.phase == .saving {
        Button(draft.message == nil ? "Save Drawing" : "Retry Save", action: save).disabled(draft.busy)
          .accessibilityIdentifier("drawing.codex.save")
      }
    }
  }
}
