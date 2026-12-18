import DrawingLibrary
import Foundation
import PortraitCore
@testable import PortraitLibrary
import Testing

/// Only the digest-checked synthetic A0 archive is accepted. Read selected
/// locators and published assets from a clone without restoring any session.
struct ArchivedFeedbackFixture {
  static let enabled = ProcessInfo.processInfo.environment["STUDIO_ARCHIVE_PIN"] != nil
  let library: DrawingLibrary
  let pins: ArchiveControl.Pins

  init(directory: URL) throws {
    let pins = try ArchiveControl.copy("clean", to: directory)
    try #require(pins.snapshot.pruneRevisions.count == 5)
    self.pins = pins
    library = DrawingLibrary(directoryURL: directory)
  }

  private struct Row<Value: Decodable>: Decodable { let value: Value }
  private struct Locator: Decodable { let id: UUID; let feedback: FlowPortfolioFeedbackReference }
  private struct Feature: Decodable { let id: UUID; let asset: ExchangeAsset }
  private struct TaskLocator: Decodable { let publication: DrawingLibraryFeedbackRef }

  func reference(_ category: String, _ id: UUID) async throws -> FlowPortfolioFeedbackReference {
    let key = DrawingLibraryRecordKey(kind: "adaptiveplotter.flow-" + category + "/2", id: id)
    let row = try #require(try await library.record(key))
    let locator = try JSONDecoder().decode(Row<Locator>.self, from: row.payload).value
    try #require(locator.id == id)
    return locator.feedback
  }

  func combined() async throws -> ValidatedExchangePackage {
    let rows = try await library.records(kind: "adaptiveplotter.flow-training/2")
    try #require(rows.count == 1)
    let task = try JSONDecoder().decode(Row<TaskLocator>.self, from: rows[0].payload).value
    return try await library.feedback(task.publication)
  }

  func asset(_ id: UUID) async throws -> ExchangeAsset {
    let row = try #require(try await library.record(.init(kind: "adaptiveplotter.flow-features/2", id: id)))
    let item = try JSONDecoder().decode(Row<Feature>.self, from: row.payload).value
    try #require(item.id == id)
    return item.asset
  }

  func feature(_ id: UUID, in package: ValidatedExchangePackage) async throws -> FlowPortfolioFeatureCapsule {
    let locator = try await asset(id)
    let value = try FlowFeedbackReader.feature(locator, package: package)
    try #require(value.id == id)
    return value
  }
}

/// Repack mutated synthetic evidence in private temporary storage only.
struct FlowPreparedFeedback {
  let package: ValidatedExchangePackage
  let temporaryRoot: URL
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
