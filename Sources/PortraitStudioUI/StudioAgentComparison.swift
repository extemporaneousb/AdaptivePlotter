import CoreGraphics
import DrawingLibrary
import ImageIO
import Foundation
import Observation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary

@Observable @MainActor
final class StudioAgentComparisonModel {
  static let rubric = "crop-and-line-economy/1"
  static let question = "Which drawing better describes the prepared reference with legible, economical lines?"

  struct Pair: Sendable {
    let id: UUID
    let drawings: [Drawing]
    let presentation: CorpusComparison
    let images: [Data]
    let referencePNG: Data
    let displayImages: [CGImage]
  }

  typealias Choice = CodexAssessmentResponse.Choice

  enum JudgeState: Equatable {
    case unanswered, waiting, chosen(Choice, String), abstained(String), failed(String)
  }

  let candidate: StudioCodexCandidate
  let retained: Drawing
  let model: CodexModelIdentity
  let current: @MainActor () -> Bool
  private let library: DrawingLibrary
  private let transport: any CodexModelTransport
  private let status: PortraitCorpusCaptureStatus
  private let flowFirst: Bool
  private let beforeDisplayDecode: @Sendable () async -> Void
  private(set) var pair: Pair?
  private(set) var preparing = false
  private(set) var exposed = false
  private(set) var failure: String?
  private(set) var humanChoice: Choice?
  private(set) var judgeState: JudgeState = .unanswered
  var approveRemote = false
  @ObservationIgnored private var prepTask: Task<Void, Never>?
  @ObservationIgnored private var judgeTask: Task<Void, Never>?
  @ObservationIgnored private var writer: StudioCorpusWriter?
  @ObservationIgnored private var closed = false
  @ObservationIgnored private var pendingAgentAssessment: CorpusAssessment?

  init(candidate: StudioCodexCandidate, retained: Drawing, library: DrawingLibrary, transport: any CodexModelTransport,
    status: PortraitCorpusCaptureStatus, flowFirst: Bool, beforeDisplayDecode: @escaping @Sendable () async -> Void,
    current: @escaping @MainActor () -> Bool) {
    self.candidate = candidate; self.retained = retained; self.library = library; self.transport = transport
    self.status = status; self.flowFirst = flowFirst; self.current = current; self.beforeDisplayDecode = beforeDisplayDecode
    model = transport.identity
  }

  private var active: Bool { !closed && current() && !Task.isCancelled }

  @discardableResult func prepare() -> Task<Void, Never> {
    guard active, !preparing, pair == nil, let photo = candidate.photo,
      PortraitImageAnalyzer.cachedRasterIsCompatible(photo.raster, with: .flowEdges),
      let reference = retained.reference, retained.program == candidate.drawing.program else { return Task {} }
    let admission = library.corpusAdmissionSnapshot()
    writer = StudioCorpusWriter.begin(library, status: status, admission: admission)
    preparing = true
    failure = nil
    let task = Task { await preparePair(photo: photo, reference: reference, admission: admission) }
    prepTask = task
    return task
  }

  private func preparePair(photo: StudioCodexPhoto, reference: DrawingRef, admission: CorpusAdmission) async {
    defer { preparing = false }
    let intent = DrawingLibraryRetentionIntent()
    let nativeAttempt = UUID()
    let capture = await PortraitCorpusCapture.begin(library, id: nativeAttempt, source: photo.frozen.photo.reference,
      status: status, admission: admission)
    do {
      let exact = try await library.drawing(reference)
      guard active, exact.program == candidate.drawing.program else { throw CancellationError() }
      await capture?.sink.record(.artifact(.preparedInput, photo.png))
      let native = try await PortraitFlowDrawingProducer().matchedFlow(retainedInput: photo.frozen, raster: photo.raster,
        style: candidate.style, size: candidate.requestedSize, target: candidate.target,
        budget: candidate.budget, capture: capture?.sink)
      guard active else { throw CancellationError() }
      let order = flowFirst ? [native.drawing, retained] : [retained, native.drawing]
      let rendered = try await render(order, field: photo.field)
      await beforeDisplayDecode()
      guard active else { throw CancellationError() }
      let display = try await decodeDisplay(rendered.map(\.png) + [photo.png])
      guard active else { throw CancellationError() }
      let receipt = try await library.retainUnlessCancelled(native.drawing, reason: "matched-native-flow", intent: intent)
      await capture?.finish(drawing: receipt.reference, boundInput: native.drawing.input,
        previewRecipe: .init(physicalHeightMM: displayHeight, appearance: candidate.appearance))
      guard active else { return }
      let savedNative = try await library.drawing(receipt.reference)
      let drawings = flowFirst ? [savedNative, retained] : [retained, savedNative]
      let nativeLink = try await capturedAttempt(nativeAttempt, for: savedNative, producer: .nativeFlow)
      let codexLink = try await capturedAttempt(candidate.attempt, for: retained, producer: .codexStroke)
      guard active else { return }
      let links = flowFirst ? [nativeLink, codexLink] : [codexLink, nativeLink]
      pair = makePair(drawings: drawings, rendered: rendered, display: display, photo: photo, attempts: links)
    } catch {
      await library.discardPending(intent.id)
      await capture?.finish(rejecting: error)
      if active { failure = error.localizedDescription }
    }
  }

  private var displayHeight: Double { candidate.requestedSize?.height ?? 100 }
  private struct Rendered: Sendable {
    let geometry: CorpusPresentedGeometry
    let png: Data
  }

  private func render(_ drawings: [Drawing], field size: Size2<FieldSpace>) async throws -> [Rendered] {
    let field = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0, maxX: size.width, maxY: size.height)
    let height = displayHeight, appearance = candidate.appearance
    let render = Task.detached(priority: .userInitiated) {
      try drawings.map { drawing in
        try Task.checkCancellation()
        let artwork = DrawingRenderGeometry.authored(drawing.program, physicalHeightMM: height, appearance: appearance)
        let geometry = CorpusPresentedGeometry(field: field, geometry: artwork)
        return Rendered(geometry: geometry, png: try geometry.render())
      }
    }
    return try await withTaskCancellationHandler { try await render.value } onCancel: { render.cancel() }
  }

  private func capturedAttempt(_ id: UUID, for drawing: Drawing,
    producer: CorpusMatchedDrawingComparison.Producer) async throws -> UUID? {
    guard writer != nil, let reference = drawing.reference,
      case .attempt(let attempt)? = try await library.corpusRecord(id),
      attempt.drawing == reference, attempt.program == drawing.program,
      attempt.provenance?.identity.artist == producer.rawValue, drawing.producer.id == producer.rawValue else { return nil }
    return id
  }

  private func decodeDisplay(_ bytes: [Data]) async throws -> [CGImage] {
    let task = Task.detached(priority: .userInitiated) {
      try bytes.map { data in
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1,
          let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { throw CorpusError.invalid("The exact comparison raster could not be displayed.") }
        return image
      }
    }
    return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
  }

  private func makePair(drawings: [Drawing], rendered: [Rendered], display: [CGImage], photo: StudioCodexPhoto,
    attempts: [UUID?]) -> Pair {
    let source = photo.frozen.photo.reference
    let producers: [CorpusMatchedDrawingComparison.Producer] = flowFirst ? [.nativeFlow, .codexStroke] : [.codexStroke, .nativeFlow]
    let shown = drawings.indices.map { index in
      let drawing = drawings[index], render = rendered[index]
      let missing = attempts[index] == nil ? "The exact \(producers[index] == .nativeFlow ? "native Flow" : "Codex") attempt was not retained." : nil
      return CorpusPresentedCandidate(id: drawing.program.id.rawValue, attempt: attempts[index],
        drawing: drawing.reference, program: drawing.program, previewPNG: render.png, source: source,
        displayGeometry: render.geometry, attemptUnavailable: missing)
    }
    let match = CorpusMatchedDrawingComparison(input: photo.frozen.reference, referencePNG: photo.png,
      field: photo.field, requestedSize: candidate.requestedSize, target: candidate.target,
      budget: candidate.budget, appearance: candidate.appearance, producers: producers)
    let context = [
      "sides": "Anonymized and randomized A, B; the operator may recognize artwork viewed before comparison.",
      "rubric": Self.rubric, "renderer": CorpusPresentedGeometry.renderer,
      "preparedInput": photo.frozen.reference.digest.description,
      "field": "\(photo.field.width) × \(photo.field.height)", "displayHeightMM": String(displayHeight),
      "appearance": candidate.appearance.source.rawValue,
      "target": candidate.target?.resolutionEvidence.source.rawValue ?? "unavailable",
    ]
    let id = UUID()
    let presentation = CorpusComparison(id: id, candidates: shown, prompt: Self.question, conditions: context,
      blind: true, source: source, matched: match)
    return .init(id: id, drawings: drawings, presentation: presentation, images: rendered.map(\.png),
      referencePNG: photo.png, displayImages: display)
  }

  func expose(_ id: UUID) async {
    guard active, !exposed, let pair, pair.id == id, pair.displayImages.count == 3 else { return }
    if let writer, !(await writer.record(pair.presentation)) { self.writer = nil }
    if active, self.pair?.id == id { exposed = true }
  }

  func answer(_ choice: Choice) async {
    guard active, exposed, humanChoice == nil, let pair else { return }
    humanChoice = choice
    _ = await writer?.record(id: UUID(), target: .comparison(pair.id), answer: answer(choice, in: pair, reason: "Skip"))
    await publishSettledJudge()
  }

  @discardableResult func judge() -> Task<Void, Never> {
    guard active, exposed, approveRemote, judgeState == .unanswered, let pair else { return Task {} }
    approveRemote = false
    judgeState = .waiting
    let task = Task {
      let author = CorpusAssessmentAuthor.agent(model: model.model, revision: model.revision, rubric: Self.rubric)
      let result: CorpusAssessmentAnswer
      let state: JudgeState
      let rationale: String?
      do {
        // A and B are the exact displayed rasters. The reference is third.
        // Neither IDs, receipts, path counts nor provider labels are submitted.
        let prompt = """
          Evaluate two anonymous line drawings. Image 1 is A, image 2 is B, and image 3 is their prepared reference.
          Rubric \(Self.rubric): \(Self.question) Judge legibility of the major contours, placement of salient details and use of economical marks.
          Choose A or B only when supported, or abstain if neither is clearly preferable. Give a short reason.
          Return a JSON object with a choice of A, B or abstain and a reason.
          """
        let response = try await transport.invoke(.init(purpose: .assessment, prompt: prompt,
          images: pair.images + [pair.referencePNG]))
        guard active, self.pair?.id == pair.id else { return }
        if response.identity != model { throw CodexModelError.unexpectedModel }
        let parsed = try CodexAssessmentResponse(bytes: response.bytes)
        result = answer(parsed.choice, in: pair, reason: parsed.reason)
        rationale = parsed.choice == .abstain ? nil : parsed.reason
        state = parsed.choice == .abstain ? .abstained(parsed.reason) : .chosen(parsed.choice, parsed.reason)
      } catch is CancellationError {
        if active { judgeState = .unanswered }
        return
      } catch {
        guard active, self.pair?.id == pair.id else { return }
        let publicError = error as? CodexModelError ?? .unavailable
        result = .agentFailure(code: String(describing: publicError))
        rationale = nil
        state = .failed(publicError.localizedDescription)
      }
      judgeState = state
      if writer != nil {
        pendingAgentAssessment = .init(id: UUID(), target: .comparison(pair.id),
          author: author, answer: result, agentRationale: rationale)
        if humanChoice != nil { await publishSettledJudge() }
      }
    }
    judgeTask = task
    return task
  }

  private func publishSettledJudge() async {
    guard let writer, let assessment = pendingAgentAssessment else { return }
    pendingAgentAssessment = nil
    do { try await library.retainCorpusAssessment(assessment, consent: writer.consent) }
    catch { status.reportWrite(error) }
  }

  func close() -> Task<Void, Never>? {
    closed = true
    let preparation = prepTask, judgment = judgeTask
    preparation?.cancel()
    judgment?.cancel()
    guard preparation != nil || judgment != nil else { return nil }
    return Task {
      await preparation?.value
      await judgment?.value
      await publishSettledJudge()
    }
  }

  private func answer(_ choice: Choice, in pair: Pair, reason: String) -> CorpusAssessmentAnswer {
    switch choice {
    case .a: .selected(pair.presentation.candidates[0].id)
    case .b: .selected(pair.presentation.candidates[1].id)
    case .abstain: .abstained(reason: reason)
    }
  }

}
