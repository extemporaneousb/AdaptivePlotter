import Drawing
import DrawingLibrary
import Foundation
import PlotterModel
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Private corpus through Studio models", .serialized)
@MainActor struct StudioCorpusWorkflowTests {
  @Test("Studio saves the actual edited Drawing, exports a pinned snapshot and revokes pending capture on deletion")
  func correctionAndControls() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory.appendingPathComponent("Library", isDirectory: true))
    try await library.open()
    let controls = StudioCorpusReviewModel(library: library)
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches)
    let original = try await sketches.retain(DrawingEditFixture.value(), reason: "synthetic edit")
    try sketches.selectLoaded(original)
    await controls.setRetention(true)
    let editor = try #require(browser.beginEdit())
    await editor.load()
    editor.remove([original.program.strokes[0].id])
    #expect(await editor.save())
    let child = try #require(editor.savedDrawing)
    let childRef = try #require(child.reference)
    #expect(browser.finishEdit(editor))

    await controls.refresh()
    let history = try await library.corpusHistory()
    #expect(controls.summaries.count == history.count && controls.detail == nil)
    let attempts = history.compactMap { record -> CorpusAttempt? in
      if case .attempt(let attempt) = record { return attempt }
      return nil
    }
    let basis = try #require(attempts.first { $0.origin == .retainedBaseline })
    let result = try #require(attempts.first { $0.outcome == .corrected })
    #expect(basis.drawing == original.reference && result.drawing == childRef)
    #expect(result.program == child.program && result.parents == [basis.id])
    #expect(history.contains { record in
      if case .assessment(let value) = record {
        return value.author == .human && value.answer == .correction(from: basis.id, to: result.id)
      }
      return false
    })
    controls.selected = result.id
    await controls.loadSelection()
    #expect(controls.detail?.id == result.id)
    controls.dismissReview()
    #expect(controls.selected == nil && controls.detail == nil)

    controls.cutoff = Date().addingTimeInterval(1)
    await controls.freeze()
    let snapshot = try #require(controls.exports.first)
    let copy = directory.appendingPathComponent("Export")
    await controls.exportSnapshot(snapshot.digest, to: copy)
    #expect(controls.verified?.digest == snapshot.digest && controls.verified?.recordCount == history.count)
    let ownedFile = copy.appendingPathComponent("user-note.txt")
    let originalBytes = Data("unrelated file".utf8)
    try originalBytes.write(to: ownedFile)
    await controls.exportSnapshot(snapshot.digest, to: copy)
    #expect(try Data(contentsOf: ownedFile) == originalBytes)
    try FileManager.default.removeItem(at: ownedFile)
    let forbidden = library.directoryURL.appendingPathComponent("Copy")
    await controls.exportSnapshot(snapshot.digest, to: forbidden)
    #expect(!FileManager.default.fileExists(atPath: forbidden.path))
    controls.expectedDigest = String(repeating: "a", count: 64)
    await controls.verify(at: copy)
    #expect(controls.verified == nil)
    controls.expectedDigest = snapshot.digest.description
    await controls.verify(at: copy)
    #expect(controls.verified?.recordCount == history.count)

    let stale = try #require(await PortraitCorpusCapture.begin(library, status: browser.corpusCaptureStatus))
    await controls.erase(nil)
    #expect(controls.enabled == false && controls.summaries.isEmpty && controls.exports.isEmpty && controls.detail == nil)
    await controls.setRetention(true)
    await stale.finish(rejecting: CancellationError())
    #expect(browser.corpusCaptureStatus.issue == .consentChanged)
    #expect(try await library.corpusHistory().isEmpty)
    #expect(try await library.drawing(childRef).program == child.program)
    await library.closeLibrary()
  }

  @Test("Private review reopens the managed snapshot inventory and can revoke or erase damaged data")
  func damagedPrivateInventory() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let libraryDirectory = directory.appendingPathComponent("Library", isDirectory: true)
    let library = DrawingLibrary(directoryURL: libraryDirectory)
    try await library.open()
    let consent = try #require(try await library.setCorpusRetentionEnabled(true))
    let record = UUID()
    try await library.retainCorpusAttempt(.init(id: record, provenance: nil, document: nil,
      program: nil, diagnostics: [.init(code: "test-failure", detail: "Synthetic failed invocation.")],
      outcome: .failed), consent: consent)
    let cutoff = Date().addingTimeInterval(1)
    for offset in 0..<8 {
      _ = try await library.freezeCorpus(includedAsOf: cutoff.addingTimeInterval(Double(offset)))
    }
    await #expect(throws: CorpusError.self) {
      _ = try await library.freezeCorpus(includedAsOf: cutoff.addingTimeInterval(8))
    }
    let managed = try await library.managedCorpusExports()
    #expect(managed.count == 8)
    let broken = try #require(managed.first)
    let interrupted = try #require(managed.last)
    try Data("corrupt".utf8).write(to: broken.directory.appendingPathComponent("manifest.json"))
    let recordName = "record-" + record.uuidString.lowercased() + ".json"
    try FileManager.default.removeItem(at: interrupted.directory.appendingPathComponent(recordName))
    try FileManager.default.removeItem(at: libraryDirectory
      .appendingPathComponent("private-corpus/records", isDirectory: true).appendingPathComponent(recordName))
    await library.closeLibrary()

    let reopened = DrawingLibrary(directoryURL: libraryDirectory)
    try await reopened.open()
    let controls = StudioCorpusReviewModel(library: reopened)
    await controls.refresh()
    #expect(controls.enabled == true && controls.summaries.map(\.id) == [record])
    #expect(controls.detail == nil && controls.exports.count == 8)
    #expect(controls.exports.contains { $0.digest == broken.digest && $0.manifest == nil })
    controls.selected = record
    await controls.loadSelection()
    #expect(controls.detail == nil && controls.detailUnavailable)

    let copy = directory.appendingPathComponent("Interrupted copy")
    await controls.exportSnapshot(interrupted.digest, to: copy)
    #expect(FileManager.default.fileExists(atPath: copy.path))
    #expect(!FileManager.default.fileExists(atPath: copy.appendingPathComponent("manifest.json").path))
    #expect(!FileManager.default.fileExists(atPath: copy.appendingPathComponent(recordName).path))
    await controls.verify(at: copy, pin: interrupted.digest)
    #expect(controls.verified == nil)
    let siblings = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    #expect(!siblings.contains { $0.hasPrefix(".private-corpus-") })

    await controls.eraseSnapshot(broken.digest)
    #expect(controls.exports.count == 7 && !controls.exports.contains { $0.digest == broken.digest })
    await controls.setRetention(false)
    #expect(controls.enabled == false && controls.selected == nil && controls.detail == nil)
    await controls.erase(nil)
    #expect(controls.summaries.isEmpty && controls.exports.isEmpty && controls.detail == nil)
    #expect(try await reopened.corpusConsent() == nil)
    await reopened.closeLibrary()
  }

  @Test("Canceling after the first payload or published manifest removes only owned export files",
    arguments: [StudioCorpusReviewModel.ExportCheckpoint.firstRecordWritten, .manifestPublished], [false, true])
  func cancelPrivateExport(boundary: StudioCorpusReviewModel.ExportCheckpoint, preserveUnrelatedFile: Bool) async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory.appendingPathComponent("Library", isDirectory: true))
    try await library.open()
    let consent = try #require(try await library.setCorpusRetentionEnabled(true))
    for _ in 0..<2 {
      try await library.retainCorpusAttempt(.init(id: UUID(), provenance: nil, document: nil,
        program: nil, diagnostics: [.init(code: "test-failure", detail: "Synthetic failed invocation.")],
        outcome: .failed), consent: consent)
    }
    let gate = DrawingEditCommitGate()
    defer { gate.release() }
    let controls = StudioCorpusReviewModel(library: library, exportCheckpoint: { current in
      if current == boundary {
        _ = await Task.detached { try? gate.hold() }.value
      }
    })
    controls.cutoff = Date().addingTimeInterval(1)
    await controls.freeze()
    let frozen = try #require(controls.exports.first)
    let destination = directory.appendingPathComponent("Canceled export")
    let task = Task { await controls.exportSnapshot(frozen.digest, to: destination) }
    try #require(await gate.waitUntilHeld())
    let written = try FileManager.default.contentsOfDirectory(atPath: destination.path)
    switch boundary {
    case .firstRecordWritten:
      #expect(written.count == 1 && written.first?.hasPrefix("record-") == true)
    case .manifestPublished:
      #expect(written.count == 3 && written.contains("manifest.json"))
      let read = try CorpusSnapshot.verify(directory: destination, expected: frozen.digest, materializeRecords: false)
      #expect(read.recordCount == 2)
    }
    let sidecar = destination.appendingPathComponent("user-note.txt")
    let text = Data("Keep this exact file".utf8)
    if preserveUnrelatedFile { try text.write(to: sidecar) }
    controls.cancelExport()
    gate.release()
    await task.value
    #expect(controls.verified == nil && controls.result?.contains("canceled") == true)
    if preserveUnrelatedFile {
      #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["user-note.txt"])
      #expect(try Data(contentsOf: sidecar) == text)
    } else {
      #expect(!FileManager.default.fileExists(atPath: destination.path))
    }
    let siblings = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    #expect(!siblings.contains { $0.hasPrefix(".private-corpus-") })
    #expect(try await library.managedCorpusExports().map(\.digest) == [frozen.digest])
    await library.closeLibrary()
  }
}
