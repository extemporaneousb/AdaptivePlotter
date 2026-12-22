import Foundation
import DrawingLibrary
import PortraitCore
import PortraitArtists
import PlotterModel

package struct FlowPortfolioFeedbackReference: Codable, Equatable, Sendable {
  package let publication: DrawingLibraryFeedbackRef
  package let assessment: AssessmentRef
  package let ranking: RankingCapsuleRef?
}
struct FlowFeedbackNavigation: Codable, Identifiable {
  let id: UUID
  let feedback: FlowPortfolioFeedbackReference
  let drawing: DrawingRef?
}
/// Frozen v2 dimensions are a decoding constraint, never an extraction API.
package enum FlowArtistFeatures {
  package static let revision = "flow-artist-image-and-mask-features-v2"
  package static let drawingCount = 153
  package static let strokeCount = 106
}
package struct FlowFeatureExtractorConfiguration: Codable, Equatable, Sendable {
  package let profile: String
  package let revision: String
  package let drawingCount: Int
  package let strokeCount: Int
  package var requiredFeatures: [String] = []
  package static let current = Self(profile: "adaptiveplotter.flow-extractor/1", revision: FlowArtistFeatures.revision,
    drawingCount: FlowArtistFeatures.drawingCount, strokeCount: FlowArtistFeatures.strokeCount)
}
struct FlowCanonicalPruneAnswer: Codable {
  let id: UUID
  let createdAt: Date
  let candidateID: UUID
  let parentRevisionID: UUID?
  let action: FlowPruneAction
  let affectedStrokeIDs: [StrokeID]
  let removedStrokeIDs: [StrokeID]
  let operationID: UUID?
  let undoOperationIDs: [UUID]
  let redoOperationIDs: [UUID]
  func projection(basis: [StrokeID]) throws -> FlowPortfolioPruneRevision {
    guard Set(basis).count == basis.count else { throw FlowPortfolioError.invalid("Repeated canonical stroke identity.") }
    let positions = Dictionary(uniqueKeysWithValues: basis.enumerated().map { ($0.element, $0.offset) })
    func indices(_ ids: [StrokeID]) throws -> [Int] {
      guard Set(ids).count == ids.count else { throw FlowPortfolioError.invalid("Duplicate canonical stroke label.") }
      return try ids.map { id in guard let index = positions[id] else { throw FlowPortfolioError.invalid("Foreign canonical stroke label.") }; return index }.sorted()
    }
    return try .init(id: id, createdAt: createdAt, candidateID: candidateID, parentRevisionID: parentRevisionID,
      action: action, affectedIndices: indices(affectedStrokeIDs), removedIndices: indices(removedStrokeIDs), modelID: nil,
      operationID: operationID, inheritedFromRevisionID: nil, historicalRecord: nil, probabilities: nil, threshold: nil,
      policy: nil, undoOperationIDs: undoOperationIDs, redoOperationIDs: redoOperationIDs)
  }
}

/// Invocation-local limits for one read of historical pruning records.
package struct FlowFeatureReadStatistics: Codable, Equatable, Sendable {
  package var decodedCapsules = 0
  package var decodedStrokeMatrices = 0
  package var reusedEncodedStrokeMatrices = 0
  package var metadataStrokeBytesSkipped: UInt64 = 0
  package var admittedBytes: UInt64 = 0
  package var admittedElements = 0
}
final class FlowFeatureReadBudget {
  private let maximumBytes: UInt64
  private let maximumElements: Int
  private var assets: [ExchangeDigest: ExchangeAsset] = [:]
  private var usedBytes: UInt64 = 0
  private var countedFeatures = Set<ExchangeDigest>()
  private var sharedStrokeBases = Set<ExchangeDigest>()
  private var usedElements = 0
  fileprivate var features: [ExchangeDigest: FlowPortfolioFeatureCapsule] = [:]
  fileprivate var rootStrokeJSONDigests: [ExchangeDigest: ExchangeDigest] = [:]
  var statistics = FlowFeatureReadStatistics()
  fileprivate let reusesEncodedStrokeBasis: Bool
  fileprivate var verifiedBytes: [ExchangeDigest: Data] = [:]
  private let maximumCachedBytes: Int
  private var cachedByteCount = 0
  private var cachedByteOrder: [ExchangeDigest] = []
  private final class Context {
    weak var files: VerifiedExchangeFiles?
    var assets = Set<ExchangeDigest>()
    init(_ files: VerifiedExchangeFiles) { self.files = files }
  }
  private var contexts: [ObjectIdentifier: Context] = [:]
  init(maximumBytes: UInt64 = 512 * 1024 * 1024, maximumElements: Int = 8_000_000,
    maximumCachedBytes: Int = 64 * 1024 * 1024, reusesEncodedStrokeBasis: Bool = true) {
    self.maximumBytes = maximumBytes; self.maximumElements = maximumElements
    self.maximumCachedBytes = max(0, maximumCachedBytes)
    self.reusesEncodedStrokeBasis = reusesEncodedStrokeBasis
  }
  func cacheVerified(_ bytes: Data, digest: ExchangeDigest) {
    guard verifiedBytes[digest] == nil, bytes.count <= maximumCachedBytes else { return }
    while cachedByteCount + bytes.count > maximumCachedBytes, !cachedByteOrder.isEmpty {
      let old = cachedByteOrder.removeFirst()
      if let removed = verifiedBytes.removeValue(forKey: old) { cachedByteCount -= removed.count }
    }
    verifiedBytes[digest] = bytes; cachedByteCount += bytes.count; cachedByteOrder.append(digest)
  }
  func verified(_ asset: ExchangeAsset, in files: VerifiedExchangeFiles) -> Bool {
    let context = contexts[ObjectIdentifier(files)]
    return context?.files === files && context?.assets.contains(asset.object) == true
  }
  func remember(_ asset: ExchangeAsset, in files: VerifiedExchangeFiles) {
    let key = ObjectIdentifier(files)
    let context: Context
    if let old = contexts[key], old.files === files { context = old }
    else { context = Context(files); contexts[key] = context }
    context.assets.insert(asset.object)
  }
  func admit(_ asset: ExchangeAsset) throws {
    if let old = assets[asset.object] {
      guard old == asset else { throw FlowPortfolioError.invalid("Conflicting exact JSON asset descriptor.") }; return
    }
    guard asset.byteLength <= maximumBytes - usedBytes else { throw FlowPortfolioError.unavailable("Frozen feature materialization budget exceeded.") }
    usedBytes += asset.byteLength; assets[asset.object] = asset
    statistics.admittedBytes += asset.byteLength
  }
  func admitFeature(_ asset: ExchangeAsset, value: FlowPortfolioFeatureCapsule) throws {
    guard !countedFeatures.contains(asset.object) else { return }
    let basis = value.rootFeatures?.object ?? asset.object
    let count = value.drawing.count + (sharedStrokeBases.contains(basis) ? 0 : value.strokes.reduce(0) { $0 + $1.count })
    guard count <= maximumElements - usedElements else { throw FlowPortfolioError.unavailable("Frozen historical feature budget exceeded.") }
    usedElements += count; countedFeatures.insert(asset.object); sharedStrokeBases.insert(basis)
    statistics.admittedElements += count
  }
}

enum FlowFeedbackReader {
  /// Pruning is the only historical answer that can change visible ink.
  /// Other preserved assessments stay in the generic Exchange archive.
  static func pruning(reference: FlowPortfolioFeedbackReference, id: UUID,
    package: ValidatedExchangePackage, budget: FlowFeatureReadBudget = .init()) throws -> FlowPortfolioPruneRevision {
    guard let index = package.index.known, index.kind == "feedback", index.requiredFeatures.isEmpty,
      index.roots.isEmpty, index.jobs.isEmpty, index.attempts.isEmpty,
      let assessment = package.assessments[reference.assessment], assessment.requiredFeatures.isEmpty,
      assessment.unsupportedReasons.isEmpty, assessment.identity == reference.assessment.identity else {
      throw FlowPortfolioError.unavailable("Unsupported exact feedback context.")
    }
    let record = try ExchangeJSON.validate(assessment.originalJSON)
    guard let question = record["question"] as? [String: Any], question["version"] as? String == "1",
      let reviewer = record["reviewer"] as? [String: Any], let answer = record["answer"] as? [String: Any],
      let answerType = answer["type"] as? String else { throw FlowPortfolioError.invalid("Feedback envelope fields.") }
    func decode<V: Decodable>(_ value: Any?, _ type: V.Type) throws -> V {
      guard let value else { throw FlowPortfolioError.invalid("Feedback field unavailable.") }
      return try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]))
    }
    let expected = "adaptiveplotter.flow-pruning"
    guard reference.ranking == nil, answerType == expected, question["id"] as? String == expected,
      question["text"] as? String == "Which original strokes should remain?",
      reviewer["kind"] as? String == "human", reviewer["id"] as? String == "local-operator",
      assessment.supersedes.isEmpty, assessment.targets.count == 1,
      case .asset(let target) = assessment.targets[0] else {
      throw FlowPortfolioError.invalid("Feedback task answer/question.")
    }
    guard let semantic = answer["value"] as? [String: Any],
      Set(semantic.keys).isSubset(of: ["id", "createdAt", "candidateID", "parentRevisionID", "action",
        "affectedStrokeIDs", "removedStrokeIDs", "operationID", "undoOperationIDs", "redoOperationIDs"]) else {
      throw FlowPortfolioError.unavailable("Unsupported pruning answer fields.")
    }
    let root = try feature(target, package: package, budget: budget)
    var prune = try decode(semantic, FlowCanonicalPruneAnswer.self).projection(basis: root.strokeIDs)
    guard prune.id == id, assessment.supportingAssets.count == 2, assessment.supportingAssets[0] == target else {
      throw FlowPortfolioError.invalid("Prune identity/feature target.")
    }
    let edit = try feature(assessment.supportingAssets[1], package: package, budget: budget)
    let region = try decode(record["regionOrStrokes"], ExchangeAsset.self)
    let regionBytes = try exactJSON(region, package: package, budget: budget, maximumBytes: 1024 * 1024)
    guard root.id == prune.candidateID, root.candidateID == prune.candidateID, root.removedIndices.isEmpty,
      edit.rootFeatures == target, edit.id == prune.id, edit.candidateID == prune.candidateID,
      edit.programDigest == root.programDigest, edit.strokeIDs == root.strokeIDs, edit.strokes == root.strokes,
      edit.removedIndices == prune.removedIndices,
      try JSONDecoder().decode([StrokeID].self, from: regionBytes) == root.strokeIDs,
      prune.affectedIndices.allSatisfy({ root.strokeIDs.indices.contains($0) }),
      prune.action != .modelProposal, prune.action != .inheritedSelection else {
      throw FlowPortfolioError.invalid("Prune stable-stroke feature basis.")
    }
    try package.files.revalidateSelected()
    prune.feedback = reference
    return prune
  }
}

extension FlowFeedbackReader {
  private static func requireJSONContext(_ asset: ExchangeAsset, package: ValidatedExchangePackage,
    budget: FlowFeatureReadBudget, maximumBytes: Int) throws {
    guard maximumBytes >= 0, asset.byteLength <= UInt64(maximumBytes),
      let index = package.index.known, index.kind == "feedback", index.requiredFeatures.isEmpty,
      asset.mediaType == "application/json", asset.encoding == "utf8-json",
      let indexed = index.assets.first(where: { $0.asset.object == asset.object }), indexed.asset == asset else {
      throw FlowPortfolioError.unavailable("Unsupported or unindexed exact JSON asset descriptor.")
    }
    try Task.checkCancellation(); try budget.admit(asset)
  }
  static func exactJSON(_ asset: ExchangeAsset, package: ValidatedExchangePackage,
    budget: FlowFeatureReadBudget, maximumBytes: Int = 128 * 1024 * 1024) throws -> Data {
    try requireJSONContext(asset, package: package, budget: budget, maximumBytes: maximumBytes)
    if let bytes = budget.verifiedBytes[asset.object], budget.verified(asset, in: package.files) {
      // ValidatedExchangePackage established these fingerprints through carrier
      // or catalog admission. Recheck this context before reusing exact bytes.
      try package.files.verify(asset.object)
      return bytes
    }
    let bytes = try package.files.record(asset.object, maximumBytes: maximumBytes)
    try asset.validate(bytes, maximumBytes: maximumBytes)
    budget.remember(asset, in: package.files)
    budget.cacheVerified(bytes, digest: asset.object)
    return bytes
  }
  static func feature(_ asset: ExchangeAsset, package: ValidatedExchangePackage, budget: FlowFeatureReadBudget = .init(), allowRootReference: Bool = true) throws -> FlowPortfolioFeatureCapsule {
    let cacheKey = asset.object
    let cached = budget.features[cacheKey]
    var value: FlowPortfolioFeatureCapsule
    var decodedBytes: Data?
    var verifiedBase: FlowPortfolioFeatureCapsule?
    var members: [String: Range<Int>]?
    if let cached {
      try requireJSONContext(asset, package: package, budget: budget, maximumBytes: 128 * 1024 * 1024)
      if budget.verified(asset, in: package.files) { try package.files.verify(asset.object) }
      else { _ = try exactJSON(asset, package: package, budget: budget) }
      value = cached
    } else {
      let bytes = try exactJSON(asset, package: package, budget: budget)
      decodedBytes = bytes
      members = budget.reusesEncodedStrokeBasis ? FlowFeatureJSON.members(bytes) : nil
      if let rootRange = members?["rootFeatures"], let strokeRange = members?["strokes"],
        bytes[rootRange.lowerBound] != 110 {
        let root = try JSONDecoder().decode(ExchangeAsset.self, from: bytes.subdata(in: rootRange))
        guard allowRootReference, root.object != asset.object else { throw FlowPortfolioError.invalid("Cyclic root feature basis.") }
        let base = try feature(root, package: package, budget: budget, allowRootReference: false)
        verifiedBase = base
        if let rootDigest = budget.rootStrokeJSONDigests[root.object],
          ExchangeDigest.hash(bytes.subdata(in: strokeRange)) == rootDigest {
          // The exact range is already syntax/type checked by the root's
          // full decode. Validate every remaining byte without parsing the
          // same large numeric matrix again for each retained mask.
          let metadata = FlowFeatureJSON.replacingVerifiedStrokeRange(strokeRange, in: bytes)
          value = try JSONDecoder().decode(FlowFeatureMetadata.self, from: metadata).capsule(strokes: base.strokes)
          budget.statistics.reusedEncodedStrokeMatrices += 1
          budget.statistics.metadataStrokeBytesSkipped += UInt64(strokeRange.count)
        } else {
          value = try decodeFeature(bytes, specialized: budget.reusesEncodedStrokeBasis)
          budget.statistics.decodedStrokeMatrices += 1
        }
      } else {
        value = try decodeFeature(bytes, specialized: budget.reusesEncodedStrokeBasis)
        budget.statistics.decodedStrokeMatrices += 1
      }
      budget.statistics.decodedCapsules += 1
    }
    let config = try exactJSON(value.extractor.record, package: package, budget: budget, maximumBytes: 1024 * 1024)
    let receipt = try exactJSON(value.producer.record, package: package, budget: budget, maximumBytes: 1024 * 1024)
    if let root = value.rootFeatures {
      guard allowRootReference, root.object != asset.object else { throw FlowPortfolioError.invalid("Cyclic root feature basis.") }
      let base = try verifiedBase ?? feature(root, package: package, budget: budget, allowRootReference: false)
      guard base.rootFeatures == nil, base.id == value.candidateID, base.candidateID == value.candidateID,
        base.sourceID == value.sourceID, base.programDigest == value.programDigest, base.strokeIDs == value.strokeIDs,
        base.recipe == value.recipe,
        base.producer.id == value.producer.id, base.producer.version == value.producer.version, base.producer.record == value.producer.record,
        base.extractor.id == value.extractor.id, base.extractor.version == value.extractor.version, base.extractor.record == value.extractor.record,
        base.strokes == value.strokes else { throw FlowPortfolioError.invalid("Edited features differ from their exact stable stroke basis.") }
      // Native verification can be established after temporary capture, during
      // retention/admission. Keep each observed flag; the exact basis receipts
      // and numerical vectors above must still agree.
      // Value-semantic arrays share the verified root's storage. Distinct mask
      // drawing features/answers remain independently cached and validated.
      value.strokes = base.strokes
    }
    if cached == nil {
      guard value.profile == "adaptiveplotter.flow-features/3", value.requiredFeatures.isEmpty,
        (value.rootFeatures == nil) == (value.id == value.candidateID),
        value.id != value.candidateID || value.removedIndices.isEmpty, value.strokeIDs.count == value.strokes.count,
        Set(value.strokeIDs).count == value.strokeIDs.count, value.strokes.count <= 10_000,
        value.drawing.count == FlowArtistFeatures.drawingCount,
        value.strokes.allSatisfy({ $0.count == FlowArtistFeatures.strokeCount }),
        value.drawing.allSatisfy({ $0.isFinite && abs($0) <= 100 }),
        value.strokes.allSatisfy({ $0.allSatisfy { $0.isFinite && abs($0) <= 100 } }),
        value.recipe.values.allSatisfy({ $0.isFinite && (0...1).contains($0) }),
        Set(value.removedIndices).count == value.removedIndices.count,
        value.removedIndices.allSatisfy({ value.strokeIDs.indices.contains($0) }),
        value.extractor.id == "adaptiveplotter.flow-features", value.extractor.version == FlowArtistFeatures.revision,
        !value.producer.id.isEmpty, !value.producer.version.isEmpty else { throw FlowPortfolioError.invalid("Malformed or unsupported feature basis.") }
      guard try JSONDecoder().decode(FlowFeatureExtractorConfiguration.self, from: config) == .current else { throw FlowPortfolioError.unavailable("Unsupported extractor configuration.") }
      _ = try ExchangeJSON.validate(receipt)
      if value.rootFeatures == nil, let bytes = decodedBytes,
        let strokeRange = members?["strokes"] {
        budget.rootStrokeJSONDigests[asset.object] = .hash(bytes.subdata(in: strokeRange))
      }
    }
    try budget.admitFeature(asset, value: value)
    budget.features[cacheKey] = value
    return value
  }
}
