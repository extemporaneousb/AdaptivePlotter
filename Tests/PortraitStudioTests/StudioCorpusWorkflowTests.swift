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
  @Test("The mounted A/B question retains exact ordered artwork; silence, Skip, correction, Kill and Undo stay distinct")
  func populationFeedback() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let model = PortraitAuthoringModel(directory: directory, library: library)
    let controls = StudioCorpusReviewModel(library: library)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Private synthetic source")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let sheet = try #require(model.population.sheet)
    let round = sheet.record.summary.id
    let session = PopulationPairSession()

    await session.sample(model, round: round)
    let beforeConsent = try #require(session.shown)
    await controls.setRetention(true)
    #expect(controls.enabled == true)
    // The ticket exists before the mount task gets a turn.
    await session.expose(model, sheet: sheet, ticket: beforeConsent.id)
    #expect(try await library.corpusHistory().isEmpty)
    await session.answer(.skip, ticket: beforeConsent.id, model: model)
    #expect(try await library.corpusHistory().isEmpty)

    await session.sample(model, round: round)
    let unanswered = try #require(session.shown)
    await session.expose(model, sheet: sheet, ticket: unanswered.id)
    let captured = try await library.corpusHistory()
    guard case .comparison(let exact) = try #require(captured.first) else {
      Issue.record("Expected a retained presentation")
      return
    }
    #expect(captured.count == 1)
    #expect(exact.id == unanswered.id && exact.candidates.map(\.id) == unanswered.targets)
    #expect(exact.source == sheet.record.summary.photo && exact.conditions["sides"] == "A, B")
    #expect(exact.conditions["birthPolicy"] == sheet.record.summary.policy?.description)
    #expect(exact.conditions["birthTask"] == sheet.record.summary.task?.description)
    #expect(exact.conditions["scoring"] == nil)
    #expect(exact.conditions["A.artistLabel"] == PopulationPairSession.Question.label(unanswered.a))
    #expect(exact.conditions["B.strokeCount"] == String(unanswered.b.lines.count))
    #expect(exact.conditions["screenViewport"]?.contains("Resizable") == true)
    let pair = unanswered.display.pair
    #expect(exact.conditions["presentation"] == pair.presentation.digest.description)
    for (index, candidate) in exact.candidates.enumerated() {
      let member = [unanswered.a, unanswered.b][index]
      let selected = try #require(sheet.geometry(for: member))
      let display = try StudioPresentation.geometry(pair.programs[index], context: pair.presentation.context)
      #expect(selected.paths.map(\.points) == pair.programs[index].strokes.map(\.path.points))
      let program = try #require(sheet.artwork(for: member)?.program)
      #expect(try PortraitDrawingPreview.referencePNG(program) == pair.images[index])
      #expect(candidate.displayGeometry == display)
      #expect(candidate.preview?.bytes == pair.images[index])
      #expect(candidate.program == nil)
    }
    await session.countdown(model, ticket: unanswered.id, wait: {})
    #expect(try await library.corpusHistory().count == 1)
    await session.restorePrevious(model)
    let recalled = try #require(session.shown)
    #expect(recalled.targets == unanswered.targets && recalled.id != unanswered.id)
    await session.expose(model, sheet: sheet, ticket: recalled.id)
    await session.answer(.preferSecond, ticket: recalled.id, model: model)
    let choice = try #require(model.population.review?.events.last)

    await session.restorePrevious(model)
    let corrected = try #require(session.shown)
    await session.expose(model, sheet: sheet, ticket: corrected.id)
    await session.answer(.preferFirst, ticket: corrected.id, model: model)
    let replacement = try #require(model.population.review?.events.last)
    await session.restorePrevious(model)
    let skipped = try #require(session.shown)
    await session.expose(model, sheet: sheet, ticket: skipped.id)
    await session.answer(.skip, ticket: skipped.id, model: model)
    let abstention = try #require(model.population.review?.events.last)

    let member = corrected.a
    let kill = model.populationExposure(for: [member], sheet: sheet, prompt: "Kill", conditions: ["surface": "Gallery"])
    let rejection = try #require(await model.judgePopulation(.reject, targets: [member.id], exposure: kill))
    let undo = model.populationExposure(for: [member], sheet: sheet, prompt: "Undo kill", conditions: ["surface": "Removed"])
    let restoration = try #require(await model.judgePopulation(.clear, targets: [member.id], exposure: undo))

    let history = try await library.corpusHistory()
    let answers = Dictionary(uniqueKeysWithValues: history.compactMap { record -> (UUID, CorpusAssessment)? in
      guard case .assessment(let value) = record else { return nil }
      return (value.id, value)
    })
    #expect(answers.count == 5 && model.corpusCaptureStatus.issue == nil)
    #expect(answers[choice.id]?.answer == .selected(recalled.b.id))
    #expect(answers[replacement.id]?.answer == .selected(corrected.a.id))
    #expect(answers[replacement.id]?.supersedes == choice.id)
    let recalledDisclosure = try #require(history.compactMap { record -> CorpusComparison? in
      if case .comparison(let comparison) = record, comparison.id == corrected.id { return comparison }
      return nil
    }.first)
    #expect(recalledDisclosure.conditions["questionHelp"]?.contains("You chose B") == true)
    #expect(recalledDisclosure.conditions["recalledFrom"] == recalled.id.uuidString.lowercased())
    #expect(answers[abstention.id]?.answer == .abstained(reason: "Skip"))
    #expect(answers[abstention.id]?.supersedes == nil)
    #expect(answers[rejection.id]?.answer == .rejected([member.id]))
    #expect(answers[restoration.id]?.answer == .restored([member.id]))
    #expect(answers[restoration.id]?.supersedes == rejection.id)
    #expect(answers.values.allSatisfy { $0.author == .human })
    #expect(answers.values.allSatisfy { $0.target != .comparison(unanswered.id) })

    await session.restorePrevious(model)
    let revoked = try #require(session.shown)
    await session.expose(model, sheet: sheet, ticket: revoked.id)
    let beforeStale = model.population.review?.events.count
    await session.answer(.preferSecond, ticket: skipped.id, model: model)
    #expect(model.population.review?.events.count == beforeStale)
    await controls.setRetention(false)
    await controls.setRetention(true)
    await session.answer(.preferSecond, ticket: revoked.id, model: model)
    #expect(model.corpusCaptureStatus.issue == .consentChanged)
    let ledger = try await StudioDecisionStore(library: library).history(for: sheet.record.summary.photo)
    let recorded = try #require(ledger.events.last)
    #expect(recorded.presentation?.id == revoked.id && recorded.vote == .preferSecond)
    #expect(ledger.events.filter { $0.presentation?.id == revoked.id }.count == 1)
    #expect(ledger.events.contains { $0.id == replacement.id && $0.predecessor == choice.id })
    #expect(ledger.events.contains { $0.signal == .timeout && $0.presentation?.id == unanswered.id })
    let noRevokedAnswer = try await library.corpusHistory()
    #expect(!noRevokedAnswer.contains { record in
      if case .assessment(let value) = record { return value.target == .comparison(revoked.id) }
      return false
    })

    let consent = try #require(try await library.corpusConsent())
    let agent = CorpusAssessment(id: UUID(), target: .comparison(recalled.id),
      author: .agent(model: "Synthetic reviewer", revision: "test-1", rubric: "Ordered silhouette"),
      answer: .selected(recalled.a.id))
    try await library.retainCorpusAssessment(agent, consent: consent)
    let mismatch = CorpusAssessment(id: UUID(), target: .comparison(recalled.id), author: .human,
      answer: .selected(recalled.b.id), supersedes: agent.id)
    await #expect(throws: CorpusError.self) { try await library.retainCorpusAssessment(mismatch, consent: consent) }

    #expect(await model.shutdown())
    await library.closeLibrary()
  }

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
