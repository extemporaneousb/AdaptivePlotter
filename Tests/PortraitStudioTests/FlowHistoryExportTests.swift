import DrawingLibrary
import Foundation
import PortraitCore
@testable import PortraitLibrary
import Testing

@Suite("Read-only historical Flow export")
struct FlowHistoryExportTests {
  private let files = FileManager.default
  private let kind = "adaptiveplotter.flow-historical-archive/1"

  enum Fault: CaseIterable, Sendable {
    case foreignSnapshot, foreignRecord, brokenPredecessor, duplicatePath, corruptObject, corruptRecord
  }

  // Synthetic domain bytes exercise the decoder without installing a portfolio writer.
  private func fixture(in root: URL, fault: Fault? = nil) async throws -> (UUID, [String: Data]) {
    let id = UUID()
    let opaque = Data([0xFF, 0x00, 0x80, 0x11])
    let object = DrawingArtifactCoding.sha256(opaque)
    let start = try DrawingEditFixture.json([
      "schemaVersion": 1, "sequence": 0,
      "portfolioID": (fault == .foreignRecord ? UUID() : id).uuidString,
      "delta": ["choices": [["id": UUID().uuidString]]]
    ])
    let first = DrawingArtifactCoding.sha256(start)
    let end = try DrawingEditFixture.json([
      "schemaVersion": 1, "sequence": 1, "portfolioID": id.uuidString,
      "previousRecordSHA256": fault == .brokenPredecessor ? object : first,
      "delta": ["fits": [["sha256": object]]]
    ])
    let last = DrawingArtifactCoding.sha256(end)
    let head: [String: Any] = ["schemaVersion": 2, "portfolioID": id.uuidString, "revision": 1, "recordSHA256": last]
    var expected = [
      "portfolio.json": try DrawingEditFixture.json(head), "records/" + first: start,
      "records/" + last: end, "objects/" + object: opaque
    ]
    var artifacts = expected.map { ["path": "/missing/old-tree/" + $0.key, "sha256": DrawingArtifactCoding.sha256($0.value)] }
    if fault == .duplicatePath { artifacts.append(artifacts[0]) }
    let plan = try DrawingEditFixture.json([
      "profile": "adaptiveplotter.personal-flow-recovery/1", "head": head, "artifacts": artifacts,
      "snapshot": ["id": (fault == .foreignSnapshot ? UUID() : id).uuidString, "fits": "obsolete"]
    ])
    let assets = try (Array(expected.values) + [plan]).map { bytes -> DrawingLibraryClosureAsset in
      let asset = try ExchangeAsset(bytes: bytes, mediaType: "application/octet-stream", encoding: "opaque")
      return .init(descriptor: .init(asset: asset), bytes: bytes)
    }
    let payload = try DrawingEditFixture.json(["profile": kind, "plan": DrawingArtifactCoding.sha256(plan)])
    let library = DrawingLibrary(directoryURL: root)
    try await library.commitRecords([.init(kind: kind, id: id, payload: payload, assets: assets.map(\.descriptor.asset.object))],
      assets: assets)
    await library.closeLibrary()
    if fault == .corruptRecord || fault == .corruptObject {
      let digest = fault == .corruptRecord ? first : object
      let file = root.appendingPathComponent("objects/sha256/" + digest)
      var data = try Data(contentsOf: file)
      data[0] ^= 1
      try data.write(to: file, options: .atomic)
    }
    expected["writer.lock"] = Data()
    return (id, expected)
  }

  private func hashes(_ root: URL) throws -> [String: String] {
    var result = [String: String]()
    for path in try files.subpathsOfDirectory(atPath: root.path) {
      let url = root.appendingPathComponent(path)
      let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
      try #require(info.isSymbolicLink != true)
      if info.isDirectory == true { continue }
      try #require(info.isRegularFile == true)
      result[path] = DrawingArtifactCoding.sha256(try Data(contentsOf: url))
    }
    return result
  }

  @Test("Export preserves every byte, does not open obsolete paths and cannot overwrite a Library or an earlier export")
  func exactTree() async throws {
    let root = DrawingEditFixture.root()
    defer { try? files.removeItem(at: root) }
    let source = root.appendingPathComponent("source")
    let output = root.appendingPathComponent("export")
    let (id, expected) = try await fixture(in: source)
    let before = try hashes(source)
    let reader = DrawingLibrary(directoryURL: source)
    try await FlowHistoryExport.exportArchive(id: id, library: reader, to: output)
    await #expect(throws: (any Error).self) {
      try await FlowHistoryExport.exportArchive(id: id, library: reader, to: output)
    }
    await #expect(throws: (any Error).self) {
      try await FlowHistoryExport.exportArchive(id: id, library: reader, to: source.appendingPathComponent("export"))
    }
    await #expect(throws: (any Error).self) {
      try await FlowHistoryExport.exportArchive(id: UUID(), library: reader, to: root.appendingPathComponent("missing"))
    }
    await reader.closeLibrary()
    #expect(try hashes(output) == expected.mapValues(DrawingArtifactCoding.sha256))
    #expect(try hashes(source) == before)
    #expect(try files.contentsOfDirectory(atPath: root.path).sorted() == ["export", "source"])
  }

  @Test("Corruption and inconsistent identity leave neither output nor staged files", arguments: Fault.allCases)
  func refuse(fault: Fault) async throws {
    let root = DrawingEditFixture.root()
    defer { try? files.removeItem(at: root) }
    let source = root.appendingPathComponent("source")
    let (id, _) = try await fixture(in: source, fault: fault)
    let before = try hashes(source)
    let reader = DrawingLibrary(directoryURL: source)
    await #expect(throws: (any Error).self) {
      try await FlowHistoryExport.exportArchive(id: id, library: reader, to: root.appendingPathComponent("export"))
    }
    await reader.closeLibrary()
    #expect(try hashes(source) == before)
    #expect(try files.contentsOfDirectory(atPath: root.path) == ["source"])
  }

  @Test("Exact pre-cutover export tree from a disposable Library clone",
    .enabled(if: ProcessInfo.processInfo.environment["STUDIO_ARCHIVE_PIN"] != nil))
  func pinnedExport() async throws {
    struct Manifest: Decodable {
      struct Observations: Decodable { let exports: [String: String] }
      let observations: Observations
    }
    let root = DrawingEditFixture.root()
    defer { try? files.removeItem(at: root) }
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    let source = root.appendingPathComponent("source")
    let output = root.appendingPathComponent("export")
    try ArchiveControl.copy("clean", to: source)
    let base = try #require(ProcessInfo.processInfo.environment["STUDIO_BASELINE_ROOT"])
    let manifest = URL(fileURLWithPath: base).appendingPathComponent("archive/manifest.json")
    let expected = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifest)).observations.exports
    let before = try hashes(source)
    let reader = DrawingLibrary(directoryURL: source)
    let records = try await reader.records(kind: kind)
    try #require(records.count == 1)
    try await FlowHistoryExport.exportArchive(id: records[0].id, library: reader, to: output)
    await reader.closeLibrary()
    #expect(try hashes(output) == expected)
    #expect(try hashes(source) == before)
  }
}
