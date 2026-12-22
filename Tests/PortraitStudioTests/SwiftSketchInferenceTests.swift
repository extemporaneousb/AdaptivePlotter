import PlotterModel
import Foundation
import PortraitCore
@testable import PortraitArtists
import Testing

@Suite("SwiftSketch inference process ownership")
struct SwiftSketchInferenceTests {
  @Test("Same input coalesces and the remaining waiter owns the single worker")
  func sharedWorker() async throws {
    let control = InferenceGate()
    let cleanup = InferenceCleanupGate()
    let runtime = FileManager.default.temporaryDirectory.appendingPathComponent("coalesced-runtime-\(UUID())")
    try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: runtime) }
    _ = try fixtureRuntime(at: runtime)
    let service = SwiftSketchInference(runtime: runtime, beforeCancellationCleanup: { await cleanup.hold() }) { _, _ in
      try await control.run()
    }
    let input = Data("synthetic-raster".utf8)
    let first = Task { try await service.infer(input: input) }
    try await observe { await control.starts == 1 }
    let second = Task { try await service.infer(input: input) }
    try await observe { await service.statistics.joins == 1 }
    #expect(await service.statistics.runtimeChecks == 1)
    await #expect(throws: SwiftSketchError.self) { try await service.infer(input: Data([2])) }

    first.cancel()
    try await observe { await cleanup.entered }
    let output = fixture(input)
    await control.finish(.success(output))
    await #expect(throws: CancellationError.self) { try await first.value }
    let admitted = try await second.value.receipt
    #expect(admitted.requestID == output.receipt.requestID && admitted.runtimeIdentity != nil)
    await cleanup.release()
    #expect(try await service.infer(input: input).receipt == admitted)
    let counts = await service.statistics
    #expect(counts.starts == 1 && counts.joins == 1 && counts.cacheHits == 1 && counts.cancellations == 1)
    #expect(counts.runtimeChecks == 4)
  }

  @Test("Warm inference rejects an unpinned HEAD and invalidates an index-only staged change")
  func gitMetadataAdmission() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("synthetic-git-runtime-\(UUID())", isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: root) }
    let (upstream, pinned) = try gitFixture(at: root)
    let service = SwiftSketchInference(runtime: root, pinnedUpstreamRevision: pinned) { input, _ in
      guard try fixtureGit(upstream, ["status", "--porcelain", "--untracked-files=no"]).isEmpty else {
        throw SwiftSketchError.invalid("The fixture worker found staged source changes.")
      }
      return fixture(input)
    }
    let input = Data([11])
    let initial = try await service.infer(input: input)
    #expect(try await service.infer(input: input).receipt == initial.receipt)
    let workingFile = upstream.appendingPathComponent("SwiftSketch/model.py")
    let original = try Data(contentsOf: workingFile)
    let originalModification = try workingFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate

    let alternate = try fixtureGit(upstream, ["commit-tree", "HEAD^{tree}", "-m", "Same tree, different revision"])
    _ = try fixtureGit(upstream, ["update-ref", "HEAD", alternate])
    #expect(try fixtureGit(upstream, ["status", "--porcelain", "--untracked-files=no"]).isEmpty)
    await #expect(throws: SwiftSketchError.self) { try await service.infer(input: input) }
    #expect(await service.statistics.starts == 1)

    _ = try fixtureGit(upstream, ["update-ref", "HEAD", pinned])
    _ = try fixtureGit(upstream, ["update-index", "--chmod=+x", "SwiftSketch/model.py"])
    #expect(try fixtureGit(upstream, ["status", "--porcelain", "--untracked-files=no"]).hasPrefix("MM "))
    #expect(try Data(contentsOf: workingFile) == original)
    #expect(try workingFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == originalModification)
    await #expect(throws: SwiftSketchError.self) { try await service.infer(input: input) }
    let counts = await service.statistics
    #expect(counts.starts == 2 && counts.cacheHits == 1)
  }

  @Test("A worker-side refresh of clean index metadata requires one stable retry")
  func cleanIndexRefresh() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("synthetic-index-refresh-\(UUID())", isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: root) }
    let (upstream, pinned) = try gitFixture(at: root)
    let source = upstream.appendingPathComponent("SwiftSketch/model.py")
    let originalSource = try Data(contentsOf: source)
    let index = upstream.appendingPathComponent(".git/index")
    let originalIndex = try Data(contentsOf: index)
    // Force the next status to refresh its cached stat data while the tracked
    // file content stays clean.
    try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 946_684_800)], ofItemAtPath: source.path)
    let input = Data([23])
    let rejected = fixture(input)
    let acceptable = fixture(input)
    let service = SwiftSketchInference(runtime: root, pinnedUpstreamRevision: pinned) { _, _ in
      let before = try Data(contentsOf: index)
      guard try fixtureGit(upstream, ["status", "--porcelain", "--untracked-files=no"], optionalLocks: true).isEmpty else {
        throw SwiftSketchError.invalid("The fixture worker found tracked source changes.")
      }
      return before == (try Data(contentsOf: index)) ? acceptable : rejected
    }

    do {
      _ = try await service.infer(input: input)
      Issue.record("A changing Git index must prevent worker replay publication.")
    } catch SwiftSketchError.unavailable(let reason) {
      #expect(reason.contains("runtime changed during inference"))
    }
    let refreshedIndex = try Data(contentsOf: index)
    #expect(refreshedIndex != originalIndex)
    #expect(try Data(contentsOf: source) == originalSource)
    #expect(await service.statistics.cacheHits == 0)
    let recovered = try await service.infer(input: input)
    #expect(recovered.receipt.requestID == acceptable.receipt.requestID)
    #expect(try await service.infer(input: input).receipt == recovered.receipt)
    #expect(try Data(contentsOf: index) == refreshedIndex)
    let counts = await service.statistics
    #expect(counts.starts == 2 && counts.cacheHits == 1)
  }

  @Test("Completion cannot publish a replay after the last waiter cancels before actor cleanup")
  func completionBeforeCleanup() async throws {
    let control = InferenceGate()
    let cleanup = InferenceCleanupGate()
    let service = SwiftSketchInference(beforeCancellationCleanup: { await cleanup.hold() }) { _, _ in
      try await control.run()
    }
    let input = Data([7])
    let waiter = Task { try await service.infer(input: input) }
    try await observe { await control.starts == 1 }
    waiter.cancel()
    try await observe { await cleanup.entered }
    let obsolete = fixture(input)
    await control.finish(.success(obsolete))
    await #expect(throws: CancellationError.self) { try await waiter.value }

    let retry = Task { try await service.infer(input: input) }
    try await observe { await control.starts == 2 }
    let current = fixture(input)
    await control.finish(.success(current))
    #expect(try await retry.value.receipt == current.receipt)
    #expect(await service.statistics.cacheHits == 0)
    await cleanup.release()
  }

  @Test("The last cancelled request stays exclusive until its worker finishes, and late or failed results do not enter replay")
  func cancelledAndFailedRetry() async throws {
    let control = InferenceGate()
    let service = SwiftSketchInference { _, _ in try await control.run() }
    let input = Data([3])
    let cancelled = Task { try await service.infer(input: input) }
    try await observe { await control.starts == 1 }
    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    await #expect(throws: SwiftSketchError.self) { try await service.infer(input: input) }
    await control.finish(.success(fixture(input)))

    func retryAfterReap() async throws -> SwiftSketchInference.Output {
      let clock = ContinuousClock()
      let deadline = clock.now.advanced(by: .seconds(2))
      while true {
        do { return try await service.infer(input: input) }
        catch SwiftSketchError.busy where clock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
      }
    }
    let failed = Task { try await retryAfterReap() }
    try await observe { await control.starts == 2 }
    await control.finish(.failure(SwiftSketchError.invalid("deliberate worker failure")))
    await #expect(throws: SwiftSketchError.self) { try await failed.value }

    let recovered = Task { try await service.infer(input: input) }
    try await observe { await control.starts == 3 }
    let output = fixture(input)
    await control.finish(.success(output))
    #expect(try await recovered.value.receipt == output.receipt)
    #expect(await service.statistics.cacheHits == 0)
  }

  private func observe(_ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while !(await condition()) {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  func fixture(_ bytes: Data, raw: Data? = nil) -> SwiftSketchInference.Output {
    let digest = ExchangeDigest.hash(bytes)
    return .init(raw: raw ?? bytes, receipt: .init(requestID: UUID(), requestedSeed: 42, effectiveSeed: 42,
      modelRevision: "controlled-fixture", adapterRevision: "controlled-fixture", adapterSHA256: digest,
      manifestSHA256: digest, modelAssets: [:], requestedInputSHA256: digest, artistInputSHA256: digest,
      rawCurvesSHA256: .hash(raw ?? bytes), previewSHA256: digest, workerProvenanceSHA256: digest, workerResponseSHA256: digest,
      workerVersions: [:], elapsedSeconds: 1, peakRSSBytes: 0, stageSeconds: [:]))
  }

  func fixtureCurves(_ value: UInt8) throws -> Data {
    let curves = (0..<32).map { n in
      let y = 40.0 + 4 * Double(n)
      let x = 45.0 + Double(value)
      return [[x, y], [x + 40, y], [x + 80, y], [x + 120, y]]
    }
    return try JSONSerialization.data(withJSONObject: ["schema_version": 1, "canvas_width": 224,
      "canvas_height": 224, "coordinate_space": "image-pixels-y-down", "curve_kind": "ordered-open-cubic",
      "refined": curves, "refined_normalized": curves, "diffusion_normalized": curves], options: [.sortedKeys])
  }

  @Test("SwiftSketch proposes the exact prepared crop and the common host admits the resulting Stroke document")
  func registeredArtist() async throws {
    let photo = try await FixedArtistFixture.crop()
    let prepared = try SwiftSketchArtist.inputPNG(for: photo.raster)
    let style = try StrokeStyle(nominalLineWidth: 0.5, penProfileID: PenProfileID())
    let service = SwiftSketchInference { input, _ in
      guard input == prepared else { throw SwiftSketchError.invalid("Unexpected input crop") }
      return try fixture(input, raw: fixtureCurves(3))
    }
    let artist = SwiftSketchArtist.registration(inference: service)
    let attempt = UUID()
    let draft = try await artist.draw(photo: photo, style: style, size: nil, attempt: attempt)
    let program = draft.drawing.program
    #expect(program == draft.artifacts.program)
    #expect(program.strokes.count == 32)
    #expect(program.fieldExtent == photo.field)
    #expect(program.strokes.allSatisfy { $0.style == style })
    #expect(draft.provenance.identity.modelRevision == SwiftSketchInference.modelRevision)
    #expect(draft.provenance.seed == SwiftSketchInference.seed)
    #expect(draft.provenance.budget == .comparison)
    let repeated = try await artist.draw(photo: photo, style: style, size: nil, attempt: attempt)
    #expect(repeated.drawing.program == program)
    #expect(await service.statistics.cacheHits == 1)
    let next = try await artist.draw(photo: photo, style: style, size: nil, attempt: UUID())
    #expect(next.drawing.program == program)
    #expect(await service.statistics.starts == 2)
  }

  @Test("A runtime change invalidates inference replay without changing an admitted drawing")
  func registeredRuntime() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("synthetic-model-runtime-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let module = try fixtureRuntime(at: root)
    let photo = try await FixedArtistFixture.crop()
    let service = SwiftSketchInference(runtime: root) { input, _ in
      guard let value = try Data(contentsOf: module).first else { throw SwiftSketchError.invalid("Empty fixture package") }
      return try fixture(input, raw: fixtureCurves(value))
    }
    let artist = SwiftSketchArtist.registration(inference: service)
    let attempt = UUID(), style = StudioArtists.referenceStyle
    let original = try await artist.draw(photo: photo, style: style, size: nil, attempt: attempt)
    let image = try original.artifacts.referencePNG()
    try Data([4, 5]).write(to: module)
    let replacement = try await artist.draw(photo: photo, style: style, size: nil, attempt: attempt)
    #expect(replacement.drawing.program != original.drawing.program)
    #expect(await service.statistics.starts == 2)
    try FileManager.default.removeItem(at: root)
    await #expect(throws: ArtistInvocationFailure.self) {
      try await artist.draw(photo: photo, style: style, size: nil, attempt: attempt)
    }
    #expect(try ArtistArtwork(drawing: original.drawing).referencePNG() == image)
  }

  private func fixtureRuntime(at root: URL) throws -> URL {
    let manager = FileManager.default
    let module = "venv/lib/fixture-python/site-packages/deep/package/implementation.py"
    let assets = ["diffusion", "diffusion_args", "refinement", "refinement_args", "clip"]
    let files = ["adapter/worker.py", "proof.json", "venv/bin/python", "venv/pyvenv.cfg",
      "upstream/SwiftSketch/model.py", "upstream/.git/index", module] + assets
    for path in files {
      let url = root.appendingPathComponent(path)
      try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data([3]).write(to: url)
    }
    let entries = Dictionary(uniqueKeysWithValues: assets.map { name in
      (name, ["path": root.appendingPathComponent(name).path])
    })
    let data = try JSONSerialization.data(withJSONObject: ["upstream_root": root.appendingPathComponent("upstream").path, "assets": entries])
    try data.write(to: root.appendingPathComponent("manifest.json"))
    try Data((SwiftSketchInference.modelRevision + "\n").utf8).write(to: root.appendingPathComponent("upstream/.git/HEAD"))
    return root.appendingPathComponent(module)
  }

  private func gitFixture(at root: URL) throws -> (upstream: URL, revision: String) {
    _ = try fixtureRuntime(at: root)
    let upstream = root.appendingPathComponent("upstream", isDirectory: true)
    try FileManager.default.removeItem(at: upstream.appendingPathComponent(".git"))
    _ = try fixtureGit(upstream, ["init", "--quiet"])
    _ = try fixtureGit(upstream, ["add", "SwiftSketch/model.py"])
    _ = try fixtureGit(upstream, ["commit", "--quiet", "-m", "Pinned fixture source"])
    return (upstream, try fixtureGit(upstream, ["rev-parse", "HEAD"]))
  }

  private func fixtureGit(_ directory: URL, _ command: [String], optionalLocks: Bool = false) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = (optionalLocks ? [] : ["--no-optional-locks"]) + ["-C", directory.path, "-c", "user.name=Runtime Fixture",
      "-c", "user.email=runtime@example.invalid", "-c", "core.filemode=true", "-c", "commit.gpgsign=false"] + command
    process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let bytes = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let result = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard process.terminationStatus == 0 else { throw SwiftSketchError.invalid("Fixture Git failed: \(result)") }
    return result
  }
}

private actor InferenceCleanupGate {
  private(set) var entered = false
  private var continuation: CheckedContinuation<Void, Never>?

  func hold() async {
    entered = true
    await withCheckedContinuation { continuation = $0 }
  }

  func release() {
    continuation?.resume()
    continuation = nil
  }
}

private actor InferenceGate {
  private(set) var starts = 0
  private var pending: CheckedContinuation<SwiftSketchInference.Output, any Error>?

  func run() async throws -> SwiftSketchInference.Output {
    starts += 1
    return try await withCheckedThrowingContinuation { pending = $0 }
  }

  func finish(_ result: Result<SwiftSketchInference.Output, any Error>) {
    pending?.resume(with: result)
    pending = nil
  }
}
