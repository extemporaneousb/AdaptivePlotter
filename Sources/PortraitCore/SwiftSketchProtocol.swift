import Drawing
import Foundation

public enum SwiftSketchPreprocessing: String, Codable, CaseIterable, Hashable, Sendable {
  case unchanged, gamma08, contrast115
}

public struct SwiftSketchRequest: Sendable {
  public let requestID: UUID
  /// Caller-frozen square crop/pad, orientation and fixed mask, before the paired sRGB LUT.
  public let inputPNG: Data
  public let preprocessing: SwiftSketchPreprocessing
  public let seed: Int
  public init(requestID: UUID = UUID(), inputPNG: Data,
    preprocessing: SwiftSketchPreprocessing = .unchanged, seed: Int = 42) {
    self.requestID = requestID; self.inputPNG = inputPNG
    self.preprocessing = preprocessing; self.seed = seed
  }
}

public enum SwiftSketchWorkerStatus: String, Codable, Sendable {
  case succeeded, failed, unavailable, cancelled, timedOut
}

public struct SwiftSketchWorkerResult: Sendable {
  public let requestID: UUID
  public let status: SwiftSketchWorkerStatus
  public let reason: String?
  public let rawOutputJSON: Data?
  public let artistInputPNG: Data?
  public let previewPNG: Data?
  public let provenanceJSON: Data?
  public let responseJSON: Data
  public let attemptDirectory: URL
  public init(requestID: UUID, status: SwiftSketchWorkerStatus, reason: String?,
    rawOutputJSON: Data?, artistInputPNG: Data?, previewPNG: Data?, provenanceJSON: Data?,
    responseJSON: Data, attemptDirectory: URL) {
    self.requestID = requestID; self.status = status; self.reason = reason
    self.rawOutputJSON = rawOutputJSON; self.artistInputPNG = artistInputPNG
    self.previewPNG = previewPNG; self.provenanceJSON = provenanceJSON
    self.responseJSON = responseJSON; self.attemptDirectory = attemptDirectory
  }
}

public struct SwiftSketchWorkerConfiguration: Sendable {
  public let pythonExecutable: URL
  public let workerScript: URL
  public let modelManifest: URL
  public let proofReceipt: URL
  public let attemptRoot: URL
  public let timeoutSeconds: Double
  public let maximumRSSBytes: UInt64
  public init(pythonExecutable: URL, workerScript: URL, modelManifest: URL,
    proofReceipt: URL, attemptRoot: URL, timeoutSeconds: Double = 600,
    maximumRSSBytes: UInt64 = 6 * 1024 * 1024 * 1024) {
    self.pythonExecutable = pythonExecutable; self.workerScript = workerScript
    self.modelManifest = modelManifest; self.proofReceipt = proofReceipt
    self.attemptRoot = attemptRoot; self.timeoutSeconds = timeoutSeconds
    self.maximumRSSBytes = maximumRSSBytes
  }
}

public struct SwiftSketchAvailability: Sendable, Equatable {
  public let available: Bool
  public let reason: String
  public init(available: Bool, reason: String) { self.available = available; self.reason = reason }
}

public enum SwiftSketchError: Error, LocalizedError, Sendable {
  case invalid(String), unavailable(String), busy
  public var errorDescription: String? {
    switch self {
    case .invalid(let reason), .unavailable(let reason): reason
    case .busy: "SwiftSketch already has one active request."
    }
  }
}

/// The exact byte pins from one admitted SwiftSketch invocation.
package struct SwiftSketchInferenceReceipt: Codable, Equatable, Sendable {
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
  package var runtimeIdentity: ExchangeDigest? = nil

  package init(requestID: UUID, requestedSeed: UInt64, effectiveSeed: UInt64,
    modelRevision: String, adapterRevision: String, adapterSHA256: ExchangeDigest,
    manifestSHA256: ExchangeDigest, modelAssets: [String: ExchangeDigest], requestedInputSHA256: ExchangeDigest,
    artistInputSHA256: ExchangeDigest, rawCurvesSHA256: ExchangeDigest, previewSHA256: ExchangeDigest,
    workerProvenanceSHA256: ExchangeDigest, workerResponseSHA256: ExchangeDigest, workerVersions: [String: String],
    elapsedSeconds: Double, peakRSSBytes: UInt64, stageSeconds: [String: Double]) {
    self.requestID = requestID; self.requestedSeed = requestedSeed; self.effectiveSeed = effectiveSeed
    self.modelRevision = modelRevision; self.adapterRevision = adapterRevision; self.adapterSHA256 = adapterSHA256
    self.manifestSHA256 = manifestSHA256; self.modelAssets = modelAssets; self.requestedInputSHA256 = requestedInputSHA256
    self.artistInputSHA256 = artistInputSHA256; self.rawCurvesSHA256 = rawCurvesSHA256; self.previewSHA256 = previewSHA256
    self.workerProvenanceSHA256 = workerProvenanceSHA256; self.workerResponseSHA256 = workerResponseSHA256; self.workerVersions = workerVersions
    self.elapsedSeconds = elapsedSeconds; self.peakRSSBytes = peakRSSBytes; self.stageSeconds = stageSeconds
  }
}

/// The same completed worker facts are checked at invocation and by the
/// independent corpus reader. Neither path needs to run the model again.
package struct SwiftSketchWorkerFacts: Decodable, Sendable {
  package static let seed: UInt64 = 42
  package static let modelRevision = "6f9fa8654711b9a5d3022b08a59835f0dda08f40"
  package static let adapterRevision = "swiftsketch-cpu-adapter-v2-pinned-failure-context"
  package static let assetNames: Set<String> = ["diffusion", "diffusion_args", "refinement", "refinement_args", "clip"]

  private let schemaVersion: Int
  private let status, phase, requestValidation, runAdapterRevision, upstreamCommit, upstreamHead, upstreamSourceObservation: String
  private let request: Request
  package let adapterSHA256: ExchangeDigest
  private let officialAssetSHA256: [String: ExchangeDigest]
  private let modelAssets: [String: Asset]
  private let effectiveSettings: Settings
  package let elapsedSeconds: Double
  package let peakRSSBytes: UInt64
  package let outputs: [String: ExchangeDigest]

  package var assetDigests: [String: ExchangeDigest] { modelAssets.mapValues(\.observedSHA256) }
  package var versions: [String: String] { effectiveSettings.versions }
  package var stageSeconds: [String: Double] { effectiveSettings.stageTimings }

  package static func read(_ data: Data, requestID: UUID, inputDigest: ExchangeDigest) throws -> Self {
    _ = try ExchangeJSON.validate(data, maximumBytes: 2 * 1024 * 1024)
    let facts = try JSONDecoder().decode(Self.self, from: data)
    guard facts.schemaVersion == 1, facts.status == "succeeded", facts.phase == "complete",
      facts.requestValidation == "verified", facts.request.schemaVersion == 1,
      facts.request.requestID == requestID, facts.request.seed == seed,
      facts.request.preprocessing == .unchanged, facts.request.maskPolicy == "fixed-input-no-segmentation-v1",
      facts.request.inputSHA256 == inputDigest, facts.runAdapterRevision == adapterRevision,
      facts.upstreamCommit == modelRevision, facts.upstreamHead == modelRevision,
      facts.upstreamSourceObservation == "verified-pinned-tracked-source",
      Set(facts.modelAssets.keys) == assetNames, facts.officialAssetSHA256 == facts.assetDigests,
      facts.modelAssets.values.allSatisfy({
        $0.observation == "verified" && $0.observedSHA256 == $0.expectedSHA256 && $0.observedSHA256 == $0.declaredSHA256
      }),
      facts.elapsedSeconds.isFinite, facts.elapsedSeconds > 0, facts.peakRSSBytes > 0,
      Set(facts.versions.keys) == ["torch", "torchvision", "numpy"], facts.versions.values.allSatisfy({ !$0.isEmpty }),
      !facts.stageSeconds.isEmpty, facts.stageSeconds.values.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
      throw SwiftSketchError.invalid("SwiftSketch success provenance does not match the pinned request.")
    }
    return facts
  }

  enum CodingKeys: String, CodingKey {
    case schemaVersion = "schema_version", status, phase, request, requestValidation = "request_validation"
    case runAdapterRevision = "adapter_revision", adapterSHA256 = "adapter_sha256"
    case upstreamCommit = "upstream_commit", upstreamHead = "upstream_head"
    case upstreamSourceObservation = "upstream_source_observation", modelAssets = "model_assets"
    case effectiveSettings = "effective_settings", elapsedSeconds = "elapsed_seconds", peakRSSBytes = "peak_rss_bytes"
    case officialAssetSHA256 = "official_asset_sha256", outputs
  }

  private struct Request: Decodable, Sendable {
    let schemaVersion: Int
    let requestID: UUID
    let seed: UInt64
    let inputSHA256: ExchangeDigest
    let preprocessing: SwiftSketchPreprocessing
    let maskPolicy: String
    enum CodingKeys: String, CodingKey {
      case schemaVersion = "schema_version", requestID = "request_id", seed, inputSHA256 = "input_sha256"
      case preprocessing, maskPolicy = "mask_policy"
    }
  }

  private struct Asset: Decodable, Sendable {
    let expectedSHA256, declaredSHA256, observedSHA256: ExchangeDigest
    let observation: String
    enum CodingKeys: String, CodingKey {
      case expectedSHA256 = "expected_sha256", declaredSHA256 = "declared_sha256"
      case observedSHA256 = "observed_sha256", observation
    }
  }

  private struct Settings: Decodable, Sendable {
    let versions: [String: String]
    let stageTimings: [String: Double]
    enum CodingKeys: String, CodingKey { case versions, stageTimings = "stage_timings" }
  }
}

extension SwiftSketchInferenceReceipt {
  package var hasPinnedInvocation: Bool {
    requestedSeed == SwiftSketchWorkerFacts.seed && effectiveSeed == SwiftSketchWorkerFacts.seed
      && modelRevision == SwiftSketchWorkerFacts.modelRevision && adapterRevision == SwiftSketchWorkerFacts.adapterRevision
      && Set(modelAssets.keys) == SwiftSketchWorkerFacts.assetNames
      && Set(workerVersions.keys) == ["torch", "torchvision", "numpy"] && workerVersions.values.allSatisfy { !$0.isEmpty }
      && elapsedSeconds.isFinite && elapsedSeconds > 0 && peakRSSBytes > 0
      && !stageSeconds.isEmpty && stageSeconds.values.allSatisfy { $0.isFinite && $0 >= 0 }
  }

  package func verifyWorkerFacts(_ facts: SwiftSketchWorkerFacts) throws {
    guard hasPinnedInvocation, adapterSHA256 == facts.adapterSHA256, modelAssets == facts.assetDigests,
      workerVersions == facts.versions, elapsedSeconds == facts.elapsedSeconds, peakRSSBytes == facts.peakRSSBytes,
      stageSeconds == facts.stageSeconds, facts.outputs == workerOutputs else {
      throw SwiftSketchError.invalid("SwiftSketch receipt differs from the exact worker provenance.")
    }
  }

  package func verifyWorkerResponse(_ data: Data) throws {
    struct Response: Decodable {
      let schemaVersion: Int
      let requestID: UUID
      let status: SwiftSketchWorkerStatus
      let files: [String: ExchangeDigest]
      enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version", requestID = "request_id", status, files
      }
    }
    _ = try ExchangeJSON.validate(data, maximumBytes: 2 * 1024 * 1024)
    let response = try JSONDecoder().decode(Response.self, from: data)
    var expected = workerOutputs
    expected["provenance.json"] = workerProvenanceSHA256
    guard ExchangeDigest.hash(data) == workerResponseSHA256, response.schemaVersion == 1,
      response.requestID == requestID, response.status == .succeeded, response.files == expected else {
      throw SwiftSketchError.invalid("SwiftSketch receipt differs from the exact worker response.")
    }
  }

  private var workerOutputs: [String: ExchangeDigest] {
    ["artist-input.png": artistInputSHA256, "raw-curves.json": rawCurvesSHA256, "preview.png": previewSHA256]
  }
}
