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
    let model = PortraitAuthoringModel(directory: directory, library: library, purpose: .validationFixture)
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
    #expect(exact.conditions["A.artistLabel"] == PopulationPairSession.Question.label(unanswered.a))
    #expect(exact.conditions["B.strokeCount"] == String(unanswered.b.lines.count))
    #expect(exact.conditions["screenViewport"]?.contains("Resizable") == true)
    for (candidate, member) in zip(exact.candidates, [unanswered.a, unanswered.b]) {
      let geometry = try #require(sheet.geometry(for: member))
      let display = CorpusPresentedGeometry(field: sheet.field, geometry: geometry)
      #expect(candidate.displayGeometry == display)
      #expect(candidate.preview?.bytes == (try display.render()))
      #expect(candidate.program == nil)
    }
    await session.countdown(model, ticket: unanswered.id, wait: {})
    #expect(try await library.corpusHistory().count == 1)
    session.restorePrevious(model)
    let recalled = try #require(session.shown)
    #expect(recalled.targets == unanswered.targets && recalled.id != unanswered.id)
    await session.expose(model, sheet: sheet, ticket: recalled.id)
    await session.answer(.preferSecond, ticket: recalled.id, model: model)
    let choice = try #require(model.population.review?.events.last)

    session.restorePrevious(model)
    let corrected = try #require(session.shown)
    await session.expose(model, sheet: sheet, ticket: corrected.id)
    await session.answer(.preferFirst, ticket: corrected.id, model: model)
    let replacement = try #require(model.population.review?.events.last)
    session.restorePrevious(model)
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

    session.restorePrevious(model)
    let revoked = try #require(session.shown)
    await session.expose(model, sheet: sheet, ticket: revoked.id)
    let beforeStale = model.population.review?.events.count
    await session.answer(.preferSecond, ticket: skipped.id, model: model)
    #expect(model.population.review?.events.count == beforeStale)
    await controls.setRetention(false)
    await controls.setRetention(true)
    await session.answer(.preferSecond, ticket: revoked.id, model: model)
    #expect(model.corpusCaptureStatus.issue == .consentChanged)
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

  @Test("Successive Flow pruning corrections preserve exact ordinary held masks through restore, Undo and Redo")
  func successiveFlowPrunes() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let model = PortraitAuthoringModel(directory: directory, library: library,
      purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(1), title: "Synthetic Flow masks")
    model.count = 3
    await model.generate(refining: false)
    let chosen = try #require(model.roundCandidates.first)
    await model.selectCandidate(chosen.id, prune: true)
    let original = try #require(model.program)
    let first = original.strokes[0].id, second = original.strokes[1].id
    _ = try await library.setCorpusRetentionEnabled(true)
    let edits: [(FlowPruneAction, Set<StrokeID>, Set<StrokeID>)] = [
      (.remove, [first], [first]), (.remove, [second], [first, second]),
      (.restore, [first, second], []), (.undo, [], [first, second]), (.redo, [], [])
    ]
    var previous: UUID?
    var completion: AssessmentRef?
    var corrections: [UUID] = []
    for (action, strokes, removed) in edits {
      await model.edit(action, ids: strokes)
      let revision = try #require(model.prune)
      #expect(revision.action == action && revision.parentRevisionID == previous && model.removedIDs == removed)
      let exchange = try #require(revision.feedback?.assessment)
      let drawing = try #require(revision.drawing)
      let current = try await library.drawing(drawing)
      #expect(current.program.strokes.map(\.id) == original.strokes.filter { !removed.contains($0.id) }.map(\.id))
      guard case .attempt(let captured)? = try await library.corpusRecord(revision.id) else {
        Issue.record("Missing corrected attempt for an exact Studio prune revision")
        return
      }
      #expect(captured.drawing == drawing && captured.program == current.program && captured.outcome == .corrected)
      let base = try #require(captured.parents.first)
      if let previous { #expect(base == previous) }
      let answers = try await library.corpusHistory().compactMap { record -> CorpusAssessment? in
        if case .assessment(let value) = record, value.answer == .correction(from: base, to: revision.id) { return value }
        return nil
      }
      let retained = try #require(answers.first)
      #expect(answers.count == 1 && retained.author == .human && retained.exchangeAssessment == exchange)
      corrections.append(retained.id)
      previous = revision.id
      if action == .remove, removed == [first, second] {
        await model.edit(.completeTarget)
        let completed = try #require(model.prune)
        #expect(completed.action == .completeTarget && completed.parentRevisionID == revision.id && completed.drawing == drawing)
        #expect(try await library.corpusRecord(completed.id) == nil)
        completion = try #require(completed.feedback?.assessment)
        previous = completed.id
      }
      if action == .restore {
        let exactCompletion = try #require(completion)
        #expect(retained.flowPruneProof?.unchangedBasis?.map(\.reference) == [exactCompletion])
      }
    }
    #expect(model.corpusCaptureStatus.issue == nil)
    let frozen = try await library.freezeCorpus(includedAsOf: Date().addingTimeInterval(1))
    let read = try CorpusSnapshot.verify(directory: frozen.directory, expected: frozen.digest)
    #expect(Set(corrections).isSubset(of: Set(read.records.map(\.id))))
    #expect(await model.shutdown())
    await library.closeLibrary()
  }

  @Test("An uncaptured Flow predecessor keeps its exact revision when its mask repeats earlier captured artwork")
  func repeatedFlowMask() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let model = PortraitAuthoringModel(directory: directory, library: library,
      purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(1), title: "Synthetic repeated Flow mask")
    model.count = 3
    await model.generate(refining: false)
    let candidate = try #require(model.roundCandidates.first)
    await model.selectCandidate(candidate.id, prune: true)
    let original = try #require(model.program)
    let first = original.strokes[0].id, second = original.strokes[1].id

    _ = try await library.setCorpusRetentionEnabled(true)
    await model.edit(.remove, ids: [first])
    let earlier = try #require(model.prune)
    guard case .attempt(let firstRemoval)? = try await library.corpusRecord(earlier.id) else {
      Issue.record("The first removal should already be captured")
      return
    }
    _ = try await library.setCorpusRetentionEnabled(false)
    await model.edit(.restore, ids: [first])
    await model.edit(.remove, ids: [first])
    let exact = try #require(model.prune)
    let exactRef = try #require(exact.drawing)
    let exactDrawing = try await library.drawing(exactRef)
    #expect(exact.id != earlier.id && exactDrawing.program.strokes == firstRemoval.program?.strokes)
    #expect(try await library.corpusRecord(exact.id) == nil)

    _ = try await library.setCorpusRetentionEnabled(true)
    await model.edit(.remove, ids: [second])
    let successor = try #require(model.prune)
    #expect(successor.parentRevisionID == exact.id)
    guard case .attempt(let normalized)? = try await library.corpusRecord(exact.id),
      case .attempt(let captured)? = try await library.corpusRecord(successor.id) else {
      Issue.record("The exact predecessor and corrected successor should be retained")
      return
    }
    #expect(normalized.origin == .retainedBaseline && normalized.drawing == exactRef)
    #expect(normalized.program == exactDrawing.program && captured.parents == [exact.id])
    let frozen = try await library.freezeCorpus(includedAsOf: Date().addingTimeInterval(1))
    let read = try CorpusSnapshot.verify(directory: frozen.directory, expected: frozen.digest)
    let corrections = read.records.compactMap { record -> CorpusAssessment? in
      guard case .assessment(let value) = record, case .correction(_, let next) = value.answer,
        next == exact.id || next == successor.id else { return nil }
      return value
    }
    let correction = try #require(corrections.first)
    #expect(corrections.count == 1 && correction.answer == .correction(from: exact.id, to: successor.id))
    #expect(correction.exchangeAssessment == successor.feedback?.assessment && correction.author == .human)

    let forged = directory.appendingPathComponent("wrong-flow-predecessor")
    try FileManager.default.copyItem(at: frozen.directory, to: forged)
    let manifestURL = forged.appendingPathComponent("manifest.json")
    var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
    var entries = try #require(manifest["entries"] as? [[String: Any]])
    func replace(_ id: UUID, variant: String, dependencies: [UUID], apply: (inout [String: Any]) -> Void) throws {
      let url = forged.appendingPathComponent("record-" + id.uuidString.lowercased() + ".json")
      var record = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
      var wrapper = try #require(record[variant] as? [String: Any])
      var value = try #require(wrapper["_0"] as? [String: Any])
      apply(&value)
      wrapper["_0"] = value
      record[variant] = wrapper
      let typed = try JSONDecoder().decode(CorpusRecord.self, from: JSONSerialization.data(withJSONObject: record))
      let bytes = try DrawingArtifactCoding.encoder().encode(typed)
      try bytes.write(to: url)
      let row = try #require(entries.firstIndex { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == id })
      entries[row]["digest"] = ExchangeDigest.hash(bytes).description
      entries[row]["byteCount"] = bytes.count
      entries[row]["declaredDependencies"] = dependencies.map(\.uuidString).sorted()
    }
    try replace(successor.id, variant: "attempt", dependencies: [earlier.id]) {
      $0["parents"] = [earlier.id.uuidString]
    }
    try replace(correction.id, variant: "assessment", dependencies: [earlier.id, successor.id]) {
      $0["target"] = ["attempt": ["_0": earlier.id.uuidString]]
      $0["answer"] = ["correction": ["from": earlier.id.uuidString, "to": successor.id.uuidString]]
    }
    func verifyRefusal(_ expected: String) throws {
      manifest["entries"] = entries
      let typed = try JSONDecoder().decode(CorpusSnapshotManifest.self, from: JSONSerialization.data(withJSONObject: manifest))
      let bytes = try DrawingArtifactCoding.encoder().encode(typed)
      try bytes.write(to: manifestURL)
      do {
        _ = try CorpusSnapshot.verify(directory: forged, expected: .hash(bytes))
        Issue.record("An earlier Flow revision with the same mask replaced the actual predecessor.")
      } catch CorpusError.invalid(let reason) {
        #expect(reason == expected)
      }
    }
    try verifyRefusal("Flow correction differs from its exact preceding prune revision.")

    try FileManager.default.removeItem(at: forged)
    try FileManager.default.copyItem(at: frozen.directory, to: forged)
    manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
    entries = try #require(manifest["entries"] as? [[String: Any]])
    let earlierURL = forged.appendingPathComponent("record-" + earlier.id.uuidString.lowercased() + ".json")
    let earlierWire = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: earlierURL)) as? [String: Any])
    let earlierVariant = try #require(earlierWire["attempt"] as? [String: Any])
    let earlierValue = try #require(earlierVariant["_0"] as? [String: Any])
    let earlierProgram = try #require(earlierValue["program"] as? [String: Any])
    try replace(exact.id, variant: "attempt", dependencies: []) { value in
      for key in ["drawing", "drawingProof", "program", "canonicalStroke", "preview", "previewRecipe", "custody", "sourceProof"] {
        value[key] = earlierValue[key]
      }
      if var document = value["document"] as? [String: Any] {
        document["id"] = earlierProgram["id"]
        value["document"] = document
      }
    }
    try verifyRefusal("The preceding Flow mask does not bind its exact producing revision.")

    #expect(model.corpusCaptureStatus.issue == nil)
    #expect(await model.shutdown())
    await library.closeLibrary()
  }

  @Test("Reopened Flow history generates no label until new explicit feedback references its exact ordered bitmaps")
  func flowReopen() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let model = PortraitAuthoringModel(directory: directory, library: library,
      purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(1), title: "Synthetic Flow")
    model.count = 3
    await model.generate(refining: false)
    let round = try #require(model.round)
    await model.presentRanking(scope: .round(round.id), count: 2)
    let original = try #require(model.presentation)
    await model.compare(preferred: original.items[0].id)
    let oldAnswer = try #require(model.document?.rankings.first { $0.presentationID == original.id })
    #expect(try await library.corpusHistory().isEmpty)

    let controls = StudioCorpusReviewModel(library: library)
    await controls.setRetention(true)
    await model.selectPresentation(original.id)
    let history = try await library.corpusHistory()
    guard case .comparison(let exposure) = try #require(history.first) else {
      Issue.record("Expected one reopened comparison")
      return
    }
    #expect(history.count == 1 && exposure.candidates.map(\.id) == original.items.map(\.id))
    #expect(exposure.candidates.map { $0.preview?.bytes } == original.items.map { model.rankingPreviews[$0.id] })
    try await library.feedbackFault(.afterSQLCommit)
    await model.declineRanking(neither: true)
    #expect(model.needsRecovery)
    try await library.feedbackFault(nil)
    await model.recoverAutosave()
    #expect(!model.needsRecovery)
    let comparable = try await library.corpusHistory()
    let judgments = comparable.compactMap { if case .assessment(let value) = $0 { return value }; return nil }
    let new = try #require(judgments.first)
    #expect(judgments.count == 1 && new.id != oldAnswer.id && new.author == .human)
    #expect(new.target == .comparison(exposure.id) && new.answer == .rejected(original.items.map(\.id)))
    #expect(new.exchangeRanking != nil && new.exchangeAssessment == nil && new.supersedes == nil)
    #expect(model.corpusCaptureStatus.issue == nil)
    #expect(await model.shutdown())
    await library.closeLibrary()
  }
}
