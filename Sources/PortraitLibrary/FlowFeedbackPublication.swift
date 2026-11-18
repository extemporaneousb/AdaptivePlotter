import Foundation
import DrawingLibrary
import PortraitCore
import PortraitArtists
import PlotterModel

extension FlowPortfolioStore {
  func featureSupport(_ bytes: Data) throws -> ExchangeAsset {
    let asset = try ExchangeAsset(bytes: bytes, mediaType: "application/json", encoding: "utf8-json")
    featureSupportingAssets[asset.object] = bytes
    return asset
  }
  func featureClosureAssets() throws -> [DrawingLibraryClosureAsset] {
    var result = try featureSupportingAssets.values.map { bytes in
      DrawingLibraryClosureAsset(descriptor: .init(asset: try ExchangeAsset(bytes: bytes, mediaType: "application/json", encoding: "utf8-json")), bytes: bytes)
    }
    for capsule in featureCapsules.values {
      result.append(.init(descriptor: .init(asset: try capsule.asset), bytes: try DrawingArtifactCoding.encoder().encode(capsule)))
    }
    return result
  }
  func readFeature(_ asset: ExchangeAsset, expectedID: UUID? = nil, candidateID: UUID? = nil) async throws -> FlowPortfolioFeatureCapsule {
    let bytes = try await storage.library.asset(asset.object, maximumBytes: 128 * 1024 * 1024)
    try asset.validate(bytes, maximumBytes: 128 * 1024 * 1024)
    let value = try JSONDecoder().decode(FlowPortfolioFeatureCapsule.self, from: bytes)
    guard value.profile == "adaptiveplotter.flow-features/3", value.requiredFeatures.isEmpty, expectedID == nil || value.id == expectedID,
      candidateID == nil || value.candidateID == candidateID,
      value.strokeIDs.count == value.strokes.count, Set(value.strokeIDs).count == value.strokeIDs.count,
      value.drawing.count == FlowArtistFeatures.drawingCount, value.strokes.count <= 10_000,
      value.strokes.allSatisfy({ $0.count == FlowArtistFeatures.strokeCount }),
      (value.drawing + value.strokes.flatMap { $0 }).allSatisfy({ $0.isFinite && abs($0) <= 100 }),
      Set(value.removedIndices).count == value.removedIndices.count,
      value.removedIndices.allSatisfy({ value.strokeIDs.indices.contains($0) }),
      value.extractor.id == "adaptiveplotter.flow-features", value.extractor.version == FlowArtistFeatures.revision else {
      throw FlowPortfolioError.invalid("Unsupported or malformed frozen feature basis.")
    }
    let configuration = try await readFeedbackAsset(value.extractor.record)
    guard try JSONDecoder().decode(FlowFeatureExtractorConfiguration.self, from: configuration) == .current else {
      throw FlowPortfolioError.unavailable("Frozen feature extractor configuration is unsupported.")
    }
    _ = try ExchangeJSON.validate(await readFeedbackAsset(value.producer.record))
    return value
  }
  func readFeedbackAsset(_ asset: ExchangeAsset) async throws -> Data {
    let bytes = try await storage.library.asset(asset.object, maximumBytes: 128 * 1024 * 1024)
    try asset.validate(bytes, maximumBytes: 128 * 1024 * 1024); return bytes
  }

  private func feedbackFeatureAssets(_ item: FlowPortfolioPresentationItem, root includedRoot: FlowPortfolioFeatureCapsule? = nil) async throws
    -> (value: FlowPortfolioFeatureCapsule, assets: [(ExchangeAsset, Data)]) {
    let value = try await featureCapsule(candidateID: item.candidateID, revisionID: item.revisionID)
    var assets = [(try value.asset, try DrawingArtifactCoding.encoder().encode(value))]
    if let root = value.rootFeatures {
      let original: FlowPortfolioFeatureCapsule
      if let includedRoot { original = includedRoot }
      else { original = try await featureCapsule(candidateID: value.candidateID) }
      guard try original.asset == root else { throw FlowPortfolioError.invalid("Exact root feature basis changed.") }
      if includedRoot == nil { assets.append((root, try DrawingArtifactCoding.encoder().encode(original))) }
    }
    for asset in [value.producer.record, value.extractor.record] {
      let bytes: Data
      if let local = featureSupportingAssets[asset.object] { bytes = local }
      else { bytes = try await readFeedbackAsset(asset) }
      assets.append((asset, bytes))
    }
    return (value, assets)
  }

  /// Package canonical human responses and exact feature dependencies.
  func prepareFeedback(next: inout FlowPortfolioSnapshot) async throws -> FlowPreparedFeedback? {
    let newChoices = next.choices.filter { $0.feedback == nil }
    let newRanks = next.rankings.filter { $0.feedback == nil }
    let newPrunes = next.pruneRevisions.filter { $0.feedback == nil && $0.action != .modelProposal && $0.action != .inheritedSelection }
    guard !newChoices.isEmpty || !newRanks.isEmpty || !newPrunes.isEmpty else { return nil }
    var files: [String: Data] = [:], descriptors: [ExchangeDigest: ExchangeAssetDescriptor] = [:]
    var assessments: [AssessmentRef] = [], rankings: [RankingCapsuleRef] = []
    var pointers: [UUID: (AssessmentRef, RankingCapsuleRef?)] = [:]
    func object<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(value)) }
    func json(_ value: [String: Any]) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) }
    func addAsset(_ asset: ExchangeAsset, bytes: Data) throws {
      try asset.validate(bytes, maximumBytes: 128 * 1024 * 1024)
      let descriptor = ExchangeAssetDescriptor(asset: asset)
      if let old = descriptors[asset.object], old != descriptor { throw FlowPortfolioError.invalid("Feedback asset descriptor conflict.") }
      descriptors[asset.object] = descriptor; files["data/objects/sha256/" + asset.object.description] = bytes
    }
    func localAsset(_ bytes: Data) throws -> ExchangeAsset {
      let asset = try ExchangeAsset(bytes: bytes, mediaType: "application/json", encoding: "utf8-json")
      try addAsset(asset, bytes: bytes); return asset
    }
    func identity(_ id: UUID) throws -> Any { try object(ExchangeIdentity(issuer: state.id, revision: id)) }
    func timestamp(_ date: Date) throws -> Any { try object(ExchangeTimestamp(wallTime: ISO8601DateFormatter().string(from: date))) }
    func question(_ id: String, _ text: String) -> [String: Any] { ["id": id, "version": "1", "text": text] }
    let human: [String: Any] = ["kind": "human", "id": "local-operator"]
    func assessment(id: UUID, date: Date, target: [String: Any], answerType: String, answer: Any,
      support: [ExchangeAsset], region: ExchangeAsset? = nil, previous: [AssessmentRef] = [], administrative: Bool = false) throws -> AssessmentRef {
      let reviewer: [String: Any]
      if administrative { reviewer = ["kind": "algorithm", "id": "adaptiveplotter.flow-feedback-adapter", "version": "1"] }
      else { reviewer = human }
      let questionID = administrative ? "adaptiveplotter.recorded-ranking-revision" : answerType
      let questionText: String
      if administrative { questionText = "Recorded ranking revision" }
      else if answerType == "adaptiveplotter.flow-choice" { questionText = "Which offered direction did you choose?" }
      else { questionText = "Which original strokes should remain?" }
      let wireIdentity = try identity(id)
      let wireTime = try timestamp(date)
      let wireSupport = try object(support)
      let wirePrevious = try object(previous)
      let wireQuestion = question(questionID, questionText)
      let wireAnswer: [String: Any] = ["type": answerType, "value": answer]
      var record: [String: Any] = ["profile": "adaptiveplotter.assessment/1", "requiredFeatures": [String](),
        "ref": wireIdentity, "targets": [target], "reviewer": reviewer, "question": wireQuestion,
        "time": wireTime, "answer": wireAnswer, "supportingAssets": wireSupport, "supersedes": wirePrevious]
      if let region { record["regionOrStrokes"] = try object(region) }
      let bytes = try json(record), ref = AssessmentRef(issuer: state.id, revision: id, digest: .hash(bytes))
      _ = try ExchangeAssessment(originalJSON: bytes)
      files["data/assessments/" + state.id.uuidString.lowercased() + "/" + id.uuidString.lowercased() + ".json"] = bytes
      assessments.append(ref); return ref
    }
    for choice in newChoices {
      var support: [ExchangeAsset] = []
      for item in choice.offeredItems {
        let resolved = try await feedbackFeatureAssets(item)
        for (asset, bytes) in resolved.assets { try addAsset(asset, bytes: bytes) }
        support.append(try resolved.value.asset)
      }
      guard let selected = choice.offeredItems.firstIndex(where: { $0.id == choice.selectedItemID }) else { throw FlowPortfolioError.invalid("Choice target missing.") }
      let ref = try assessment(id: choice.id, date: choice.createdAt, target: ["kind": "asset", "asset": try object(support[selected])],
        answerType: "adaptiveplotter.flow-choice", answer: object(FlowCanonicalChoiceAnswer(choice)), support: support)
      pointers[choice.id] = (ref, nil)
    }
    for prune in newPrunes {
      guard let candidate = next.candidates.first(where: { $0.id == prune.candidateID }) else { throw FlowPortfolioError.invalid("Prune candidate missing.") }
      let baseAssets = try await feedbackFeatureAssets(.init(id: candidate.id, candidateID: candidate.id, revisionID: nil, sourceID: candidate.sourceID, removedIndices: []))
      for (asset, bytes) in baseAssets.assets { try addAsset(asset, bytes: bytes) }
      let base = baseAssets.value
      let editedAssets = try await feedbackFeatureAssets(.init(id: prune.id, candidateID: candidate.id, revisionID: prune.id, sourceID: candidate.sourceID, removedIndices: prune.removedIndices), root: base)
      for (asset, bytes) in editedAssets.assets { try addAsset(asset, bytes: bytes) }
      let edited = editedAssets.value
      let region = try localAsset(DrawingArtifactCoding.encoder().encode(base.strokeIDs))
      let ref = try assessment(id: prune.id, date: prune.createdAt, target: ["kind": "asset", "asset": try object(base.asset)],
        answerType: "adaptiveplotter.flow-pruning", answer: object(FlowCanonicalPruneAnswer(prune, basis: base.strokeIDs)), support: [base.asset, edited.asset], region: region)
      pointers[prune.id] = (ref, nil)
    }
    for rank in newRanks {
      guard let presentation = next.presentations.first(where: { $0.id == rank.presentationID }) else { throw FlowPortfolioError.invalid("Ranking presentation missing.") }
      var shown: [[String: Any]] = []
      for item in presentation.items {
        let resolved = try await feedbackFeatureAssets(item)
        for (asset, bytes) in resolved.assets { try addAsset(asset, bytes: bytes) }
        let value = resolved.value
        shown.append(["id": item.id.uuidString.lowercased(), "features": try object(value.asset),
          "producer": ["id": value.producer.id, "version": value.producer.version, "record": value.producer.record.object.description],
          "extractor": ["id": value.extractor.id, "version": value.extractor.version, "record": value.extractor.record.object.description]])
      }
      let navigation = FlowRankingNavigation(id: rank.id, createdAt: rank.createdAt, presentationID: rank.presentationID, supersedesID: rank.supersedesID)
      let ranked = Set(rank.orderedGroups.flatMap { $0 }), all = Set(presentation.items.map(\.id))
      let response: [String: Any], required: [String]
      if rank.neither { response = ["kind": "neither"]; required = [ExchangeRankingCapsule.neitherFeature] }
      else if rank.skipped { response = ["kind": "skip", "reason": "Operator skipped this presentation."]; required = [] }
      else if ranked == all { response = ["kind": "ranking", "groups": rank.orderedGroups.map { $0.map { $0.uuidString.lowercased() } }]; required = [] }
      else { response = ["kind": "partial-ranking", "groups": rank.orderedGroups.map { $0.map { $0.uuidString.lowercased() } }, "unranked": presentation.items.filter { !ranked.contains($0.id) }.map { $0.id.uuidString.lowercased() }]; required = [ExchangeRankingCapsule.partialRankingFeature] }
      let record: [String: Any] = ["profile": "adaptiveplotter.feature-ranking/1", "requiredFeatures": required, "ref": try identity(rank.id),
        "geometry": "omitted", "limitations": "Features only; no geometry re-extraction or arbitrary future image labels.", "createdAt": try timestamp(rank.createdAt), "reviewer": human,
        "question": question("adaptiveplotter.flow-ranking", "Which offered directions do you prefer?"), "presentations": shown, "response": response,
        "flowNavigation": try object(navigation), "flowPresentation": try object(presentation)]
      let bytes = try json(record), capsule = RankingCapsuleRef(issuer: state.id, revision: rank.id, digest: .hash(bytes))
      _ = try ExchangeRankingCapsule(originalJSON: bytes)
      files["data/rankings/" + state.id.uuidString.lowercased() + "/" + rank.id.uuidString.lowercased() + ".json"] = bytes; rankings.append(capsule)
      var previous: [AssessmentRef] = []
      if let supersedes = rank.supersedesID {
        guard let prior = next.rankings.first(where: { $0.id == supersedes }), prior.presentationID == rank.presentationID,
          let exact = prior.feedback else { throw FlowPortfolioError.invalid("Ranking supersession scope or prior marker unavailable.") }
        let package = try await storage.library.feedback(exact.publication)
        for entry in package.files.entries.values where entry.path.hasPrefix("data/") && entry.path != "data/exchange.json" {
          let old = try package.files.record(at: entry.path, maximumBytes: 128 * 1024 * 1024)
          if let existing = files[entry.path], existing != old { throw FlowPortfolioError.invalid("Feedback closure conflict.") }; files[entry.path] = old
        }
        for descriptor in package.index.known?.assets ?? [] {
          if let old = descriptors[descriptor.asset.object], old != descriptor { throw FlowPortfolioError.invalid("Feedback descriptor conflict.") }; descriptors[descriptor.asset.object] = descriptor
        }
        previous = [exact.assessment]
      }
      let marker = try assessment(id: UUID(), date: rank.createdAt, target: ["kind": "ranking-capsule", "ref": try object(capsule)],
        answerType: "adaptiveplotter.recorded-ranking-revision", answer: object(capsule), support: [], previous: previous, administrative: true)
      pointers[rank.id] = (marker, capsule)
    }
    // Display-only previews are excluded from training manifests.
    for value in try await storage.closureAssets(previewArtifacts.values.map(\.image)) {
      let asset = value.descriptor.asset
      if let old = descriptors[asset.object], old != value.descriptor { throw FlowPortfolioError.invalid("Preview descriptor conflict.") }
      try asset.validate(value.bytes, maximumBytes: 128 * 1024 * 1024)
      descriptors[asset.object] = value.descriptor; files["data/objects/sha256/" + asset.object.description] = value.bytes
    }
    let index: [String: Any] = ["profile": "adaptiveplotter.exchange/1", "requiredFeatures": [String](), "kind": "feedback", "roots": [String](),
      "includedAsOf": ISO8601DateFormatter().string(from: Date()), "attempts": [String](), "assessments": try object(assessments),
      "rankingCapsules": try object(rankings), "assets": try object(descriptors.values.sorted { $0.asset.object.description < $1.asset.object.description })]
    files["data/exchange.json"] = try json(index)
    let prepared = try FlowFeedbackCarrier.prepare(files)
    let publication = DrawingLibraryFeedbackRef(publication: prepared.package)
    for (id, refs) in pointers {
      let pointer = FlowPortfolioFeedbackReference(publication: publication, assessment: refs.0, ranking: refs.1)
      if let i = next.choices.firstIndex(where: { $0.id == id }) { next.choices[i].feedback = pointer }
      if let i = next.pruneRevisions.firstIndex(where: { $0.id == id }) { next.pruneRevisions[i].feedback = pointer }
      if let i = next.rankings.firstIndex(where: { $0.id == id }) { next.rankings[i].feedback = pointer }
    }
    return prepared
  }
}

enum FlowFeedbackCarrier {
  static func prepare(_ files: [String: Data]) throws -> FlowPreparedFeedback {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("flow-feedback-" + UUID().uuidString.lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    var success = false; defer { if !success { try? FileManager.default.removeItem(at: root) } }
    let bag = root.appendingPathComponent("bag", isDirectory: true)
    for (path, bytes) in files {
      guard path.hasPrefix("data/"), !path.split(separator: "/").contains("..") else { throw FlowPortfolioError.invalid("Feedback path.") }
      let target = bag.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try bytes.write(to: target, options: .atomic)
    }
    let bagit = Data("BagIt-Version: 1.0\nTag-File-Character-Encoding: UTF-8\n".utf8)
    let manifest = Data(files.keys.sorted().map { ExchangeDigest.hash(files[$0]!).description + "  " + $0 + "\n" }.joined().utf8)
    try bagit.write(to: bag.appendingPathComponent("bagit.txt")); try manifest.write(to: bag.appendingPathComponent("manifest-sha256.txt"))
    try Data((ExchangeDigest.hash(bagit).description + "  bagit.txt\n" + ExchangeDigest.hash(manifest).description + "  manifest-sha256.txt\n").utf8).write(to: bag.appendingPathComponent("tagmanifest-sha256.txt"))
    let staged = try DrawingExchangeCarrier.stageDirectory(bag, stagingParent: root)
    let package = try ExchangeAdmission.validate(staged); success = true
    return .init(package: package, temporaryRoot: root)
  }
}
