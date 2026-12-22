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
  var hide: (() -> Void)? = nil
  var revise: (() -> Void)? = nil
  var compare: (() -> Void)? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Prompt Agent").font(.title2.bold())
      if draft.catalog != nil, draft.phase == .ready {
        StudioModelPicker(draft: draft)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if draft.phase == .ready { inputForm }
          if draft.phase == .generating, let progress = draft.progress { drawingStatus(progress) }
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
    VStack(alignment: .leading, spacing: 10) {
      Picker("Prompt", selection: Binding(get: { draft.prompt }, set: { draft.selectPrompt($0) })) {
        ForEach(StudioDrawingPrompt.allCases, id: \.self) { choice in
          if choice == .robot || choice == .sad { Divider() }
          Text(choice.rawValue).tag(Optional(choice))
        }
        Divider()
        Text("Custom").tag(nil as StudioDrawingPrompt?)
      }
      .pickerStyle(.menu)
      .accessibilityIdentifier("drawing.agent.prompt")
      TextField("Drawing instructions", text: $draft.instruction, axis: .vertical)
        .lineLimit(4...8)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("drawing.codex.instructions")
      HStack(alignment: .top, spacing: 16) {
        VStack(alignment: .leading, spacing: 12) {
          if let ref = draft.photoReference {
            Picker("Input", selection: $draft.usePhoto) {
              Text(draft.crop == nil ? "Prepared photo variant \(ref.revision.uuidString.prefix(8))" : "Current crop").tag(true)
              Text("Blank field").tag(false)
            }.pickerStyle(.radioGroup)
              .accessibilityIdentifier("drawing.codex.input")
          } else {
            Text("Blank field").font(.headline)
            Text("Choose a photo in Drawing to use its crop, or a saved variant in Photos.").foregroundStyle(.secondary)
          }
          if draft.usePhoto || draft.canUsePrevious {
            Picker("Starting point", selection: $draft.guideKind) {
              Text("Free drawing").tag(nil as StudioArtistGuide.Kind?)
              if draft.usePhoto {
                Text("Measure on field grid").tag(Optional(StudioArtistGuide.Kind.grid))
                Text("Correct Flow Edge").tag(Optional(StudioArtistGuide.Kind.flow))
              }
              if draft.canUsePrevious { Text("Revise previous drawing").tag(Optional(StudioArtistGuide.Kind.revision)) }
            }.accessibilityIdentifier("drawing.agent.guide")
          }
          if let observation = draft.observation { targetOption(observation) }
          if !draft.useTarget {
            LabeledContent("Intended height (mm)") {
              TextField("Optional", text: Binding(get: { draft.requestedHeight }, set: {
                draft.requestedHeight = $0
                draft.approval = false
              })).textFieldStyle(.roundedBorder).frame(maxWidth: 120)
                .accessibilityLabel("Intended height in millimeters")
            }.frame(maxWidth: 320)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
        if draft.guideKind == .revision, let previous = draft.previous {
          StudioArtworkCanvas(drawing: previous.drawing, target: previous.target)
            .frame(width: 148, height: 148).accessibilityLabel("Drawing to revise")
        } else if let ref = draft.photoReference, draft.usePhoto {
          Group {
            if let crop = draft.crop {
              PortraitAuthoringImage(data: crop.png, identity: ref.digest.description, maximumDimension: 320)
            } else {
              DrawingLibraryThumbnail(library: library, source: .input(ref), maximumDimension: 320)
            }
          }.frame(width: 148, height: 148).accessibilityLabel("Selected prepared raster")
        }
      }
      if let policy = draft.plotPolicy {
        Text(policy.prompt).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
        .disabled(!draft.proportionalTarget)
      Text("\(basis) · \(physical)").font(.caption).foregroundStyle(.secondary)
      if !draft.proportionalTarget {
        Text("Camera correction changes the controller lengths. Use a uniform height to keep the crop proportions.")
          .font(.caption).foregroundStyle(.secondary)
        Button("Use placement height") {
          draft.useTarget = false
          draft.requestedHeight = String(field.height * observation.placement.uniformScale)
        }
      }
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
      if draft.guideKind == .grid {
        Text("Also sends a copy of this crop with field coordinates so the artist can check proportions.")
          .foregroundStyle(.secondary)
      } else if let kind = draft.guideKind {
        Text("\(kind.rawValue) includes a rendered image and path coordinates." +
          (kind == .revision ? " The prior time and mark checks are included." : ""))
          .foregroundStyle(.secondary)
      }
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
    return VStack(alignment: .leading) {
      StudioPlotEstimateView(estimate: candidate.estimate)
      if let index = candidate.estimate.firstViolation {
        Text("Stroke \(index) misses the minimum. Revise the drawing before saving.")
          .font(.callout).foregroundStyle(.orange)
      } else if let failure = candidate.estimate.clearanceFailure {
        Text("\(failure) Revise the drawing before saving.")
          .font(.callout).foregroundStyle(.orange)
      }
      HStack(spacing: 12) {
        if let photo = value.photo {
          PortraitAuthoringImage(data: photo.png, identity: photo.frozen.reference.digest.description, maximumDimension: 320)
            .frame(width: 144, height: 144).accessibilityLabel("Submitted crop")
        }
        if let guide = draft.submittedGuide {
          VStack {
            PortraitAuthoringImage(data: guide.reference.png, identity: value.attempt.uuidString, maximumDimension: 384)
              .frame(width: 144, height: 144)
            Text(guide.kind.rawValue).font(.caption)
          }
        }
        if let artwork = candidate.artwork {
          StudioArtworkCanvas(artwork: artwork).frame(height: 286)
        }
      }
      if let revise, draft.message == nil {
        HStack {
          Button("Revise…", action: revise).disabled(draft.busy)
            .accessibilityIdentifier("drawing.agent.revise")
          Text(candidate.artwork != nil
            ? "Use this draft as the next guide. This replaces the unsaved result."
            : "Revise from Stroke coordinates and diagnostics. No drawing image will be sent.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      Text(draft.instruction).font(.callout).fixedSize(horizontal: false, vertical: true)
      if let selected = draft.selectedOption {
        Text([selected.title, draft.model.effort.map { "\($0.title) reasoning" }].compactMap { $0 }.joined(separator: " · "))
          .foregroundStyle(.secondary)
      }
      if candidate.corrected { Text("First pass refused · Correction compiled").foregroundStyle(.secondary) }
      let strokes = drawing.cachedSummary.strokeCount
      Text("\(strokes == 1 ? "1 stroke" : "\(strokes) strokes") · Passed Stroke compilation").foregroundStyle(.secondary)
    }
  }

  private func drawingStatus(_ progress: DrawingModelProgress) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      TimelineView(.periodic(from: .now, by: 1)) { _ in
        HStack {
          ProgressView().controlSize(.small)
          Text(draft.statusLabel(progress.stage)).font(.headline)
          Spacer()
          Text(progress.started.duration(to: .now).formatted(.time(pattern: .minuteSecond)))
            .monospacedDigit().foregroundStyle(.secondary)
        }
      }
      Text([draft.prompt?.rawValue ?? "Custom", draft.selectedOption?.title ?? draft.model.model,
        draft.model.effort.map { "\($0.title) reasoning" }].compactMap { $0 }.joined(separator: " · "))
        .foregroundStyle(.secondary)
      Text(draft.instruction).fixedSize(horizontal: false, vertical: true)
      Text("Detailed drawings can take several minutes. Cancel stops waiting and closes this draft.")
        .font(.callout).foregroundStyle(.secondary)
    }
    .padding(.vertical, 12)
    .accessibilityIdentifier("drawing.agent.progress")
  }

  private var controls: some View {
    HStack {
      if draft.phase == .preparing || draft.phase == .saving {
        ProgressView().controlSize(.small)
        Text(draft.phase == .preparing ? "Loading the input…" : "Saving Drawing…")
      }
      Spacer()
      if let hide, !draft.busy {
        Button("Review later", action: hide).accessibilityIdentifier("drawing.agent.hide")
      }
      Button(draft.busy ? "Cancel" : hide == nil ? "Close" : "Discard", action: close)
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
        if let compare, draft.canSaveAndCompare {
          Button("Save & Compare", action: compare)
            .accessibilityIdentifier("drawing.agent.compare")
        }
        Button(draft.message == nil ? "Save Drawing" : "Retry Save", action: save).disabled(!draft.canSave)
          .accessibilityIdentifier("drawing.codex.save")
      }
    }
  }
}

extension StudioCodexDraft {
  var backgroundTitle: String {
    switch phase {
    case .preparing: "Preparing drawing…"
    case .generating: progress.map { statusLabel($0.stage) } ?? "Drawing…"
    case .saving: "Saving drawing…"
    case .compiled: message != nil ? "Save failed" : canSave ? "Drawing ready" : "Review mark limits"
    case .failed: "Request failed"
    case .refused: "Drawing needs attention"
    case .ready: "Edit request"
    }
  }

  func statusLabel(_ stage: DrawingModelProgress.Stage) -> String {
    switch stage {
    case .starting: "Starting \(providerName)…"
    case .connecting: "Connecting to \(providerName)…"
    case .submitting: "Sending drawing request…"
    case .waiting: "Waiting for \(providerName) to draw…"
    case .receiving: "Receiving drawing…"
    case .checking: "Checking strokes…"
    }
  }
}
