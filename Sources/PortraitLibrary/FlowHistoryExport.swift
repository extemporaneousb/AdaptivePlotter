import DrawingLibrary
import Foundation
import PortraitCore

/// Recreate the exact archived tree using only the selected Library's digest-verified
/// assets. The historical machine's paths, choices and models are never opened.
package enum FlowHistoryExport {
  private static let kind = "adaptiveplotter.flow-historical-archive/1"
  private static let invalid = DrawingExchangeError.malformed("Invalid historical Flow archive")
  private struct Plan: Decodable {
    struct Snapshot: Decodable { let id: UUID }
    struct Artifact: Decodable { let path: String; let sha256: ExchangeDigest }
    let profile: String
    let snapshot: Snapshot
    let head: Head
    let artifacts: [Artifact]
  }
  private struct Head: Decodable, Equatable {
    let schemaVersion: Int
    let portfolioID: UUID
    let revision: Int
    let recordSHA256: ExchangeDigest
  }
  private struct Record: Decodable {
    let schemaVersion: Int
    let portfolioID: UUID
    let sequence: Int
    let previousRecordSHA256: ExchangeDigest?
  }

  package static func exportArchive(id: UUID, library: DrawingLibrary, to destination: URL) async throws {
    let files = FileManager.default
    let output = destination.standardizedFileURL
    let parent = output.deletingLastPathComponent().resolvingSymlinksInPath()
    guard !files.fileExists(atPath: output.path),
      !parent.pathComponents.starts(with: library.directoryURL.standardizedFileURL.resolvingSymlinksInPath().pathComponents)
    else { throw DrawingExchangeError.malformed("Choose a new export directory outside the Library.") }
    let key = DrawingLibraryRecordKey(kind: kind, id: id)
    guard let row = try await library.record(key) else { throw DrawingExchangeError.missingAsset("Historical Flow archive") }
    let inventory = try ExchangeJSON.validate(row.payload)
    guard inventory["profile"] as? String == kind, let hash = inventory["plan"] as? String,
      row.photos.isEmpty, row.drawings.isEmpty, row.inputs.isEmpty else { throw invalid }
    let digest = try ExchangeDigest(hash)
    guard row.assets.contains(digest) else { throw invalid }
    let bytes = try await library.asset(digest, maximumBytes: 16 << 20)
    let decoder = JSONDecoder()
    let plan = try decoder.decode(Plan.self, from: bytes)
    guard plan.profile == "adaptiveplotter.personal-flow-recovery/1", plan.snapshot.id == id,
      plan.head.portfolioID == id, (1...2).contains(plan.head.schemaVersion),
      plan.artifacts.count <= 10_000, plan.head.revision >= 0, plan.head.revision < plan.artifacts.count,
      Set(row.assets) == Set(plan.artifacts.map(\.sha256) + [digest]) else { throw invalid }

    // Stage privately beside the destination. A broken final record must not
    // expose a partial archive or cause cleanup of a pre-existing directory.
    let staging = parent.appendingPathComponent(".flow-export-" + UUID().uuidString, isDirectory: true)
    try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: staging) }
    var names = Set<String>()
    var records = [ExchangeDigest: Record]()
    for item in plan.artifacts {
      try Task.checkCancellation()
      let path = item.path.split(separator: "/").suffix(2).map(String.init)
      let relative: String
      if path.last == "portfolio.json" {
        relative = "portfolio.json"
      } else {
        guard path.count == 2, let folder = path.first, folder == "objects" || folder == "records",
          path.last == item.sha256.description else { throw invalid }
        relative = folder + "/" + item.sha256.description
      }
      guard names.insert(relative).inserted else { throw invalid }
      let raw = try await library.asset(item.sha256, maximumBytes: 128 << 20)
      if relative == "portfolio.json" {
        guard try decoder.decode(Head.self, from: raw) == plan.head else { throw invalid }
      } else if path.first == "records" {
        let record = try decoder.decode(Record.self, from: raw)
        guard record.schemaVersion == 1, record.portfolioID == id else { throw invalid }
        records[item.sha256] = record
      }
      let file = staging.appendingPathComponent(relative)
      try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try raw.write(to: file, options: .withoutOverwriting)
    }
    guard names.contains("portfolio.json"), records.count == plan.head.revision + 1 else { throw invalid }
    var cursor: ExchangeDigest? = plan.head.recordSHA256
    for sequence in (0...plan.head.revision).reversed() {
      guard let hash = cursor, let record = records.removeValue(forKey: hash), record.sequence == sequence else { throw invalid }
      cursor = record.previousRecordSHA256
    }
    guard cursor == nil, try await library.record(key) == row else { throw invalid }
    // This empty legacy administrative file grants no current ownership.
    try Data().write(to: staging.appendingPathComponent("writer.lock"), options: .withoutOverwriting)
    try Task.checkCancellation()
    try files.moveItem(at: staging, to: output)
  }
}
