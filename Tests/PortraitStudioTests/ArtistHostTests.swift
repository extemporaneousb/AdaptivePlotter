import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
import Testing

@Suite("Artist host compilation and cancellation", .serialized)
struct ArtistHostTests {
  private struct Settings: Codable, Sendable { let stroke: StrokeStyle }

  private struct FeedbackArtist: Artist {
    let document: StrokeDocument

    func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) async throws -> StrokeDocument {
      let feedback = try await context.feedback(for: document)
      #expect(feedback.isEmpty)
      await #expect(throws: ArtistHostError.self) { try await context.feedback(for: document) }
      return document
    }
  }

  private struct FixedArtist: Artist {
    let document: StrokeDocument
    func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) async throws -> StrokeDocument {
      document
    }
  }

  private struct RefusingArtist: Artist {
    enum Mode { case stroke, feedback, cancelled }
    let document: StrokeDocument
    let mode: Mode

    func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) async throws -> StrokeDocument {
      switch mode {
      case .stroke: _ = try StrokeCompiler.compile(document)
      case .feedback: _ = try await context.feedback(for: document)
      case .cancelled: throw CancellationError()
      }
      return document
    }
  }

  private struct SeededArtist: Artist {
    func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) async throws -> StrokeDocument {
      let seed = try #require(request.seed)
      let sample: String
      switch request.attempt {
      case .replay: sample = "replay"
      case .sample(let id): sample = id.uuidString
      }
      return try DrawingProgramCatalog.document(for: seed.isMultiple(of: 2) ? .circle : .star,
        style: .init(nominalLineWidth: request.settings.stroke.nominalLineWidth,
          penProfileID: PenProfileID(PortraitVectorizer.stableID("\(request.identity.revision)/\(seed)/\(sample)"))))
    }
  }

  private func request(seed: UInt64? = 40, revision: String = "1", attempt: ArtistAttempt = .replay,
    budget: ArtistBudget = .standard) throws -> ArtistRequest<Settings> {
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    return .init(input: .blank, requestedSize: try .init(width: 75, height: 75),
      instructions: "Use open marks", settings: .init(stroke: style),
      identity: .init(artist: "fixture.artist", revision: revision, modelRevision: "fixture-model-1"),
      seed: seed, attempt: attempt, budget: budget)
  }

  @Test("Unchanged feedback and finalization share one compile with zero shared retention")
  func feedbackWithoutSharedCache() async throws {
    let host = ArtistHost(pointCacheLimit: 0) { try StrokeCompiler.compile($0) }
    let request = try request(budget: .init(maximumStrokes: 6, maximumPoints: 200, maximumFeedbackCalls: 1))
    let candidate = try DrawingProgramCatalog.document(for: .circle, style: request.settings.stroke)
    let result = try await host.draw(FeedbackArtist(document: candidate), request: request)
    #expect(result.document == candidate)
    #expect(try result.requireProgram() == StrokeCompiler.compile(candidate))
    #expect(result.provenance.seed == request.seed && result.provenance.instructions == request.instructions)
    #expect(result.provenance.requestedSize == request.requestedSize && result.provenance.target == nil)
    #expect(result.provenance.input == .blank)
    let stats = await host.statistics()
    #expect(stats.compilations == 1 && stats.cacheHits == 0 && stats.retainedPoints == 0)
    let bounded = try await host.compile(candidate,
      for: self.request(budget: .init(maximumStrokes: 0, maximumPoints: 1, maximumFeedbackCalls: 1)))
    #expect(bounded.diagnostics == [.strokeBudget(maximum: 0)] && bounded.program == nil)
    let pointBounded = try await host.compile(candidate,
      for: self.request(budget: .init(maximumStrokes: 1, maximumPoints: 1, maximumFeedbackCalls: 1)))
    #expect(pointBounded.diagnostics == [.pointBudget(maximum: 1)] && pointBounded.program == nil)
    #expect(await host.statistics().compilations == 1)
  }

  @Test("Only cooperative Stroke compilation observes ambient cancellation")
  func explicitCompilerCancellation() async throws {
    let request = try request()
    let candidate = try DrawingProgramCatalog.document(for: .circle, style: request.settings.stroke)
    let expected = try StrokeCompiler.compile(candidate)
    let cancelled = Task { () throws -> DrawingProgram in
      withUnsafeCurrentTask { $0?.cancel() }
      #expect(throws: CancellationError.self) { try StrokeCompiler.compileCancellable(candidate) }
      return try StrokeCompiler.compile(candidate)
    }
    #expect(try await cancelled.value == expected)
  }

  @Test("A large source identifier remains compilable without consuming the completed cache")
  func oversizedMetadata() async throws {
    let host = ArtistHost()
    let request = try request()
    let basis = try DrawingProgramCatalog.document(for: .line, style: request.settings.stroke)
    let provenance = try DrawingSourceProvenance(kind: "fixture", sourceIdentifier: String(repeating: "x", count: 1_100_000))
    let candidate = StrokeDocument(id: basis.id, fieldExtent: basis.fieldExtent, strokes: basis.strokes, source: provenance)
    let result = try await host.compile(candidate, for: request)
    #expect(result.program != nil)
    let snapshot = await host.statistics()
    #expect(snapshot.compilations == 1 && snapshot.retainedPoints == 0 && snapshot.retainedMetadataBytes == 0)
  }

  @Test("Seed and revision invalidate artistic output while deterministic replays recover the same geometry")
  func seededCandidates() async throws {
    let host = ArtistHost()
    let artist = SeededArtist()
    let first = try await host.draw(artist, request: request())
    let replay = try await host.draw(artist, request: request())
    let newSeed = try await host.draw(artist, request: request(seed: 41))
    let newRevision = try await host.draw(artist, request: request(revision: "2"))
    let one = try await host.draw(artist, request: request(attempt: .sample(UUID())))
    let two = try await host.draw(artist, request: request(attempt: .sample(UUID())))
    #expect(first.program == replay.program && first.provenance.seed == replay.provenance.seed)
    #expect(first.program != newSeed.program && first.program != newRevision.program)
    #expect(one.program != two.program && one.provenance.attempt != two.provenance.attempt)
    let stats = await host.statistics()
    #expect(stats.compilations == 5 && stats.cacheHits == 1)
  }

  @Test("Concurrent identical candidates coalesce and losing one caller leaves the other")
  func cancelOne() async throws {
    let compiler = ControlledCompiler()
    let host = ArtistHost(pointCacheLimit: 1_000) { try await compiler.run($0) }
    let request = try request()
    let candidate = try DrawingProgramCatalog.document(for: .circle, style: request.settings.stroke)
    let first = Task { try await host.compile(candidate, for: request) }
    try await wait { await compiler.count == 1 }
    let second = Task { try await host.compile(candidate, for: request) }
    try await wait { await host.statistics().joinedCompilations == 1 }
    first.cancel()
    await #expect(throws: CancellationError.self) { try await first.value }
    await compiler.release()
    let result = try await second.value
    #expect(result.program != nil)
    #expect(await host.statistics().compilations == 1)
    #expect(await host.statistics().cancelledCompilations == 0)
  }

  @Test("Losing every caller cancels the pending candidate and a later request compiles again")
  func cancelAll() async throws {
    let compiler = ControlledCompiler()
    let host = ArtistHost(pointCacheLimit: 1_000) { try await compiler.run($0) }
    let request = try request()
    let candidate = try DrawingProgramCatalog.document(for: .circle, style: request.settings.stroke)
    let first = Task { try await host.compile(candidate, for: request) }
    try await wait { await compiler.count == 1 }
    let second = Task { try await host.compile(candidate, for: request) }
    try await wait { await host.statistics().joinedCompilations == 1 }
    first.cancel()
    second.cancel()
    await #expect(throws: CancellationError.self) { try await first.value }
    await #expect(throws: CancellationError.self) { try await second.value }
    #expect(await host.statistics().cancelledCompilations == 1)
    await compiler.release()
    try await wait { await compiler.observedCancellation }
    let retry = Task { try await host.compile(candidate, for: request) }
    try await wait { await compiler.count == 2 }
    await compiler.release()
    #expect(try await retry.value.program != nil)
    #expect(await host.statistics().compilations == 2)
    #expect(await host.statistics().cacheHits == 0)
  }

  @Test("An immediately finishing worker cannot memoize for canceled callers while actor cleanup waits")
  func completionBeforeCancellationCleanup() async throws {
    let compiler = ControlledCompiler()
    let cleanup = CancellationCleanupGate()
    defer { Task { await cleanup.release() } }
    let host = ArtistHost(pointCacheLimit: 1_000, beforeCancellationCleanup: { await cleanup.hold() }) {
      try await compiler.run($0)
    }
    let request = try request()
    let candidate = try DrawingProgramCatalog.document(for: .circle, style: request.settings.stroke)
    let first = Task { try await host.compile(candidate, for: request) }
    try await wait { await compiler.count == 1 }
    let second = Task { try await host.compile(candidate, for: request) }
    try await wait { await host.statistics().joinedCompilations == 1 }
    first.cancel()
    second.cancel()
    try await wait { await cleanup.count == 2 }
    await compiler.release()
    await #expect(throws: CancellationError.self) { try await first.value }
    await #expect(throws: CancellationError.self) { try await second.value }
    let settled = await host.statistics()
    #expect(settled.cancelledCompilations == 1 && settled.retainedPoints == 0)
    let retry = Task { try await host.compile(candidate, for: request) }
    try await wait { await compiler.count == 2 }
    await compiler.release()
    #expect(try await retry.value.program != nil)
    #expect(await host.statistics().cacheHits == 0)
  }

  @Test("A new live identical waiter can claim work while older cancellation cleanup waits")
  func newWaiterBeforeCancellationCleanup() async throws {
    let compiler = ControlledCompiler()
    let cleanup = CancellationCleanupGate()
    defer { Task { await cleanup.release() } }
    let host = ArtistHost(pointCacheLimit: 1_000, beforeCancellationCleanup: { await cleanup.hold() }) {
      try await compiler.run($0)
    }
    let request = try request()
    let candidate = try DrawingProgramCatalog.document(for: .circle, style: request.settings.stroke)
    let old = Task { try await host.compile(candidate, for: request) }
    try await wait { await compiler.count == 1 }
    old.cancel()
    try await wait { await cleanup.count == 1 }
    let live = Task { try await host.compile(candidate, for: request) }
    try await wait { await host.statistics().joinedCompilations == 1 }
    await compiler.release()
    await #expect(throws: CancellationError.self) { try await old.value }
    #expect(try await live.value.program != nil)
    let state = await host.statistics()
    #expect(state.compilations == 1 && state.retainedPoints > 0 && state.cancelledCompilations == 0)
  }

  @Test("Preparing a composite honors its budget without compiling any geometry")
  func preparationBudget() async throws {
    let host = ArtistHost()
    let bounded = try request(budget: .init(maximumStrokes: 1, maximumPoints: 1, maximumFeedbackCalls: 0))
    let document = try DrawingProgramCatalog.document(for: .circle, style: bounded.settings.stroke)
    do {
      _ = try await host.prepare(FixedArtist(document: document), request: bounded)
      Issue.record("An over-budget composite was returned")
    } catch let failure as ArtistInvocationFailure {
      #expect(failure.diagnostic == .pointBudget(maximum: 1))
      #expect(failure.provenance.input == .blank && failure.provenance.budget == bounded.budget)
    }
    #expect(await host.statistics().compilations == 0)
  }

  @Test("An artist refusal preserves typed diagnostics and provenance before any document exists")
  func preDocumentFailures() async throws {
    let host = ArtistHost()
    let request = try request(budget: .init(maximumStrokes: 2, maximumPoints: 100, maximumFeedbackCalls: 0))
    let basis = try DrawingProgramCatalog.document(for: .line, style: request.settings.stroke)
    let empty = StrokeDocument(id: basis.id, fieldExtent: basis.fieldExtent, strokes: [], source: basis.source)
    do {
      _ = try await host.draw(RefusingArtist(document: empty, mode: .stroke), request: request)
      Issue.record("Missing typed Stroke refusal")
    } catch let failure as ArtistInvocationFailure {
      guard case let .stroke(diagnostic) = failure.diagnostic else {
        Issue.record("Missing typed Stroke diagnostic"); return
      }
      #expect(diagnostic.code == .emptyProgram)
      #expect(failure.provenance.instructions == request.instructions && failure.provenance.seed == request.seed)
      #expect(failure.provenance.identity == request.identity && failure.provenance.requestedSize == request.requestedSize)
    }
    do {
      _ = try await host.draw(RefusingArtist(document: basis, mode: .feedback), request: request)
      Issue.record("Feedback budget was ignored")
    } catch let failure as ArtistInvocationFailure {
      guard case .some(.feedbackBudget) = failure.underlyingError as? ArtistHostError else {
        Issue.record("Missing feedback budget refusal"); return
      }
      #expect(failure.provenance.budget == request.budget)
    }
    await #expect(throws: CancellationError.self) {
      try await host.draw(RefusingArtist(document: basis, mode: .cancelled), request: request)
    }
    #expect(await host.statistics().compilations == 0)
  }

  @Test("A transient failure is retried, semantic negatives retain exact diagnostics")
  func failedCompilation() async throws {
    actor FlakyCompiler {
      var count = 0
      func run(_ document: StrokeDocument) throws -> DrawingProgram {
        count += 1
        if count == 1 { throw CocoaError(.fileReadUnknown) }
        return try StrokeCompiler.compile(document)
      }
    }
    let flaky = FlakyCompiler()
    let host = ArtistHost(pointCacheLimit: 1_000) { try await flaky.run($0) }
    let request = try request()
    let candidate = try DrawingProgramCatalog.document(for: .circle, style: request.settings.stroke)
    await #expect(throws: CocoaError.self) { try await host.compile(candidate, for: request) }
    #expect(try await host.compile(candidate, for: request).program != nil)
    let empty = StrokeDocument(id: candidate.id, fieldExtent: candidate.fieldExtent, strokes: [], source: candidate.source)
    let negative = try await host.compile(empty, for: request)
    let repeated = try await host.compile(empty, for: request)
    #expect(negative.program == nil && negative.diagnostics == repeated.diagnostics)
    guard case .stroke(let diagnostic) = try #require(negative.diagnostics.first) else {
      Issue.record("Missing typed Stroke diagnostic"); return
    }
    #expect(diagnostic.code == .emptyProgram)
    #expect(await host.statistics().compilations == 3)
    #expect(await host.statistics().cacheHits == 1)
  }

  private func wait(until condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !(await condition()) {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  private actor CancellationCleanupGate {
    private var held: [CheckedContinuation<Void, Never>] = []
    var count: Int { held.count }

    func hold() async {
      await withCheckedContinuation { held.append($0) }
    }

    func release() {
      for continuation in held { continuation.resume() }
      held.removeAll()
    }
  }

  private actor ControlledCompiler {
    var count = 0
    var observedCancellation = false
    var held: CheckedContinuation<Void, Never>?

    func run(_ document: StrokeDocument) async throws -> DrawingProgram {
      count += 1
      await withCheckedContinuation { held = $0 }
      if Task.isCancelled { observedCancellation = true }
      return try StrokeCompiler.compile(document)
    }

    func release() {
      let continuation = held
      held = nil
      continuation?.resume()
    }
  }
}
