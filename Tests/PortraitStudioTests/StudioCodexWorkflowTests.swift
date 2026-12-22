import AppKit
@testable import Drawing
@testable import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudio
@testable import PortraitStudioUI
import SwiftUI
import Testing
import Vision

@Suite("Codex authoring uses the Studio drawing workflow", .serialized)
@MainActor
struct StudioCodexWorkflowTests {
  @Test("Flow, correction and text-only repair of refused geometry preserve crop, approval boundaries, plot checks and exact guide bytes")
  func guidedRevision() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("Studio"))
    let original = FlowAuthoringFixture.image(1)
    let photo = try PortraitDrawingImages.photo(data: original, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: .now)
    let native = try await StudioArtists.flow.make().draw(input: .init(data: original, photo: photo),
      settings: .init(recipe: .standard, analysisOptions: .init(cropToFace: false, removeBackground: false),
        strokeStyle: PortraitAuthoringModel.defaultStrokeStyle))
    let input = try #require(native.pendingInput)
    _ = try await library.retain(native.drawing, reason: "synthetic", closure: .init(input: input))
    let field = native.drawing.program.fieldExtent
    let header = "FIELD \(field.width) \(field.height)\n"
    let transport = CodexWorkflowTransport(["STROKE 0 0 5000 0\n", "STROKE 1 1 1.01 1\n",
      "STROKE 1 1 20 55 40 1\n"].map { Data((header + $0).utf8) })
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    route.focusPhoto(photo.reference)
    route.input = input.reference
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    _ = try await library.setCorpusRetentionEnabled(true)
    let draft = try #require(browser.beginCodexAuthoring(route: route))
    draft.usePhoto = true
    draft.approval = true
    draft.guideKind = .flow
    #expect(!draft.approval && !draft.canGenerate)
    draft.approval = true
    draft.requestedHeight = "60"
    #expect(!draft.approval)
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    try #require(draft.canCorrect && !draft.approval, Comment(rawValue: draft.message ?? "Expected refusal"))
    let initial = try #require(await transport.requests.first)
    let checked = try CodexArtistProtocol.Input(initial)
    try #require(checked.images.count == 2)
    #expect(checked.images.last == draft.submittedGuide?.reference.png)
    #expect(initial.prompt.contains("Flow Edge gesture") && initial.prompt.contains("60 mm intended height"))
    #expect(try requestJSON(initial)["guideGeometry"] as? String == draft.submittedGuide?.reference.geometry)
    draft.approval = true
    await browser.generateCodex(draft, correcting: true, route: navigation).value
    let small = try #require(draft.candidate)
    #expect(small.estimate.firstViolation == 1 && small.estimate.shortStrokeCount == 1)
    #expect(small.artwork == nil)
    #expect(!draft.canSave && !draft.canSaveAndCompare && draft.beginSave() == nil)
    let repair = try #require(await transport.requests.last)
    #expect(repair.purpose == .correction && repair.images == initial.images)
    browser.reviseCodex(draft)
    #expect(draft.previous?.drawing.program == small.value.drawing.program && draft.guideKind == .revision)
    #expect(draft.phase == .ready && !draft.approval && !draft.canGenerate)
    #expect(await transport.requests.count == 2)
    draft.instruction = "Keep the curve. Remove fragments."
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    let revised = try #require(draft.candidate, Comment(rawValue: draft.message ?? "Expected revision"))
    let request = try #require(await transport.requests.last)
    let validated = try CodexArtistProtocol.Input(request)
    #expect(validated.images.first == checked.images.first)
    #expect(validated.images.count == 1)
    #expect(request.prompt.contains("No drawing image is attached"))
    #expect(draft.submittedGuide == nil)
    #expect(request.prompt.contains("First failing stroke 1") && request.prompt.contains("Remove fragments"))
    #expect(request.prompt.contains("Start (1.0, 1.0)") && request.prompt.contains("end (1.01, 1.0)"))
    #expect(draft.canSave && draft.canSaveAndCompare && revised.estimate.meetsMinimums)
    try await mount(StudioCodexAuthoringView(draft: draft, library: library,
      generate: { _ in }, save: {}, close: {}, hide: {}, revise: {}, compare: {}).padding(20),
      name: "StudioRevisionCandidate", labels: ["Timing assumptions", "Save Drawing", "Compare"],
      size: CGSize(width: 640, height: 570))
    let settings = try JSONDecoder().decode(CodexStrokeProfile.Settings.self, from: revised.value.draft.provenance.settingsJSON)
    #expect(settings.guideKind == nil && settings.guidePNG == nil && settings.guideGeometry == nil)
    #expect(settings.correctionOf == nil)
    await browser.saveCodex(draft, route: navigation).value
    try #require(sketches.selected?.program.contentHash == revised.value.drawing.program.contentHash)
    let ref = try #require(sketches.selected?.reference)
    let verified = try await StudioArtistProof.resolve(in: library, drawing: ref)
    #expect(verified.guideKind == nil)
    let revisit = try #require(browser.beginCodexAuthoring(route: route))
    #expect(revisit.usePhoto && revisit.canUsePrevious && !revisit.approval)
    revisit.usePhoto = false
    #expect(!revisit.canUsePrevious && revisit.guideKind == nil)
    revisit.usePhoto = true
    #expect(revisit.canUsePrevious && revisit.guideKind == nil)
    await browser.stopCodexWork()
    #expect(try await library.drawings().entries.count == 2)
    let snapshot = try await library.freezeCorpus(includedAsOf: Date())
    _ = try CorpusSnapshot.verify(directory: snapshot.directory, expected: snapshot.digest)
  }

  @Test("Blank submission, exact compiler correction, retry, edit, exchange and pinned corpus replay")
  func blankCorrectionAndSave() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let libraryURL = root.appendingPathComponent("Studio")
    let library = DrawingLibrary(directoryURL: libraryURL)
    let sketches = PortraitSketchCollection(library: library)
    let prompt = "Draw a private synthetic sailboat."
    let invalid = Data("FIELD 100  100\r\nSTROKE 10 10  50 101  90 10\r\nSTROKE 70 39 30 31\r\n".utf8)
    let repaired = Data("FIELD 100 100\nSTROKE 10 10 50 85 90 10\nSTROKE 70 39 30 31\n".utf8)
    let transport = CodexWorkflowTransport([invalid, repaired])
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    _ = try await library.setCorpusRetentionEnabled(true)

    // The typed model and hand-authored text must report the same geometry refusal.
    let hand = try #require(browser.beginStrokeAuthoring())
    hand.edit(String(decoding: invalid, as: UTF8.self))
    await browser.saveStroke(hand, route: navigation).value
    let expected = try #require(hand.diagnostic)
    browser.dismissStrokeAuthoring()
    let agent = try #require(browser.beginCodexAuthoring(route: route))
    agent.instruction = prompt
    agent.requestedHeight = "43"
    try await mount(StudioCodexAuthoringView(draft: agent, library: library,
      generate: { _ in }, save: {}, close: {}), name: "StudioCodexEntry",
      labels: ["Prompt Agent", "Intended height", "Studio fixture", "High reasoning", "Allow this submission"])
    await browser.generateCodex(agent, correcting: false, route: navigation).value
    #expect(await transport.requests.isEmpty && agent.phase == .ready)
    agent.approval = true
    await browser.generateCodex(agent, correcting: false, route: navigation).value
    #expect(agent.phase == .refused && agent.canCorrect && !agent.approval)
    let diagnosis = try #require(agent.diagnostics.first)
    #expect(diagnosis.code == expected.code.rawValue && diagnosis.pointIndex == expected.pointIndex)
    #expect(diagnosis.line == expected.location?.line && diagnosis.column == expected.location?.column)
    await browser.generateCodex(agent, correcting: true, route: navigation).value
    #expect(await transport.requests.count == 1)
    agent.approval = true
    await browser.generateCodex(agent, correcting: true, route: navigation).value
    let compiled = try #require(agent.candidate, Comment(rawValue: agent.message ?? "No compiled result"))
    #expect(agent.phase == .compiled && !agent.canCorrect)
    try await mount(StudioCodexAuthoringView(draft: agent, library: library,
      generate: { _ in }, save: {}, close: {}), name: "StudioCodexCandidate",
      labels: ["First pass refused", "Correction compiled", "Passed Stroke compilation", "Save Drawing"])
    let requests = await transport.requests
    #expect(requests.map(\.purpose.rawValue) == ["drawing", "correction"])
    #expect(requests.allSatisfy { $0.images.isEmpty })
    let packet = try requestJSON(requests[1])
    #expect(packet["refusedStroke"] as? String == String(decoding: invalid, as: UTF8.self))
    #expect((packet["observations"] as? [[String: Any]])?.first?["code"] as? String == diagnosis.code)
    #expect((packet["observations"] as? [[String: Any]])?.first?["strokeID"] == nil)
    #expect(packet["target"] == nil && packet["requestedHeightMM"] as? Double == 43)

    try await library.editFault(.beforeSQLCommit)
    await browser.saveCodex(agent, route: navigation).value
    #expect(agent.phase == .compiled && agent.message?.contains("Save failed") == true)
    #expect(agent.candidate?.intent == compiled.intent && route.drawing == nil)
    let pending = try #require(await library.strokePendingReference(compiled.intent.id))
    try await library.editFault(nil)
    await browser.saveCodex(agent, route: navigation).value
    #expect(await transport.requests.count == 2 && route.drawing == pending)
    let drawing = try #require(sketches.selected)
    #expect(drawing.reference == pending && drawing.program == compiled.value.drawing.program)
    #expect(drawing.input == .none && drawing.units.intendedPhysicalFieldMM?.height == 43)
    #expect(!browser.canCompareDrawing(drawing))
    await #expect(throws: (any Error).self) {
      _ = try await StudioArtistProof.resolve(in: library, drawing: pending)
    }
    let records = try await library.corpusHistory()
    let attempts = records.compactMap { record -> CorpusAttempt? in
      if case .attempt(let attempt) = record, attempt.provenance?.identity.artist == CodexStrokeProfile.producer { return attempt }
      return nil
    }
    let refusal = try #require(attempts.first { $0.outcome == .rejected })
    let correction = try #require(attempts.first { $0.outcome == .corrected })
    #expect(refusal.rawOutput?.bytes == invalid && refusal.compilerDiagnostics == [diagnosis])
    #expect(correction.id != refusal.id && correction.parents == [refusal.id] && correction.rawOutput?.bytes == repaired)
    #expect(correction.provenance?.instructions == prompt && correction.provenance?.target == nil)
    #expect(correction.provenance?.identity.modelRevision == "Studio fixture/fixture-1")
    #expect(correction.drawing == pending && correction.program == drawing.program)
    #expect(correction.preview != nil && correction.compilerDiagnostics == [])
    #expect(records.contains {
      guard case .assessment(let value) = $0 else { return false }
      return value.target == .attempt(refusal.id) && value.author == .compiler(revision: "adaptiveplotter.stroke-program/1")
        && value.answer == .diagnostics([diagnosis])
    })
    #expect(browser.corpusCaptureStatus.issue == nil)

    let editor = try #require(browser.beginEdit())
    await editor.load()
    editor.remove([drawing.program.strokes[0].id])
    #expect(await editor.save())
    #expect(browser.finishEdit(editor))
    let edited = try #require(sketches.selected)
    let editedRef = try #require(edited.reference)
    #expect(edited.parent == .present(pending) && edited.program.strokes == Array(drawing.program.strokes.suffix(1)))
    browser.close()
    await sketches.shutdown()
    let frozen = try await library.freezeCorpus(includedAsOf: Date().addingTimeInterval(1))
    let separate = root.appendingPathComponent("Verified")
    try FileManager.default.copyItem(at: frozen.directory, to: separate)
    await library.closeLibrary()

    let snapshot = try CorpusSnapshot.verify(directory: separate, expected: frozen.digest)
    #expect(snapshot.digest == frozen.digest)
    try rejectRepinned(snapshot: separate, root: root, name: "wrong-refusal", id: correction.id, variant: "attempt") {
      let provenance = try #require($0["provenance"] as? [String: Any])
      let text = try #require(provenance["settingsJSON"] as? String)
      let data = try #require(Data(base64Encoded: text))
      var settings = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
      settings["refusedRaw"] = ExchangeDigest.hash(repaired).description
      var changed = provenance
      changed["settingsJSON"] = try JSONSerialization.data(withJSONObject: settings).base64EncodedString()
      $0["provenance"] = changed
    }
    let reopened = DrawingLibrary(directoryURL: libraryURL)
    #expect(try await reopened.drawing(editedRef).program == edited.program)
    let dxURL = root.appendingPathComponent("AgentDrawing.zip")
    try await reopened.exportDrawing(editedRef, to: dxURL)
    let carrier = try DrawingExchangeCarrier.stageZIP(dxURL, stagingParent: root)
    #expect(!carrier.files.entries.keys.contains { $0.contains("corpus") })
    let portable = DrawingLibrary(directoryURL: root.appendingPathComponent("Portable"))
    #expect(try await portable.importDrawings(from: dxURL) == [editedRef])
    let portableBase = try await portable.drawing(pending)
    #expect(portableBase.program == drawing.program && portableBase.producer == drawing.producer)
    let receipt = String(decoding: portableBase.producer.originalJSON, as: UTF8.self)
    #expect(!receipt.contains(prompt) && !receipt.contains("STROKE") && receipt.contains("Studio fixture"))
    await portable.closeLibrary()
    await reopened.closeLibrary()

    if let output = ProcessInfo.processInfo.environment["STUDIO_CODEX_FIXTURE_OUTPUT"] {
      let directory = URL(fileURLWithPath: output, isDirectory: true)
      try FileManager.default.copyItem(at: separate, to: directory.appendingPathComponent("snapshot"))
      try FileManager.default.copyItem(at: dxURL, to: directory.appendingPathComponent("AgentDrawing.zip"))
      try (frozen.digest.description + "\n").write(to: directory.appendingPathComponent("freeze-pin.txt"),
        atomically: true, encoding: .utf8)
    }
  }

  @Test("A refusal is retained when its exact correction exceeds the prompt cap", arguments: [false, true])
  func repairSizeBound(escaped: Bool) async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let sketches = PortraitSketchCollection(library: library)
    let raw = Data(String(repeating: escaped ? "\\" : "x", count: (escaped ? 200 : 400) * 1_024).utf8)
    let transport = CodexWorkflowTransport([raw])
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    _ = try await library.setCorpusRetentionEnabled(true)
    let draft = try #require(browser.beginCodexAuthoring(route: route))
    draft.instruction = "Draw a synthetic example."
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    #expect(draft.phase == .refused && !draft.canCorrect && draft.message?.contains("correction submission limit") == true)
    draft.approval = true
    await browser.generateCodex(draft, correcting: true, route: navigation).value
    #expect(await transport.requests.map(\.purpose) == [.drawing])
    let records = try await library.corpusHistory()
    let first = try #require(records.compactMap { record -> CorpusAttempt? in
      if case .attempt(let value) = record { return value }
      return nil
    }.first)
    #expect(first.outcome == .rejected && first.rawOutput?.bytes == raw && first.diagnostics == draft.diagnostics)
    #expect(browser.corpusCaptureStatus.issue == nil)
    await browser.stopCodexWork()
    await sketches.shutdown()
    await library.closeLibrary()
  }

  @Test("Compound budget and geometry refusal retains the first host diagnostic and corrects with exact lineage")
  func budgetPrecedesGeometry() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let sketches = PortraitSketchCollection(library: library)
    let refused = Data(("FIELD 100 100\n" + String(repeating: "STROKE 1 1 2 2\n", count: 1_500)
      + "STROKE 1 1 101 2\n").utf8)
    let corrected = Data("FIELD 100 100\nSTROKE 1 1 2 2\n".utf8)
    let transport = CodexWorkflowTransport([refused, corrected])
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    _ = try await library.setCorpusRetentionEnabled(true)
    let draft = try #require(browser.beginCodexAuthoring(route: route))
    draft.instruction = "Draw three synthetic marks."
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    let expected = CorpusDiagnostic(.strokeBudget(maximum: 1_500))
    #expect(draft.phase == .refused && draft.canCorrect && draft.diagnostics == [expected])
    let history = try await library.corpusHistory()
    let refusal = try #require(history.compactMap { if case .attempt(let value) = $0 { value } else { nil } }.first)
    #expect(refusal.rawOutput?.bytes == refused && refusal.compilerDiagnostics == [expected])
    let compiler = try #require(history.compactMap { if case .assessment(let value) = $0 { value } else { nil } }.first)
    let solo = try await library.freezeCorpus(includedAsOf: Date(), excluding: [compiler.id: "Isolate first-pass diagnostic replay."])
    #expect(try CorpusSnapshot.verify(directory: solo.directory, expected: solo.digest).recordCount == 1)
    try rejectRepinned(snapshot: solo.directory, root: root, name: "changed-compiler-budget", id: refusal.id,
      variant: "attempt", errorText: "differs from the ArtistHost admission order") {
      let changed = [CorpusDiagnostic(.strokeBudget(maximum: 1_499))]
      let value = try JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(changed))
      $0["diagnostics"] = value
      $0["compilerDiagnostics"] = value
    }
    draft.approval = true
    await browser.generateCodex(draft, correcting: true, route: navigation).value
    let accepted = try #require(draft.candidate)
    #expect(accepted.parents == [refusal.id] && accepted.corrected)
    await browser.saveCodex(draft, route: navigation).value
    let retained = try #require(try await library.corpusRecord(accepted.value.attempt))
    guard case .attempt(let result) = retained else { throw CorpusError.invalid("Missing compound-refusal successor.") }
    #expect(result.outcome == .corrected && result.parents == [refusal.id])
    let prompt = try #require(await transport.requests.last)
    let repairPacket = try requestJSON(prompt)
    #expect(repairPacket["refusedStroke"] as? String == String(decoding: refused, as: UTF8.self))
    #expect((repairPacket["observations"] as? [[String: Any]])?.first?["maximum"] as? Int == 1_500)
    #expect(browser.corpusCaptureStatus.issue == nil)
    await browser.stopCodexWork()
    await sketches.shutdown()
    await library.closeLibrary()
  }

  @Test("Explicitly selected Photo variant sends only its locally verified prepared raster")
  func photoVariantWithoutSelectedDrawing() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let libraryURL = root.appendingPathComponent("Studio")
    let library = DrawingLibrary(directoryURL: libraryURL)
    let original = FlowAuthoringFixture.image(3)
    let photo = try PortraitDrawingImages.photo(data: original, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: .now)
    let style = PortraitAuthoringModel.defaultStrokeStyle
    let produced = try await StudioArtists.flow.make().draw(input: .init(data: original, photo: photo),
      settings: .init(recipe: .standard, analysisOptions: .init(cropToFace: false, removeBackground: false), strokeStyle: style))
    let input = try #require(produced.pendingInput)
    _ = try await library.retain(produced.drawing, reason: "synthetic variant", closure: .init(input: input))
    let field = produced.drawing.program.fieldExtent
    let text = "FIELD \(field.width) \(field.height)\nSTROKE 0 0 \(field.width) \(field.height)\n"
    let output = Data(text.utf8)
    let transport = CodexWorkflowTransport([output])
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    route.focusPhoto(photo.reference)
    route.input = input.reference
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    let draft = try #require(browser.beginCodexAuthoring(route: route))
    #expect(sketches.selected == nil && route.drawing == nil && draft.photoReference == input.reference)
    #expect(draft.usePhoto && !draft.approval && draft.instruction.contains("this crop"))
    #expect(!draft.canGenerate && draft.guideKind == nil)
    draft.selectPrompt(.movieStar)
    try await mount(StudioCodexAuthoringView(draft: draft, library: library,
      generate: { _ in }, save: {}, close: {}).padding(20), name: "StudioPhotoPrompt",
      labels: ["Movie star", "background bare", "Prepared photo", "Intended height", "Allow this submission"],
      size: CGSize(width: 640, height: 570))
    draft.instruction = "Trace the prepared synthetic shape."
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    let candidate = try #require(draft.candidate, Comment(rawValue: draft.message ?? "No candidate was compiled"))
    let request = try #require(await transport.requests.first)
    let raster = try #require(input.assets.first { $0.descriptor.asset == input.record.raster })
    #expect(request.images == [try DrawingLibraryThumbnail.displayPixels(raster)])
    #expect(request.images.allSatisfy { $0 != original })
    #expect(candidate.value.drawing.input == .present(input.reference))
    #expect(candidate.value.drawing.program.fieldExtent == field)
    #expect((try requestJSON(request))["cropAttached"] as? Bool == true)
    #expect(request.prompt.contains("VERSION 1\nFIELD \(field.width) \(field.height)\n"))
    #expect(request.prompt.contains("Y = \(field.height), \(field.height / 2), 0"))
    #expect(!request.prompt.contains("Invent a face"))
    await browser.saveCodex(draft, route: navigation).value
    let saved = try #require(sketches.selected)
    #expect(route.photo == photo.reference && route.drawing == saved.reference)
    #expect(PortraitLineEditModel.canShowSource(saved))
    let presentedCrop = try await library.input(input.reference)
    #expect(saved.input == .present(presentedCrop.reference) && saved.capabilities.supported.contains(.preview))
    #expect(presentedCrop.record.supportsSourceProjection && presentedCrop.photo.record.supportsSourceProjection)
    let overlay = try DrawingSourceOverlay(drawing: saved, input: presentedCrop)
    let lo = try Point2<FieldSpace>(x: 0, y: 0)
    let hi = try Point2<FieldSpace>(x: field.width, y: field.height)
    let projected = try [lo, hi].map(overlay.sourcePoint)
    #expect(overlay.artwork.paths[0].points == projected)
    #expect(try overlay.fieldPoint(projected[1]).distance(to: hi) < 1e-6)
    #expect(try await library.corpusHistory().isEmpty)
    let savedRef = try #require(saved.reference)
    let portable = root.appendingPathComponent("PhotoCodexDrawing.zip")
    try await library.exportDrawing(savedRef, to: portable)
    browser.close()
    await sketches.shutdown()
    await library.closeLibrary()
    let cold = DrawingLibrary(directoryURL: libraryURL)
    #expect(try await cold.drawing(savedRef).program == saved.program)
    let approved = try await StudioArtistProof.resolve(in: cold, drawing: savedRef)
    #expect(approved.input.reference == input.reference && approved.png == request.images.first)
    #expect(approved.attempt == candidate.value.attempt && approved.context.requestedSize == nil)
    let pair = try await StudioComparison.prepare(in: cold, drawing: savedRef, epoch: UUID(), flowFirst: false)
    #expect(pair.referencePNG == approved.png && pair.programs.first == saved.program)
    let reopened = try await StudioComparison.replay(in: cold, presentation: pair.presentation)
    #expect(reopened.images == pair.images && reopened.referencePNG == approved.png)
    #expect(try await cold.drawings().entries.count == 2)
    #expect(try await cold.corpusHistory().isEmpty)
    let fromCarrier = DrawingLibrary(directoryURL: root.appendingPathComponent("Receiver"))
    #expect(try await fromCarrier.importDrawings(from: portable) == [savedRef])
    let received = try await fromCarrier.drawing(savedRef)
    // Import conveys the Drawing and digest, never another Library's local approval.
    await #expect(throws: (any Error).self) {
      _ = try await StudioComparison.prepare(in: fromCarrier, drawing: savedRef, epoch: UUID(), flowFirst: true)
    }
    let importedCrop = try await fromCarrier.input(input.reference)
    #expect(received.program == saved.program && received.input == .present(input.reference))
    #expect(importedCrop.reference == input.reference && importedCrop.photo.reference == photo.reference)
    let importedOverlay = try DrawingSourceOverlay(drawing: received, input: importedCrop)
    #expect(importedOverlay.artwork.paths[0].points == projected)
    if let output = ProcessInfo.processInfo.environment["STUDIO_CODEX_FIXTURE_OUTPUT"] {
      let directory = URL(fileURLWithPath: output, isDirectory: true)
      try FileManager.default.copyItem(at: portable, to: directory.appendingPathComponent("PhotoCodexDrawing.zip"))
    }
    await fromCarrier.closeLibrary()
    await cold.closeLibrary()
  }

  @Test("One submitted request survives navigation, stays unsaved and stops on shutdown", arguments: [false, true])
  func backgroundRequest(close: Bool) async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let sketches = PortraitSketchCollection(library: library)
    let transport = CodexWorkflowTransport([Data("FIELD 100 100\nSTROKE 1 1 80 40\n".utf8)], holdFirst: true)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    let draft = try #require(browser.beginCodexAuthoring(route: route))
    draft.approval = true
    let task = browser.generateCodex(draft, correcting: false, route: navigation)
    await transport.waitUntilFirstInvocation()
    #expect(browser.codexInBackground && !browser.isAuthoringStroke)
    route.collection = .drawings
    let destination = route
    await browser.restore(route)
    #expect(browser.beginCodexAuthoring(route: route) == nil)
    #expect(browser.beginStrokeAuthoring() != nil)
    browser.dismissStrokeAuthoring()
    #expect(browser.codexDraft === draft && draft.phase == .generating)
    if close { browser.close() }
    await transport.releaseFirst()
    await task.value
    #expect(route == destination && sketches.selected == nil)
    #expect(await transport.requests.count == 1)
    #expect(try await library.drawings().entries.isEmpty)
    if close {
      #expect(browser.codexDraft == nil && draft.candidate == nil)
    } else {
      #expect(browser.codexDraft === draft && draft.phase == .compiled)
      await browser.saveCodex(draft, route: navigation).value
      #expect(route.drawing != nil && !browser.codexInBackground && browser.codexDraft == nil)
      #expect(try await library.drawings().entries.count == 1)
    }
    browser.close()
    await browser.stopCodexWork()
    await sketches.shutdown()
  }

  @Test("A cancelled attempt cannot change the replacement draft; discard retains private bytes when enabled")
  func cancelAndReplace() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let sketches = PortraitSketchCollection(library: library)
    let raw = Data("FIELD 100 100\nSTROKE 1 1 80 40\n".utf8)
    let transport = CodexWorkflowTransport([raw, raw], holdFirst: true)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    _ = try await library.setCorpusRetentionEnabled(true)
    let first = try #require(browser.beginCodexAuthoring(route: route))
    first.instruction = "First synthetic shape"
    first.approval = true
    let late = browser.generateCodex(first, correcting: false, route: navigation)
    await transport.waitUntilFirstInvocation()
    #expect(first.phase == .generating)
    let progress = try #require(first.progress)
    progress.update(.waiting)
    try await mount(StudioCodexAuthoringView(draft: first, library: library,
      generate: { _ in }, save: {}, close: {}).padding(20), name: "StudioWaitingForDrawing",
      labels: ["Waiting for Codex", "First synthetic shape", "Cancel"],
      size: CGSize(width: 640, height: 570))
    browser.dismissCodexAuthoring()
    let replacement = try #require(browser.beginCodexAuthoring(route: route))
    replacement.instruction = "Replacement synthetic shape"
    replacement.approval = true
    await browser.generateCodex(replacement, correcting: false, route: navigation).value
    let settled = try #require(replacement.candidate?.value)
    await transport.releaseFirst()
    await late.value
    #expect(first.progress == nil && replacement.progress == nil)
    #expect(replacement.candidate?.value.attempt == settled.attempt && first.candidate == nil)
    browser.dismissCodexAuthoring()
    var discarded: CorpusAttempt?
    for _ in 0..<200 {
      if case .attempt(let record)? = try await library.corpusRecord(settled.attempt) {
        discarded = record
        break
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(discarded?.outcome == .cancelled && discarded?.rawOutput?.bytes == raw)
    #expect(discarded?.program == settled.drawing.program && discarded?.drawing == nil)
    #expect(discarded?.compilerDiagnostics == [] && browser.corpusCaptureStatus.issue == nil)
    #expect(try await library.drawings().entries.isEmpty)
    browser.close()
    await sketches.shutdown()
    await library.closeLibrary()
  }

  @Test("Closing Codex before Library save admission settles only the opted-in compiler capture", arguments: [false, true])
  func cancelQueuedCodexSave(retain: Bool) async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let sketches = PortraitSketchCollection(library: library)
    let bytes = Data("FIELD 100 100\nSTROKE 1 1 20 25\n".utf8)
    let transport = CodexWorkflowTransport([bytes])
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    if retain { _ = try await library.setCorpusRetentionEnabled(true) }
    let draft = try #require(browser.beginCodexAuthoring(route: route))
    draft.instruction = "Draw one synthetic line."
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    let candidate = try #require(draft.candidate)
    #expect(draft.phase == .compiled && candidate.value.drawing.program.strokes.count == 1)
    let gate = DrawingEditCommitGate()
    try await library.editGate(gate)
    let unrelated = try DrawingEditFixture.value()
    let holding = Task { try await library.retain(unrelated, reason: "unrelated prior save") }
    defer { gate.release() }
    try #require(await gate.waitUntilHeld())
    let save = browser.saveCodex(draft, route: navigation)
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while sketches.inFlight == 0, draft.busy, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(sketches.inFlight == 1 && draft.phase == .saving)
    browser.dismissCodexAuthoring()
    gate.release()
    let control = try await holding.value
    await save.value
    await browser.stopCodexWork()
    #expect(await transport.requests.count == 1)
    #expect(browser.codexDraft == nil && route.drawing == nil && sketches.selected == nil)
    #expect(try await library.drawings().entries.map(\.reference) == [control.reference])
    #expect(await library.pendingEditResources().count == 0)
    let records = try await library.corpusHistory()
    if retain {
      let retained = try #require(try await library.corpusRecord(candidate.value.attempt))
      guard case .attempt(let cancelled) = retained else { throw CorpusError.invalid("Missing cancelled Codex attempt.") }
      #expect(cancelled.outcome == .cancelled && cancelled.drawing == nil && cancelled.compilerDiagnostics == [])
      #expect(cancelled.program == candidate.value.drawing.program && cancelled.rawOutput?.bytes == bytes)
      #expect(records.count == 2 && records.contains { record in
        if case .assessment(let assessment) = record {
          return assessment.target == .attempt(cancelled.id) && assessment.answer == .diagnostics([])
        }
        return false
      })
    } else { #expect(records.isEmpty) }
    #expect(browser.corpusCaptureStatus.issue == nil)
    browser.close()
    await sketches.shutdown()
    await library.closeLibrary()
  }

  @Test("Changing private retention during a submission cannot reauthorize its old capture")
  func revokedCaptureStillSavesDrawing() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let sketches = PortraitSketchCollection(library: library)
    let raw = Data("FIELD 100 100\nSTROKE 10 10 60 70\n".utf8)
    let transport = CodexWorkflowTransport([raw], holdFirst: true)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    _ = try await library.setCorpusRetentionEnabled(true)
    let draft = try #require(browser.beginCodexAuthoring(route: route))
    draft.instruction = "Draw a disposable test line"
    draft.approval = true
    let ongoing = browser.generateCodex(draft, correcting: false, route: navigation)
    await transport.waitUntilFirstInvocation()
    _ = try await library.setCorpusRetentionEnabled(false)
    _ = try await library.setCorpusRetentionEnabled(true)
    await transport.releaseFirst()
    await ongoing.value
    await browser.saveCodex(draft, route: navigation).value
    #expect(sketches.selected != nil)
    #expect(await transport.requests.count == 1)
    #expect(try await library.corpusHistory().isEmpty)
    #expect(browser.corpusCaptureStatus.issue == .consentChanged)
    browser.close()
    await sketches.shutdown()
    await library.closeLibrary()
  }

  @Test("Local choice replays approved saved Codex after erasure while historical private v1 evidence remains strict")
  func matchedComparison() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("Studio"))
    let original = FlowAuthoringFixture.image(1)
    let photo = try PortraitDrawingImages.photo(data: original, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: .now)
    let native = try await StudioArtists.flow.make().draw(input: .init(data: original, photo: photo),
      settings: .init(recipe: .standard, analysisOptions: .init(cropToFace: false, removeBackground: false),
        strokeStyle: PortraitAuthoringModel.defaultStrokeStyle))
    let input = try #require(native.pendingInput)
    _ = try await library.retain(native.drawing, reason: "synthetic", closure: .init(input: input))
    let field = native.drawing.program.fieldExtent
    let source = "FIELD \(field.width) \(field.height)\nSTROKE 1 1 20 55 40 1\n"
    let transport = CodexWorkflowTransport([Data(source.utf8)])
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    route.focusPhoto(photo.reference)
    route.input = input.reference
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    _ = try await library.setCorpusRetentionEnabled(true)
    let draft = try #require(browser.beginCodexAuthoring(route: route))
    draft.instruction = "Draw a private synthetic tent."
    draft.requestedHeight = "48"
    draft.usePhoto = true
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    let generated = try #require(draft.candidate)
    await browser.saveCodex(draft, route: navigation).value
    let saved = try #require(sketches.selected, Comment(rawValue: draft.message ?? "Agent candidate did not save"))
    let agentReference = try #require(saved.reference)
    let standalone = try await library.freezeCorpus(includedAsOf: Date())
    let loneAttempt = try #require(try CorpusSnapshot.verify(directory: standalone.directory, expected: standalone.digest).records.compactMap {
      if case .attempt(let firstPass) = $0 { return firstPass }
      return nil
    }.first)
    #expect(loneAttempt.outcome == .accepted && loneAttempt.parents.isEmpty)
    try rejectRepinned(snapshot: standalone.directory, root: root, name: "wrong-accepted-budget",
      id: loneAttempt.id, variant: "attempt", errorText: "exceeds its admitted artist budget") {
      var provenance = try #require($0["provenance"] as? [String: Any])
      var budget = try #require(provenance["budget"] as? [String: Any])
      budget["maximumPoints"] = 1
      provenance["budget"] = budget
      $0["provenance"] = provenance
    }

    #expect(browser.canCompareDrawing(saved))
    browser.compareDrawing(saved)
    #expect(browser.comparisonDrawing == agentReference)
    let approved = try await StudioArtistProof.resolve(in: library, drawing: agentReference)
    let epoch = UUID()
    let pair = try await StudioComparison.prepare(in: library, drawing: agentReference, epoch: epoch, flowFirst: true)
    #expect(pair.referencePNG == approved.png && pair.presentation.context == approved.context)
    #expect(pair.presentation.candidates[1].priorPreview && pair.presentation.candidates[1].attempt == loneAttempt.id)
    #expect(pair.presentation.context.requestedSize?.height == 48 && pair.presentation.context.target == nil)
    #expect(pair.presentation.context.budget == StudioComparisonContext.limits)
    #expect(pair.presentation.context.appearance == .unknown && pair.programs[1] == saved.program)
    let replay = try await StudioComparison.replay(in: library, presentation: pair.presentation)
    #expect(replay.images == pair.images && replay.programs == pair.programs)
    #expect(try await library.drawings().entries.count == 2)
    #expect(try await library.inputs(for: photo.reference).entries.count == 1)
    #expect(try await library.corpusHistory().count == standalone.manifest.entries.count)
    #expect(await transport.requests.count == 1)
    browser.dismissComparison()
    #expect(browser.comparisonDrawing == nil)
    #expect(sketches.selected?.reference == agentReference)

    let legacy = try await legacyPair(in: library, candidate: generated.value, saved: saved, linked: true)
    let consent = try #require(try await library.corpusConsent())
    try await library.retainCorpusAssessment(.init(id: UUID(), target: .comparison(legacy.id), author: .human,
      answer: .selected(legacy.candidates[0].id)), consent: consent)
    try await library.retainCorpusAssessment(.init(id: UUID(), target: .comparison(legacy.id),
      author: .agent(model: "Studio fixture", revision: "fixture-1", rubric: "crop-and-line-economy/1"),
      answer: .selected(legacy.candidates[1].id), agentRationale: "B has more legible contours."), consent: consent)
    let frozen = try await library.freezeCorpus(includedAsOf: Date().addingTimeInterval(1))
    let checked = try CorpusSnapshot.verify(directory: frozen.directory, expected: frozen.digest)
    #expect(checked.records.contains { if case .comparison(let value) = $0 { return value.id == legacy.id }; return false })
    try rejectRepinned(snapshot: frozen.directory, root: root, name: "same-producer", id: legacy.id, variant: "comparison") {
      var match = try #require($0["matched"] as? [String: Any])
      match["producers"] = ["adaptiveplotter.flow-native", "adaptiveplotter.flow-native"]
      $0["matched"] = match
    }
    try rejectRepinned(snapshot: frozen.directory, root: root, name: "reversed-producer", id: legacy.id, variant: "comparison") {
      var match = try #require($0["matched"] as? [String: Any])
      match["producers"] = ["adaptiveplotter.codex-stroke", "adaptiveplotter.flow-native"]
      $0["matched"] = match
    }
    try rejectRepinned(snapshot: frozen.directory, root: root, name: "wrong-match-budget", id: legacy.id, variant: "comparison") {
      var match = try #require($0["matched"] as? [String: Any])
      var budget = try #require(match["budget"] as? [String: Any])
      budget["maximumPoints"] = 20_001
      match["budget"] = budget
      $0["matched"] = match
    }
    try rejectRepinned(snapshot: frozen.directory, root: root, name: "wrong-match-reference", id: legacy.id, variant: "comparison") {
      var match = try #require($0["matched"] as? [String: Any])
      let replacement = try #require(legacy.candidates.first?.preview)
      match["reference"] = try JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(replacement))
      $0["matched"] = match
    }
    if let output = ProcessInfo.processInfo.environment["STUDIO_CODEX_FIXTURE_OUTPUT"] {
      let directory = URL(fileURLWithPath: output, isDirectory: true)
      try FileManager.default.copyItem(at: frozen.directory, to: directory.appendingPathComponent("comparison-snapshot"))
      try (frozen.digest.description + "\n").write(to: directory.appendingPathComponent("comparison-pin.txt"),
        atomically: true, encoding: .utf8)
    }
    let votes = StudioDecisionStore(library: library)
    #expect(try await votes.history(for: photo.reference).events.isEmpty)
    let receipt = try pair.presentation.displayed(images: pair.images, reference: pair.referencePNG, epoch: epoch)
    let decision = try await votes.record(pair: pair, exposure: receipt, vote: .preferSecond, predecessor: nil, id: UUID())
    #expect(decision.winner == agentReference.revision)
    let bytes = try DrawingArtifactCoding.encoder().encode(decision)
    #expect(!String(decoding: bytes, as: UTF8.self).contains(draft.instruction))
    try await library.eraseCorpus()
    browser.close()
    await sketches.shutdown()
    await library.closeLibrary()
    let cold = DrawingLibrary(directoryURL: root.appendingPathComponent("Studio"))
    try await cold.open()
    let playback = try await StudioDecisionStore(library: cold).history(for: photo.reference, verifying: true)
    #expect(playback.eligible == [decision])
    #expect(try await cold.corpusHistory().isEmpty)
    #expect(await transport.requests.count == 1)
    await cold.closeLibrary()
  }

  @Test("Approval and Drawing publish together on retry and imported or altered evidence cannot stand in for them")
  func incompleteComparisonEvidence() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let original = FlowAuthoringFixture.image(1)
    let photo = try PortraitDrawingImages.photo(data: original, issuer: UUID(), captureID: UUID(),
      capturedAt: nil, importedAt: .now)
    let native = try await StudioArtists.flow.make().draw(input: .init(data: original, photo: photo),
      settings: .init(recipe: .standard, analysisOptions: .init(cropToFace: false, removeBackground: false),
        strokeStyle: PortraitAuthoringModel.defaultStrokeStyle))
    let input = try #require(native.pendingInput)
    _ = try await library.retain(native.drawing, reason: "synthetic", closure: .init(input: input))
    let field = native.drawing.program.fieldExtent
    let stroke = Data("FIELD \(field.width) \(field.height)\nSTROKE 1 1 20 55 40 1\n".utf8)
    let transport = CodexWorkflowTransport([stroke, stroke])
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    route.focusPhoto(photo.reference)
    route.input = input.reference
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    let draft = try #require(browser.beginCodexAuthoring(route: route))
    draft.instruction = "Draw a synthetic tent."
    draft.usePhoto = true
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    let generated = try #require(draft.candidate)
    let kind = "studio.codex.approval.v1"
    try await library.editFault(.beforeSQLCommit)
    await browser.saveCodex(draft, route: navigation).value
    #expect(draft.phase == .compiled && draft.candidate?.intent == generated.intent)
    let pending = try #require(await library.strokePendingReference(generated.intent.id))
    #expect(try await library.records(kind: kind).isEmpty)
    #expect(try await library.drawings().entries.count == 1)
    try await library.editFault(nil)
    await browser.saveCodex(draft, route: navigation).value
    let saved = try #require(sketches.selected)
    let savedRef = try #require(saved.reference)
    #expect(savedRef == pending)
    #expect(await transport.requests.count == 1)
    let rows = try await library.records(kind: kind)
    let row = try #require(rows.first)
    #expect(rows.count == 1 && row.drawings == [savedRef] && row.inputs == [input.reference])
    #expect(!String(decoding: row.payload, as: UTF8.self).contains(draft.instruction))
    #expect(!String(decoding: row.payload, as: UTF8.self).contains("STROKE"))
    let approved = try await StudioArtistProof.resolve(in: library, drawing: savedRef)
    #expect(approved.attempt == generated.value.attempt)
    var forged = try #require(try JSONSerialization.jsonObject(with: row.payload) as? [String: Any])
    forged["attempt"] = UUID().uuidString
    try await library.commitRecords([.init(kind: row.kind, id: row.id,
      payload: JSONSerialization.data(withJSONObject: forged, options: [.sortedKeys, .withoutEscapingSlashes]),
      drawings: row.drawings, photos: row.photos, inputs: row.inputs)])
    await #expect(throws: (any Error).self) {
      _ = try await StudioComparison.prepare(in: library, drawing: savedRef, epoch: UUID(), flowFirst: true)
    }
    try await library.commitRecords([row])
    #expect(try await library.corpusHistory().isEmpty)
    let consent = try #require(try await library.setCorpusRetentionEnabled(true))
    let historical = UUID()
    try await library.retainHistoricalCorpusDrawing(savedRef, id: historical, consent: consent)
    let pair = try await legacyPair(in: library, candidate: generated.value, saved: saved, linked: false)
    #expect(pair.candidates[1].attempt == nil)
    #expect(try await library.corpusRecord(generated.value.attempt) == nil)
    let flowAttempt = try #require(pair.candidates[0].attempt)
    #expect(flowAttempt != historical)
    let frozen = try await library.freezeCorpus(includedAsOf: Date().addingTimeInterval(1))
    let isolated = root.appendingPathComponent("IncompleteComparison")
    try FileManager.default.copyItem(at: frozen.directory, to: isolated)
    let verified = try CorpusSnapshot.verify(directory: isolated, expected: frozen.digest)
    let review = try #require(verified.manifest.entries.first { $0.id == pair.id })
    #expect(review.declaredDependencies == [flowAttempt])
    #expect(verified.manifest.entries.filter { $0.group == review.group }.count >= 3)
    #expect(verified.manifest.entries.filter { $0.group == review.group }.allSatisfy {
      if case .inspection = $0.disposition { return true }; return false
    })
    if let output = ProcessInfo.processInfo.environment["STUDIO_CODEX_FIXTURE_OUTPUT"] {
      let destination = URL(fileURLWithPath: output)
      try FileManager.default.copyItem(at: isolated, to: destination.appendingPathComponent("incomplete-comparison-snapshot"))
      try (frozen.digest.description + "\n").write(to: destination.appendingPathComponent("incomplete-comparison-pin.txt"),
        atomically: true, encoding: .utf8)
    }
    // An old receipt can describe precisely the same geometry without
    // establishing which comparison constraints the operator approved.
    let old = try Drawing(program: saved.program, input: saved.input, parent: .none,
      producer: StudioCodexProof.producer(model: "Studio fixture", revision: "fixture-1", cliVersion: nil,
        proof: nil), units: saved.units)
    let legacy = try await library.retain(old, reason: "pre-approval fixture").reference
    #expect(!StudioCodexProof.hasApprovalDigest(old))
    await #expect(throws: (any Error).self) {
      _ = try await StudioArtistProof.resolve(in: library, drawing: legacy)
    }

    // A durable commit can lose its reply. Dismissing the failed save must
    // resolve the original occurrence and must not invent a cancellation.
    let second = try #require(browser.beginCodexAuthoring(route: route))
    second.instruction = "Draw another synthetic tent."
    second.usePhoto = true
    second.approval = true
    await browser.generateCodex(second, correcting: false, route: navigation).value
    let next = try #require(second.candidate)
    try await library.editFault(.afterSQLCommit)
    await browser.saveCodex(second, route: navigation).value
    #expect(second.phase == .compiled)
    let admitted = try #require(await library.strokePendingReference(next.intent.id))
    try await library.editFault(nil)
    await browser.stopCodexWork()
    #expect(await library.pendingEditResources().count == 0)
    #expect(route.drawing == savedRef && admitted != savedRef)
    let proof = try await StudioArtistProof.resolve(in: library, drawing: admitted)
    #expect(proof.attempt == next.value.attempt && proof.attempt != approved.attempt)
    guard case .attempt(let captured)? = try await library.corpusRecord(proof.attempt) else {
      throw CorpusError.invalid("Missing admitted Codex capture.")
    }
    #expect(captured.outcome == .accepted && captured.drawing == admitted)
    #expect(browser.corpusCaptureStatus.issue == nil)
    #expect(await transport.requests.count == 2)
    browser.close()
    await sketches.shutdown()
    await library.closeLibrary()
  }

  /// Construct only the old private wire evidence for offline-reader tests.
  /// No Studio comparison writes these v1 observations.
  private func legacyPair(in library: DrawingLibrary, candidate: StudioCodexCandidate,
    saved: Drawing, linked: Bool) async throws -> CorpusComparison {
    let photo = try #require(candidate.photo)
    let source = photo.frozen.photo.reference
    let consent = try #require(try await library.corpusConsent())
    let id = UUID()
    let capture = try #require(await PortraitCorpusCapture.begin(library, id: id, source: source))
    await capture.sink.record(.artifact(.preparedInput, photo.png))
    let native = try await StudioArtists.flow.make().matchedFlow(retainedInput: photo.frozen, raster: photo.raster,
      style: candidate.style, size: candidate.requestedSize, target: nil, budget: candidate.budget,
      attempt: .sample(id), capture: capture.sink)
    let ref = try await library.retain(native.drawing, reason: "synthetic legacy fixture").reference
    let flow = try await library.drawing(ref)
    let height = candidate.requestedSize?.height ?? 100
    await capture.finish(drawing: ref, boundInput: flow.input,
      previewRecipe: .init(physicalHeightMM: height, appearance: candidate.appearance))
    let field = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0, maxX: photo.field.width, maxY: photo.field.height)
    let shown = try [flow, saved].enumerated().map { index, drawing in
      let paths = DrawingRenderGeometry.authored(drawing.program, physicalHeightMM: height, appearance: candidate.appearance)
      let geometry = CorpusPresentedGeometry(field: field, geometry: paths)
      let bitmap = try PortraitDrawingPreview.referenceImage(field: field, geometry: paths)
      return CorpusPresentedCandidate(id: drawing.program.id.rawValue, attempt: index == 0 ? id : (linked ? candidate.attempt : nil),
        drawing: drawing.reference, program: drawing.program, previewPNG: try PortraitDrawingPreview.png(bitmap), source: source,
        displayGeometry: geometry, attemptUnavailable: index == 1 && !linked ? "The exact Codex attempt is unavailable." : nil)
    }
    let match = CorpusMatchedDrawingComparison(input: photo.frozen.reference, referencePNG: photo.png,
      field: photo.field, requestedSize: candidate.requestedSize, target: nil,
      budget: candidate.budget, appearance: candidate.appearance, producers: [.nativeFlow, .codexStroke])
    let legacy = CorpusComparison(id: UUID(), candidates: shown,
      prompt: "Which drawing better describes the prepared reference with legible, economical lines?",
      conditions: ["rubric": "crop-and-line-economy/1", "renderer": CorpusPresentedGeometry.renderer],
      blind: true, source: source, matched: match)
    try await library.retainCorpusComparison(legacy, consent: consent)
    return legacy
  }

  #if DEBUG
  nonisolated private static var studioLoopbackPort: UInt16? {
    let environment = ProcessInfo.processInfo.environment
    guard environment["STUDIO_CODEX_LOOPBACK_CASE"] == "studio" else { return nil }
    return environment["STUDIO_CODEX_LOOPBACK_PORT"].flatMap(UInt16.init)
  }

  @Test("The signed Codex CLI returns a synthetic drawing through Studio save", .enabled(if: studioLoopbackPort != nil))
  func signedStudioAuthoringLoopback() async throws {
    let port = try #require(Self.studioLoopbackPort)
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let sketches = PortraitSketchCollection(library: library)
    let transport = CodexArtistClient(loopbackPort: port)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: transport)
    var route = DrawingLibraryRoute()
    let navigation = Binding(get: { route }, set: { route = $0 })
    await browser.restore(route)
    _ = try await library.setCorpusRetentionEnabled(true)
    let draft = try #require(browser.beginCodexAuthoring(route: route))
    await draft.loadModels()
    try #require(draft.modelReady && draft.model == transport.identity, Comment(rawValue: draft.modelError ?? "Missing default"))
    if ProcessInfo.processInfo.environment["STUDIO_CODEX_LOOPBACK_ALTERNATE"] == "1" {
      draft.selectModel("gpt-6.3-astra")
      draft.selectEffort(.medium)
      try #require(draft.model.model == "gpt-6.3-astra" && draft.model.effort == .medium)
    }
    let selected = draft.model
    draft.selectPrompt(.robot)
    if ProcessInfo.processInfo.environment["STUDIO_CODEX_FIXTURE_OUTPUT"] != nil {
      try await mount(StudioCodexAuthoringView(draft: draft, library: library,
        generate: { _ in }, save: {}, close: {}).padding(20), name: "StudioCodexPicker",
        labels: ["Model", "Reasoning", "Allow this submission"], size: CGSize(width: 640, height: 570))
    }
    draft.instruction = "STUDIO_SYNTHETIC_STROKE_ONLY"
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    let candidate = try #require(draft.candidate, Comment(rawValue: draft.message ?? "Signed subprocess supplied no candidate"))
    let program = candidate.value.drawing.program
    #expect(program.fieldExtent == (try Size2<FieldSpace>(width: 100, height: 100)))
    #expect(program.strokes.count == 1)
    let coordinates = try [Point2<FieldSpace>(x: 1, y: 2), Point2<FieldSpace>(x: 10, y: 12)]
    #expect(program.strokes.first?.path.points == coordinates)
    await browser.saveCodex(draft, route: navigation).value
    let reference = try #require(sketches.selected?.reference, Comment(rawValue: draft.message ?? "No retained Drawing"))
    browser.close()
    await browser.stopCodexWork()
    await sketches.shutdown()
    await library.closeLibrary()
    let cold = DrawingLibrary(directoryURL: root)
    let reopened = try await cold.drawing(reference)
    #expect(reopened.program == program && reopened.input == .none)
    #expect(reopened.producer.id == CodexStrokeProfile.producer)
    let receipt = try #require(JSONSerialization.jsonObject(with: reopened.producer.originalJSON) as? [String: String])
    #expect(receipt["modelRevision"] == "synthetic-loopback" && receipt["model"] == selected.model)
    #expect(receipt["reasoningEffort"] == selected.effort?.rawValue)
    let record = try #require(try await cold.corpusRecord(candidate.value.attempt))
    guard case .attempt(let retained) = record else { throw CorpusError.invalid("The signed Studio attempt did not survive cold open.") }
    #expect(retained.provenance?.identity.modelRevision == selected.model + "/synthetic-loopback")
    #expect(retained.outcome == .accepted && retained.drawing == reference)
    await cold.closeLibrary()
  }
  #endif

  @Test("Prompt Agent shows the selected model and reasoning level in the sheet")
  func promptModelPicker() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let transport = DrawingToolsTransport(selectable: true)
    let draft = StudioCodexDraft(photoReference: nil, photoOwner: nil, observation: nil,
      model: transport.identity, catalog: transport.catalog)
    await draft.loadModels()
    draft.selectModel("Second")
    draft.selectEffort(.medium)
    try await mount(StudioCodexAuthoringView(draft: draft, library: library,
      generate: { _ in }, save: {}, close: {}).padding(20), name: "StudioModelPicker",
      labels: ["Model", "Reasoning", "Second", "Medium", "Ink portrait", "Invent a face", "background bare", "Allow this submission"],
      size: CGSize(width: 640, height: 570))
    #expect(!draft.approval && !draft.canGenerate)
    await library.closeLibrary()
  }

  private func mount<Content: View>(_ content: Content, name: String, labels: [String],
    size: CGSize = CGSize(width: 950, height: 720)) async throws {
    _ = NSApplication.shared
    let view = content.frame(width: size.width, height: size.height).background(.white).environment(\.colorScheme, .light)
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: CGRect(origin: .init(x: -10_000, y: -10_000), size: size),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(160))
    host.layoutSubtreeIfNeeded()
    window.display()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let image = try #require(bitmap.cgImage)
    let text = VNRecognizeTextRequest()
    text.recognitionLevel = .accurate
    try VNImageRequestHandler(cgImage: image).perform([text])
    let recognized = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    for label in labels { #expect(recognized.localizedCaseInsensitiveContains(label), Comment(rawValue: recognized)) }
    if let output = ProcessInfo.processInfo.environment["STUDIO_CODEX_FIXTURE_OUTPUT"] {
      let url = URL(fileURLWithPath: output).appendingPathComponent(name + ".png")
      try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
    }
  }

  private func rejectRepinned(snapshot: URL, root: URL, name: String, id: UUID, variant: String,
    errorText: String? = nil, mutation: (inout [String: Any]) throws -> Void) throws {
    let forged = root.appendingPathComponent(name)
    try FileManager.default.copyItem(at: snapshot, to: forged)
    let payload = forged.appendingPathComponent("record-" + id.uuidString.lowercased() + ".json")
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: payload)) as? [String: Any])
    var tagged = try #require(json[variant] as? [String: Any])
    var body = try #require(tagged["_0"] as? [String: Any])
    try mutation(&body)
    tagged["_0"] = body
    json[variant] = tagged
    let record = try JSONDecoder().decode(CorpusRecord.self, from: JSONSerialization.data(withJSONObject: json))
    let encoded = try DrawingArtifactCoding.encoder().encode(record)
    try encoded.write(to: payload)
    let manifestURL = forged.appendingPathComponent("manifest.json")
    var manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
    var entries = try #require(manifest["entries"] as? [[String: Any]])
    let index = try #require(entries.firstIndex { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == id })
    entries[index]["digest"] = ExchangeDigest.hash(encoded).description
    entries[index]["byteCount"] = encoded.count
    manifest["entries"] = entries
    let typed = try JSONDecoder().decode(CorpusSnapshotManifest.self, from: JSONSerialization.data(withJSONObject: manifest))
    let bytes = try DrawingArtifactCoding.encoder().encode(typed)
    try bytes.write(to: manifestURL)
    let error = #expect(throws: CorpusError.self) { try CorpusSnapshot.verify(directory: forged, expected: .hash(bytes)) }
    if let errorText { #expect(error?.localizedDescription.contains(errorText) == true, Comment(rawValue: error?.localizedDescription ?? "No error")) }
  }

  private func requestJSON(_ request: CodexModelRequest) throws -> [String: Any] {
    let json = try #require(request.prompt.split(separator: "\n").last)
    return try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
  }
}

private actor CodexWorkflowTransport: CodexModelTransport {
  nonisolated let identity = CodexModelIdentity(model: "Studio fixture", revision: "fixture-1", effort: .high)
  private let samples: [Data]
  private let holdInvocation: Int?
  private let gate = CodexWorkflowGate()
  private(set) var requests: [CodexModelRequest] = []

  init(_ samples: [Data], holdFirst: Bool = false, holdInvocation: Int? = nil) {
    self.samples = samples; self.holdInvocation = holdFirst ? 0 : holdInvocation
  }

  func invoke(_ request: CodexModelRequest) async throws -> CodexModelResponse {
    let index = requests.count
    requests.append(request)
    guard samples.indices.contains(index) else { throw CodexModelError.unavailable }
    if index == holdInvocation { await gate.hold() }
    return .init(bytes: samples[index], identity: identity)
  }

  func waitUntilFirstInvocation() async { await gate.waitUntilHeld() }
  func waitUntilHeld() async { await gate.waitUntilHeld() }
  func releaseFirst() async { await gate.resume() }
}

private actor CodexWorkflowGate {
  private var enrolled: [CheckedContinuation<Void, Never>] = []
  private var release: CheckedContinuation<Void, Never>?

  func hold() async {
    await withCheckedContinuation { continuation in
      release = continuation
      for waiting in enrolled { waiting.resume() }
      enrolled.removeAll()
    }
  }

  func waitUntilHeld() async {
    if release == nil { await withCheckedContinuation { enrolled.append($0) } }
  }

  func resume() {
    release?.resume()
    release = nil
  }
}
