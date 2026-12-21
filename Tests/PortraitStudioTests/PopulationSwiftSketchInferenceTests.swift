import DrawingLibrary
import Foundation
import PortraitCore
@testable import PortraitArtists
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("SwiftSketch model-study process ownership")
struct PopulationSwiftSketchInferenceTests {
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

  private func fixture(_ bytes: Data, raw: Data? = nil) -> SwiftSketchInference.Output {
    let digest = ExchangeDigest.hash(bytes)
    return .init(raw: raw ?? bytes, receipt: .init(requestID: UUID(), requestedSeed: 42, effectiveSeed: 42,
      modelRevision: "controlled-fixture", adapterRevision: "controlled-fixture", adapterSHA256: digest,
      manifestSHA256: digest, modelAssets: [:], requestedInputSHA256: digest, artistInputSHA256: digest,
      rawCurvesSHA256: .hash(raw ?? bytes), previewSHA256: digest, workerProvenanceSHA256: digest, workerResponseSHA256: digest,
      workerVersions: [:], elapsedSeconds: 1, peakRSSBytes: 0, stageSeconds: [:]))
  }

  private func fixtureCurves(_ value: UInt8) throws -> Data {
    let curves = (0..<32).map { n in
      let y = 40.0 + 4 * Double(n)
      let x = 45.0 + Double(value)
      return [[x, y], [x + 40, y], [x + 80, y], [x + 120, y]]
    }
    return try JSONSerialization.data(withJSONObject: ["schema_version": 1, "canvas_width": 224,
      "canvas_height": 224, "coordinate_space": "image-pixels-y-down", "curve_kind": "ordered-open-cubic",
      "refined": curves, "refined_normalized": curves, "diffusion_normalized": curves], options: [.sortedKeys])
  }

  @MainActor
  @Test("SwiftSketch stays with its original crop through artist changes, photo navigation and review")
  func backgroundPreview() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let runtime = root.appendingPathComponent("runtime")
    _ = try fixtureRuntime(at: runtime)
    let control = InferenceCleanupGate()
    let service = SwiftSketchInference(runtime: runtime) { input, _ in
      await control.hold()
      return try fixture(input, raw: fixtureCurves(3))
    }
    let model = PortraitAuthoringModel(directory: root.appendingPathComponent("studio"))
    await model.open()
    // The cropped single-rectangle fixture has too few Flow marks for a
    // second artist. Use a multilevel image with interior edges in this crop.
    await model.addPhoto(data: try PopulationAuditionTests.source(), title: "Original")
    let photo = try #require(model.currentPhotoRef)
    let workspace = model.population
    let crop = PortraitAnalysisOptions(cropToFace: false, removeBackground: false,
      manualRegion: .init(x: 0.1, y: 0.1, width: 0.8, height: 0.8))
    workspace.options = crop
    model.startSwiftSketch(inference: service)
    let run = try #require(model.currentSwiftSketch)
    let task = try #require(workspace.swiftSketchTask)
    let deadline = ContinuousClock.now.advanced(by: .seconds(60))
    while !(await control.entered), workspace.swiftSketchTask != nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(await control.entered)
    model.startSwiftSketch(inference: service)
    #expect(!model.isBusy && model.currentSwiftSketch?.id == run.id)
    _ = try await model.previewArtist(.flow)
    workspace.options.manualRegion = nil
    #expect(model.currentSwiftSketch == nil)
    await model.addPhoto(data: FlowAuthoringFixture.image(4), title: "Other")
    let other = try #require(model.currentPhotoRef)
    #expect(other != photo && model.currentSwiftSketch == nil)
    model.startSwiftSketch(inference: service)
    await control.release()
    await task.value
    #expect(await service.statistics.starts == 1)
    #expect(await service.statistics.cancellations == 0)
    #expect(model.currentPhotoRef == other && workspace.selectedID == nil && workspace.rounds.isEmpty)
    let sheet = try #require(workspace.swiftSketch?.sheet)
    let picked = try #require(sheet.record.search.members.first)
    #expect(await !model.useArtist(sheet, selection: picked.id))
    #expect(await model.returnToSwiftSketch(run.id, isStillCurrent: { false }) == nil)
    #expect(model.currentPhotoRef == other)
    #expect(await model.returnToSwiftSketch(run.id, isStillCurrent: { true }) == photo)
    #expect(workspace.options == crop && workspace.revealSwiftSketch == run.id)
    #expect(model.currentSwiftSketch?.sheet?.record.summary.id == run.id)
    #expect(workspace.rounds.isEmpty && workspace.selectedID == nil)
    try #require(await model.useArtist(sheet, selection: picked.id))
    #expect(workspace.selectedID == run.id && workspace.swiftSketch == nil)
    #expect(workspace.members == sheet.record.search.members)
    #expect(try await model.drawingLibrary?.drawings(in: .photo(photo)).entries.isEmpty == true)
    #expect(await model.shutdown())
  }

  @MainActor
  @Test("SwiftSketch cancellation and shutdown drain the local worker and discard late results", arguments: [false, true])
  func cancelPreview(quit: Bool) async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let runtime = root.appendingPathComponent("runtime")
    _ = try fixtureRuntime(at: runtime)
    let control = InferenceCleanupGate()
    let service = SwiftSketchInference(runtime: runtime) { input, _ in
      await control.hold()
      return try fixture(input, raw: fixtureCurves(3))
    }
    let model = PortraitAuthoringModel(directory: root.appendingPathComponent("studio"))
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Original")
    model.startSwiftSketch(inference: service)
    let task = try #require(model.population.swiftSketchTask)
    let deadline = ContinuousClock.now.advanced(by: .seconds(60))
    while !(await control.entered), model.population.swiftSketchTask != nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(await control.entered)
    let shutdown = Task {
      if quit { return await model.shutdown() }
      model.population.discardSwiftSketch()
      return true
    }
    while await service.statistics.cancellations == 0 && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(model.population.swiftSketch == nil && model.population.swiftSketchTask != nil)
    await control.release()
    await task.value
    #expect(await shutdown.value)
    #expect(await service.statistics.cancellations == 1)
    #expect(model.population.swiftSketch == nil && model.population.swiftSketchTask == nil)
    #expect(model.population.rounds.isEmpty)
    if !quit { #expect(await model.shutdown()) }
  }

  @Test("Exact and closest Model banks reject changed runtime, while frozen births and review survive its removal")
  func modelBankRuntime() async throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("synthetic-model-runtime-\(UUID())", isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: root) }
    let runtime = root.appendingPathComponent("runtime", isDirectory: true)
    let module = try fixtureRuntime(at: runtime)
    let inference = SwiftSketchInference(runtime: runtime) { input, _ in
      guard let value = try Data(contentsOf: module).first else { throw SwiftSketchError.invalid("Empty fixture package") }
      let raw = try fixtureCurves(value)
      return fixture(input, raw: raw)
    }
    let source = FlowAuthoringFixture.image(3)
    let photo = try PortraitDrawingImages.photo(data: source, issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: Date())
    let store = StudioPopulationStore(library: DrawingLibrary(directoryURL: root.appendingPathComponent("studio")))
    try await store.library.commitRecords([], closure: .init(photo: photo))
    let renderer = PortraitAuthoringRenderer()
    let options = PortraitAnalysisOptions(cropToFace: false, removeBackground: false)
    func study(parent: PopulationRecord? = nil, seed: UInt64 = 132) async throws -> PopulationRecord {
      try await renderer.population(photo: photo.reference, data: source, options: options, study: .models, rounds: 0,
        parent: parent, store: store, seed: seed, width: 0.4, inference: inference).record
    }

    let original = try await study()
    let hit = try await study()
    #expect(hit.poolDigest == original.poolDigest)
    #expect(await inference.statistics.starts == 1)

    // Edit the same-size nested file without changing its inode or parent entry.
    let write = try FileHandle(forWritingTo: module)
    try write.write(contentsOf: Data([7]))
    try write.close()
    let mutated = try await study()
    #expect(mutated.poolDigest != original.poolDigest)
    #expect(mutated.pool.swiftSketchReceipt?.runtimeIdentity != original.pool.swiftSketchReceipt?.runtimeIdentity)
    #expect(mutated.pool.bank.layers[.swiftSketch] != original.pool.bank.layers[.swiftSketch])
    #expect(mutated.pool.bank.layers[.flow] == original.pool.bank.layers[.flow])
    let extended = try await PortraitLinePool.prepare(raster: original.pool.raster, width: 0.4, study: .models,
      extending: original.pool, source: source, inference: inference)
    #expect(extended.swiftSketchReceipt == mutated.pool.swiftSketchReceipt)
    #expect(await inference.statistics.starts == 2)

    await renderer.exerciseClosestModelBank()
    try Data([9]).write(to: module, options: .atomic)
    let replaced = try await study()
    #expect(replaced.pool.swiftSketchReceipt?.runtimeIdentity != mutated.pool.swiftSketchReceipt?.runtimeIdentity)
    #expect(replaced.pool.bank.layers[.swiftSketch] != mutated.pool.bank.layers[.swiftSketch])
    #expect(await inference.statistics.starts == 3)

    try manager.removeItem(at: module)
    await #expect(throws: (any Error).self) { try await study() }
    #expect(await inference.statistics.starts == 4)
    try manager.removeItem(at: runtime.appendingPathComponent("proof.json"))
    await #expect(throws: SwiftSketchError.self) { try await study() }
    let restored = try await renderer.restore(original.summary, store: store).record
    #expect(restored.poolDigest == original.poolDigest)
    #expect(restored.search.members == original.search.members)
    let child = try await study(parent: restored, seed: 301)
    #expect(child.poolDigest == original.poolDigest)
    #expect(child.pool.swiftSketchReceipt == original.pool.swiftSketchReceipt)
    let modelMember = try #require(child.search.population.first { child.index.usesSwiftSketch($0) })
    let inherited = try #require(JSONSerialization.jsonObject(with: child.provenance(modelMember)) as? [String: Any])
    #expect(inherited["swiftSketchEvidence"] as? String == "inheritedFromBank")

    let encoder = DrawingArtifactCoding.encoder()
    var old = try #require(JSONSerialization.jsonObject(with: encoder.encode(original.pool)) as? [String: Any])
    old.removeValue(forKey: "swiftSketchReceipt")
    let legacy = try JSONDecoder().decode(PortraitLinePool.self, from: JSONSerialization.data(withJSONObject: old))
    let oldAsset = try StudioPopulationStore.populationAsset(legacy)
    let oldSummary = PopulationSummary(id: UUID(), photo: photo.reference, title: "Legacy Model study",
      previous: nil, createdAt: Date(), options: options, memberCount: original.search.members.count,
      createdCount: original.search.population.count)
    let oldRecord = PopulationRecord(summary: oldSummary, pool: legacy, index: try legacy.indexed(),
      poolDigest: oldAsset.descriptor.asset.object, search: original.search, decisionIDs: [],
      review: PopulationReview(round: oldSummary.id, search: original.search, previous: nil))
    try await store.publishPopulation(oldRecord, newPool: oldAsset)
    let archived = try await renderer.restore(oldSummary, store: store).record
    let archivedChild = try await study(parent: archived, seed: 809)
    let archivedMember = try #require(archivedChild.search.population.first { archivedChild.index.usesSwiftSketch($0) })
    let unknown = try #require(JSONSerialization.jsonObject(with: archivedChild.provenance(archivedMember)) as? [String: Any])
    #expect(unknown["swiftSketchEvidence"] as? String == "unknown")
    #expect(unknown["swiftSketch"] == nil)
    #expect(await inference.statistics.starts == 4)
    await store.library.closeLibrary()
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

private extension PortraitAuthoringRenderer {
  func exerciseClosestModelBank() {
    let sources = PopulationMarkSource.sources(for: .models)
    guard let entry = populationCache?.entries.removeValue(forKey: sources) else { return }
    // Model studies currently has one source-set key. Preserve its bank under
    // a neighbouring key to exercise the closest-bank admission route.
    populationCache?.entries[sources.filter { $0 != .broadFlow }] = entry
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
