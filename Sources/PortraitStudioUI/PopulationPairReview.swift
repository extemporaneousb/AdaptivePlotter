import SwiftUI
import PortraitArtists
import PortraitLibrary

/// Sampling and labeling are independent of breeding. The two presented
/// identities remain fixed until the event has been committed successfully.
struct PopulationPairReview: View {
  let model: FlowAuthoringModel
  let sheet: PopulationSheet
  let close: () -> Void
  let preview: (PopulationMember) -> AnyView

  @State private var shown: [PopulationMember] = []
  @State private var seen = Set<Set<UUID>>()
  @State private var count = 0
  @State private var density: PortraitPreference.Direction?
  @State private var failure: String?
  @State private var pending = true
  @State private var query = 0

  var body: some View {
    VStack(spacing: 12) {
      HStack {
        Button("All drawings", systemImage: "chevron.left", action: close)
          .accessibilityIdentifier("population.allDrawings")
        Spacer()
        if let density {
          Text("More strokes \(density.mean.formatted(.percent.precision(.fractionLength(0))))")
            .help("Estimated chance the denser drawing wins, from \(density.observations) comparisons with different stroke counts. Other differences can affect the choice.")
        }
        Text(count == 1 ? "1 observation" : "\(count) observations").monospacedDigit().foregroundStyle(.secondary)
          .help("Eligible explicit comparisons and labels across the library. Excluded photos never train the model.")
      }
      Text("Which drawing better captures this person?").font(.title2)
      if shown.count == 2, PopulationComparison.matched(shown[0], shown[1]) {
        Text("Same dominant style · \(shown[0].lines.count) and \(shown[1].lines.count) strokes")
          .font(.callout).foregroundStyle(.secondary)
      }
      if let failure {
        ContentUnavailableView("Comparison unavailable", systemImage: "exclamationmark.triangle",
          description: Text(failure))
      } else if shown.count == 2 {
        HStack(spacing: 14) {
          ForEach(0..<2, id: \.self) { side in
            Button { answer(side == 0 ? .preferFirst : .preferSecond) } label: {
              VStack(spacing: 8) {
                preview(shown[side])
                Text(side == 0 ? "A" : "B").font(.title3.weight(.medium))
              }
            }.buttonStyle(.plain)
              .keyboardShortcut(side == 0 ? "a" : "b", modifiers: [])
              .accessibilityIdentifier(side == 0 ? "population.preferA" : "population.preferB")
              .accessibilityLabel(side == 0 ? "Prefer A" : "Prefer B")
          }
        }.disabled(pending || model.isBusy)
        HStack {
          Text("A or B records a preference. Both stay in the population.").foregroundStyle(.secondary)
          Spacer()
          Button("Skip") { answer(.skip) }.disabled(pending || model.isBusy)
            .keyboardShortcut(.space, modifiers: []).accessibilityIdentifier("population.skip")
        }
      } else if pending {
        Spacer()
        ProgressView("Choosing a pair…")
        Spacer()
      } else {
        Spacer()
        Text("All distinct pairs reviewed.").foregroundStyle(.secondary)
        Button("Breed another drawing", systemImage: "plus") {
          Task { await model.generatePopulation(evolving: true) }
        }.disabled(model.isBusy)
        Spacer()
      }
    }
    .task(id: Query(round: sheet.record.summary.id, revision: query)) { await sample() }
  }

  private struct Query: Equatable {
    let round: UUID
    let revision: Int
  }

  private func sample() async {
    guard let store = model.store, let current = model.population.current else { return }
    pending = true
    defer { pending = false }
    do {
      let fit = try await store.populationPreference()
      try Task.checkCancellation()
      let killed = current.review.killed
      let survivors = current.search.population.filter { !killed.contains($0.id) }
      let prior = current.review.events.filter { $0.targets.count == 2 }.map { Set($0.targets) }
      let history = seen.union(prior)
      let next = await Task.detached(priority: .userInitiated) {
        PopulationComparison.pair(from: survivors, excluding: history,
          preference: fit, seed: .random(in: 1...UInt64.max), seekMatch: history.count % 3 == 2)
      }.value
      guard !Task.isCancelled, current.summary.id == model.population.selectedID else { return }
      count = fit.count
      density = fit.directions?["lifts"]
      seen = history
      shown = next
      // Exhaustion adds one new individual. Earlier judgments stay attached
      // to their original occurrences and the previous pair is never replayed.
      if next.isEmpty, survivors.count >= 2, !history.isEmpty, !model.isBusy {
        await model.generatePopulation(evolving: true)
      }
    } catch is CancellationError { return }
    catch { failure = error.localizedDescription }
  }

  private func answer(_ vote: PopulationVote) {
    guard !pending, !model.isBusy, shown.count == 2 else { return }
    let ids = shown.map(\.id), round = sheet.record.summary.id
    pending = true
    let before = model.population.review?.events.count ?? 0
    Task { @MainActor in
      await model.judgePopulation(vote, targets: ids)
      guard model.population.selectedID == round, let review = model.population.review,
        review.events.count > before, review.events.last?.targets == ids else {
        pending = false
        return
      }
      seen.insert(Set(ids))
      query += 1
    }
  }
}
