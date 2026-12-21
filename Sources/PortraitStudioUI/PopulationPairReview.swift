import SwiftUI
import PortraitArtists
import PortraitLibrary

struct PopulationPairReview: View {
  @Environment(\.scenePhase) private var phase
  let model: PortraitAuthoringModel
  let sheet: PopulationSheet
  let close: () -> Void
  let fixed: Bool
  @State private var session: PopulationPairSession

  init(model: PortraitAuthoringModel, sheet: PopulationSheet, evolving: Bool,
    fixed: [PopulationMember]? = nil, close: @escaping () -> Void) {
    self.model = model
    self.sheet = sheet
    self.close = close
    self.fixed = fixed != nil
    let session = PopulationPairSession(fixed: fixed)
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
    guard !fixed, let pair = session.shown, session.exposure?.presentation == pair.id, pair.round == sheet.record.summary.id, !session.pending,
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
        if let pair = session.shown {
          Text(pair.display.pair.presentation.question).font(.headline)
        }
        Spacer()
        if !fixed {
          Button("Previous", systemImage: "arrow.uturn.backward") {
            Task { await session.restorePrevious(model) }
          }
          .disabled(!session.canRecall(model) || session.pending || model.isBusy)
          .accessibilityIdentifier("population.previousPair")
          .help("Recall the last question and hold it. A or B replaces an earlier preference.")
        }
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
        let ready = !session.pending && !model.isBusy && !model.population.guidePresented
          && session.exposure?.presentation == pair.id
        let duplicate = pair.display.pair.presentation.aliases
        Text("Your answers are saved locally. You may recognize drawings you saw earlier.")
          .font(.callout).foregroundStyle(.secondary)
        ZStack {
          StudioComparisonCanvas(display: pair.display, painted: { ticket in
            Task { await session.expose(model, sheet: sheet, ticket: ticket) }
          }).padding(.bottom, 34)
          HStack(spacing: 0) {
            choice(pair.a, side: "A", ticket: pair.id, vote: .preferFirst)
            VStack { Spacer(); Text("Prepared photo").font(.callout) }
              .frame(maxWidth: .infinity)
            choice(pair.b, side: "B", ticket: pair.id, vote: .preferSecond)
          }.disabled(!ready || duplicate)
        }.id(pair.id).frame(maxWidth: .infinity, minHeight: 160, maxHeight: .infinity)
        HStack {
          Text(duplicate ? "Identical ink. Skip to continue." : fixed
            ? "A is the source. B is the variant." : pair.explanation(study: sheet.record.search.study))
            .font(.callout).foregroundStyle(.secondary)
          Spacer()
          if fixed {
            Button("Both") { answer(.both, ticket: pair.id) }.disabled(!ready || duplicate)
          }
          Button("Skip") { answer(.skip, ticket: pair.id) }
            .disabled(!ready)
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
          Text("Draw another option to compare.")
        } actions: {
          Button("Draw another", systemImage: "plus") { model.startEvolution(singleStep: true) }
        }
      }
      if !fixed { controls }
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
      Text(session.held ? "Held" : model.population.playing ? "Drawing…" : countdown == nil ? "Paused" : "Next in \(session.remaining)s")
        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
      Spacer(minLength: 0)
      let state = model.population
      Text(state.runStep >= state.runLimit ? "Limit reached" : "Drawings \(state.runStep) / \(state.runLimit)")
        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        .help("Drawings in this run. At the limit, questions continue without automatic births.")
      Toggle("Draw on timeout", isOn: $session.evolve)
        .accessibilityIdentifier("population.evolveOnTimeout")
        .help("Add one drawing on each timeout for up to \(model.population.runLimit) steps. Silence never counts as a vote.")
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
    let masked = session.shown?.hidesTreatment == true
    return Button { answer(vote, ticket: ticket) } label: {
      VStack(spacing: 8) {
        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        HStack {
          Text(side).font(.title3.weight(.semibold))
          if !masked {
            Text(PopulationPairSession.Question.label(member)).lineLimit(1)
            Spacer()
            Text("\(member.lines.count) strokes").monospacedDigit().foregroundStyle(.secondary)
          }
        }
      }.contentShape(Rectangle())
    }.buttonStyle(.plain)
      .keyboardShortcut(vote == .preferFirst ? "a" : "b", modifiers: [])
      .accessibilityIdentifier("population.prefer" + side)
      .accessibilityLabel("Prefer " + side)
      .accessibilityValue(masked ? "" : "\(member.lines.count) strokes")
  }

  private func answer(_ vote: PopulationVote, ticket: UUID) {
    Task {
      if await session.answer(vote, ticket: ticket, model: model), fixed { close() }
    }
  }
}
