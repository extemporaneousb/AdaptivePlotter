import AppKit
import DrawingLibrary
import ImageIO
import Observation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
import SwiftUI

extension StudioCodexDraft {
  /// Only photo-based drafts carrying a comparison approval can replay after
  /// saving. The Library verifies that approval against the retained revision.
  var canSaveAndCompare: Bool {
    guard canSave, let candidate, candidate.proof != nil else { return false }
    return StudioCodexProof.hasApprovalDigest(candidate.value.drawing)
  }
}

@MainActor @Observable
final class StudioComparisonSession {
  enum Source: Sendable {
    case drafts([StudioComparison.Draft])
    case drawings([DrawingRef])
    case mixed(saved: DrawingRef, draft: StudioComparison.Draft)
    case drawing(DrawingRef)
  }
  struct Display: Sendable {
    let pair: StudioComparison
    let images: [CGImage]

    init(_ pair: StudioComparison) throws {
      guard pair.images.count == 2 else { throw CorpusError.invalid("Incomplete display pair.") }
      self.pair = pair
      images = try Self.decode([pair.images[0], pair.referencePNG, pair.images[1]])
    }

    static func decode(_ pixels: [Data]) throws -> [CGImage] {
      try pixels.map { bytes in
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
          throw CorpusError.invalid("The comparison could not be displayed.")
        }
        return image
      }
    }
  }

  private(set) var epoch = UUID()
  private(set) var display: Display?
  private(set) var exposure: StudioPresentation.Exposure?
  private(set) var issue: String?
  private(set) var saving = false
  private(set) var saved: DrawingRef?
  private(set) var answer: StudioVote?
  private(set) var previous: StudioDecision?
  private(set) var retry: StudioVote?
  private var decisionID = UUID()
  @ObservationIgnored private var recording: Task<StudioDecision, Error>?
  private var saveIntent = DrawingLibraryRetentionIntent()
  @ObservationIgnored private var submission: (owner: DrawingLibrary, task: Task<DrawingRef, Error>)?
  @ObservationIgnored private var receipt: Task<Void, Never>?

  func prepare(in library: DrawingLibrary, source: Source, flowFirst: Bool = Bool.random()) async {
    dismiss()
    let expected = epoch
    decisionID = UUID()
    answer = nil
    previous = nil
    retry = nil
    saveIntent = .init()
    saved = nil
    issue = nil
    do {
      // Reconcile any earlier interrupted answer before choosing an opponent.
      try await library.open()
      let store = StudioDecisionStore(library: library)
      let pair: StudioComparison
      switch source {
      case .drafts(let drafts):
        pair = try await .prepare(in: library, drafts: drafts, epoch: expected)
      case .drawings(let drawings):
        pair = try await .prepare(in: library, drawings: drawings, epoch: expected)
      case .mixed(let ref, let draft):
        pair = try await .prepare(in: library, saved: ref, draft: draft, epoch: expected)
      case .drawing(let ref):
        guard case .present(let input) = try await library.drawing(ref).input else { throw StudioCropError.cropUnavailable }
        let photo = try await library.input(input).photo.reference
        let history = try await store.history(for: photo)
        let previous = history.effective.last { event in
          guard let proof = event.presentation, proof.rubric == StudioPresentation.questionRevision,
            proof.candidates.contains(where: { $0.source == .saved(ref) }) else { return false }
          return proof.candidates.contains { if case .flow = $0.source { true } else { false } }
        }
        if let presentation = previous?.presentation {
          let original = try await StudioComparison.replay(in: library, presentation: presentation)
          pair = try await Task.detached { try original.renewed(epoch: expected) }.value
        } else {
          pair = try await .prepare(in: library, drawing: ref, epoch: expected, flowFirst: flowFirst)
        }
      }
      let prior = try await store.previous(for: pair)
      guard !Task.isCancelled, epoch == expected else { return }
      let decoded = try await Task.detached(priority: .userInitiated) { try Display(pair) }.value
      guard !Task.isCancelled, epoch == expected else { return }
      previous = prior
      display = decoded
    } catch is DrawingExchangeError {
      guard !Task.isCancelled, epoch == expected else { return }
      issue = "Studio couldn’t verify this pair. Choose two distinct artist results with the same original photo, crop, pen and review size. Saved results need their local comparison records."
    } catch {
      if !Task.isCancelled, epoch == expected { issue = error.localizedDescription }
    }
  }

  /// A correction follows the same candidates even when their order changes.
  var previousVote: StudioVote? {
    guard let previous, previous.vote != .clear, let pair = display?.pair else { return nil }
    guard let winner = previous.winner else { return previous.vote }
    guard let attempt = previous.presentation?.candidates.first(where: { $0.id == winner })?.attempt else { return nil }
    return attempt == pair.presentation.candidates[0].attempt ? .preferFirst : .preferSecond
  }

  /// Called from the single native canvas only after all three bitmaps have
  /// actually been painted. Merely constructing the view is not exposure.
  func painted(_ ticket: UUID) {
    guard let pair = display?.pair, pair.presentation.epoch == epoch, pair.presentation.id == ticket,
      exposure == nil, receipt == nil else { return }
    let expected = epoch
    receipt = Task {
      do {
        let value = try await Task.detached(priority: .userInitiated) {
          try pair.presentation.displayed(images: pair.images, reference: pair.referencePNG, epoch: expected)
        }.value
        guard !Task.isCancelled, expected == epoch, display?.pair.presentation.id == ticket else { return }
        try pair.presentation.validate(exposure: value, epoch: expected)
        exposure = value
      } catch {
        guard !Task.isCancelled, expected == epoch else { return }
        display = nil
        issue = error.localizedDescription
      }
    }
  }

  func vote(_ vote: StudioVote, in library: DrawingLibrary, ticket: UUID) async {
    guard !Task.isCancelled, !saving, answer == nil, retry == nil || retry == vote,
      let pair = display?.pair, !pair.presentation.aliases, pair.presentation.purpose == .ordinary,
      let exposure, exposure.id == ticket, exposure.epoch == epoch,
      [.preferFirst, .preferSecond, .tie, .neither, .skip, .clear].contains(vote), vote != .clear || previousVote != nil else { return }
    let expected = epoch, predecessor = vote == .skip ? nil : previous?.id, id = decisionID
    saving = true
    retry = vote
    issue = nil
    defer { if epoch == expected { saving = false; recording = nil } }
    let work = Task {
      try await StudioDecisionStore(library: library).record(pair: pair, exposure: exposure,
        vote: vote, predecessor: predecessor, id: id)
    }
    recording = work
    do {
      _ = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
      guard epoch == expected else { return }
      answer = vote
      retry = nil
    } catch let error as StudioDecisionError {
      guard epoch == expected else { return }
      dismiss()
      issue = error.localizedDescription
    } catch {
      if epoch == expected { issue = error.localizedDescription }
    }
  }

  func dismiss() {
    recording?.cancel()
    recording = nil
    saving = false
    if let submission {
      self.submission = nil
      let token = saveIntent.id
      submission.task.cancel()
      Task {
        _ = await submission.task.result
        await submission.owner.discardPending(token)
      }
    }
    epoch = UUID()
    receipt?.cancel()
    receipt = nil
    display = nil
    exposure = nil
  }

  func saveFlow(in library: DrawingLibrary, ticket: UUID, retained: () -> Void = {}) async {
    guard !saving, retry == nil, saved == nil, let pair = display?.pair, let exposure, exposure.id == ticket else { return }
    let expected = epoch
    saving = true
    defer { if epoch == expected { saving = false } }
    do {
      try pair.presentation.validate(exposure: exposure, epoch: expected)
      let intent = saveIntent
      let task = Task { try await pair.saveFlow(in: library, intent: intent, title: "Native Flow") }
      submission = (library, task)
      let result = try await task.value
      retained()
      if expected == epoch {
        submission = nil
        saved = result
        issue = nil
      }
    } catch {
      if expected == epoch { issue = error.localizedDescription }
    }
  }
}

/// One view confirms that each exact bitmap was drawn in the requested
/// position. A completion for a replaced page cannot authorize another.
struct StudioComparisonCanvas: NSViewRepresentable {
  struct Content {
    let ticket: UUID
    let images: [CGImage]

    init(_ display: StudioComparisonSession.Display) {
      ticket = display.pair.presentation.id
      images = display.images
    }

    init(ticket: UUID, images: [CGImage]) {
      self.ticket = ticket
      self.images = images
    }
  }

  let content: Content
  let painted: @MainActor (UUID) -> Void

  init(display: StudioComparisonSession.Display, painted: @escaping @MainActor (UUID) -> Void) {
    self.init(content: .init(display), painted: painted)
  }

  init(content: Content, painted: @escaping @MainActor (UUID) -> Void) {
    self.content = content
    self.painted = painted
  }

  final class Panel: NSView {
    var content: Content?
    var painted: (@MainActor (UUID) -> Void)?
    private var announced: UUID?

    override func draw(_ dirtyRect: NSRect) {
      guard let content, (2...3).contains(content.images.count), let graphics = NSGraphicsContext.current?.cgContext,
        bounds.width >= 90, bounds.height >= 30 else { return }
      let column = bounds.width / CGFloat(content.images.count)
      graphics.interpolationQuality = .high
      for (index, image) in content.images.enumerated() {
        let scale = min((column - 12) / CGFloat(image.width), bounds.height / CGFloat(image.height))
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        let rect = CGRect(x: column * (CGFloat(index) + 0.5) - w / 2, y: bounds.midY - h / 2,
          width: w, height: h)
        graphics.draw(image, in: rect)
      }
      let ticket = content.ticket
      guard announced != ticket, window?.isVisible == true, !isHiddenOrHasHiddenAncestor,
        visibleRect.contains(bounds), dirtyRect.contains(bounds) else { return }
      Task { @MainActor [weak self] in
        guard let self, announced != ticket, window?.isVisible == true, !isHiddenOrHasHiddenAncestor,
          ticket == self.content?.ticket else { return }
        announced = ticket
        painted?(ticket)
      }
    }
  }

  func makeNSView(context: Context) -> Panel {
    let panel = Panel()
    panel.setAccessibilityElement(true)
    panel.setAccessibilityRole(.image)
    return panel
  }

  func updateNSView(_ view: Panel, context: Context) {
    view.painted = painted
    if view.content?.ticket != content.ticket {
      view.setAccessibilityLabel(content.images.count == 3
        ? "Drawing A, prepared photograph, drawing B" : "Drawing, prepared photograph")
      view.content = content
      view.needsDisplay = true
    }
  }
}

struct StudioComparisonView: View {
  let library: DrawingLibrary
  let source: StudioComparisonSession.Source
  let close: () -> Void
  var retained: () -> Void = {}
  @State private var session = StudioComparisonSession()

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Compare drawings").font(.title2.bold())
        Spacer()
        Button("Close") { session.dismiss(); close() }
          .disabled(session.saving).accessibilityIdentifier("studio.comparison.close")
      }
      if let display = session.display {
        Text(display.pair.presentation.question)
        Text("Choices are saved locally. Save a drawing separately to keep it.").foregroundStyle(.secondary)
        HStack(spacing: 0) {
          ForEach(["A", "Prepared photo", "B"], id: \.self) { label in
            Text(label).font(.headline).frame(maxWidth: .infinity)
          }
        }
        StudioComparisonCanvas(display: display, painted: session.painted)
          .frame(maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
        if display.pair.presentation.aliases {
          Text("Both drawings show the same ink. This pair is for inspection only.")
        }
        if let ticket = session.exposure?.id {
          if !display.pair.presentation.aliases {
            VStack(alignment: .leading, spacing: 8) {
              if let answer = session.answer {
                Text(Self.feedback(answer))
              } else if let retry = session.retry {
                if session.saving { ProgressView().controlSize(.small) }
                else { choice("Retry same response", retry, ticket) }
              } else {
                if let previous = session.previousVote {
                  HStack {
                    Text(Self.feedback(previous, previous: true)).foregroundStyle(.secondary)
                    choice("Clear", .clear, ticket)
                  }
                }
                HStack {
                  choice("Prefer A", .preferFirst, ticket)
                  choice("Prefer B", .preferSecond, ticket)
                  choice("Tie", .tie, ticket)
                    .help("Both drawings are equally preferable for this crop.")
                  choice("Reject both", .neither, ticket)
                    .help("Record that neither drawing is acceptable. Neither drawing wins.")
                  choice("Skip", .skip, ticket)
                    .help("Leave any earlier answer unchanged.")
                }
              }
            }.disabled(session.saving)
          }
          HStack {
            Text(session.saved == nil ? "Comparing keeps the gallery unchanged." : "Flow drawing saved.")
              .foregroundStyle(.secondary)
            Spacer()
            if case .drawing = source {
              Button("Save Flow") { Task { await session.saveFlow(in: library, ticket: ticket, retained: retained) } }
                .disabled(session.saved != nil || session.saving || session.retry != nil)
                .accessibilityIdentifier("studio.comparison.saveFlow")
            }
          }
        }
      } else if session.issue == nil {
        ProgressView("Preparing matched drawings…").frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      if let issue = session.issue { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
    }
    .padding(20)
    .frame(minWidth: 360, minHeight: 360)
    .interactiveDismissDisabled(session.saving)
    .task { await session.prepare(in: library, source: source) }
    .onDisappear { session.dismiss() }
  }

  static func feedback(_ vote: StudioVote, previous: Bool = false) -> String {
    switch vote {
    case .preferFirst: previous ? "Previous choice A" : "Saved choice A."
    case .preferSecond: previous ? "Previous choice B" : "Saved choice B."
    case .neither: previous ? "Previously rejected both drawings." : "Rejected both drawings."
    case .tie: previous ? "Previous choice was a tie." : "Recorded a tie."
    case .both: previous ? "Previously accepted both drawings." : "Accepted both drawings."
    case .clear: "Choice cleared."
    case .skip: "Skipped. Previous choices are unchanged."
    case .parent, .reject, .save: "No comparison choice."
    }
  }

  private func choice(_ title: String, _ vote: StudioVote, _ ticket: UUID) -> some View {
    Button(title) { Task { await session.vote(vote, in: library, ticket: ticket) } }
      .accessibilityIdentifier("studio.comparison." + vote.rawValue)
  }
}
