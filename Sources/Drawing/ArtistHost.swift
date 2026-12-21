import Foundation
import PlotterModel

/// Request-scoped compiler feedback. Final materialization does not spend a
/// feedback call. Both paths look up the same exact typed candidate.
public actor ArtistContext {
  private let host: ArtistHost
  private let strokeLimit: Int
  private let pointLimit: Int
  private var remainingFeedback: Int
  private let provenance: ArtistProvenance
  private let capture: ArtistCapture?
  private var lastEvaluation: (StrokeDocument, ArtistHost.Compilation)?

  fileprivate init(host: ArtistHost, provenance: ArtistProvenance, capture: ArtistCapture?) {
    self.host = host
    self.provenance = provenance
    self.capture = capture
    let budget = provenance.budget, target = provenance.target
    (strokeLimit, pointLimit) = ArtistHost.limits(budget, target: target)
    remainingFeedback = max(0, budget.maximumFeedbackCalls)
  }

  public func feedback(for candidate: StrokeDocument) async throws -> [ArtistDiagnostic] {
    try Task.checkCancellation()
    guard remainingFeedback > 0 else { throw ArtistHostError.feedbackBudget }
    remainingFeedback -= 1
    let value = try await evaluate(candidate)
    if let capture {
      await capture.record(.feedback(.init(use: value.use, document: candidate, program: value.program,
        diagnostics: value.diagnostics, provenance: provenance)))
    }
    return value.diagnostics
  }

  fileprivate func evaluate(_ candidate: StrokeDocument) async throws -> ArtistHost.Compilation {
    try Task.checkCancellation()
    if let lastEvaluation, lastEvaluation.0 == candidate { return lastEvaluation.1.replayed }
    let value = try await host.evaluate(candidate, strokeLimit: strokeLimit, pointLimit: pointLimit)
    try Task.checkCancellation()
    // An over-budget document can be larger than the host's hard ceiling.
    // Its inexpensive refusal does not need to occupy the invocation cache.
    if value.program != nil || value.diagnostics.contains(where: {
      if case .stroke = $0 { return true }
      return false
    }) {
      lastEvaluation = (candidate, value)
    }
    return value
  }
}

public actor ArtistHost {
  public static let shared = ArtistHost()
  private static let metadataCacheLimit = 1_024 * 1_024

  public struct Statistics: Sendable {
    public fileprivate(set) var compilations = 0
    public fileprivate(set) var cacheHits = 0
    public fileprivate(set) var joinedCompilations = 0
    public fileprivate(set) var cancelledCompilations = 0
    public fileprivate(set) var retainedPoints = 0
    public fileprivate(set) var retainedMetadataBytes = 0
    public fileprivate(set) var compilationTime: Duration = .zero
  }

  /// An inexpensive hash indexes the cache. Exact equality still compares
  /// every typed stroke and source location, including rejected candidates.
  private struct Candidate: Hashable {
    let document: StrokeDocument
    let points: Int
    var metadataBytes: Int {
      document.source.kind.utf8.count + document.source.sourceIdentifier.utf8.count
    }

    func hash(into hasher: inout Hasher) {
      hasher.combine(document.id)
      hasher.combine(document.fieldExtent)
      hasher.combine(document.source)
      hasher.combine(document.strokes.count)
      hasher.combine(points)
    }
  }

  fileprivate struct Compilation: Sendable {
    let program: DrawingProgram?
    let diagnostics: [ArtistDiagnostic]
    var use: ArtistCapture.Use = .executed
    var replayed: Self { .init(program: program, diagnostics: diagnostics, use: .compilerReplay) }
  }

  private struct Waiter {
    let claim: ArtistWorkClaim
    let continuation: CheckedContinuation<Compilation, any Error>
  }

  private struct Work {
    let id: UUID
    let task: Task<Void, Never>
    var waiters: [UUID: Waiter]
  }

  private let pointCacheLimit: Int
  private let compiler: @Sendable (StrokeDocument) async throws -> DrawingProgram
  private let beforeCancellationCleanup: @Sendable () async -> Void
  private var counts = Statistics()
  private var completed: [(Candidate, Compilation)] = []
  private var pending: [Candidate: Work] = [:]
  private var activeCompilations = 0

  public init() {
    pointCacheLimit = 500_000
    compiler = { try Self.compileDocument($0) }
    beforeCancellationCleanup = {}
  }

  package init(pointCacheLimit: Int, beforeCancellationCleanup: @escaping @Sendable () async -> Void = {},
    compiler: @escaping @Sendable (StrokeDocument) async throws -> DrawingProgram) {
    self.pointCacheLimit = max(0, pointCacheLimit)
    self.compiler = compiler
    self.beforeCancellationCleanup = beforeCancellationCleanup
  }

  public func statistics() -> Statistics { counts }

  /// Prepares a budgeted candidate without compiling it. Composite artists
  /// can use its strokes as material and compile the selected document later.
  public nonisolated func prepare<A: Artist>(_ artist: A,
    request: ArtistRequest<A.Settings>) async throws -> StrokeDocument {
    let provenance = try ArtistProvenance(request)
    let capture = request.capture
    let context = ArtistContext(host: self, provenance: provenance, capture: capture)
    await capture?.record(.started(provenance, request.input))
    do {
      try Task.checkCancellation()
      let document = try await artist.draw(request, using: context)
      await capture?.record(.candidate(document))
      let (strokes, points) = Self.limits(request.budget, target: request.target)
      _ = try Self.pointCount(document, strokeLimit: strokes, pointLimit: points)
      try Task.checkCancellation()
      await capture?.record(.prepared(document))
      return document
    } catch {
      throw await Self.invocationError(error, provenance: provenance, capture: capture)
    }
  }

  public nonisolated func draw<A: Artist>(_ artist: A,
    request: ArtistRequest<A.Settings>) async throws -> ArtistResult {
    let provenance = try ArtistProvenance(request)
    let capture = request.capture
    let context = ArtistContext(host: self, provenance: provenance, capture: capture)
    await capture?.record(.started(provenance, request.input))
    let candidate: StrokeDocument
    do {
      try Task.checkCancellation()
      candidate = try await artist.draw(request, using: context)
      await capture?.record(.candidate(candidate))
      try Task.checkCancellation()
    } catch {
      throw await Self.invocationError(error, provenance: provenance, capture: capture)
    }
    do {
      let value = try await context.evaluate(candidate)
      try Task.checkCancellation()
      let result = ArtistResult(use: value.use, document: candidate, program: value.program, diagnostics: value.diagnostics, provenance: provenance)
      await capture?.record(.evaluated(result, use: value.use))
      return result
    } catch {
      _ = await Self.invocationError(error, provenance: provenance, capture: capture)
      throw error
    }
  }

  private nonisolated static func invocationError(_ error: any Error, provenance: ArtistProvenance,
    capture: ArtistCapture?) async -> any Error {
    if Task.isCancelled || error is CancellationError {
      await capture?.record(.cancelled)
      return CancellationError()
    }
    let failure = ArtistInvocationFailure(provenance: provenance, underlyingError: error)
    await capture?.record(.failed(failure))
    return failure
  }

  public nonisolated func compile<S>(_ candidate: StrokeDocument, for request: ArtistRequest<S>) async throws -> ArtistResult {
    let provenance = try ArtistProvenance(request)
    let capture = request.capture
    await capture?.record(.started(provenance, request.input))
    await capture?.record(.candidate(candidate))
    do {
      try Task.checkCancellation()
      let (strokes, points) = Self.limits(request.budget, target: request.target)
      let value = try await evaluate(candidate, strokeLimit: strokes, pointLimit: points)
      try Task.checkCancellation()
      let result = ArtistResult(use: value.use, document: candidate, program: value.program, diagnostics: value.diagnostics, provenance: provenance)
      await capture?.record(.evaluated(result, use: value.use))
      return result
    } catch {
      _ = await Self.invocationError(error, provenance: provenance, capture: capture)
      throw error
    }
  }

  fileprivate static func limits(_ budget: ArtistBudget, target: DrawingTarget?) -> (Int, Int) {
    let targetStrokes = target?.budget.maximumStrokes ?? DrawingExchangeLimits.maximumStrokes
    let targetPoints = target?.budget.maximumPoints ?? DrawingExchangeLimits.maximumPoints
    return (max(0, min(budget.maximumStrokes, targetStrokes, DrawingExchangeLimits.maximumStrokes)),
      max(0, min(budget.maximumPoints, targetPoints, DrawingExchangeLimits.maximumPoints)))
  }

  /// Materialize an already composed document in a synchronous search loop.
  /// Use the same limits and cancellable compiler as the async invocation.
  package static func compileForReview(_ document: StrokeDocument, budget: ArtistBudget = .standard,
    target: DrawingTarget? = nil) throws -> DrawingProgram {
    try validateBudget(document, budget: budget, target: target)
    return try compileDocument(document)
  }

  private static func compileDocument(_ document: StrokeDocument) throws -> DrawingProgram {
    try StrokeCompiler.compileCancellable(document)
  }

  package static func validateBudget(_ candidate: StrokeDocument, budget: ArtistBudget, target: DrawingTarget?) throws {
    let (strokes, points) = limits(budget, target: target)
    _ = try pointCount(candidate, strokeLimit: strokes, pointLimit: points)
  }

  private static func pointCount(_ candidate: StrokeDocument, strokeLimit: Int, pointLimit: Int) throws -> Int {
    try Task.checkCancellation()
    guard candidate.strokes.count <= strokeLimit else { throw ArtistDiagnostic.strokeBudget(maximum: strokeLimit) }
    var points = 0
    for (index, stroke) in candidate.strokes.enumerated() {
      if index.isMultiple(of: 256) { try Task.checkCancellation() }
      let count = stroke.path.points.count
      guard count <= pointLimit - points else { throw ArtistDiagnostic.pointBudget(maximum: pointLimit) }
      points += count
    }
    return points
  }

  fileprivate func evaluate(_ candidate: StrokeDocument, strokeLimit: Int, pointLimit: Int) async throws -> Compilation {
    let points: Int
    do {
      points = try Self.pointCount(candidate, strokeLimit: strokeLimit, pointLimit: pointLimit)
    } catch let diagnostic as ArtistDiagnostic {
      return .init(program: nil, diagnostics: [diagnostic])
    }
    let key = Candidate(document: candidate, points: points)
    if let index = completed.firstIndex(where: { $0.0 == key }) {
      counts.cacheHits += 1
      let hit = completed.remove(at: index)
      completed.append(hit)
      return hit.1.replayed
    }
    let waiterID = UUID()
    let claim = ArtistWorkClaim()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if claim.isCancelled || Task.isCancelled {
          continuation.resume(throwing: CancellationError())
        } else {
          enqueue(key, waiterID: waiterID, waiter: Waiter(claim: claim, continuation: continuation))
        }
      }
    } onCancel: {
      claim.cancel()
      Task {
        await self.beforeCancellationCleanup()
        await self.cancel(key, waiter: waiterID)
      }
    }
  }

  private func enqueue(_ candidate: Candidate, waiterID: UUID, waiter: Waiter) {
    if let work = pending[candidate] {
      guard work.waiters.count < 128 else {
        waiter.continuation.resume(throwing: ArtistHostError.compilerBusy)
        return
      }
      counts.joinedCompilations += 1
      pending[candidate]?.waiters[waiterID] = waiter
      return
    }
    guard activeCompilations < 8 else {
      waiter.continuation.resume(throwing: ArtistHostError.compilerBusy)
      return
    }
    let id = UUID()
    counts.compilations += 1
    activeCompilations += 1
    let task = Task.detached(priority: Task.currentPriority) { [compiler] in
      let clock = ContinuousClock()
      let began = clock.now
      let result: Result<Compilation, any Error>
      do {
        try Task.checkCancellation()
        result = .success(.init(program: try await compiler(candidate.document), diagnostics: []))
      } catch let error as StrokeDiagnostic {
        result = .success(.init(program: nil, diagnostics: [.stroke(error)]))
      } catch {
        result = .failure(error)
      }
      await self.finish(candidate, id: id, result: result, elapsed: began.duration(to: clock.now))
    }
    pending[candidate] = Work(id: id, task: task, waiters: [waiterID: waiter])
  }

  private func finish(_ candidate: Candidate, id: UUID, result: Result<Compilation, any Error>,
    elapsed: Duration) {
    activeCompilations -= 1
    counts.compilationTime += elapsed
    guard let work = pending[candidate], work.id == id else { return }
    pending.removeValue(forKey: candidate)
    var completedWaiters: [Waiter] = []
    for waiter in work.waiters.values {
      if waiter.claim.completeIfWaiting() { completedWaiters.append(waiter) }
      else { waiter.continuation.resume(throwing: CancellationError()) }
    }
    guard !completedWaiters.isEmpty else {
      counts.cancelledCompilations += 1
      return
    }
    if case .success(let value) = result, pointCacheLimit > 0, candidate.points <= pointCacheLimit,
      candidate.metadataBytes <= Self.metadataCacheLimit {
      completed.append((candidate, value))
      counts.retainedPoints += candidate.points
      counts.retainedMetadataBytes += candidate.metadataBytes
      while completed.count > 48 || counts.retainedPoints > pointCacheLimit
        || counts.retainedMetadataBytes > Self.metadataCacheLimit {
        let released = completed.removeFirst().0
        counts.retainedPoints -= released.points
        counts.retainedMetadataBytes -= released.metadataBytes
      }
    }
    for waiter in completedWaiters { waiter.continuation.resume(with: result) }
  }

  private func cancel(_ candidate: Candidate, waiter: UUID) {
    // A stale cancellation can arrive after completion or after a new compile
    // of the same document. Only the exact registered waiter can remove work.
    guard let removed = pending[candidate]?.waiters.removeValue(forKey: waiter) else { return }
    if let work = pending[candidate], work.waiters.isEmpty {
      pending.removeValue(forKey: candidate)
      counts.cancelledCompilations += 1
      work.task.cancel()
    }
    removed.continuation.resume(throwing: CancellationError())
  }
}
