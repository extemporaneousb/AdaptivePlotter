import Foundation

public struct ExchangeClosureLimits: Sendable {
  public var maximumRecords = 10_000
  public var maximumDepth = 64
  public var maximumRecordBytes = ExchangeJSON.maximumRecordBytes
  public var maximumMaterializedBytes: UInt64 = 256 * 1024 * 1024
  public init() {}
}
public enum ExchangeOperation: String, Hashable, Sendable { case preserve, inspect, drawing, interpretResults, train, physicalInterpretation }
public struct ExchangeCapabilities: Sendable {
  public let supported: Set<ExchangeOperation>
  public let unsupportedReasons: [String]
}
/// Only semantic admission can construct this token. It grants no readiness or retry authority.
public struct ValidatedExchangePackage: Sendable {
  public let files: VerifiedExchangeFiles
  public let index: ExchangeIndexAdmission
  public let drawings: [DrawingRef: DrawingRecordAdmission]
  public let receipts: [JobReceiptRef: ExchangeJobReceipt]
  public let attempts: [SnapshotRef: ExchangeAttemptSnapshot]
  public let assessments: [AssessmentRef: ExchangeAssessment]
  public let rankingCapsules: [RankingCapsuleRef: ExchangeRankingCapsule]
  public let opaqueRecords: [String: Data]
  public let capabilities: ExchangeCapabilities
  /// Exact snapshot scopes whose own envelope, receipt, coverage, source and
  /// owner binding were understood. Unrelated assessment answers do not erase
  /// this proof; it grants no physical interpretation or retry authority.
  public let interpretableAttempts: Set<SnapshotRef>
  public let assetSupport: [ExchangeDigest: ExchangeAssetSupport]
  public let integrityVerified: Bool
  public let knownClosureSemanticsSupported: Bool
  public var statistics: ExchangeCarrierStatistics { files.statistics }
  fileprivate init(_ v: ExchangeClosureValidator) {
    files = v.originalFiles; index = v.indexAdmission
    let unresolvedIndexFeatures = v.index?.requiredFeatures.filter { !v.features.contains($0) } ?? []
    // Index requirements are external context, not intrinsic Drawing requirements.
    // Withhold unrestricted values until that context is understood; a bare Drawing
    // could otherwise be edited or frozen into a new occurrence without the index.
    drawings = v.drawings.mapValues { admission in
      guard !unresolvedIndexFeatures.isEmpty, case .materialized(let frozen) = admission else { return admission }
      return .opaque(originalJSON: frozen.originalJSON, profile: DrawingExchangeCodec.drawingProfile)
    }
    receipts = v.receipts; attempts = v.attempts
    interpretableAttempts = v.interpretableAttempts
    assessments = v.assessments; rankingCapsules = v.rankings; opaqueRecords = v.opaque
    assetSupport = v.assetSupport
    integrityVerified = true
    var supported: Set<ExchangeOperation> = [.preserve, .inspect]
    let envelopeReasons = v.reasons.filter {
      !$0.hasPrefix("Unsupported owner payload semantics:") && !$0.hasPrefix("Unsupported owner binding semantics:") && !$0.hasPrefix("Unsupported assessment answer semantics:")
    }
    knownClosureSemanticsSupported = envelopeReasons.isEmpty
    if knownClosureSemanticsSupported { supported.insert(.drawing) }
    if v.reasons.isEmpty { supported.insert(.interpretResults) }
    // Training and physical interpretation additionally require task-specific and native owner admission.
    capabilities = .init(supported: supported, unsupportedReasons: Array(v.reasons).sorted())
  }
}
/// Proof for one selected authored closure. It does not assert that unselected
/// publication assets, jobs, attempts, or transport manifests were revalidated.
public struct SelectedDrawingAdmission: Sendable {
  public let originalIndexJSON: Data
  public let indexDigest: ExchangeDigest
  public let reference: DrawingRef
  public let admission: DrawingRecordAdmission
  public let capabilities: ExchangeCapabilities
  public let files: VerifiedExchangeFiles
  public var statistics: ExchangeCarrierStatistics { files.statistics }
  fileprivate init(_ validator: ExchangeClosureValidator, selected: DrawingRef) throws {
    originalIndexJSON = validator.indexAdmission.originalJSON; indexDigest = .hash(originalIndexJSON)
    reference = selected; files = validator.originalFiles
    var selectedAdmission = validator.drawings[selected]
    let unsupportedContext = validator.index == nil || !(validator.index?.requiredFeatures.filter { !validator.features.contains($0) }.isEmpty ?? false)
      || !(validator.index.map { ["drawing", "result", "feedback"].contains($0.kind) } ?? false)
    if unsupportedContext, let value = selectedAdmission, case .materialized(let frozen) = value {
      selectedAdmission = .opaque(originalJSON: frozen.originalJSON, profile: DrawingExchangeCodec.drawingProfile)
    }
    guard let selectedAdmission else {
      throw DrawingExchangeError.unsupportedProfile("Selected drawing is unavailable under this exchange index")
    }
    admission = selectedAdmission
    var supported: Set<ExchangeOperation> = [.preserve, .inspect]
    if validator.reasons.isEmpty { supported.insert(.drawing) }
    capabilities = .init(supported: supported, unsupportedReasons: Array(validator.reasons).sorted())
  }
}

public enum ExchangeAdmission {
  /// Admits one exact catalog inventory without a transport restaging round trip.
  /// The resolver establishes every file's bytes before the existing full closure
  /// validator grants its proof. This is not selected-Drawing admission.
  public static func validate(files: VerifiedExchangeFiles,
    producerValidators: DrawingProducerValidators = .init(),
    payloadValidators: ExchangePayloadValidators = .init(), supportedFeatures: Set<String> = [],
    limits: ExchangeClosureLimits = .init()) throws -> ValidatedExchangePackage {
    try files.verifyInventory()
    let bounded = files.scoped(maximumMaterializedBytes: limits.maximumMaterializedBytes)
    try DrawingExchangeCarrier.verifyManifests(files.entries) {
      try bounded.record(at: $0, maximumBytes: limits.maximumRecordBytes)
    }
    let index = try files.scoped(maximumMaterializedBytes: limits.maximumMaterializedBytes)
      .record(at: "data/exchange.json", maximumBytes: limits.maximumRecordBytes)
    let staged = StagedExchangePackage(files: files, indexJSON: index, stagingURL: files.stagingURL)
    return try validate(staged, producerValidators: producerValidators,
      payloadValidators: payloadValidators, supportedFeatures: supportedFeatures, limits: limits)
  }
  public static func selectDrawing(originalIndexJSON: Data, selected: DrawingRef,
    files: VerifiedExchangeFiles, producerValidators: DrawingProducerValidators = .init(),
    supportedFeatures: Set<String> = [], limits: ExchangeClosureLimits = .init()) throws -> SelectedDrawingAdmission {
    let sealedIndex = try files.scoped(maximumMaterializedBytes: limits.maximumMaterializedBytes)
      .record(at: "data/exchange.json", maximumBytes: limits.maximumRecordBytes)
    guard sealedIndex == originalIndexJSON else { throw DrawingExchangeError.digestMismatch("Selected exchange index context") }
    let staged = StagedExchangePackage(files: files, indexJSON: sealedIndex, stagingURL: files.stagingURL)
    let validator = try ExchangeClosureValidator(staged, producers: producerValidators, payloads: .init(),
      features: supportedFeatures, limits: limits)
    try validator.validateSelectedDrawing(selected)
    try validator.drawingContext.revalidateFiles()
    return try SelectedDrawingAdmission(validator, selected: selected)
  }
  public static func validate(_ staged: StagedExchangePackage, producerValidators: DrawingProducerValidators = .init(),
    payloadValidators: ExchangePayloadValidators = .init(), supportedFeatures: Set<String> = [],
    limits: ExchangeClosureLimits = .init()) throws -> ValidatedExchangePackage {
    let validator = try ExchangeClosureValidator(staged, producers: producerValidators, payloads: payloadValidators,
      features: supportedFeatures, limits: limits)
    try validator.validate()
    try validator.drawingContext.revalidateFiles()
    return ValidatedExchangePackage(validator)
  }
}
final class ExchangeClosureValidator {
  let originalFiles: VerifiedExchangeFiles
  let files: VerifiedExchangeFiles
  let index: ExchangeIndex?
  let indexAdmission: ExchangeIndexAdmission
  let limits: ExchangeClosureLimits
  let producers: DrawingProducerValidators
  let payloads: ExchangePayloadValidators
  let features: Set<String>
  let resolver: ExchangePayloadResolver
  let drawingContext: DrawingRecordAdmissionContext
  var selectedOnly = false
  var descriptors: [ExchangeDigest: ExchangeAssetDescriptor] = [:]
  var assetSupport: [ExchangeDigest: ExchangeAssetSupport] = [:]
  var drawings: [DrawingRef: DrawingRecordAdmission] = [:]
  var receipts: [JobReceiptRef: ExchangeJobReceipt] = [:]
  var attempts: [SnapshotRef: ExchangeAttemptSnapshot] = [:]
  var assessments: [AssessmentRef: ExchangeAssessment] = [:]
  var rankings: [RankingCapsuleRef: ExchangeRankingCapsule] = [:]
  var opaque: [String: Data] = [:]
  var reasons = Set<String>()
  var identities: [ExchangeIdentity: (String, ExchangeDigest)] = [:]
  var records: [String: Data] = [:]
  var active = Set<String>()
  var completed = Set<String>()
  // Only Drawing ancestry and Photo/Input dependencies form this DAG. Result
  // attempts and assessments may have permitted active back-references instead.
  var drawingSourceDepths: [String: Int] = [:]
  var clientRequests: [String: (ExchangeDigest, JobRef)] = [:]
  var runForJob: [JobRef: String] = [:]
  var earliestPossibleInk: [String: UInt64] = [:]
  var latestNotDispatched: [String: UInt64] = [:]
  var runForIssuance: [UUID: String] = [:]
  var factsByRun: [String: ExchangePayloadFacts] = [:]
  var interpretableAttempts = Set<SnapshotRef>()
  var interpretableReceipts = Set<JobReceiptRef>()
  var understoodCoverage = Set<ExchangeDigest>()
  init(_ staged: StagedExchangePackage, producers: DrawingProducerValidators, payloads: ExchangePayloadValidators,
    features: Set<String>, limits: ExchangeClosureLimits) throws {
    guard limits.maximumRecords > 0, limits.maximumDepth > 0, limits.maximumRecordBytes > 0,
      limits.maximumMaterializedBytes > 0 else { throw DrawingExchangeError.limit("Closure policy") }
    originalFiles = staged.files
    files = staged.files.scoped(maximumMaterializedBytes: limits.maximumMaterializedBytes)
    let json = try ExchangeJSON.validate(staged.indexJSON, maximumBytes: limits.maximumRecordBytes)
    let profile: String = try envelopeValue(json, "profile")
    guard exchangeNamespacedID(profile) else { throw DrawingExchangeError.malformed("Index profile") }
    if profile == "adaptiveplotter.exchange/1" {
      let value = try ExchangeIndex(originalJSON: staged.indexJSON)
      index = value; indexAdmission = .known(value)
    } else {
      guard !knownProfiles.contains(profile) else { throw DrawingExchangeError.malformed("Wrong index profile") }
      index = nil; indexAdmission = .opaque(originalJSON: staged.indexJSON, profile: profile)
    }
    self.producers = producers; self.payloads = payloads
    self.features = features.subtracting(ExchangeRankingCapsule.localFeatures); self.limits = limits
    var descriptorInventory: [ExchangeDigest: ExchangeAssetDescriptor] = [:]
    for descriptor in index?.assets ?? [] {
      if let previous = descriptorInventory[descriptor.asset.object], previous != descriptor {
        throw DrawingExchangeError.malformed("Conflicting asset descriptors")
      }
      descriptorInventory[descriptor.asset.object] = descriptor
    }
    resolver = .init(files: files, originalMediaFiles: originalFiles, assetDescriptors: descriptorInventory, limits: limits)
    drawingContext = .init(objects: .files(files, budget: .init(maximum: files.limits.maximumMaterializedBytes)),
      validators: producers, supportedFeatures: features.subtracting(ExchangeRankingCapsule.localFeatures),
      assetDescriptors: descriptorInventory)
  }
  func unsupported(_ features: [String]) { for feature in features where !self.features.contains(feature) { reasons.insert("Required feature: " + feature) } }
  func validateSelectedDrawing(_ selected: DrawingRef) throws {
    selectedOnly = true
    guard let index else { throw DrawingExchangeError.unsupportedProfile("Selected exchange index") }
    unsupported(index.requiredFeatures)
    if !["drawing", "result", "feedback"].contains(index.kind) { reasons.insert("Unsupported exchange kind: " + index.kind) }
    guard index.assets.count <= limits.maximumRecords else { throw DrawingExchangeError.limit("Asset descriptor count") }
    // Descriptor metadata may be inspected, but unrelated files remain unopened.
    for descriptor in index.assets {
      if let old = descriptors[descriptor.asset.object], old != descriptor { throw DrawingExchangeError.malformed("Conflicting asset descriptors") }
      descriptors[descriptor.asset.object] = descriptor
    }
    if let scope = index.scope { try asset(scope) }
    try drawing(selected, depth: 0)
  }
  func validate() throws {
    guard let index else {
      if case .opaque(let bytes, let profile) = indexAdmission {
        reasons.insert("Unsupported exchange profile: " + profile); opaque["data/exchange.json"] = bytes
      }
      return
    }
    unsupported(index.requiredFeatures)
    if !["drawing", "result", "feedback"].contains(index.kind) { reasons.insert("Unsupported exchange kind: " + index.kind) }
    guard index.assets.count <= limits.maximumRecords else { throw DrawingExchangeError.limit("Asset descriptor count") }
    for descriptor in index.assets {
      if let old = descriptors[descriptor.asset.object], old != descriptor { throw DrawingExchangeError.malformed("Conflicting asset descriptors") }
      descriptors[descriptor.asset.object] = descriptor
      let path = "data/objects/sha256/" + descriptor.asset.object.description
      guard let file = files.entries[path], file.digest == descriptor.asset.object, file.byteLength == descriptor.asset.byteLength else { throw DrawingExchangeError.digestMismatch("Canonical object descriptor: " + path) }
      assetSupport[descriptor.asset.object] = try files.validateAsset(descriptor)
    }
    if let scope = index.scope { try asset(scope) }
    for ref in index.roots { try drawing(ref, depth: 0) }
    for ref in index.photos { try identityRecord(ref, kind: "photos", depth: 0) }
    for ref in index.inputs { try identityRecord(ref, kind: "inputs", depth: 0) }
    for ref in index.jobs { try receipt(ref, depth: 0) }
    for ref in index.attempts { try attempt(ref, depth: 0) }
    for ref in index.assessments { try assessment(ref, depth: 0) }
    for ref in index.rankingCapsules { try ranking(ref, depth: 0) }
    // The v1 application payload is closed independently of the BagIt manifests.
    // Retained unselected typed records are valid; every object still needs its
    // canonical digest path and an index declaration, even for opaque encodings.
    for path in files.entries.keys.sorted() where path.hasPrefix("data/") && path != "data/exchange.json" {
      if path.hasPrefix("data/objects/") {
        guard let file = files.entries[path], path == "data/objects/sha256/" + file.digest.description,
          descriptors[file.digest] != nil else { throw DrawingExchangeError.malformed("Unindexed or noncanonical object payload: " + path) }
      } else { try discover(path) }
    }
    if index.kind == "result" {
      for ref in index.jobs {
        guard let receipt = receipts[ref] else { reasons.insert("Unsupported result receipt"); continue }
        guard index.roots.contains(receipt.drawing) else { throw DrawingExchangeError.malformed("Receipt drawing is not an exact included root") }
        let matching = attempts.values.filter { $0.job == ref }
        if receipt.disposition == "refused", !matching.isEmpty { throw DrawingExchangeError.malformed("Refused job has attempts") }
        if matching.isEmpty && receipt.disposition == "accepted" { throw DrawingExchangeError.malformed("Zero-attempt result is not refused") }
      }
      for value in attempts.values {
        guard index.jobs.contains(value.job), index.roots.contains(value.drawing) else { throw DrawingExchangeError.malformed("Attempt job/drawing not included in exact result roots") }
      }
    }
  }
  func load(_ path: String, digest: ExchangeDigest? = nil) throws -> Data {
    if let bytes = records[path] {
      if let digest, ExchangeDigest.hash(bytes) != digest { throw DrawingExchangeError.digestMismatch(path) }; return bytes
    }
    guard records.count < limits.maximumRecords, let file = files.entries[path] else { throw DrawingExchangeError.missingAsset(path) }
    if let digest, file.digest != digest { throw DrawingExchangeError.digestMismatch(path) }
    guard limits.maximumRecordBytes > 0, file.byteLength <= UInt64(limits.maximumRecordBytes) else {
      throw DrawingExchangeError.limit("Closure materialization budget")
    }
    _ = try files.pinned(at: path)
    let data = try resolver.record(file.digest, maximumBytes: limits.maximumRecordBytes)
    records[path] = data; return data
  }
  func enter(_ path: String, depth: Int) throws -> Bool {
    guard depth <= limits.maximumDepth else { throw DrawingExchangeError.limit("Closure depth") }
    if completed.contains(path) { return false }
    guard active.insert(path).inserted else { return false }; return true
  }
  func finish(_ path: String) { active.remove(path); completed.insert(path) }
  func profile(_ data: Data, path: String, expected: String, localFeatures: Set<String> = []) throws -> [String: Any]? {
    let j = try ExchangeJSON.validate(data); let p: String = try envelopeValue(j, "profile")
    guard exchangeNamespacedID(p) else { throw DrawingExchangeError.malformed("Record profile") }
    if p != expected {
      guard !knownProfiles.contains(p) else { throw DrawingExchangeError.malformed("Recognized record has wrong kind at " + path) }
      opaque[path] = data; reasons.insert("Unsupported profile: " + p); return nil
    }
    unsupported(try envelopeFeatures(j).filter { !localFeatures.contains($0) }); return j
  }
  func register(_ identity: ExchangeIdentity, kind: String, digest: ExchangeDigest) throws {
    if let old = identities[identity], old.0 != kind || old.1 != digest { throw DrawingExchangeError.malformed("Conflicting global record identity") }
    identities[identity] = (kind, digest)
  }
  func path<T>(_ ref: ExchangeRef<T>, kind: String) -> String {
    let suffix = ["drawings":"drawing.json", "photos":"photo.json", "inputs":"input.json"]
    let base = "data/\(kind)/\(ref.issuer.uuidString.lowercased())/\(ref.revision.uuidString.lowercased())"
    return suffix[kind].map { base + "/" + $0 } ?? base + ".json"
  }
  func asset(_ asset: ExchangeAsset) throws {
    guard let indexed = descriptors[asset.object], indexed.asset == asset else { throw DrawingExchangeError.malformed("Missing or conflicting indexed asset descriptor") }
    guard try files.byteLength(asset.object) == asset.byteLength else { throw DrawingExchangeError.malformed("Asset reference length") }
    if selectedOnly, assetSupport[asset.object] == nil {
      let canonical = "data/objects/sha256/" + asset.object.description
      guard let file = files.entries[canonical], file.digest == asset.object, file.byteLength == asset.byteLength else {
        throw DrawingExchangeError.digestMismatch("Selected canonical object descriptor")
      }
      try files.verify(asset.object)
      assetSupport[asset.object] = try files.validateAsset(indexed)
    }
  }
  func object(_ digest: ExchangeDigest) throws {
    guard let descriptor = descriptors[digest] else { throw DrawingExchangeError.missingAsset("Object descriptor " + digest.description) }; try asset(descriptor.asset)
  }
  func checkDrawingSourceDepth(_ path: String, depth: Int) throws {
    guard depth <= limits.maximumDepth,
      (drawingSourceDepths[path] ?? 0) <= limits.maximumDepth - depth else {
      throw DrawingExchangeError.limit("Closure depth")
    }
  }
  func drawing(_ ref: DrawingRef, depth: Int) throws {
    let p = path(ref, kind: "drawings"); try register(ref.identity, kind: "drawing", digest: ref.digest)
    try checkDrawingSourceDepth(p, depth: depth)
    guard try enter(p, depth: depth) else { return }; defer { finish(p) }
    let data = try load(p, digest: ref.digest)
    guard let j = try profile(data, path: p, expected: "adaptiveplotter.drawing/1") else {
      drawingSourceDepths[p] = 0; return
    }
    let identity: ExchangeIdentity = try envelopeValue(j, "ref")
    guard identity == ref.identity else { throw DrawingExchangeError.digestMismatch("Drawing identity") }
    let input: SourceLink<ImageInputRef> = try envelopeValue(j, "input")
    let parent: SourceLink<DrawingRef> = try envelopeValue(j, "parent")
    var descendantDepth = 0
    if case .present(let value) = input {
      try identityRecord(value, kind: "inputs", depth: depth + 1)
      descendantDepth = 1 + (drawingSourceDepths[path(value, kind: "inputs")] ?? 0)
    }
    if case .present(let value) = parent {
      guard !active.contains(path(value, kind: "drawings")) else { throw DrawingExchangeError.malformed("Cyclic drawing parent") }
      try drawing(value, depth: depth + 1)
      descendantDepth = max(descendantDepth, 1 + (drawingSourceDepths[path(value, kind: "drawings")] ?? 0))
    }
    guard let representation = j["representation"] as? [String: Any], let producer = j["producer"] as? [String: Any] else { throw DrawingExchangeError.malformed("Drawing representation/producer") }
    try object(envelopeValue(representation, "object")); try producerRecord(producer)
    let admitted = try drawingContext.decode(data, expected: ref)
    drawings[ref] = admitted
    drawingSourceDepths[p] = descendantDepth
    if case .opaque = admitted { reasons.insert("Unsupported drawing representation") }
  }
  func identityRecord<T>(_ ref: ExchangeRef<T>, kind: String, depth: Int) throws {
    let p = path(ref, kind: kind); try register(ref.identity, kind: kind, digest: ref.digest)
    try checkDrawingSourceDepth(p, depth: depth)
    guard try enter(p, depth: depth) else { return }; defer { finish(p) }
    let data = try load(p, digest: ref.digest)
    let expected = kind == "photos" ? "adaptiveplotter.photo/1" : "adaptiveplotter.image-input/1"
    guard let j = try profile(data, path: p, expected: expected) else {
      drawingSourceDepths[p] = 0; return
    }
    let identity: ExchangeIdentity = try envelopeValue(j, "ref")
    guard identity == ref.identity else { throw DrawingExchangeError.digestMismatch("Source record identity") }
    if kind == "photos" {
      let original: ExchangeAsset = try envelopeValue(j, "original"); try asset(original)
      if let capture: ExchangeAsset = try envelopeOptional(j, "captureFacts") { try asset(capture) }
      let photo = PhotoRef(issuer: ref.issuer, revision: ref.revision, digest: ref.digest)
      let result = try DrawingImageAdmission.photo(photo, files: files, supportedFeatures: features, assetDescriptors: descriptors)
      if !result.supportedSemantics { reasons.insert("Unsupported photo semantics") }
      drawingSourceDepths[p] = 0
    } else {
      let raster: ExchangeAsset = try envelopeValue(j, "raster"); try asset(raster)
      if let mask = j["mask"] as? [String: Any], mask["state"] as? String == "present" { let a: ExchangeAsset = try envelopeValue(mask, "asset"); try asset(a) }
      guard let operations = j["operations"] as? [[String: Any]], let preparation = j["preparation"] as? [String: Any] else { throw DrawingExchangeError.malformed("Input operations/preparation") }
      for operation in operations { let a: ExchangeAsset = try envelopeValue(operation, "parameters"); try asset(a) }
      try producerRecord(preparation)
      let photo: PhotoRef = try envelopeValue(j, "photo"); try identityRecord(photo, kind: "photos", depth: depth + 1)
      let input = ImageInputRef(issuer: ref.issuer, revision: ref.revision, digest: ref.digest)
      let result = try DrawingImageAdmission.input(input, objects: drawingContext.objects,
        supportedFeatures: features, assetDescriptors: descriptors, proofCache: drawingContext.jsonProofs)
      if !result.supportedSemantics { reasons.insert("Unsupported input semantics") }
      drawingSourceDepths[p] = 1 + (drawingSourceDepths[path(photo, kind: "photos")] ?? 0)
    }
  }
  func producerRecord(_ j: [String: Any]) throws {
    let id: String = try envelopeValue(j, "id"), version: String = try envelopeValue(j, "version")
    guard exchangeNamespacedID(id), !version.isEmpty else { throw DrawingExchangeError.malformed("Producer") }
    let digest: ExchangeDigest = try envelopeValue(j, "record"); try object(digest)
    try drawingContext.jsonProofs.validate(digest: digest, bytes: resolver.record(digest))
  }
  func discover(_ p: String) throws {
    let parts = p.split(separator: "/").map(String.init)
    guard parts.count >= 4 else { throw DrawingExchangeError.malformed("Typed record path") }
    let bytes = try load(p), digest = ExchangeDigest.hash(bytes)
    switch parts[1] {
    case "drawings", "photos", "inputs":
      guard parts.count == 5, parts[4] == ["drawings":"drawing.json", "photos":"photo.json", "inputs":"input.json"][parts[1]] else { throw DrawingExchangeError.malformed("Record path") }
      let issuer = try exchangeUUID(parts[2]), revision = try exchangeUUID(parts[3])
      if parts[1] == "drawings" { try drawing(.init(issuer: issuer, revision: revision, digest: digest), depth: 0) }
      else if parts[1] == "photos" { try identityRecord(PhotoRef(issuer: issuer, revision: revision, digest: digest), kind: "photos", depth: 0) }
      else { try identityRecord(ImageInputRef(issuer: issuer, revision: revision, digest: digest), kind: "inputs", depth: 0) }
    case "assessments", "rankings":
      guard parts.count == 4, parts[3].hasSuffix(".json") else { throw DrawingExchangeError.malformed("Feedback path") }
      let issuer = try exchangeUUID(parts[2]), revision = try exchangeUUID(String(parts[3].dropLast(5)))
      if parts[1] == "assessments" { try assessment(.init(issuer: issuer, revision: revision, digest: digest), depth: 0) }
      else { try ranking(.init(issuer: issuer, revision: revision, digest: digest), depth: 0) }
    case "jobs":
      guard parts.count == 5, parts[4] == "receipt.json" else { throw DrawingExchangeError.malformed("Job path") }
      try receipt(.init(handle: .init(engine: exchangeUUID(parts[2]), job: exchangeUUID(parts[3])), receiptDigest: digest), depth: 0)
    case "attempts":
      guard parts.count == 6, parts[5] == "attempt.json", let sequence = UInt64(parts[4]), String(sequence) == parts[4] else { throw DrawingExchangeError.malformed("Attempt path") }
      try attempt(.init(archive: exchangeUUID(parts[2]), run: exchangeUUID(parts[3]), sequence: sequence, digest: digest), depth: 0)
    default: throw DrawingExchangeError.malformed("Unknown typed payload path: " + p)
    }
  }
}
private let knownProfiles: Set<String> = ["adaptiveplotter.exchange/1", "adaptiveplotter.drawing/1", "adaptiveplotter.photo/1", "adaptiveplotter.image-input/1", "adaptiveplotter.plot-job-receipt/1", "adaptiveplotter.plot-attempt/1", "adaptiveplotter.assessment/1", "adaptiveplotter.feature-ranking/1", "adaptiveplotter.coverage/1"]
