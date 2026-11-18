import Foundation

public struct ExchangePayloadKey: Hashable, Sendable {
  public let encoding: String
  public let version: String
  public init(encoding: String, version: String) { self.encoding = encoding; self.version = version }
}
/// These are assertions of a trusted owner codec, not fields trusted from exchange JSON.
/// Omitted historical facts remain unknown and never become zero frontiers.
public struct ExchangePayloadFacts: Sendable {
  public var run: UUID?
  public var job: JobRef?
  public var drawing: DrawingRef?
  public var clientRequestDigest: ExchangeDigest?
  public var clientNamespace: UUID?
  public var clientRequest: UUID?
  public var issuance: UUID?
  public var programSemanticHash: ExchangeDigest?
  public var programObjectDigest: ExchangeDigest?
  public var plan: ExchangeDigest?
  public var preMotion: ExchangeDigest?
  public var frontiers: [String: UInt64]
  public init(run: UUID? = nil, job: JobRef? = nil, drawing: DrawingRef? = nil,
    clientRequestDigest: ExchangeDigest? = nil, clientNamespace: UUID? = nil, clientRequest: UUID? = nil, issuance: UUID? = nil, programSemanticHash: ExchangeDigest? = nil, programObjectDigest: ExchangeDigest? = nil,
    plan: ExchangeDigest? = nil, preMotion: ExchangeDigest? = nil, frontiers: [String: UInt64] = [:]) {
    self.run = run; self.job = job; self.drawing = drawing; self.clientRequestDigest = clientRequestDigest; self.clientNamespace = clientNamespace; self.clientRequest = clientRequest
    self.issuance = issuance; self.programSemanticHash = programSemanticHash; self.programObjectDigest = programObjectDigest; self.plan = plan; self.preMotion = preMotion; self.frontiers = frontiers
  }
}
public enum ExchangePayloadValidation: Sendable { case verified(ExchangePayloadFacts), unsupported(reason: String) }
public struct ExchangePayloadContext: Sendable {
  public let current: ExchangeAttemptSnapshot?
  public let prior: ExchangeAttemptSnapshot?
  public let receipt: ExchangeJobReceipt?
  public let drawing: DrawingRef?
  public let descriptor: ExchangeAssetDescriptor
  public let resolver: ExchangePayloadResolver
}
/// Enforces a shared load budget and per-record bound, including inside owner callbacks.
public final class ExchangePayloadResolver: @unchecked Sendable {
  private let files: VerifiedExchangeFiles
  private let originalMediaFiles: VerifiedExchangeFiles
  private let assetDescriptors: [ExchangeDigest: ExchangeAssetDescriptor]
  private let maximum: Int
  private let budget: UInt64
  private var used: UInt64 = 0
  private var originalMediaSizes: [ExchangeDigest: UInt64] = [:]
  private var originalMediaBytes: UInt64 = 0
  private var originalMediaReadBytes: UInt64 = 0
  private var terminalRecordSizes: [ExchangeDigest: UInt64] = [:]
  private var terminalRecordBytes: UInt64 = 0
  private var terminalRecordReadBytes: UInt64 = 0
  private let lock = NSLock()
  private var remainingMaterializationBytes: UInt64 {
    guard used <= budget, terminalRecordBytes <= budget - used,
      originalMediaBytes <= budget - used - terminalRecordBytes else { return 0 }
    return budget - used - terminalRecordBytes - originalMediaBytes
  }
  init(files: VerifiedExchangeFiles, originalMediaFiles: VerifiedExchangeFiles,
    assetDescriptors: [ExchangeDigest: ExchangeAssetDescriptor], limits: ExchangeClosureLimits) {
    self.files = files; self.originalMediaFiles = originalMediaFiles
    self.assetDescriptors = assetDescriptors
    maximum = limits.maximumRecordBytes; budget = limits.maximumMaterializedBytes
  }
  public func record(_ digest: ExchangeDigest, maximumBytes: Int = ExchangeJSON.maximumRecordBytes) throws -> Data {
    let size = try files.byteLength(digest)
    lock.lock(); defer { lock.unlock() }
    guard maximumBytes > 0, size <= UInt64(min(maximum, maximumBytes)), size <= remainingMaterializationBytes else { throw DrawingExchangeError.limit("Closure materialization budget") }
    used += size
    return try files.record(digest, maximumBytes: min(maximum, maximumBytes))
  }
  public func byteLength(_ digest: ExchangeDigest) throws -> UInt64 { try files.byteLength(digest) }
  /// Exact index metadata supplied by semantic admission, never an owner codec's
  /// untrusted replacement descriptor. Conflicting declarations are rejected.
  public func assetDescriptor(_ digest: ExchangeDigest) throws -> ExchangeAssetDescriptor {
    guard let value = assetDescriptors[digest] else { throw DrawingExchangeError.missingAsset("Object descriptor " + digest.description) }
    return value
  }
  /// Native terminal records contain the existing owner's inline coverage
  /// derivative, including per-pixel provenance and visibility masks. This
  /// exact encoding may exceed the portable JSON envelope limit; other JSON
  /// keeps that limit. Bound one transient record to 256 MiB and the caller's
  /// closure budget, distinct records to that budget, and repeat read work to
  /// four passes. The resolver retains sizes only, never decoded raw records.
  public func rawTerminalRecord(_ digest: ExchangeDigest) throws -> Data {
    let descriptor = try assetDescriptor(digest)
    guard descriptor.asset.encoding == "adaptiveplotter.raw-terminal-record/1",
      descriptor.asset.mediaType == "application/json" else {
      throw DrawingExchangeError.malformed("Native terminal record requires its exact owner descriptor")
    }
    let size = try originalMediaFiles.byteLength(digest)
    lock.lock(); defer { lock.unlock() }
    let recordLimit = min(budget, UInt64(256 * 1024 * 1024))
    let workLimit = budget > UInt64.max / 4 ? UInt64.max : budget * 4
    guard size <= recordLimit, terminalRecordReadBytes <= workLimit,
      size <= workLimit - terminalRecordReadBytes else {
      throw DrawingExchangeError.limit("Native terminal record/read-work budget")
    }
    if terminalRecordSizes[digest] == nil {
      guard size <= remainingMaterializationBytes else {
        throw DrawingExchangeError.limit("Native terminal distinct-byte budget")
      }
      terminalRecordSizes[digest] = size; terminalRecordBytes += size
    }
    terminalRecordReadBytes += size
    return try originalMediaFiles.record(digest, maximumBytes: Int(recordLimit))
  }
  /// Reads one verified original frame transiently, without retaining a frame
  /// dictionary or applying the JSON record limit. Distinct frame bytes fit the
  /// closure budget; repeat native verification has a separate four-pass work
  /// budget. Generic record accounting and its per-record limit are unchanged.
  public func originalMedia(_ digest: ExchangeDigest, maximumBytes: Int = 64 * 1024 * 1024) throws -> Data {
    let descriptor = try assetDescriptor(digest)
    guard descriptor.asset.mediaType != "application/json",
      ["image/png", "image/jpeg"].contains(descriptor.asset.mediaType)
        || (descriptor.pixelLayout != nil && descriptor.asset.encoding.hasPrefix("raw-")) else {
      throw DrawingExchangeError.malformed("Original media requires an image or raw-pixel descriptor")
    }
    let size = try originalMediaFiles.byteLength(digest)
    lock.lock(); defer { lock.unlock() }
    let frameLimit = min(budget, UInt64(64 * 1024 * 1024))
    let workLimit = budget > UInt64.max / 4 ? UInt64.max : budget * 4
    guard maximumBytes > 0, size <= min(frameLimit, UInt64(maximumBytes)),
      originalMediaReadBytes <= workLimit, size <= workLimit - originalMediaReadBytes else {
      throw DrawingExchangeError.limit("Original media frame/read-work budget")
    }
    if originalMediaSizes[digest] == nil {
      guard size <= remainingMaterializationBytes else {
        throw DrawingExchangeError.limit("Original media distinct-byte budget")
      }
      originalMediaSizes[digest] = size; originalMediaBytes += size
    }
    originalMediaReadBytes += size
    return try originalMediaFiles.record(digest, maximumBytes: min(maximumBytes, Int(frameLimit)))
  }
}
public typealias ExchangePayloadValidator = @Sendable (ExchangePayloadContext) throws -> ExchangePayloadValidation
public struct ExchangePayloadValidators: Sendable {
  let validators: [ExchangePayloadKey: ExchangePayloadValidator]
  public init(_ validators: [ExchangePayloadKey: ExchangePayloadValidator] = [:]) { self.validators = validators }
}
