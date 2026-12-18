import Foundation
import DrawingLibrary
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
import Testing

@Suite("DX09 portable canonical feedback", .serialized, .enabled(if: ArchivedFeedbackFixture.enabled))
struct DrawingExchangePortableFeedbackTests {
  @Test("The ranking capsule contains the answer and its software marker targets that exact revision")
  func canonicalRankingAndMarker() async throws {
    let root = DrawingExchangeFeedbackFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try ArchivedFeedbackFixture(directory: root)
    let rank = try #require(fixture.pins.snapshot.rankings.first)
    let ref = try await fixture.reference("ranking", rank.id)
    try #require(ref == rank.feedback)
    let original = try await fixture.library.feedback(ref.publication)
    let capsuleRef = try #require(ref.ranking)
    let capsule = try #require(original.rankingCapsules[capsuleRef])
    #expect(capsule.responseKind == "ranking")
    let targets = try #require(original.assessments[ref.assessment]?.targets)
    try #require(targets.count == 1)
    if case .rankingCapsule(let target) = targets[0] { #expect(target == capsuleRef) }
    else { Issue.record("Software marker did not target exact human capsule") }
    let marker = try #require(original.assessments[ref.assessment])
    #expect(marker.supersedes.isEmpty && marker.answerType == "adaptiveplotter.recorded-ranking-revision")
    let decoded = try FlowFeedbackReader.value(FlowPortfolioRanking.self, reference: ref, id: rank.id, package: original)
    #expect(decoded == rank)
    await fixture.library.closeLibrary()
  }

  @Test("Closed feedback reopens byte-for-byte without source records or programs")
  func offlineFeatureOnly() async throws {
    let root = DrawingExchangeFeedbackFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let directory = root.appendingPathComponent("original")
    let fixture = try ArchivedFeedbackFixture(directory: directory)
    let rank = try #require(fixture.pins.snapshot.rankings.first)
    let ref = try await fixture.reference("ranking", rank.id)
    try #require(ref == rank.feedback)
    let original = try await fixture.library.feedback(ref.publication)
    let originalBytes = try Dictionary(uniqueKeysWithValues: original.files.entries.keys.map { ($0, try original.files.record(at: $0)) })
    let exported = root.appendingPathComponent("feedback.zip")
    try await fixture.library.exportFeedback(ref.publication, to: exported)
    await fixture.library.closeLibrary()
    try FileManager.default.removeItem(at: directory)
    let offline = DrawingLibrary(directoryURL: root.appendingPathComponent("offline"))
    let imported = try await offline.mountFeedback(from: exported)
    #expect(imported == ref.publication)
    let package = try await offline.feedback(imported)
    #expect(package.index.originalJSON == original.index.originalJSON)
    #expect(package.drawings.isEmpty)
    #expect(!package.files.entries.keys.contains { $0.hasPrefix("data/photos/") || $0.hasPrefix("data/inputs/") || $0.hasPrefix("data/drawings/") })
    for (path, entry) in original.files.entries {
      #expect(package.files.entries[path]?.digest == entry.digest)
      #expect(try package.files.record(at: path) == originalBytes[path])
    }
    let decoded: FlowPortfolioRanking = try FlowFeedbackReader.value(FlowPortfolioRanking.self, reference: ref, id: rank.id, package: package)
    #expect(decoded.orderedGroups == rank.orderedGroups && !decoded.skipped && !decoded.neither)
    #expect(try await offline.drawings().entries.isEmpty)
    await offline.closeLibrary()
  }

  @Test("The archived choice retains its exact offered candidates and the observed feature basis")
  func choiceAndFeatureFacts() async throws {
    let root = DrawingExchangeFeedbackFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try ArchivedFeedbackFixture(directory: root)
    let choice = try #require(fixture.pins.snapshot.choices.first)
    let ref = try await fixture.reference("choice", choice.id)
    let package = try await fixture.library.feedback(ref.publication)
    let decoded = try FlowFeedbackReader.value(FlowPortfolioChoice.self, reference: ref, id: choice.id, package: package)
    #expect(decoded == choice)
    let candidate = try #require(fixture.pins.snapshot.candidates.first { $0.id == choice.candidateID })
    let drawing = try await fixture.library.drawing(try #require(candidate.drawing))
    let capsule = try await fixture.feature(candidate.id, in: package)
    #expect(capsule.strokeIDs == drawing.program.strokes.map(\.id))
    #expect(capsule.recipe == candidate.recipe && capsule.strokes.count == capsule.strokeIDs.count)
    #expect(capsule.programDigest.description == candidate.programHash)
    #expect(capsule.producer.id == drawing.producer.id && capsule.producer.version == drawing.producer.version)
    #expect(capsule.producer.record.object == ExchangeDigest.hash(drawing.producer.originalJSON))
    #expect(!capsule.producer.nativeVerified && !capsule.extractor.nativeVerified)
    #expect(capsule.extractor.version == FlowArtistFeatures.revision)
    await fixture.library.closeLibrary()
  }

  @Test("Preserved feedback does not acquire Flow meaning through an unknown question, adapter or marker answer", arguments: ["question", "adapter", "answer"])
  func strictTaskReader(field: String) async throws {
    let root = DrawingExchangeFeedbackFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try ArchivedFeedbackFixture(directory: root)
    let rank = try #require(fixture.pins.snapshot.rankings.first)
    let ref = try await fixture.reference("ranking", rank.id)
    try #require(ref == rank.feedback)
    let original = try await fixture.library.feedback(ref.publication)
    var files: [String: Data] = [:]
    for path in original.files.entries.keys where path.hasPrefix("data/") { files[path] = try original.files.record(at: path) }
    let path = "data/assessments/" + ref.assessment.issuer.uuidString.lowercased() + "/" + ref.assessment.revision.uuidString.lowercased() + ".json"
    let prior = try #require(files[path])
    var object = try #require(JSONSerialization.jsonObject(with: prior) as? [String: Any])
    switch field {
    case "question":
      var value = try #require(object["question"] as? [String: Any]); value["id"] = "example.other-question"; object["question"] = value
    case "adapter":
      var value = try #require(object["reviewer"] as? [String: Any]); value["id"] = "example.other-adapter"; object["reviewer"] = value
    default:
      var value = try #require(object["answer"] as? [String: Any]); value["type"] = "example.other-answer"; object["answer"] = value
    }
    let changed = try DrawingExchangeFeedbackFixture.json(object)
    files[path] = changed
    let index = try #require(files["data/exchange.json"])
    files["data/exchange.json"] = Data(String(decoding: index, as: UTF8.self).replacingOccurrences(of: ref.assessment.digest.description, with: ExchangeDigest.hash(changed).description).utf8)
    let prepared = try FlowFeedbackCarrier.prepare(files)
    defer { try? FileManager.default.removeItem(at: prepared.temporaryRoot) }
    let selected = FlowPortfolioFeedbackReference(publication: DrawingLibraryFeedbackRef(publication: prepared.package),
      assessment: .init(issuer: ref.assessment.issuer, revision: ref.assessment.revision, digest: .hash(changed)), ranking: ref.ranking)
    #expect(prepared.package.assessments[selected.assessment]?.originalJSON == changed)
    #expect(throws: (any Error).self) { try FlowFeedbackReader.value(FlowPortfolioRanking.self, reference: selected, id: rank.id, package: prepared.package) }
    await fixture.library.closeLibrary()
  }

  @Test("Feature-only task pruning answers preserve semantic edits without local transport references")
  func pruneAnswerIsSemanticOnly() async throws {
    let root = DrawingExchangeFeedbackFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try ArchivedFeedbackFixture(directory: root)
    let revisions = Array(fixture.pins.snapshot.pruneRevisions.prefix(2))
    let candidate = try #require(fixture.pins.snapshot.candidates.first)
    let task = try await fixture.combined()
    let publication = DrawingLibraryFeedbackRef(publication: task)
    let forbidden: Set<String> = ["drawing", "feedback", "historicalRecord", "publication", "archiveURL", "libraryURL", "affectedIndices", "removedIndices"]
    let basis = try await fixture.library.drawing(try #require(candidate.drawing)).program.strokes.map(\.id)
    func transportKeys(_ value: Any) -> Set<String> {
      if let object = value as? [String: Any] {
        return Set(object.keys).intersection(forbidden).union(object.values.reduce(into: Set<String>()) { $0.formUnion(transportKeys($1)) })
      }
      if let values = value as? [Any] { return values.reduce(into: Set<String>()) { $0.formUnion(transportKeys($1)) } }
      return []
    }
    for revision in revisions {
      let originalRef = try await fixture.reference("prune", revision.id)
      let ref = FlowPortfolioFeedbackReference(publication: publication, assessment: originalRef.assessment, ranking: nil)
      let assessment = try #require(task.assessments[ref.assessment])
      let record = try #require(JSONSerialization.jsonObject(with: assessment.originalJSON) as? [String: Any])
      let answer = try #require(record["answer"] as? [String: Any])
      let value = try #require(answer["value"] as? [String: Any])
      #expect(transportKeys(value).isEmpty)
      let semantic = try JSONDecoder().decode(FlowCanonicalPruneAnswer.self, from: DrawingExchangeFeedbackFixture.json(value))
      #expect(semantic.affectedStrokeIDs == revision.affectedIndices.map { basis[$0] })
      #expect(semantic.removedStrokeIDs == revision.removedIndices.map { basis[$0] })
      let decoded: FlowPortfolioPruneRevision = try FlowFeedbackReader.value(FlowPortfolioPruneRevision.self, reference: ref, id: revision.id, package: task)
      #expect(decoded.action == revision.action && decoded.affectedIndices == revision.affectedIndices)
      #expect(decoded.removedIndices == revision.removedIndices && decoded.parentRevisionID == revision.parentRevisionID)
      #expect(decoded.operationID == revision.operationID)
      #expect(decoded.undoOperationIDs == revision.undoOperationIDs && decoded.redoOperationIDs == revision.redoOperationIDs)
      #expect(decoded.drawing == nil && decoded.historicalRecord == nil)
    }
    #expect(task.drawings.isEmpty)
    #expect(!task.files.entries.keys.contains { $0.hasPrefix("data/drawings/") || $0.hasPrefix("data/photos/") || $0.hasPrefix("data/inputs/") })
    #expect(task.index.known?.assets.allSatisfy { !["image/png", "image/jpeg"].contains($0.asset.mediaType) } == true)
    await fixture.library.closeLibrary()
  }

  @Test("A freshly rehashed predecessor chain remains preservable but rejects unsupported or divergent task meaning", arguments: ["intact", "required-feature", "response", "presentation-order", "feature-basis"])
  func strictPredecessorChain(mutation: String) async throws {
    let root = DrawingExchangeFeedbackFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try ArchivedFeedbackFixture(directory: root)
    let rank = try #require(fixture.pins.snapshot.rankings.first)
    let ref = try await fixture.reference("ranking", rank.id)
    try #require(ref == rank.feedback)
    let package = try await fixture.library.feedback(ref.publication)
    let predecessor = try #require(ref.ranking)
    var files: [String: Data] = [:]
    for path in package.files.entries.keys where path.hasPrefix("data/") { files[path] = try package.files.record(at: path) }
    let rankingPath = "data/rankings/" + predecessor.issuer.uuidString.lowercased() + "/" + predecessor.revision.uuidString.lowercased() + ".json"
    let old = try #require(files[rankingPath])
    var ranking = try #require(JSONSerialization.jsonObject(with: old) as? [String: Any])
    switch mutation {
    case "intact": break
    case "required-feature": ranking["requiredFeatures"] = ["example.unknown-predecessor/1"]
    case "response": ranking["response"] = ["kind": "future-response"]
    default:
      var presentations = try #require(ranking["presentations"] as? [[String: Any]])
      try #require(presentations.count >= 2)
      if mutation == "presentation-order" { presentations.swapAt(0, 1) }
      else { presentations[0]["features"] = presentations[1]["features"] }
      ranking["presentations"] = presentations
    }
    let changed = try DrawingExchangeFeedbackFixture.json(ranking)
    files[rankingPath] = changed
    let priorPath = "data/assessments/" + ref.assessment.issuer.uuidString.lowercased() + "/" + ref.assessment.revision.uuidString.lowercased() + ".json"
    let marker = try #require(files[priorPath])
    let prior = Data(String(decoding: marker, as: UTF8.self).replacingOccurrences(of: predecessor.digest.description,
      with: ExchangeDigest.hash(changed).description).utf8)
    files[priorPath] = prior
    let priorRef = AssessmentRef(issuer: ref.assessment.issuer, revision: ref.assessment.revision, digest: .hash(prior))
    // The pinned fixture has one response. Make a successor in this disposable
    // test package only, keeping its task, offered order and features intact.
    let next = UUID(), nextMarker = UUID(), issuer = predecessor.issuer
    func wire<T: Encodable>(_ value: T) throws -> Any {
      try JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(value))
    }
    var successor = try ExchangeJSON.validate(old)
    var navigation = try #require(successor["flowNavigation"] as? [String: Any])
    navigation["id"] = next.uuidString
    navigation["supersedesID"] = rank.id.uuidString
    successor["flowNavigation"] = navigation
    successor["ref"] = try wire(ExchangeIdentity(issuer: issuer, revision: next))
    let bytes = try DrawingExchangeFeedbackFixture.json(successor)
    let exact = RankingCapsuleRef(issuer: issuer, revision: next, digest: .hash(bytes))
    files["data/rankings/" + issuer.uuidString.lowercased() + "/" + next.uuidString.lowercased() + ".json"] = bytes
    var event = try ExchangeJSON.validate(marker)
    event["ref"] = try wire(ExchangeIdentity(issuer: issuer, revision: nextMarker))
    event["supersedes"] = try wire([priorRef])
    event["targets"] = [["kind": "ranking-capsule", "ref": try wire(exact)]]
    event["answer"] = ["type": "adaptiveplotter.recorded-ranking-revision", "value": try wire(exact)]
    let current = try DrawingExchangeFeedbackFixture.json(event)
    files["data/assessments/" + issuer.uuidString.lowercased() + "/" + nextMarker.uuidString.lowercased() + ".json"] = current
    let assessment = AssessmentRef(issuer: issuer, revision: nextMarker, digest: .hash(current))
    var index = try ExchangeJSON.validate(try #require(files["data/exchange.json"]))
    index["assessments"] = try wire([assessment])
    index["rankingCapsules"] = try wire([exact])
    files["data/exchange.json"] = try DrawingExchangeFeedbackFixture.json(index)
    let rebuilt = try FlowFeedbackCarrier.prepare(files)
    defer { try? FileManager.default.removeItem(at: rebuilt.temporaryRoot) }
    let selected = FlowPortfolioFeedbackReference(publication: DrawingLibraryFeedbackRef(publication: rebuilt.package),
      assessment: assessment, ranking: exact)
    let exactPredecessor = RankingCapsuleRef(issuer: predecessor.issuer, revision: predecessor.revision, digest: .hash(changed))
    #expect(rebuilt.package.rankingCapsules[exactPredecessor]?.originalJSON == changed)
    #expect(rebuilt.package.assessments[assessment]?.supersedes == [priorRef])
    if mutation == "intact" {
      let decoded = try FlowFeedbackReader.value(FlowPortfolioRanking.self, reference: selected, id: next, package: rebuilt.package)
      #expect(decoded.supersedesID == rank.id && decoded.orderedGroups == rank.orderedGroups)
    } else {
      #expect(throws: (any Error).self) {
        try FlowFeedbackReader.value(FlowPortfolioRanking.self, reference: selected, id: next, package: rebuilt.package)
      }
    }
    await fixture.library.closeLibrary()
  }

  @Test("Nested producer descriptors require exact registered JSON semantics despite identical bytes", arguments: ["mediaType", "encoding"])
  func nestedExactAssetDescriptor(field: String) async throws {
    let root = DrawingExchangeFeedbackFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try ArchivedFeedbackFixture(directory: root)
    let rank = try #require(fixture.pins.snapshot.rankings.first)
    let ref = try await fixture.reference("ranking", rank.id)
    try #require(ref == rank.feedback)
    let package = try await fixture.library.feedback(ref.publication)
    let id = try #require(rank.orderedGroups.first?.first)
    let capsule = try await fixture.feature(id, in: package)
    let asset = try capsule.asset
    let positive = try FlowFeedbackReader.feature(asset, package: package)
    #expect(positive.producer.record == capsule.producer.record)
    let featureBytes = try package.files.record(asset.object)
    let mismatch = try ExchangeAsset(bytes: featureBytes, mediaType: "application/json", encoding: "opaque")
    #expect(mismatch.object == asset.object && mismatch.byteLength == asset.byteLength)
    #expect(throws: (any Error).self) { try FlowFeedbackReader.feature(mismatch, package: package) }
    #expect(throws: (any Error).self) {
      try FlowFeedbackReader.feature(asset, package: package, budget: FlowFeatureReadBudget(maximumBytes: 1))
    }
    var files: [String: Data] = [:]
    for path in package.files.entries.keys where path.hasPrefix("data/") { files[path] = try package.files.record(at: path) }
    let indexBytes = try #require(files["data/exchange.json"])
    var index = try #require(JSONSerialization.jsonObject(with: indexBytes) as? [String: Any])
    var descriptors = try #require(index["assets"] as? [[String: Any]])
    let position = try #require(descriptors.firstIndex { $0["object"] as? String == capsule.producer.record.object.description })
    descriptors[position][field] = field == "mediaType" ? "application/octet-stream" : "opaque"
    index["assets"] = descriptors
    files["data/exchange.json"] = try DrawingExchangeFeedbackFixture.json(index)
    let changed = try FlowFeedbackCarrier.prepare(files)
    defer { try? FileManager.default.removeItem(at: changed.temporaryRoot) }
    // Core can preserve this descriptor and JSON bytes; the owning Flow task
    // must not silently substitute its nested receipt's original descriptor.
    #expect(try changed.package.files.record(capsule.producer.record.object) == package.files.record(capsule.producer.record.object))
    #expect(throws: (any Error).self) { try FlowFeedbackReader.feature(asset, package: changed.package) }
    let selected = FlowPortfolioFeedbackReference(publication: DrawingLibraryFeedbackRef(publication: changed.package), assessment: ref.assessment, ranking: ref.ranking)
    #expect(throws: (any Error).self) {
      try FlowFeedbackReader.value(FlowPortfolioRanking.self, reference: selected, id: rank.id, package: changed.package)
    }
    await fixture.library.closeLibrary()
  }

}
