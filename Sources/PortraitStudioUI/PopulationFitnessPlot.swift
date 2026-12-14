import Charts
import PortraitArtists
import SwiftUI

/// The points use the complete score. The line is a counterfactual slice
/// through one drawing, so correlations with other features remain visible.
struct PopulationFitnessPlot: View {
  let fit: PortraitPreference
  let members: [PopulationMember]
  let active: Bool
  private let colors: [Color] = [.blue, .orange, .teal, .purple, .pink, .indigo]

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Fitness on this photo").font(.title2.bold())
      if !fit.isTrained {
        Text("Pick A or B, keep a panel or kill a drawing to start learning. The dots show the fixed score until a preference is available.")
      } else if !active {
        Text("The learned model is shown for inspection. Current settings bypass it during breeding.")
      } else {
        Text("Higher scores favor selection. Some positions also favor styles missing from the panel.")
      }
      if let reference = members.first {
        plot(reference: reference)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3)) {
          ForEach(members.indices, id: \.self) { i in
            let member = members[i]
            let score = fit.selectionScore(member.metrics).formatted(.number.precision(.fractionLength(2)))
            HStack(spacing: 5) {
              Circle().fill(colors[i % colors.count]).frame(width: 8, height: 8)
              Text("#\(i + 1) · \(member.lines.count) · \(score)")
                .font(.caption.monospacedDigit())
            }.accessibilityElement(children: .ignore)
              .accessibilityLabel("Card \(i + 1), \(member.lines.count) strokes, score \(score)")
          }
        }
        if fit.isTrained {
          Text("Gallery card · strokes · score. The line varies stroke count on card 1 with all other features fixed.")
            .foregroundStyle(.secondary)
        }
      } else {
        Text("Generate a population to plot the scores of its visible drawings.")
      }
      Divider()
      if let votes = fit.directions?["lifts"] {
        Text("Pair wins  ·  More strokes \(votes.more)  ·  Fewer strokes \(votes.less)")
          .help("Only counts pair decisions with a stroke difference above 5%.")
      }
      Text("Examples \(fit.count)  ·  Informative pairs \(fit.comparisonCount)  ·  Adaptive rounds \(fit.recommendedRounds)")
        .font(.callout.monospacedDigit())
      if fit.exemplarCount > 0 {
        Text("Repeated favorites shaping the score · \(fit.exemplarCount)")
          .help("Similarity to a drawing enters the fit after it wins against three distinct alternatives.")
      }
      if let next = fit.nextRoundThreshold {
        Text("Next increase at \(next) pairs. Training volume measures exposure, not accuracy.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }.fixedSize(horizontal: false, vertical: true).padding(20).frame(width: 500)
      .accessibilityIdentifier("population.fitnessPlot")
  }

  private func plot(reference: PopulationMember) -> some View {
    let counts = members.map(\.lines.count)
    let upper = max(3, Int(Double(counts.max() ?? 1) * 1.18))
    let lower = max(1, min(upper - 2, Int(Double(counts.min() ?? 1) * 0.8)))
    let sample = Array(Set((0...40).map { lower + (upper - lower) * $0 / 40 })).sorted()
    let base = fit.selectionScore(reference.metrics)
    return Chart {
      if fit.isTrained {
        ForEach(sample, id: \.self) { count in
          LineMark(x: .value("Strokes", count),
            y: .value("Utility", base + fit.strokeEffect(count, relativeTo: reference.lines.count)))
            .foregroundStyle(Color.accentColor.opacity(0.6))
        }
      }
      ForEach(members.indices, id: \.self) { i in
        let member = members[i]
        PointMark(x: .value("Strokes", member.lines.count),
          y: .value("Score", fit.selectionScore(member.metrics)))
          .foregroundStyle(colors[i % colors.count])
          .accessibilityLabel("Card \(i + 1)")
      }
    }.chartXAxisLabel("Strokes")
      .chartYAxisLabel(fit.isTrained ? "Learned utility" : "Fixed score")
      .frame(height: 190)
  }
}
