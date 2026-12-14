import SwiftUI
import PortraitArtists
import PortraitLibrary

struct PopulationPairReview<Preview: View>: View {
  @Environment(\.scenePhase) private var phase
  let model: PortraitAuthoringModel
  let sheet: PopulationSheet
  let close: () -> Void
  let preview: (PopulationMember) -> Preview
  @State private var session: PopulationPairSession

  init(model: PortraitAuthoringModel, sheet: PopulationSheet, evolving: Bool, close: @escaping () -> Void,
    preview: @escaping (PopulationMember) -> Preview) {
    self.model = model
    self.sheet = sheet
    self.close = close
    self.preview = preview
    let session = PopulationPairSession()
    session.evolve = evolving
    _session = State(initialValue: session)
  }

  private struct Query: Equatable {
    let round: UUID
    let revision: Int
    let guide: Bool
    let killed: Set<UUID>
  }

  private struct Clock: Equatable {
    let ticket: UUID
    let seconds: Int
  }

  private var countdown: Clock? {
    guard let pair = session.shown, pair.round == sheet.record.summary.id, !session.pending,
      !session.held, !model.isBusy, !model.needsRecovery, !model.population.guidePresented, phase == .active else { return nil }
    return Clock(ticket: pair.id, seconds: session.seconds)
  }

  var body: some View {
    let round = sheet.record.summary.id
    let timer = countdown
    return VStack(spacing: 12) {
      HStack {
        Button("All drawings", systemImage: "chevron.left") {
          session.dismiss(model)
          close()
        }.accessibilityIdentifier("population.allDrawings")
        Spacer()
        Text("Which drawing do you prefer?").font(.headline)
        Spacer()
        Button("Previous", systemImage: "arrow.uturn.backward") { session.restorePrevious(model) }
          .disabled(!session.canRecall(model) || (model.isBusy && !model.population.playing))
          .accessibilityIdentifier("population.previousPair")
          .help("Recall the last question and hold it. A or B replaces an earlier preference.")
      }

      if let failure = session.failure {
        ContentUnavailableView {
          Label("Comparison unavailable", systemImage: "exclamationmark.triangle")
        } description: {
          Text(failure)
        } actions: {
          Button("Retry") { session.retry() }
        }
      } else if let pair = session.shown, pair.round == round {
        HStack(spacing: 14) {
          choice(pair.a, side: "A", ticket: pair.id, vote: .preferFirst)
          choice(pair.b, side: "B", ticket: pair.id, vote: .preferSecond)
        }.id(pair.id).disabled(session.pending || model.isBusy)
        HStack {
          Text(questionHelp(pair))
            .font(.callout).foregroundStyle(.secondary)
          Spacer()
          Button("Skip") { answer(.skip, ticket: pair.id) }
            .disabled(session.pending || model.isBusy)
            .keyboardShortcut(.space, modifiers: []).accessibilityIdentifier("population.skip")
            .help("Move on without a preference. Skip keeps an earlier answer unchanged.")
        }
      } else if session.pending || model.isBusy {
        Spacer()
        ProgressView("Choosing a pair…")
        Spacer()
      } else {
        ContentUnavailableView {
          Label("No new pair available", systemImage: "rectangle.split.2x1")
        } description: {
          Text("Generate a new drawing to include another survivor.")
        } actions: {
          Button("Breed another drawing", systemImage: "plus") { model.startEvolution(singleStep: true) }
        }
      }
      controls
    }
    .task(id: Query(round: round, revision: session.revision, guide: model.population.guidePresented,
      killed: model.population.review?.killed ?? [])) {
      await session.sample(model, round: round)
    }
    .task(id: timer) {
      guard let timer else { return }
      await session.countdown(model, ticket: timer.ticket)
    }
    .onDisappear { session.dismiss(model) }
  }

  private func questionHelp(_ pair: PopulationPairSession.Question) -> String {
    if let choice = pair.choice {
      if choice == .skip { return "Previously skipped · Choose A or B to add a preference" }
      let side = choice == .preferFirst ? "A" : "B"
      return "You chose \(side) · A or B replaces your choice, Skip keeps it"
    }
    let kind: String
    if pair.controlled { kind = "Controlled pair" }
    else if sheet.record.search.study.paired { kind = "Free comparison" }
    else if PopulationComparison.matched(pair.a, pair.b) { kind = "Similar style and stroke count" }
    else if pair.a.metrics.family == pair.b.metrics.family { kind = "Same style · different detail" }
    else { kind = "Different styles" }
    return kind + (model.population.trainingExcluded
      ? " · Saved choices are excluded from training" : " · A / B to choose, Space to skip, H to hold")
  }

  private var controls: some View {
    @Bindable var session = session
    return HStack(spacing: 12) {
      Button {
        if session.held { session.held = false } else { session.hold(model) }
      } label: {
        Label(session.held ? "Resume" : "Hold", systemImage: session.held ? "play.fill" : "pause.fill")
          .frame(minWidth: 66)
      }.keyboardShortcut("h", modifiers: []).accessibilityIdentifier("population.holdPair")
        .help("Freeze this question until you answer or resume (H).")
      Picker("Time per pair", selection: $session.seconds) {
        ForEach([10, 20, 30], id: \.self) { seconds in Text("\(seconds)s").tag(seconds) }
      }.pickerStyle(.segmented).labelsHidden().fixedSize()
      Text(session.held ? "Held" : model.population.playing ? "Breeding…" : countdown == nil ? "Paused" : "Next in \(session.remaining)s")
        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
      Spacer(minLength: 0)
      let state = model.population
      Text(state.runStep >= state.runLimit ? "Limit reached" : "Births \(state.runStep) / \(state.runLimit)")
        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        .help("Births in this run. At the limit, questions continue without automatic births.")
      Toggle("Evolve on timeout", isOn: $session.evolve)
        .accessibilityIdentifier("population.evolveOnTimeout")
        .help("Breed one drawing on each timeout for up to \(model.population.runLimit) steps. Silence never counts as a vote.")
        .onChange(of: state.runStep) { _, step in
          if step >= state.runLimit { session.evolve = false }
        }
        .onChange(of: session.evolve) { _, active in
          if !active { model.population.pause() }
          else if model.population.runStep >= model.population.runLimit { model.population.runStep = 0 }
        }
    }
  }

  private func choice(_ member: PopulationMember, side: String, ticket: UUID, vote: PopulationVote) -> some View {
    Button { answer(vote, ticket: ticket) } label: {
      VStack(spacing: 8) {
        preview(member)
          .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Color.secondary.opacity(0.25)) }
        HStack {
          Text(side).font(.title3.weight(.semibold))
          Text(member.parents.isEmpty ? member.name : member.metrics.family.title).lineLimit(1)
          Spacer()
          Text("\(member.lines.count) strokes").monospacedDigit().foregroundStyle(.secondary)
        }
      }
    }.buttonStyle(.plain)
      .keyboardShortcut(vote == .preferFirst ? "a" : "b", modifiers: [])
      .accessibilityIdentifier("population.prefer" + side)
      .accessibilityLabel("Prefer " + side)
      .accessibilityValue("\(member.lines.count) strokes")
  }

  private func answer(_ vote: PopulationVote, ticket: UUID) {
    Task { await session.answer(vote, ticket: ticket, model: model) }
  }
}
