import PortraitStudioUI
import PlotterModel
import PlotterRuntime
import SwiftUI

/// Optional calibration uses existing images and leaves the artwork unchanged.
struct DrawingMaterialControls: View {
  let library: DrawingMaterialLibrary
  let currentApplicability: DrawingMaterialApplicability?
  let referencePixelsPerUnit: Double?
  let measure: () async -> String?
  var verifyMedia: (DrawingMaterialRecord) async -> String? = { _ in nil }
  @State private var mediaStatus: String?
  @State private var materialName = ""
  @State private var nominalWidthMM = DrawingMaterialGeometryPolicy.referencePenWidthMM
  @State private var actionStatus: String?
  @State private var actionInProgress = false
  @State private var managesMaterials = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Picker("Pen", selection: Binding(get: { library.activeKey ?? "" }, set: { key in
          actionStatus = key.isEmpty ? library.deactivate() : library.activate(key: key)
        })) {
          Text("Program nominal width").tag("")
          ForEach(library.records, id: \.profile.key) { record in
            Text(record.profile.name).tag(record.profile.key)
          }
        }.accessibilityIdentifier("drawing.material.selection")
        Button { managesMaterials = true } label: { Image(systemName: "ellipsis.circle") }
          .accessibilityLabel("Manage materials")
          .popover(isPresented: $managesMaterials) { management }
      }
      if let record = library.activeRecord {
        let selection = Self.selectedWidth(for: record, current: currentApplicability)
        HStack {
          Text("\(selection.width, specifier: "%.2f") mm").monospacedDigit()
          Text(qualification(selection.source)).foregroundStyle(.secondary)
          Spacer()
          StudioHelpButton("Marker thickness", text: details(record, selection: selection))
        }.font(.caption)
        HStack {
          Button("Measure Ink") { perform { await measure() } }
            .disabled(actionInProgress || currentApplicability == nil)
            .accessibilityIdentifier("drawing.material.measure")
          StudioHelpButton("Measure Ink", text: "Enter the paper stock and choose existing images in Setup. Confirm visible marks to estimate deposited width without moving the pen or changing artwork.")
        }
        if currentApplicability == nil {
          Text("Measurement needs current pen-tip calibration and paper stock in Setup.")
            .font(.caption).foregroundStyle(.secondary)
        } else if let warning = Self.resolutionWarning(nominalWidthMM: record.profile.nominalWidthMM,
          referencePixelsPerUnit: referencePixelsPerUnit) {
          Text(warning).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      if actionInProgress { ProgressView().controlSize(.small) }
      if let actionStatus {
        HStack {
          Text("Material action needs attention").font(.caption)
          StudioHelpButton("Material action", text: actionStatus)
        }
      }
      if library.persistenceError != nil {
        HStack {
          Button("Retry Save") { Task { await library.retry() } }
            .accessibilityIdentifier("drawing.material.retry")
          StudioHelpButton("Material storage", text: library.storageStatus)
        }
      }
    }
    .task { await library.load() }
    .task(id: library.activeKey) {
      mediaStatus = nil
      guard let record = library.activeRecord else { return }
      let result = await verifyMedia(record)
      guard !Task.isCancelled, library.activeKey == record.profile.key else { return }
      mediaStatus = result
    }
  }

  private var management: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Materials").font(.headline)
      TextField("Name", text: $materialName).accessibilityIdentifier("drawing.material.name")
      HStack {
        Text("Nominal width (mm)")
        TextField("Width", value: $nominalWidthMM, format: .number.precision(.fractionLength(2)))
          .frame(width: 80).accessibilityIdentifier("drawing.material.nominalWidth")
      }
      Button("Create Nominal") {
        actionStatus = library.createNominal(name: materialName, widthMM: nominalWidthMM)
        if actionStatus == nil { materialName = ""; managesMaterials = false }
      }
      .disabled(materialName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || !nominalWidthMM.isFinite || nominalWidthMM <= 0)
      .accessibilityIdentifier("drawing.material.createNominal")
      if let record = library.activeRecord {
        Button("Delete Selected Revision", role: .destructive) {
          actionStatus = library.delete(key: record.profile.key)
          if actionStatus == nil { managesMaterials = false }
        }.accessibilityIdentifier("drawing.material.delete")
      }
      StudioHelpButton("Material revisions", text: "Nominal width is an estimate. Measured width is bound to its recorded calibration, paper and pen settings. Deleting a library revision leaves immutable drawings and execution evidence unchanged.")
    }.padding(16).frame(width: 320)
  }

  private func perform(_ operation: @escaping () async -> String?) {
    actionInProgress = true
    Task { actionStatus = await operation(); actionInProgress = false }
  }

  static func selectedWidth(for record: DrawingMaterialRecord, current: DrawingMaterialApplicability?)
    -> DrawingMaterialGeometryPolicy.WidthSelection {
    DrawingMaterialGeometryPolicy.selectWidth(profile: record.profile,
      measurementIsApplicable: current != nil && current == record.applicability)
  }

  static func resolutionWarning(nominalWidthMM: Double, referencePixelsPerUnit: Double?) -> String? {
    guard let referencePixelsPerUnit else { return nil }
    let pixels = nominalWidthMM * referencePixelsPerUnit
    let minimum = DrawingMaterialMeasurementPolicy.minimumBandPixels
    guard pixels < Double(minimum) else { return nil }
    return String(format: "Nominal line ≈ %.2f px. Width estimates need an observed band of at least %d px.",
      pixels, minimum)
  }

  private func details(_ record: DrawingMaterialRecord, selection: DrawingMaterialGeometryPolicy.WidthSelection) -> String {
    var values = ["\(record.profile.name), revision \(record.profile.revision).",
      String(format: "Minimum stroke length %.2f mm. Parallel center spacing %.2f mm.",
        DrawingMaterialGeometryPolicy.minimumUsefulLength(width: selection.width),
        DrawingMaterialGeometryPolicy.minimumCenterlineSpacing(width: selection.width))]

    if let bound = record.applicability {
      values.append(bound == currentApplicability
        ? "Measurement settings match the current calibration, paper and actuation."
        : "Measurement applicability has expired or is unavailable for the current setup.")
    } else { values.append("Nominal settings. Actual marks have yet to be measured.") }
    if let distribution = record.profile.depositedWidth {
      values.append(String(format: "Recorded width %.2f–%.2f mm with uncertainty ±%.2f mm over %d samples.",
        distribution.lowerBoundMM, distribution.upperBoundMM, distribution.uncertaintyMM, distribution.sampleCount))
      values += distribution.directional.map {
        String(format: "%.0f°: %.2f ±%.2f mm (%d samples).", $0.directionRadians * 180 / .pi,
          $0.medianMM, $0.uncertaintyMM, $0.sampleCount)
      }
    }
    values += record.measurement?.limitations ?? []
    if let mediaStatus { values.append(mediaStatus) }
    return values.joined(separator: "\n\n")
  }

  private func qualification(_ value: DrawingMaterialGeometryPolicy.WidthSelection.Source) -> String {
    switch value {
    case .nominal: "nominal"
    case .nominalFallback: "nominal fallback"
    case .controllerCoordinateEstimate: "camera estimate"
    case .independentlyMeasured: "measured"
    case .recordedBound: "recorded bound"
    }
  }
}
