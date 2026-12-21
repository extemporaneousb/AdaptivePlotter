import Drawing
import SwiftUI

struct StudioPlotEstimateView: View {
  let estimate: PortraitPlotEstimate

  private var headline: String {
    let lifts = estimate.penLifts == 1 ? "1 lift" : "\(estimate.penLifts) lifts"
    let height = estimate.policy.heightMM.formatted(.number.precision(.fractionLength(0...2)))
    let scale = estimate.policy.usesReferenceHeight ? "reference" : "intended"
    let ink = estimate.inkMM.formatted(.number.precision(.fractionLength(0...1)))
    let travel = estimate.travelMM.formatted(.number.precision(.fractionLength(0...1)))
    return "≈ \(estimate.durationText) · \(lifts) · \(ink) mm ink · \(travel) mm travel · \(height) mm \(scale) height"
  }

  private func minutes(_ value: Double) -> String {
    if value < 1 { return (value * 60).formatted(.number.precision(.fractionLength(0...1))) + " s" }
    return value.formatted(.number.precision(.fractionLength(0...1))) + " min"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Label(headline, systemImage: "clock")
        .font(.callout.weight(.medium)).monospacedDigit()
        .accessibilityIdentifier("drawing.plot.estimate")
      DisclosureGroup("Timing assumptions and mark limits") {
        VStack(alignment: .leading, spacing: 4) {
          let feed = estimate.policy.feedMMPerMinute
          Text("Ink \(minutes(estimate.inkMM / feed))  ·  Travel \(minutes(estimate.travelMM / feed))  ·  Pen handling \(minutes(estimate.penSeconds / 60))")
            .monospacedDigit()
          Text(estimate.details).foregroundStyle(.secondary)
        }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
      }
    }.fixedSize(horizontal: false, vertical: true)
  }
}

struct StudioSavedPlotEstimate: View {
  let drawing: Drawing
  @State private var estimate: PortraitPlotEstimate?

  var body: some View {
    Group {
      if let estimate {
        StudioPlotEstimateView(estimate: estimate)
        if let index = estimate.firstViolation {
          Text("Stroke \(index) misses the mark limits at this scale.").foregroundStyle(.orange)
        } else if let failure = estimate.clearanceFailure {
          Text(failure).foregroundStyle(.orange)
        }
      } else {
        Text("Plot estimate unavailable").font(.caption).foregroundStyle(.secondary)
      }
    }
    .task {
      let result = await Self.measure(drawing)
      if !Task.isCancelled { estimate = result }
    }
  }

  private nonisolated static func measure(_ drawing: Drawing) async -> PortraitPlotEstimate? {
    PortraitPlotEstimate(drawing: drawing)
  }
}
