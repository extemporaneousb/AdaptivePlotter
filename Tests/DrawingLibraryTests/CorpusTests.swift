import Foundation
import Darwin
import CoreGraphics
import ImageIO
import DrawingLibrary
import PlotterModel
import PortraitCore
import Testing

@Suite("Private Studio corpus", .serialized)
struct CorpusTests {
  private enum Injected: Error { case interruption }

  private func root() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("studio-corpus-" + UUID().uuidString)
  }

  private func sample(_ kind: DrawingCatalogEntryID = .line) throws -> DrawingProgram {
    try DrawingProgramCatalog.program(for: kind, style: .init(nominalLineWidth: 0.4, penProfileID: .init()))
  }

  private func capture(_ program: DrawingProgram, id: UUID = UUID(), drawing: DrawingRef? = nil,
    parents: [UUID] = [], marker: String? = nil) throws -> CorpusAttemptCapture {
    let request = ArtistRequest(input: .blank, settings: "synthetic catalog", identity: .init(artist: "test.catalog", revision: "1"))
    let provenance = drawing == nil ? try ArtistProvenance(request) : nil
    return .init(id: id, provenance: provenance, document: StrokeCompiler.decompile(program), program: program,
      diagnostics: [], outcome: parents.isEmpty ? .accepted : .corrected, drawing: drawing,
      parents: parents, rawOutput: marker.map { Data($0.utf8) }, previewRecipe: .init(physicalHeightMM: 100))
  }

  private func exportedFiles(_ directory: URL) throws -> [URL] {
    let iterator = try #require(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]))
    return try iterator.compactMap { item in
      guard let url = item as? URL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
      return url
    }
  }

  @Test("Consent, exact retry, staging recovery and erasure stay within the private Library")
  func privateRecovery() async throws {
    let root = root(), library = DrawingLibrary(directoryURL: root)
    let marker = "Private stroke evidence \(UUID())"
    defer { try? FileManager.default.removeItem(at: root) }
    try await library.open()
    #expect(try await library.corpusConsent() == nil)
    #expect(try await library.corpusHistory().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("private-corpus").path))
    let fixture = try DrawingLibraryPhotoFixture(encoding: .png)
    try await fixture.publish(to: library)
    let drawing = try fixture.drawing()
    let retained = try await library.retain(drawing, reason: "ordinary drawing", closure: .init(input: fixture.input))
    let token = try #require(try await library.setCorpusRetentionEnabled(true))
    let candidate = try capture(drawing.program, drawing: retained.reference, marker: marker)
    await library.setCorpusFault { if case .afterStagingRecord = $0 { throw Injected.interruption } }
    await #expect(throws: Injected.self) { try await library.retainCorpusAttempt(candidate, consent: token) }
    await library.closeLibrary()

    let reopened = DrawingLibrary(directoryURL: root)
    #expect(try await reopened.corpusHistory().isEmpty)
    #expect(try await reopened.corpusConsent() == token)
    await reopened.setCorpusFault { if case .afterRecordCommit = $0 { throw Injected.interruption } }
    await #expect(throws: Injected.self) { try await reopened.retainCorpusAttempt(candidate, consent: token) }
    await reopened.setCorpusFault(nil)
    try await reopened.retainCorpusAttempt(candidate, consent: token)
    let history = try await reopened.corpusHistory()
    #expect(history.count == 1)
    guard case .attempt(let record) = try #require(history.first) else { Issue.record("Expected an attempt"); return }
    #expect(record.custody == .library(photo: fixture.photo.reference, input: fixture.input.reference,
      original: fixture.photo.record.original.object))
    #expect(record.preview?.bytes == (try #require(record.previewRecipe).render(drawing.program)))
    #expect(record.drawingProof?.record.digest == retained.reference.digest)
    #expect(record.rawOutput?.bytes == Data(marker.utf8))
    let conflict = try capture(drawing.program, id: candidate.id, drawing: retained.reference, marker: marker + " changed")
    await #expect(throws: CorpusError.self) { try await reopened.retainCorpusAttempt(conflict, consent: token) }

    let cutoff = Date()
    let snapshot = try await reopened.freezeCorpus(includedAsOf: cutoff)
    #expect(try await reopened.freezeCorpus(includedAsOf: cutoff).digest == snapshot.digest)
    let portable = root.appendingPathComponent("ordinary-exchange")
    try await reopened.exportDrawing(retained.reference, to: portable)
    for url in try exportedFiles(portable) {
      let bytes = try Data(contentsOf: url)
      #expect(bytes.range(of: Data(marker.utf8)) == nil)
      #expect(bytes.range(of: Data(marker.utf8).base64EncodedData()) == nil)
    }
    let db = try Data(contentsOf: root.appendingPathComponent("drawing-library.sqlite"))
    #expect(db.range(of: Data(marker.utf8)) == nil)
    #expect(db.range(of: Data(marker.utf8).base64EncodedData()) == nil)

    await reopened.setCorpusFault { if case .afterRevocation = $0 { throw Injected.interruption } }
    await #expect(throws: Injected.self) { try await reopened.eraseCorpus() }
    await reopened.closeLibrary()
    let recovered = DrawingLibrary(directoryURL: root)
    #expect(try await recovered.corpusHistory().isEmpty)
    #expect(try await recovered.corpusConsent() == nil)
    #expect(!FileManager.default.fileExists(atPath: snapshot.directory.path))
    #expect(try await recovered.photo(fixture.photo.reference).record.original == fixture.photo.record.original)
    #expect(try await recovered.drawing(retained.reference).program == drawing.program)
    let replacement = try #require(try await recovered.setCorpusRetentionEnabled(true))
    await #expect(throws: CorpusError.self) { try await recovered.retainCorpusAttempt(candidate, consent: token) }
    await #expect(throws: CorpusError.self) { try await recovered.retainCorpusAttempt(candidate, consent: replacement) }
    #expect(try await recovered.corpusHistory().isEmpty)
    await recovered.closeLibrary()
  }

  @Test("Known source aliases and excluded bridge records cannot reopen opposing splits")
  func bridgeAndErasure() async throws {
    let root = root(), library = DrawingLibrary(directoryURL: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let token = try #require(try await library.setCorpusRetentionEnabled(true))
    let a = try capture(sample(.line)), b = try capture(sample(.star))
    try await library.retainCorpusAttempt(a, consent: token)
    try await library.reserveCorpusSplit(for: a.id, split: .training)
    let training = try await library.freezeCorpus(includedAsOf: Date())
    try await library.retainCorpusAttempt(b, consent: token)
    try await library.reserveCorpusSplit(for: b.id, split: .heldOut)
    let heldOut = try await library.freezeCorpus(includedAsOf: Date(), excluding: [a.id: "Use the earlier training pin."])
    let bridge = try capture(sample(.circle), parents: [a.id, b.id])
    try await library.retainCorpusAttempt(bridge, consent: token)
    let merged = try await library.freezeCorpus(includedAsOf: Date(), excluding: [bridge.id: "Inspect lineage only."])
    #expect(merged.manifest.groups.count == 1)
    #expect(merged.manifest.groups.first?.reservations == [.heldOut, .training])
    #expect(merged.manifest.groups.first?.aliases.count == 1)
    #expect(merged.manifest.entries.filter {
      if case .inspection = $0.disposition { return true }; return false
    }.count == 2)
    #expect(merged.manifest.entries.first { $0.id == bridge.id }?.digest == nil)
    let oldA = try CorpusSnapshot.verify(directory: training.directory, expected: training.digest)
    let oldB = try CorpusSnapshot.verify(directory: heldOut.directory, expected: heldOut.digest)
    let new = try CorpusSnapshot.verify(directory: merged.directory, expected: merged.digest)
    if let path = ProcessInfo.processInfo.environment["STROKE_CORPUS_GATE_DIRECTORY"] {
      let destination = URL(fileURLWithPath: path).appendingPathComponent("group-controls", isDirectory: true)
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      try FileManager.default.copyItem(at: merged.directory, to: destination.appendingPathComponent("snapshot"))
      try Data((merged.digest.description + "\n").utf8).write(to: destination.appendingPathComponent("manifest-pin.txt"), options: .withoutOverwriting)
    }
    try CorpusSnapshot.verifyCombined([oldA, oldB])
    #expect(throws: CorpusError.self) { try CorpusSnapshot.verifyCombined([oldA, oldB, new]) }

    try await library.eraseCorpusRecord(bridge.id)
    #expect(!FileManager.default.fileExists(atPath: training.directory.path))
    #expect(!FileManager.default.fileExists(atPath: merged.directory.path))
    let reexport = try await library.freezeCorpus(includedAsOf: Date())
    #expect(reexport.manifest.groups == merged.manifest.groups)
    #expect(reexport.manifest.entries.allSatisfy { if case .inspection = $0.disposition { return true }; return false })
    await library.closeLibrary()
  }

  @Test("Equal source originals and crops group before curation exclusions")
  func sourceAliases() async throws {
    let root = root(), library = DrawingLibrary(directoryURL: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = try DrawingLibraryPhotoFixture(encoding: .png), second = try DrawingLibraryPhotoFixture(encoding: .png)
    try await first.publish(to: library)
    try await second.publish(to: library)
    #expect(first.photo.reference != second.photo.reference)
    #expect(first.photo.record.original.object == second.photo.record.original.object)
    let one = try first.drawing(), two = try second.drawing()
    let firstDrawing = try await library.retain(one, reason: "first", closure: .init(input: first.input))
    let secondDrawing = try await library.retain(two, reason: "second", closure: .init(input: second.input))
    let consent = try #require(try await library.setCorpusRetentionEnabled(true))
    let a = try capture(one.program, drawing: firstDrawing.reference), b = try capture(two.program, drawing: secondDrawing.reference)
    try await library.retainCorpusAttempt(a, consent: consent)
    try await library.retainCorpusAttempt(b, consent: consent)
    let freeze = try await library.freezeCorpus(includedAsOf: Date(), excluding: [a.id: "Intentionally withheld by operator."])
    #expect(freeze.manifest.groups.count == 1)
    #expect(freeze.manifest.entries.first { $0.id == a.id }?.digest == nil)
    #expect(freeze.manifest.entries.first { $0.id == b.id }?.digest != nil)
    let group = try #require(freeze.manifest.groups.first)
    try await library.eraseCorpus()
    let replacement = try #require(try await library.setCorpusRetentionEnabled(true))
    let newAppearance = try capture(two.program, drawing: secondDrawing.reference)
    try await library.retainCorpusAttempt(newAppearance, consent: replacement)
    let reimported = try await library.freezeCorpus(includedAsOf: Date())
    #expect(reimported.manifest.groups == [group])
    await library.closeLibrary()
  }

  @Test("A compiler refusal preserves text locations and a compiled corrected successor")
  func rejectedThenCorrected() async throws {
    let root = root(), library = DrawingLibrary(directoryURL: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let consent = try #require(try await library.setCorpusRetentionEnabled(true))
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: .init())
    let source = try DrawingSourceProvenance(kind: "test.stroke", sourceIdentifier: "private rejection fixture")
    let id = ProgramID()
    let firstText = Data("FIELD 100 100\nSTROKE 10 10 101 90\n".utf8)
    let first = try StrokeText.parse(firstText, id: id, source: source, style: style)
    let diagnostic: StrokeDiagnostic
    do {
      _ = try StrokeCompiler.compile(first)
      Issue.record("Out-of-field stroke was admitted")
      return
    } catch let error as StrokeDiagnostic { diagnostic = error }
    #expect(diagnostic.code == .outsideField)
    #expect(diagnostic.location?.line == 2 && diagnostic.location?.byteOffset != nil)
    let request = ArtistRequest(input: .blank, instructions: "Place both points inside the field.", settings: style,
      identity: .init(artist: "test.stroke", revision: "1"), seed: 7)
    let provenance = try ArtistProvenance(request), rejectedID = UUID()
    try await library.retainCorpusAttempt(.init(id: rejectedID, provenance: provenance, document: first,
      program: nil, diagnostics: [.init(.stroke(diagnostic))], outcome: .rejected, rawOutput: firstText), consent: consent)
    let correctedText = Data("FIELD 100 100\nSTROKE 10 10 99 90\n".utf8)
    let corrected = try StrokeText.parse(correctedText, id: id, source: source, style: style)
    let program = try StrokeCompiler.compile(corrected), correctedID = UUID()
    try await library.retainCorpusAttempt(.init(id: correctedID, provenance: provenance, document: corrected,
      program: program, diagnostics: [], outcome: .corrected, parents: [rejectedID], rawOutput: correctedText,
      previewRecipe: .init(physicalHeightMM: 100)), consent: consent)
    let freeze = try await library.freezeCorpus(includedAsOf: Date())
    let verified = try CorpusSnapshot.verify(directory: freeze.directory, expected: freeze.digest)
    #expect(freeze.manifest.groups.count == 1 && verified.records.count == 2)
    let checked = try #require(verified.records.first { $0.id == rejectedID })
    guard case .attempt(let refusal) = checked else { Issue.record("Expected the refused attempt"); return }
    #expect(refusal.document?.document == first && refusal.rawOutput?.bytes == firstText && refusal.program == nil)
    #expect(refusal.diagnostics.first?.byteOffset == diagnostic.location?.byteOffset)
    let contradiction = CorpusAttemptCapture(id: UUID(), provenance: provenance, document: corrected, program: program,
      diagnostics: [.init(.stroke(diagnostic))], outcome: .rejected)
    await #expect(throws: CorpusError.self) { try await library.retainCorpusAttempt(contradiction, consent: consent) }
    await library.closeLibrary()
  }

  @Test("The original DX v1 reference vector normalizes into a private baseline")
  func historicalDXReference() async throws {
    let root = root(), library = DrawingLibrary(directoryURL: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/DrawingExchange/v1/source-free.zip")
    let original = try Data(contentsOf: source)
    let reference = try #require(try await library.importDrawings(from: source).first)
    let pinned = try await library.drawing(reference)
    let consent = try #require(try await library.setCorpusRetentionEnabled(true))
    let identity = UUID()
    try await library.retainHistoricalCorpusDrawing(reference, id: identity, consent: consent)
    let managed = try await library.freezeCorpus(includedAsOf: Date())
    let verified = try CorpusSnapshot.verify(directory: managed.directory, expected: managed.digest)
    guard case .attempt(let attempt) = try #require(verified.records.first) else { Issue.record("Missing typed baseline"); return }
    #expect(attempt.id == identity && attempt.origin == .retainedBaseline && attempt.provenance == nil)
    #expect(attempt.drawing == reference && attempt.drawingProof?.record.digest == reference.digest)
    #expect(attempt.program == pinned.program && attempt.custody == .blank)
    #expect(attempt.rawOutput == nil && attempt.missing.contains { $0.fact == .provenance })
    #expect(verified.records.count == 1)
    #expect(try Data(contentsOf: source) == original)
    let tooWide = try png(width: 4097)
    let oversized = CorpusAttemptCapture(id: UUID(), provenance: nil, document: nil, program: pinned.program,
      diagnostics: [], outcome: .accepted, drawing: reference, previewPNG: tooWide)
    await #expect(throws: CorpusError.self) { try await library.retainCorpusAttempt(oversized, consent: consent) }
    await library.closeLibrary()
  }

  private func png(width: Int) throws -> Data {
    let context = try #require(CGContext(data: nil, width: width, height: 1, bitsPerComponent: 8,
      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    let image = try #require(context.makeImage()), data = NSMutableData()
    let encoder = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(encoder, image, nil)
    try #require(CGImageDestinationFinalize(encoder))
    return data as Data
  }

  @Test("Portable partitions retain the proved DX parent of independent normalized baselines")
  func portableDrawingParent() async throws {
    let root = root(), library = DrawingLibrary(directoryURL: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let line = try sample()
    let second = LogicalStroke(id: StrokeID(), path: line.strokes[0].path, style: line.strokes[0].style, ordering: 1)
    let program = try DrawingProgram(id: ProgramID(), fieldExtent: line.fieldExtent, strokes: [line.strokes[0], second], source: line.source)
    let producer = try DrawingProducerReceipt(id: "example.corpus-parent", version: "1", recordJSON: Data("{}".utf8))
    let parent = try await library.retain(Drawing(program: program, input: .none, parent: .none, producer: producer), reason: "parent")
    let exact = try await library.drawing(parent.reference)
    let edit = try exact.applying(.remove([second.id]), to: parent.reference, programID: ProgramID())
    let child = try await library.retain(edit, reason: "exact descendant")
    let consent = try #require(try await library.setCorpusRetentionEnabled(true))
    let parentID = UUID(), childID = UUID()
    try await library.retainHistoricalCorpusDrawing(parent.reference, id: parentID, consent: consent)
    try await library.retainHistoricalCorpusDrawing(child.reference, id: childID, consent: consent)
    try await library.reserveCorpusSplit(for: parentID, split: .training)
    let both = try await library.freezeCorpus(includedAsOf: Date())
    let left = try await library.freezeCorpus(includedAsOf: Date(), excluding: [childID: "Parent-only extraction."])
    let right = try await library.freezeCorpus(includedAsOf: Date(), excluding: [parentID: "Child-only extraction."])
    #expect(both.manifest.groups.count == 1)

    func incorrectSplit(_ export: CorpusExport, named: String, omittingParent: Bool = false) throws -> (URL, ExchangeDigest) {
      let directory = root.appendingPathComponent(named)
      let pin = try rewriteSnapshot(export, at: directory, changing: { manifest in
        var groups = try #require(manifest["groups"] as? [[String: Any]])
        var rows = try #require(manifest["entries"] as? [[String: Any]])
        let group = ExchangeDigest.hash(Data(named.utf8)).description
        let index = try #require(rows.firstIndex { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == childID })
        if omittingParent { groups.removeAll() }
        groups.append(["id": group, "aliases": [], "reservations": ["heldOut"]])
        let sorted = try groups.map { ($0, try #require($0["id"] as? String)) }.sorted { $0.1 < $1.1 }
        rows[index]["group"] = group
        rows[index]["disposition"] = ["included": ["_0": "heldOut"]]
        manifest["groups"] = sorted.map { $0.0 }
        manifest["entries"] = omittingParent ? [rows[index]] : rows
      })
      return (directory, pin)
    }
    let forgedSingle = try incorrectSplit(both, named: "resealed-both")
    #expect(throws: CorpusError.self) { try CorpusSnapshot.verify(directory: forgedSingle.0, expected: forgedSingle.1) }
    let forgedChild = try incorrectSplit(right, named: "resealed-child", omittingParent: true)
    let parentDirectory = root.appendingPathComponent("only-parent")
    let parentPin = try rewriteSnapshot(left, at: parentDirectory, changing: { manifest in
      let rows = try #require(manifest["entries"] as? [[String: Any]])
      manifest["entries"] = rows.filter { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == parentID }
    })
    let parentOnly = try CorpusSnapshot.verify(directory: parentDirectory, expected: parentPin)
    let childOnly = try CorpusSnapshot.verify(directory: forgedChild.0, expected: forgedChild.1)
    #expect(throws: CorpusError.self) { try CorpusSnapshot.verifyCombined([parentOnly, childOnly]) }

    let duplicateID = UUID()
    try await library.retainHistoricalCorpusDrawing(parent.reference, id: duplicateID, consent: consent)
    let requested = [parent.reference: program.id, child.reference: edit.program.id]
    #expect(try await library.corpusAttemptIDs(for: requested) == [parent.reference: parentID, child.reference: childID])
    #expect(try await library.corpusAttemptIDs(for: requested, preferring: duplicateID) ==
      [parent.reference: duplicateID, child.reference: childID])
    #expect(try await library.corpusAttemptIDs(for: [parent.reference: edit.program.id]).isEmpty)
    #expect(try await library.corpusSummaries().map(\.title) == Array(repeating: "Drawing attempt · Accepted", count: 3))
    await library.closeLibrary()
  }

  @Test("Missing indexed data cannot prevent revocation or narrow private erasure")
  func damagedErase() async throws {
    let root = root(), library = DrawingLibrary(directoryURL: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let token = try #require(try await library.setCorpusRetentionEnabled(true))
    let a = try capture(sample(.line)), b = try capture(sample(.triangle))
    try await library.retainCorpusAttempt(a, consent: token)
    try await library.retainCorpusAttempt(b, consent: token)
    let snapshot = try await library.freezeCorpus(includedAsOf: Date())
    let copy = root.appendingPathComponent("user-export")
    try FileManager.default.copyItem(at: snapshot.directory, to: copy)
    let untouched = root.appendingPathComponent("unrelated.data")
    try Data([0x42]).write(to: untouched)
    await library.closeLibrary()
    let records = root.appendingPathComponent("private-corpus/records")
    let missing = records.appendingPathComponent("record-" + a.id.uuidString.lowercased() + ".json")
    try FileManager.default.removeItem(at: missing)

    let cold = DrawingLibrary(directoryURL: root)
    try await cold.open()
    if case .unavailable = cold.corpusAdmissionSnapshot() {} else { Issue.record("Damaged corpus granted admission") }
    #expect(try await cold.corpusSummaries().count == 2)
    #expect(try await cold.corpusRecord(b.id)?.id == b.id)
    await #expect(throws: CorpusError.self) { _ = try await cold.corpusHistory() }
    _ = try await cold.setCorpusRetentionEnabled(false)
    #expect(try await cold.corpusConsent() == nil)
    try await cold.eraseCorpus()
    #expect(try await cold.corpusSummaries().isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: records.path).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: snapshot.directory.path))
    #expect(try Data(contentsOf: untouched) == Data([0x42]))
    #expect(try CorpusSnapshot.verify(directory: copy, expected: snapshot.digest).recordCount == 2)
    await cold.closeLibrary()
  }

  @Test("Live and portable relationships pin the compiled attempt, correction and compiler response")
  func resealedRelationships() async throws {
    let root = root(), library = DrawingLibrary(directoryURL: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let token = try #require(try await library.setCorpusRetentionEnabled(true))
    let first = try sample(.line), second = try sample(.star)
    let a = try capture(first), b = try capture(second), successor = try capture(sample(.triangle), parents: [a.id])
    for attempt in [a, b, successor] { try await library.retainCorpusAttempt(attempt, consent: token) }
    let recipe = CorpusPreviewRecipe(physicalHeightMM: 100)
    let left = try CorpusPresentedCandidate(id: first.id.rawValue, attempt: a.id, program: first,
      previewPNG: recipe.render(first), previewRecipe: recipe)
    let right = try CorpusPresentedCandidate(id: second.id.rawValue, attempt: b.id, program: second,
      previewPNG: recipe.render(second), previewRecipe: recipe)
    let swapped = try CorpusPresentedCandidate(id: first.id.rawValue, attempt: b.id, program: first,
      previewPNG: recipe.render(first), previewRecipe: recipe)
    await #expect(throws: CorpusError.self) {
      try await library.retainCorpusComparison(.init(id: UUID(), candidates: [swapped, right],
        prompt: "Wrong linked occurrences", conditions: [:]), consent: token)
    }
    let comparison = CorpusComparison(id: UUID(), candidates: [left, right], prompt: "Exact alternatives", conditions: [:])
    try await library.retainCorpusComparison(comparison, consent: token)
    let correction = CorpusAssessment(id: UUID(), target: .attempt(a.id), author: .human,
      answer: .correction(from: a.id, to: successor.id))
    try await library.retainCorpusAssessment(correction, consent: token)
    await #expect(throws: CorpusError.self) {
      try await library.retainCorpusAssessment(.init(id: UUID(), target: .attempt(a.id), author: .human,
        answer: .correction(from: a.id, to: b.id)), consent: token)
    }
    await #expect(throws: CorpusError.self) {
      try await library.retainCorpusAssessment(.init(id: UUID(), target: .attempt(a.id), author: .compiler(revision: "1"),
        answer: .diagnostics([.init(code: "invented", detail: "This diagnostic never occurred.")])), consent: token)
    }
    let invalid = try capture(sample(.circle), parents: [a.id])
    await #expect(throws: CorpusError.self) {
      try await library.retainCorpusAttempt(invalid, consent: token,
        correction: .init(id: UUID(), target: .attempt(b.id), author: .human, answer: .correction(from: b.id, to: invalid.id)))
    }
    #expect(try await library.corpusRecord(invalid.id) == nil)
    let snapshot = try await library.freezeCorpus(includedAsOf: Date())
    #expect(snapshot.manifest.groups.count == 1)
    let valid = try CorpusSnapshot.verify(directory: snapshot.directory, expected: snapshot.digest, materializeRecords: false)
    #expect(valid.records.isEmpty && valid.recordCount == 5)

    let badComparison = root.appendingPathComponent("wrong-comparison")
    let wrong = CorpusRecord.comparison(.init(id: comparison.id, candidates: [swapped,
      try .init(id: second.id.rawValue, attempt: a.id, program: second, previewPNG: recipe.render(second), previewRecipe: recipe)],
      prompt: comparison.prompt, conditions: [:]))
    let comparisonPin = try rewriteSnapshot(snapshot, at: badComparison, record: wrong)
    do {
      _ = try CorpusSnapshot.verify(directory: badComparison, expected: comparisonPin)
      Issue.record("Coherently re-pinned swapped candidate attempts were accepted")
    } catch CorpusError.invalid(let reason) { #expect(reason.contains("presented candidate and program")) }

    let badCorrection = root.appendingPathComponent("wrong-correction")
    let wrongCorrection = CorpusRecord.assessment(.init(id: correction.id, target: correction.target,
      author: .human, answer: .correction(from: a.id, to: b.id)))
    let correctionPin = try rewriteSnapshot(snapshot, at: badCorrection, record: wrongCorrection, dependencies: [a.id, b.id])
    do {
      _ = try CorpusSnapshot.verify(directory: badCorrection, expected: correctionPin)
      Issue.record("Accepted attempt was substituted for a corrected successor")
    } catch CorpusError.invalid(let reason) { #expect(reason.contains("before and after attempt")) }

    let changedOccurrence = root.appendingPathComponent("wrong-time")
    let changedPin = try rewriteSnapshot(snapshot, at: changedOccurrence, changing: { manifest in
      var rows = try #require(manifest["entries"] as? [[String: Any]])
      rows[0]["retainedAt"] = try #require(rows[0]["retainedAt"] as? Double) - 77
      manifest["entries"] = rows
    })
    let changed = try CorpusSnapshot.verify(directory: changedOccurrence, expected: changedPin, materializeRecords: false)
    #expect(throws: CorpusError.self) { try CorpusSnapshot.verifyCombined([valid, changed]) }
    await library.closeLibrary()
  }

  @Test("An unavailable original cannot be resealed into an eligible split")
  func falseEligibility() async throws {
    let root = root(), library = DrawingLibrary(directoryURL: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let token = try #require(try await library.setCorpusRetentionEnabled(true))
    let request = ArtistRequest(input: .unavailable(reason: "Original capture is unavailable."), settings: "fixture",
      identity: .init(artist: "test.incomplete", revision: "1"))
    try await library.retainCorpusAttempt(.init(id: UUID(), provenance: try ArtistProvenance(request),
      document: nil, program: nil, diagnostics: [.init(code: "missing-input", detail: "There is no original capture.")],
      outcome: .failed), consent: token)
    let snapshot = try await library.freezeCorpus(includedAsOf: Date())
    let changed = root.appendingPathComponent("false-eligible")
    let pin = try rewriteSnapshot(snapshot, at: changed, changing: { manifest in
      var groups = try #require(manifest["groups"] as? [[String: Any]])
      var rows = try #require(manifest["entries"] as? [[String: Any]])
      groups[0]["reservations"] = ["training"]
      rows[0]["disposition"] = ["included": ["_0": "training"]]
      manifest["groups"] = groups; manifest["entries"] = rows
    })
    do {
      _ = try CorpusSnapshot.verify(directory: changed, expected: pin)
      Issue.record("A source with no lineage entered a re-pinned training split")
    } catch CorpusError.invalid(let reason) { #expect(reason == "Unresolved source or lineage was declared eligible.") }
    await library.closeLibrary()
  }

  private func rewriteSnapshot(_ original: CorpusExport, at output: URL, record: CorpusRecord? = nil,
    dependencies: [UUID]? = nil, changing: (inout [String: Any]) throws -> Void = { _ in }) throws -> ExchangeDigest {
    try FileManager.default.copyItem(at: original.directory, to: output)
    let manifestURL = output.appendingPathComponent("manifest.json")
    var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
    if let record {
      var rows = try #require(manifest["entries"] as? [[String: Any]])
      let row = try #require(rows.firstIndex { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == record.id })
      let bytes = try DrawingArtifactCoding.encoder().encode(record)
      try bytes.write(to: output.appendingPathComponent("record-" + record.id.uuidString.lowercased() + ".json"))
      rows[row]["digest"] = ExchangeDigest.hash(bytes).description; rows[row]["byteCount"] = bytes.count
      if let dependencies { rows[row]["declaredDependencies"] = dependencies.map(\.uuidString).sorted() }
      manifest["entries"] = rows
    }
    try changing(&manifest)
    let decoded = try JSONDecoder().decode(CorpusSnapshotManifest.self, from: DrawingLibraryPhotoFixture.json(manifest))
    let bytes = try DrawingArtifactCoding.encoder().encode(decoded)
    try bytes.write(to: manifestURL)
    return .hash(bytes)
  }

  @Test("Streaming verifier bounds resident payloads at corpus review scale",
    .enabled(if: ProcessInfo.processInfo.environment["STROKE_CORPUS_SCALE_COUNT"] != nil))
  func streamingScale() async throws {
    let root = root(), library = DrawingLibrary(directoryURL: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let count = try #require(ProcessInfo.processInfo.environment["STROKE_CORPUS_SCALE_COUNT"].flatMap(Int.init))
    try #require((1...128).contains(count))
    let clock = ContinuousClock(), start = clock.now
    for _ in 0..<10_000 { if case .disabled = library.corpusAdmissionSnapshot() {} else { Issue.record("Default admission did not stay off"); return } }
    let disabled = start.duration(to: clock.now)
    let token = try #require(try await library.setCorpusRetentionEnabled(true))
    let program = try sample(.line), source = Data(repeating: 65, count: 1_048_576)
    let request = ArtistRequest(input: .blank, settings: "fixture", identity: .init(artist: "test.scale", revision: "1"))
    let provenance = try ArtistProvenance(request)
    for _ in 0..<count {
      try await library.retainCorpusAttempt(.init(id: UUID(), provenance: provenance, document: nil,
        program: program, diagnostics: [], outcome: .accepted, rawOutput: source), consent: token)
    }
    let startSummaries = clock.now
    let summaries = try await library.corpusSummaries()
    #expect(summaries.count == count)
    let list = startSummaries.duration(to: clock.now)
    let selectedID = try #require(summaries.last?.id)
    let startSelection = clock.now
    #expect(try await library.corpusRecord(selectedID)?.id == selectedID)
    let selection = startSelection.duration(to: clock.now)
    let barrier = AsyncStream<Void>.makeStream()
    let abandoned = Task {
      for await _ in barrier.stream {}
      return try await library.freezeCorpus(includedAsOf: Date())
    }
    abandoned.cancel()
    barrier.continuation.finish()
    await #expect(throws: CancellationError.self) { _ = try await abandoned.value }
    #expect(try await library.managedCorpusExports().isEmpty)
    let startFreeze = clock.now
    let snapshot = try await library.freezeCorpus(includedAsOf: Date())
    let freeze = startFreeze.duration(to: clock.now)
    let startVerifier = clock.now
    let verified = try CorpusSnapshot.verify(directory: snapshot.directory, expected: snapshot.digest, materializeRecords: false)
    let verify = startVerifier.duration(to: clock.now)
    #expect(verified.recordCount == count && verified.records.isEmpty)
    #expect(try await library.managedCorpusExports().map(\.digest) == [snapshot.digest])
    var metrics = rusage()
    #expect(getrusage(RUSAGE_SELF, &metrics) == 0)
    let total = snapshot.manifest.entries.compactMap(\.byteCount).reduce(0, +)
    print("CORPUS scale=\(count) bytes=\(total) peakRSSBytes=\(metrics.ru_maxrss) defaultOff10000=\(disabled) summaries=\(list) selected=\(selection) freeze=\(freeze) verify=\(verify)")
    await library.closeLibrary()
  }

  @Test("Independent verification rejects incomplete, linked and coherently resealed data")
  func tamper() async throws {
    let root = root(), library = DrawingLibrary(directoryURL: root)
    defer { try? FileManager.default.removeItem(at: root) }
    let consent = try #require(try await library.setCorpusRetentionEnabled(true))
    let fixture = try DrawingLibraryResultFixture.drawing().drawing
    let drawing = try Drawing(program: fixture.program, input: fixture.input, parent: fixture.parent, producer: fixture.producer)
    let saved = try await library.retain(drawing, reason: "native fixture")
    let candidate = try capture(drawing.program, drawing: saved.reference)
    try await library.retainCorpusAttempt(candidate, consent: consent)
    let frozen = try await library.freezeCorpus(includedAsOf: Date())
    let copy = root.appendingPathComponent("offline-corpus")
    try FileManager.default.copyItem(at: frozen.directory, to: copy)
    let access = try CorpusSnapshot.verify(directory: copy, expected: frozen.digest)
    #expect(access.records.count == 1)
    let manifestURL = copy.appendingPathComponent("manifest.json")
    let goodManifest = try Data(contentsOf: manifestURL)
    let extra = copy.appendingPathComponent("unlisted")
    try Data([0]).write(to: extra)
    #expect(throws: CorpusError.self) { try CorpusSnapshot.verify(directory: copy, expected: frozen.digest) }
    try FileManager.default.removeItem(at: extra)
    let entry = try #require(frozen.manifest.entries.first)
    let dataURL = copy.appendingPathComponent("record-" + entry.id.uuidString.lowercased() + ".json")
    let goodRecord = try Data(contentsOf: dataURL)
    try FileManager.default.removeItem(at: dataURL)
    #expect(throws: CorpusError.self) { try CorpusSnapshot.verify(directory: copy, expected: frozen.digest) }
    try FileManager.default.createSymbolicLink(at: dataURL, withDestinationURL: manifestURL)
    #expect(throws: CorpusError.self) { try CorpusSnapshot.verify(directory: copy, expected: frozen.digest) }
    try FileManager.default.removeItem(at: dataURL)
    try goodRecord.write(to: dataURL)

    var object = try #require(JSONSerialization.jsonObject(with: goodManifest) as? [String: Any])
    object["version"] = 2
    let unsupported = try DrawingLibraryPhotoFixture.json(object)
    try unsupported.write(to: manifestURL)
    do {
      _ = try CorpusSnapshot.verify(directory: copy, expected: .hash(unsupported))
      Issue.record("The new schema was accepted without a reader.")
    } catch CorpusError.unsupportedVersion(let version) { #expect(version == 2) }
    try goodManifest.write(to: manifestURL)
    var envelope = try #require(JSONSerialization.jsonObject(with: goodRecord) as? [String: Any])
    var attempt = try #require(envelope["attempt"] as? [String: Any])
    var body = try #require(attempt["_0"] as? [String: Any])
    let differentPNG = try CorpusPreviewRecipe(physicalHeightMM: 100).render(sample(.star))
    body["preview"] = ["digest": ExchangeDigest.hash(differentPNG).description, "bytes": differentPNG.base64EncodedString()]
    attempt["_0"] = body; envelope["attempt"] = attempt
    let tilted = try JSONDecoder().decode(CorpusRecord.self, from: DrawingLibraryPhotoFixture.json(envelope))
    let remixedRecord = try DrawingArtifactCoding.encoder().encode(tilted)
    try remixedRecord.write(to: dataURL)
    object["version"] = 1
    var rows = try #require(object["entries"] as? [[String: Any]])
    rows[0]["digest"] = ExchangeDigest.hash(remixedRecord).description
    rows[0]["byteCount"] = remixedRecord.count
    object["entries"] = rows
    let rewrittenManifest = try JSONDecoder().decode(CorpusSnapshotManifest.self, from: DrawingLibraryPhotoFixture.json(object))
    let resealed = try DrawingArtifactCoding.encoder().encode(rewrittenManifest)
    try resealed.write(to: manifestURL)
    #expect(throws: CorpusError.self) { try CorpusSnapshot.verify(directory: copy, expected: frozen.digest) }
    do {
      _ = try CorpusSnapshot.verify(directory: copy, expected: .hash(resealed))
      Issue.record("The coherently resealed replacement bitmap was accepted.")
    } catch CorpusError.invalid(let reason) { #expect(reason == "Preview does not replay from its pinned render inputs.") }
    await library.closeLibrary()
  }
}
