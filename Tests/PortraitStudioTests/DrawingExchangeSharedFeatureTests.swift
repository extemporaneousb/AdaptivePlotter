import Foundation
import DrawingLibrary
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
import Testing

@Suite("Shared immutable prune feature basis", .serialized, .enabled(if: ArchivedFeedbackFixture.enabled))
struct DrawingExchangeSharedFeatureTests {
@Test("Distinct prune answers share a verified immutable stroke basis within the materialization budget")
func sharedPruneStrokeBasis() async throws {
  let root = DrawingExchangeFeedbackFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
  let fixture = try ArchivedFeedbackFixture(directory: root)
  let first = fixture.pins.snapshot.pruneRevisions[0]
  let second = fixture.pins.snapshot.pruneRevisions[1]
  let package = try await fixture.combined()
  let base = try await fixture.feature(first.candidateID, in: package)
  let a = try await fixture.feature(first.id, in: package)
  let b = try await fixture.feature(second.id, in: package)
  let budget = FlowFeatureReadBudget(maximumElements: base.strokes.count * FlowArtistFeatures.strokeCount + FlowArtistFeatures.drawingCount * 3)
  let rootValue = try FlowFeedbackReader.feature(base.asset, package: package, budget: budget)
  let firstValue = try FlowFeedbackReader.feature(a.asset, package: package, budget: budget)
  let secondValue = try FlowFeedbackReader.feature(b.asset, package: package, budget: budget)
  #expect(firstValue.id != secondValue.id && firstValue.removedIndices == secondValue.removedIndices)
  #expect(first.action == .remove && second.action == .completeTarget && second.parentRevisionID == first.id)
  #expect(firstValue.rootFeatures == secondValue.rootFeatures && firstValue.rootFeatures != nil)
  let p0 = rootValue.strokes.withUnsafeBufferPointer { Int(bitPattern: $0.baseAddress) }
  let p1 = firstValue.strokes.withUnsafeBufferPointer { Int(bitPattern: $0.baseAddress) }
  let p2 = secondValue.strokes.withUnsafeBufferPointer { Int(bitPattern: $0.baseAddress) }
  #expect(p0 == p1 && p0 == p2)
  #expect(package.assessments.values.filter { $0.answerType == "adaptiveplotter.flow-pruning" }.count == 2)
  await fixture.library.closeLibrary()
}

@Test("Root reuse preserves observed verification status but requires exact producer identity and receipt",
  arguments: ["observed-status", "producer-id", "producer-version", "producer-receipt"])
func provenanceBasis(change: String) async throws {
  let root = DrawingExchangeFeedbackFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
  let fixture = try ArchivedFeedbackFixture(directory: root)
  let prune = fixture.pins.snapshot.pruneRevisions[0]
  let ref = try await fixture.reference("prune", prune.id)
  let original = try await fixture.library.feedback(ref.publication)
  let base = try await fixture.feature(prune.candidateID, in: original)
  let mask = try await fixture.feature(prune.id, in: original)
  var object = try ExchangeJSON.validate(DrawingArtifactCoding.encoder().encode(mask))
  var producer = try #require(object["producer"] as? [String: Any])
  switch change {
  case "observed-status":
    producer["nativeVerified"] = !mask.producer.nativeVerified
    var extractor = try #require(object["extractor"] as? [String: Any])
    extractor["nativeVerified"] = !mask.extractor.nativeVerified
    object["extractor"] = extractor
  case "producer-id": producer["id"] = mask.producer.id + ".different"
  case "producer-version": producer["version"] = mask.producer.version + ".different"
  default:
    producer["record"] = try JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(mask.extractor.record))
  }
  object["producer"] = producer
  let changed = try JSONDecoder().decode(FlowPortfolioFeatureCapsule.self, from: DrawingExchangeFeedbackFixture.json(object))
  let asset = try changed.asset
  var files: [String: Data] = [:]
  for entry in original.files.entries.values where entry.path.hasPrefix("data/") {
    files[entry.path] = try original.files.record(at: entry.path, maximumBytes: 128 * 1024 * 1024)
  }
  files["data/objects/sha256/" + asset.object.description] = try DrawingArtifactCoding.encoder().encode(changed)
  var index = try ExchangeJSON.validate(try #require(files["data/exchange.json"]))
  var descriptors = try #require(index["assets"] as? [[String: Any]])
  descriptors.append(try #require(JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(ExchangeAssetDescriptor(asset: asset))) as? [String: Any]))
  index["assets"] = descriptors
  files["data/exchange.json"] = try DrawingExchangeFeedbackFixture.json(index)
  let prepared = try FlowFeedbackCarrier.prepare(files)
  defer { try? FileManager.default.removeItem(at: prepared.temporaryRoot) }
  if change == "observed-status" {
    let value = try FlowFeedbackReader.feature(asset, package: prepared.package)
    #expect(value.strokes == base.strokes)
    #expect(value.producer.nativeVerified != base.producer.nativeVerified)
    #expect(value.extractor.nativeVerified != base.extractor.nativeVerified)
    #expect(value.producer.record == base.producer.record)
  } else {
    #expect(throws: (any Error).self) { try FlowFeedbackReader.feature(asset, package: prepared.package) }
  }
  await fixture.library.closeLibrary()
}

@Test("A mask capsule cannot substitute different vectors or shape for its pinned root", arguments: [false, true])
func mismatchedSharedPruneBasis(shape: Bool) async throws {
  let root = DrawingExchangeFeedbackFixture.root(); defer { try? FileManager.default.removeItem(at: root) }
  let fixture = try ArchivedFeedbackFixture(directory: root)
  let prune = fixture.pins.snapshot.pruneRevisions[0]
  let ref = try await fixture.reference("prune", prune.id)
  let original = try await fixture.library.feedback(ref.publication)
  var bad = try await fixture.feature(prune.id, in: original)
  if shape { bad.strokes.removeLast() } else { bad.strokes[0][0] += 0.125 }
  let bytes = try DrawingArtifactCoding.encoder().encode(bad), asset = try bad.asset
  var files: [String: Data] = [:]
  for entry in original.files.entries.values where entry.path.hasPrefix("data/") {
    files[entry.path] = try original.files.record(at: entry.path, maximumBytes: 128 * 1024 * 1024)
  }
  files["data/objects/sha256/" + asset.object.description] = bytes
  var index = try ExchangeJSON.validate(try #require(files["data/exchange.json"]))
  var descriptors = try #require(index["assets"] as? [[String: Any]])
  descriptors.append(try #require(JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(ExchangeAssetDescriptor(asset: asset))) as? [String: Any]))
  index["assets"] = descriptors
  files["data/exchange.json"] = try DrawingExchangeFeedbackFixture.json(index)
  let prepared = try FlowFeedbackCarrier.prepare(files)
  defer { try? FileManager.default.removeItem(at: prepared.temporaryRoot) }
  #expect(throws: (any Error).self) { try FlowFeedbackReader.feature(asset, package: prepared.package) }
  await fixture.library.closeLibrary()
}

}
