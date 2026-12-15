import PlotterModel
import PortraitCore
import SwiftUI

/// Cancel discards the draft. Done publishes one immutable Drawing revision.
@MainActor
package struct DrawingMembershipEditor: View {
  @Bindable package var model: PortraitLineEditModel
  @Environment(\.drawingPresentationPolicy) private var presentationPolicy
  @State private var showsStretch = false
  @State private var widthPercent = 100.0
  @State private var heightPercent = 100.0
  private let completion: () -> Void
  private let cancel: () -> Void

  package init(model: PortraitLineEditModel, completion: @escaping () -> Void, cancel: @escaping () -> Void) {
    self.model = model; self.completion = completion; self.cancel = cancel
  }

  package var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Edit Drawing").font(.title2)
        Spacer()
        Text("\(model.remainingCount) strokes").foregroundStyle(.secondary)
      }
      HStack {
        Picker("Tool", selection: $model.tool) {
          ForEach(PortraitLineEditModel.Tool.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.frame(maxWidth: 255).accessibilityIdentifier("drawing.membershipEditor.tool").disabled(!model.canEdit)
        Toggle("Original", isOn: $model.showsOriginal).toggleStyle(.checkbox)
          .accessibilityIdentifier("drawing.membershipEditor.original").disabled(model.isBusy)
          .onChange(of: model.showsOriginal) { _, value in if value { model.showsPhoto = false } }
        if PortraitLineEditModel.canShowSource(model.base) {
          Toggle("Source Photo", isOn: $model.showsPhoto).toggleStyle(.checkbox).disabled(model.isBusy)
            .onChange(of: model.showsPhoto) { _, value in if value { model.showsOriginal = false } }
        }
        Spacer()
        Button("Undo") { model.undo() }.disabled(!model.canUndo)
        Button("Redo") { model.redo() }.disabled(!model.canRedo)
      }
      if let reason = model.editingUnavailableReason {
        HStack {
          Text(reason).foregroundStyle(.secondary)
          if model.showsOriginal || model.showsPhoto {
            Button("Return to editing") { model.returnToEditing() }
          }
        }
      } else if model.canEdit {
        switch model.tool {
        case .add: Text("Drag inside the page to draw a new stroke.").foregroundStyle(.secondary)
        case .move: Text("Select strokes with the lasso, then drag to move the selection.").foregroundStyle(.secondary)
        case .reshape: Text("Select one stroke with the lasso, then drag to draw its replacement.").foregroundStyle(.secondary)
        default: EmptyView()
        }
      }
      canvas.frame(minWidth: 600, minHeight: 320)
      DisclosureGroup("Stretch Artwork", isExpanded: $showsStretch) {
        HStack {
          TextField("Width %", value: $widthPercent, format: .number).frame(width: 140)
          TextField("Height %", value: $heightPercent, format: .number).frame(width: 140)
          Button("Apply Stretch") { model.stretch(widthFactor: widthPercent / 100, heightFactor: heightPercent / 100) }
            .disabled(!model.canStretch || (widthPercent == 100 && heightPercent == 100))
          Text("Changes the field and reshapes each stroke. Physical size is set in Plotter.").foregroundStyle(.secondary)
        }
      }
      HStack {
        Button("Delete Selected") { model.remove(model.selection) }.disabled(!model.canEdit || model.selection.isEmpty)
        Button("Restore All") { model.restore(model.restorable) }.disabled(!model.canEdit || model.restorable.isEmpty)
        Spacer()
        Button(model.isBusy ? "Close" : "Cancel") { model.close(); cancel() }
          .keyboardShortcut(.escape, modifiers: presentationPolicy.modalUnavailableReason == nil ? [] : [.command])
          .accessibilityIdentifier("drawing.membershipEditor.cancel")
        Button("Done") {
          Task { if await model.save() { completion() } }
        }.keyboardShortcut(.defaultAction).accessibilityIdentifier("drawing.membershipEditor.done").disabled(!model.canSave)
      }
      if model.isBusy { ProgressView("Saving drawing…").controlSize(.small) }
      if let error = model.error { Text(error).foregroundStyle(.red) }
    }.padding().frame(minWidth: 740, minHeight: 500).accessibilityIdentifier("drawing.membershipEditor")
      .task { await model.load() }
      .onDisappear { model.close() }
  }

  @ViewBuilder private var canvas: some View {
    if model.showsPhoto, let draft = model.sourceArtwork {
      DrawingSourceOverlayView(drawing: model.base, library: model.library, draft: draft)
    } else if let original = model.original,
      let program = model.showsOriginal ? original.program : model.displayProgram,
      original.capabilities.supported.contains(.preview) {
      let height = original.units.intendedPhysicalFieldMM?.height
      let appearance: DrawingStrokeAppearance? = original.units.nominalPenWidthMM == nil ? .unknown : nil
      VStack(alignment: .leading, spacing: 4) {
        PortraitLineEditorCanvas(model: model, program: program, physicalHeightMM: height, appearance: appearance)
        Text(PortraitPlanePreview.reference(original.program, physicalHeightMM: height, appearance: appearance).inkDescription)
          .font(.caption).foregroundStyle(.secondary)
      }
    }
  }
}
