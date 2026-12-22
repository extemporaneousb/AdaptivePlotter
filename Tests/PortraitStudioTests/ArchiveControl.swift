import DrawingLibrary
import Foundation
import PlotterModel
import PortraitCore
import PortraitLibrary
import Testing

/// A0 is a one-way fixture. Never recreate expected evidence from the reader
/// under test or acquire a writer lease on the pinned catalog.
enum ArchiveControl {
  private struct Manifest: Decodable {
    struct Observations: Decodable { let clean: String }
    let files: [String: String]
    let observations: Observations
  }

  struct Pins: Decodable {
    struct Session: Decodable {
      let id: UUID
      let candidates: [FlowPortfolioCandidate]
      let pruneRevisions: [FlowPortfolioPruneRevision]
      struct Ranking: Decodable {
        let id: UUID
        let orderedGroups: [[UUID]]
        let feedback: FlowPortfolioFeedbackReference?
      }
      struct Choice: Decodable {
        let id: UUID
        let candidateID: UUID
        let offeredCandidateIDs: [UUID]
        let feedback: FlowPortfolioFeedbackReference?
      }
      let rankings: [Ranking]
      let choices: [Choice]
    }
    struct Geometry: Decodable {
      let program: String
      let producer: String
      let orderedIDs: [StrokeID]
      let input: SourceLink<ImageInputRef>
      let parent: SourceLink<DrawingRef>
      let reference: DrawingRef?
    }
    let snapshot: Session
    let drawings: [String: Geometry]
    let photo: String
  }

  @discardableResult static func copy(_ variant: String, to root: URL) throws -> Pins {
    let env = ProcessInfo.processInfo.environment
    let pin = try #require(env["STUDIO_ARCHIVE_PIN"])
    let base = try #require(env["STUDIO_BASELINE_ROOT"])
    try #require(base.hasPrefix("/") && !variant.contains("/") && !variant.hasPrefix("."))
    let archive = URL(fileURLWithPath: base).appendingPathComponent("archive")
    let bytes = try Data(contentsOf: archive.appendingPathComponent("manifest.json"))
    try #require(DrawingArtifactCoding.sha256(bytes) == pin)
    let manifest = try JSONDecoder().decode(Manifest.self, from: bytes)
    let prefix = variant + "/"
    let expected = manifest.files.filter { $0.key.hasPrefix(prefix) }
    try #require(!expected.isEmpty)
    let fm = FileManager.default
    try fm.copyItem(at: archive.appendingPathComponent("fixtures/" + variant), to: root)
    var observed = [String: String]()
    for path in try fm.subpathsOfDirectory(atPath: root.path) {
      let file = root.appendingPathComponent(path)
      let info = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
      try #require(info.isSymbolicLink != true)
      if info.isDirectory == true { continue }
      try #require(info.isRegularFile == true)
      observed[prefix + path] = try DrawingArtifactCoding.sha256(Data(contentsOf: file))
    }
    try #require(observed == expected)
    return try JSONDecoder().decode(Pins.self, from: Data(manifest.observations.clean.utf8))
  }
}
