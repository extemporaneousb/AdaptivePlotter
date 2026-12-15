import Darwin
import Foundation
import PortraitCore

/// The production Model study owns one process slot and one bounded replay.
/// Independent waiters can cancel without interrupting a still-requested result.
package actor SwiftSketchInference {
  package static let shared = SwiftSketchInference(runtime: runtimeRoot,
    run: { try await runPinnedWorker($0, temporaryParent: $1) })
  package static let seed: UInt64 = 42
  package static let modelRevision = "6f9fa8654711b9a5d3022b08a59835f0dda08f40"
  private static let adapterRevision = "swiftsketch-cpu-adapter-v2-pinned-failure-context"
  private static let pinnedAssets: Set<String> = ["diffusion", "diffusion_args", "refinement", "refinement_args", "clip"]

  package struct Receipt: Codable, Equatable, Sendable {
    package let requestID: UUID
    package let requestedSeed: UInt64
    package let effectiveSeed: UInt64
    package let modelRevision: String
    package let adapterRevision: String
    package let adapterSHA256: ExchangeDigest
    package let manifestSHA256: ExchangeDigest
    package let modelAssets: [String: ExchangeDigest]
    package let requestedInputSHA256: ExchangeDigest
    package let artistInputSHA256: ExchangeDigest
    package let rawCurvesSHA256: ExchangeDigest
    package let previewSHA256: ExchangeDigest
    package let workerProvenanceSHA256: ExchangeDigest
    package let workerResponseSHA256: ExchangeDigest
    package let workerVersions: [String: String]
    package let elapsedSeconds: Double
    package let peakRSSBytes: UInt64
    package let stageSeconds: [String: Double]
    package fileprivate(set) var runtimeIdentity: ExchangeDigest? = nil
  }

  package struct Output: Sendable {
    let raw: Data
    let receipt: Receipt
  }

  package struct Statistics: Equatable, Sendable {
    package fileprivate(set) var starts = 0
    package fileprivate(set) var cacheHits = 0
    package fileprivate(set) var joins = 0
    package fileprivate(set) var cancellations = 0
    package fileprivate(set) var runtimeChecks = 0
    package fileprivate(set) var runtimeCheckTime: Duration = .zero
    package fileprivate(set) var mainThreadRuntimeChecks = 0
  }

  private struct Key: Equatable {
    let input: ExchangeDigest
    let freshAttempt: UUID?
    let runtime: ExchangeDigest?
  }

  private struct Waiter {
    let claim: ArtistWorkClaim
    let continuation: CheckedContinuation<Output, any Error>
  }

  private struct Active {
    let key: Key
    let task: Task<Void, Never>
    var waiters: [UUID: Waiter]
  }

  typealias Runner = @Sendable (Data, URL?) async throws -> Output
  private let run: Runner
  private let runtime: URL?
  private let pinnedUpstreamRevision: String
  private let beforeCancellationCleanup: (@Sendable () async -> Void)?
  private var active: Active?
  private var replay: (key: Key, output: Output)?
  private(set) var statistics = Statistics()

  init(runtime: URL? = nil, pinnedUpstreamRevision: String = modelRevision,
    beforeCancellationCleanup: (@Sendable () async -> Void)? = nil,
    run: @escaping Runner) {
    self.runtime = runtime
    self.pinnedUpstreamRevision = pinnedUpstreamRevision
    self.beforeCancellationCleanup = beforeCancellationCleanup
    self.run = run
  }

  package func runtimeIdentity() throws -> ExchangeDigest? {
    guard let runtime else { return nil }
    let start = ContinuousClock.now
    statistics.runtimeChecks += 1
    if Thread.isMainThread { statistics.mainThreadRuntimeChecks += 1 }
    defer { statistics.runtimeCheckTime += start.duration(to: .now) }
    return try Self.runtimeFingerprint(root: runtime, pinnedUpstreamRevision: pinnedUpstreamRevision)
  }

  func infer(input: Data, freshAttempt: UUID? = nil, temporaryParent: URL? = nil) async throws -> Output {
    try Task.checkCancellation()
    let digest = ExchangeDigest.hash(input)
    let key: Key
    if let active, active.key.input == digest, active.key.freshAttempt == freshAttempt {
      // The in-flight invocation checks the installation again before any
      // waiter can claim its result. Each join shares that terminal check.
      key = active.key
    } else {
      key = Key(input: digest, freshAttempt: freshAttempt, runtime: try runtimeIdentity())
      try Task.checkCancellation()
      if let replay, replay.key == key {
        statistics.cacheHits += 1
        return replay.output
      }
    }
    let waiter = UUID()
    let claim = ArtistWorkClaim()
    let output: Output = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        guard !claim.isCancelled else {
          continuation.resume(throwing: CancellationError())
          return
        }
        if let active {
          guard active.key == key, active.waiters.count < 16,
            active.waiters.values.contains(where: { !$0.claim.isCancelled }) else {
            continuation.resume(throwing: SwiftSketchError.busy)
            return
          }
          statistics.joins += 1
          self.active?.waiters[waiter] = Waiter(claim: claim, continuation: continuation)
        } else {
          statistics.starts += 1
          let task = Task { [run] in
            let result: Result<Output, any Error>
            do {
              let generated = try await run(input, temporaryParent)
              try Task.checkCancellation()
              guard try runtimeIdentity() == key.runtime else {
                throw SwiftSketchError.unavailable("The installed SwiftSketch runtime changed during inference. Retry the model study.")
              }
              var receipt = generated.receipt
              receipt.runtimeIdentity = key.runtime
              result = .success(Output(raw: generated.raw, receipt: receipt))
            }
            catch { result = .failure(error) }
            finish(result, key: key)
          }
          active = Active(key: key, task: task,
            waiters: [waiter: Waiter(claim: claim, continuation: continuation)])
        }
      }
    } onCancel: {
      claim.cancel()
      Task {
        await beforeCancellationCleanup?()
        await self.cancel(waiter)
      }
    }
    try Task.checkCancellation()
    return output
  }

  private func cancel(_ waiter: UUID) {
    guard let cancelled = active?.waiters.removeValue(forKey: waiter) else { return }
    statistics.cancellations += 1
    if active?.waiters.values.allSatisfy({ $0.claim.isCancelled }) == true { active?.task.cancel() }
    cancelled.continuation.resume(throwing: CancellationError())
  }

  private func finish(_ result: Result<Output, any Error>, key: Key) {
    guard let active else { return }
    self.active = nil
    var claimed = [CheckedContinuation<Output, any Error>]()
    for waiter in active.waiters.values {
      if waiter.claim.completeIfWaiting() {
        claimed.append(waiter.continuation)
      } else {
        statistics.cancellations += 1
        waiter.continuation.resume(throwing: CancellationError())
      }
    }
    if !claimed.isEmpty, case .success(let output) = result {
      replay = (Key(input: key.input, freshAttempt: nil, runtime: key.runtime), output)
    }
    for continuation in claimed { continuation.resume(with: result) }
  }

  private static func runPinnedWorker(_ input: Data, temporaryParent: URL?) async throws -> Output {
    try Task.checkCancellation()
    let manager = FileManager.default
    let runtime = runtimeRoot
    let temporary = (temporaryParent ?? manager.temporaryDirectory)
      .appendingPathComponent("population-swiftsketch-\(UUID().uuidString)", isDirectory: true)
    try manager.createDirectory(at: temporary, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: temporary) }
    let configuration = SwiftSketchWorkerConfiguration(
      pythonExecutable: runtime.appendingPathComponent("venv/bin/python"),
      workerScript: runtime.appendingPathComponent("adapter/worker.py"),
      modelManifest: runtime.appendingPathComponent("manifest.json"),
      proofReceipt: runtime.appendingPathComponent("proof.json"), attemptRoot: temporary)
    let request = SwiftSketchRequest(inputPNG: input, seed: Int(seed))
    let result: SwiftSketchWorkerResult
    do {
      result = try await SwiftSketchClient(configuration: configuration).generate(request: request)
    } catch SwiftSketchError.unavailable(let reason) {
      throw SwiftSketchError.unavailable("Model studies require the proven local SwiftSketch CPU runtime at \(runtime.path). \(reason) Install or repair that runtime and its matching proof receipt, or choose a native study.")
    }
    try Task.checkCancellation()
    if result.status == .cancelled { throw CancellationError() }
    guard result.status == .succeeded, let raw = result.rawOutputJSON,
      let inputPNG = result.artistInputPNG, let preview = result.previewPNG, let provenance = result.provenanceJSON else {
      throw SwiftSketchError.unavailable("Local SwiftSketch inference \(result.status.rawValue): \(result.reason ?? "no complete model output"). Check the pinned CPU runtime or choose a native study.")
    }
    let facts = try JSONDecoder().decode(WorkerFacts.self, from: provenance)
    let inputDigest = ExchangeDigest.hash(input)
    guard facts.status == "succeeded", facts.phase == "complete", facts.requestValidation == "verified",
      facts.request.requestID == request.requestID, facts.request.seed == seed,
      facts.request.inputSHA256 == inputDigest, facts.adapterRevision == adapterRevision,
      facts.upstreamCommit == modelRevision, facts.upstreamHead == modelRevision,
      facts.upstreamSourceObservation == "verified-pinned-tracked-source",
      Set(facts.modelAssets.keys) == pinnedAssets,
      facts.modelAssets.values.allSatisfy({ $0.observation == "verified" && $0.observedSHA256 == $0.expectedSHA256 }),
      facts.elapsedSeconds.isFinite, facts.elapsedSeconds > 0,
      facts.effectiveSettings.stageTimings.values.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
      throw SwiftSketchError.invalid("SwiftSketch success provenance does not match the pinned request.")
    }
    let receipt = Receipt(requestID: request.requestID, requestedSeed: facts.request.seed, effectiveSeed: seed,
      modelRevision: facts.upstreamCommit, adapterRevision: facts.adapterRevision, adapterSHA256: facts.adapterSHA256,
      manifestSHA256: ExchangeDigest.hash(try boundedRecord(configuration.modelManifest)),
      modelAssets: facts.modelAssets.mapValues(\.observedSHA256), requestedInputSHA256: inputDigest,
      artistInputSHA256: .hash(inputPNG), rawCurvesSHA256: .hash(raw), previewSHA256: .hash(preview),
      workerProvenanceSHA256: .hash(provenance), workerResponseSHA256: .hash(result.responseJSON),
      workerVersions: facts.effectiveSettings.versions, elapsedSeconds: facts.elapsedSeconds,
      peakRSSBytes: facts.peakRSSBytes, stageSeconds: facts.effectiveSettings.stageTimings)
    return Output(raw: raw, receipt: receipt)
  }

  private static var runtimeRoot: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/PortraitStudio/SwiftSketchRuntime", isDirectory: true)
  }

  /// Cheap replay admission for the local installation. The worker still
  /// validates exact model bytes and imports on every fresh process start.
  private static func runtimeFingerprint(root: URL, pinnedUpstreamRevision: String) throws -> ExchangeDigest {
    let manifest = try boundedRecord(root.appendingPathComponent("manifest.json"))
    guard let paths = try? JSONDecoder().decode(RuntimePaths.self, from: manifest),
      paths.upstreamRoot.hasPrefix("/") else {
      throw SwiftSketchError.invalid("The local SwiftSketch manifest does not describe the pinned model.")
    }
    let assets = try pinnedAssets.map { key in
      guard let asset = paths.assets[key], asset.path.hasPrefix("/") else {
        throw SwiftSketchError.invalid("The local SwiftSketch manifest is missing the pinned \(key) asset.")
      }
      return asset.path
    }
    let source = URL(fileURLWithPath: paths.upstreamRoot, isDirectory: true)
    let library = root.appendingPathComponent("venv/lib", isDirectory: true)
    let adapter = root.appendingPathComponent("adapter/worker.py")
    let proof = root.appendingPathComponent("proof.json")
    let frozenRecords = try [manifest, boundedRecord(adapter, maximum: 256 * 1024), boundedRecord(proof)]
      + gitAdmissionRecords(source: source, pinnedRevision: pinnedUpstreamRevision)
    let installed = [adapter.path, proof.path, root.appendingPathComponent("venv/bin/python").path,
      root.appendingPathComponent("venv/pyvenv.cfg").path, source.path, library.path]
    var inventory = try (installed + assets).map(runtimeFileStamp)
    try inventoryRuntimeTree(source, limit: 512, into: &inventory)
    try inventoryRuntimeTree(library, limit: 32_768, into: &inventory)
    try Task.checkCancellation()

    // NUL separates file names and numeric metadata. POSIX paths cannot contain it.
    let header = frozenRecords.map { ExchangeDigest.hash($0).description }.joined(separator: "\n")
    return .hash(Data((header + "\n" + inventory.sorted().joined(separator: "\0\0")).utf8))
  }

  /// Bind the worktree's effective HEAD and index to the same installation
  /// the worker proved clean. The worker owns interpretation of any changed
  /// index. Reading metadata here needs no Git process or optional lock.
  private static func gitAdmissionRecords(source: URL, pinnedRevision: String) throws -> [Data] {
    let marker = source.appendingPathComponent(".git")
    let git: URL
    if try marker.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
      git = URL(fileURLWithPath: marker.path, isDirectory: true)
    } else {
      let declaration = try gitText(boundedRecord(marker))
      guard declaration.hasPrefix("gitdir: "), declaration.count > 8 else { throw invalidGitMetadata }
      git = URL(fileURLWithPath: String(declaration.dropFirst(8)), isDirectory: true,
        relativeTo: source).standardizedFileURL
    }
    let commonDeclaration = try optionalGitRecord(git.appendingPathComponent("commondir"))
    let common: URL
    if let commonDeclaration {
      common = URL(fileURLWithPath: try gitText(commonDeclaration), isDirectory: true,
        relativeTo: git).standardizedFileURL
    } else {
      common = git
    }

    let head = try boundedRecord(git.appendingPathComponent("HEAD"))
    var revision = try gitText(head)
    var records = [head]
    if let commonDeclaration { records.append(commonDeclaration) }
    for _ in 0..<4 where revision.hasPrefix("ref: ") {
      let ref = String(revision.dropFirst(5))
      guard ref.hasPrefix("refs/"), ref.split(separator: "/", omittingEmptySubsequences: false)
        .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw invalidGitMetadata }
      if let loose = try optionalGitRecord(git.appendingPathComponent(ref))
        ?? optionalGitRecord(common.appendingPathComponent(ref)) {
        records.append(loose)
        revision = try gitText(loose)
      } else {
        let packed = try boundedRecord(common.appendingPathComponent("packed-refs"), maximum: 1024 * 1024)
        guard let line = String(decoding: packed, as: UTF8.self).split(separator: "\n")
          .first(where: { $0.dropFirst(41) == ref && $0.dropFirst(40).first == " " }) else {
          throw invalidGitMetadata
        }
        revision = String(line.prefix(40))
      }
    }
    guard revision == pinnedRevision else {
      throw SwiftSketchError.unavailable("The local SwiftSketch source is outside its pinned Git revision.")
    }
    records.append(Data(revision.utf8))
    records.append(try boundedRecord(git.appendingPathComponent("index"), maximum: 2 * 1024 * 1024))
    for file in [common.appendingPathComponent("config"), git.appendingPathComponent("config.worktree"),
      common.appendingPathComponent("info/attributes"), git.appendingPathComponent("info/sparse-checkout")] {
      if let record = try optionalGitRecord(file) { records.append(Data(file.lastPathComponent.utf8)); records.append(record) }
    }
    return records
  }

  private static var invalidGitMetadata: SwiftSketchError {
    .unavailable("The local SwiftSketch Git checkout metadata is unavailable or invalid.")
  }

  private static func gitText(_ bytes: Data) throws -> String {
    guard let value = String(data: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !value.isEmpty, value.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }) else { throw invalidGitMetadata }
    return value
  }

  private static func optionalGitRecord(_ url: URL) throws -> Data? {
    var info = stat()
    if lstat(url.path, &info) != 0, errno == ENOENT { return nil }
    return try boundedRecord(url)
  }

  private static func inventoryRuntimeTree(_ root: URL, limit: Int, into inventory: inout [String]) throws {
    var traversalFailed = false
    guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
      errorHandler: { _, _ in traversalFailed = true; return false }) else {
      throw SwiftSketchError.unavailable("A SwiftSketch runtime directory is unavailable: \(root.lastPathComponent).")
    }
    var visited = 0
    var inventoryBytes = 0
    for case let url as URL in entries {
      visited += 1
      guard visited <= limit else { throw SwiftSketchError.invalid("The local SwiftSketch runtime inventory exceeds its entry bound.") }
      if visited.isMultiple(of: 128) { try Task.checkCancellation() }
      // Generated Python cache entries do not belong to the installation.
      if url.lastPathComponent == "__pycache__" || url.lastPathComponent == ".git" {
        entries.skipDescendants()
        continue
      }
      let stamp = try runtimeFileStamp(url.path)
      inventoryBytes += stamp.utf8.count
      guard inventoryBytes <= 16 * 1024 * 1024 else {
        throw SwiftSketchError.invalid("The local SwiftSketch runtime inventory exceeds its byte bound.")
      }
      inventory.append(stamp)
    }
    guard !traversalFailed else {
      throw SwiftSketchError.unavailable("A SwiftSketch runtime directory could not be fully inspected: \(root.lastPathComponent).")
    }
  }

  private static func runtimeFileStamp(_ path: String) throws -> String {
    var info = stat()
    guard lstat(path, &info) == 0 else { throw missingDependency(path) }
    let link = fileMetadata(info)
    guard info.st_mode & S_IFMT == S_IFLNK else { return path + "\0" + link }
    guard stat(path, &info) == 0 else { throw missingDependency(path) }
    guard info.st_mode & S_IFMT != S_IFDIR else {
      throw SwiftSketchError.unavailable("SwiftSketch replay cannot inventory a linked runtime directory: \(URL(fileURLWithPath: path).lastPathComponent).")
    }
    return path + "\0" + link + "\0" + fileMetadata(info)
  }

  private static func fileMetadata(_ info: stat) -> String {
    let identity = "\(info.st_dev):\(info.st_ino):\(info.st_mode)"
    // The child inventory owns directory contents. Inference can create its
    // ignored bytecode directory without invalidating the surrounding package.
    if info.st_mode & S_IFMT == S_IFDIR { return identity }
    return identity + ":\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
  }

  private static func missingDependency(_ path: String) -> SwiftSketchError {
    .unavailable("A local SwiftSketch dependency is missing: \(URL(fileURLWithPath: path).lastPathComponent).")
  }

  private static func boundedRecord(_ url: URL, maximum: Int = 64 * 1024) throws -> Data {
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
      values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize,
      (1...maximum).contains(size), let handle = try? FileHandle(forReadingFrom: url) else {
      throw missingDependency(url.path)
    }
    defer { try? handle.close() }
    guard let bytes = try handle.read(upToCount: maximum + 1), !bytes.isEmpty, bytes.count <= maximum else {
      throw SwiftSketchError.invalid("The local SwiftSketch model record exceeds its bound.")
    }
    return bytes
  }

  private struct RuntimePaths: Decodable {
    let upstreamRoot: String
    let assets: [String: Asset]
    struct Asset: Decodable { let path: String }
    enum CodingKeys: String, CodingKey { case upstreamRoot = "upstream_root", assets }
  }

  private struct WorkerFacts: Decodable {
    let status, phase, requestValidation, adapterRevision, upstreamCommit, upstreamHead, upstreamSourceObservation: String
    let request: Request
    let adapterSHA256: ExchangeDigest
    let modelAssets: [String: Asset]
    let effectiveSettings: Settings
    let elapsedSeconds: Double
    let peakRSSBytes: UInt64

    enum CodingKeys: String, CodingKey {
      case status, phase, request, requestValidation = "request_validation"
      case adapterRevision = "adapter_revision", adapterSHA256 = "adapter_sha256"
      case upstreamCommit = "upstream_commit", upstreamHead = "upstream_head"
      case upstreamSourceObservation = "upstream_source_observation", modelAssets = "model_assets"
      case effectiveSettings = "effective_settings", elapsedSeconds = "elapsed_seconds", peakRSSBytes = "peak_rss_bytes"
    }

    struct Request: Decodable {
      let requestID: UUID
      let seed: UInt64
      let inputSHA256: ExchangeDigest
      enum CodingKeys: String, CodingKey {
        case requestID = "request_id", seed, inputSHA256 = "input_sha256"
      }
    }

    struct Asset: Decodable {
      let expectedSHA256, observedSHA256: ExchangeDigest
      let observation: String
      enum CodingKeys: String, CodingKey {
        case expectedSHA256 = "expected_sha256", observedSHA256 = "observed_sha256", observation
      }
    }

    struct Settings: Decodable {
      let versions: [String: String]
      let stageTimings: [String: Double]
      enum CodingKeys: String, CodingKey { case versions, stageTimings = "stage_timings" }
    }
  }
}
