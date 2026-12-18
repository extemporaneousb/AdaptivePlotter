import DrawingLibrary
import Foundation
import PlotterModel
import PortraitCore
import PortraitLibrary
import PortraitStudioUI
import Testing

private extension DrawingLibrary {
  func holdSelectionRead(_ gate: DrawingEditCommitGate) throws { try gate.hold() }
}

@Suite("Exact drawing projection arbitration", .serialized)
@MainActor
struct DrawingProjectionRaceTests {
  private func pair(_ library: DrawingLibrary) async throws -> (Drawing, Drawing) {
    try await library.open()
    let style = try StrokeStyle(nominalLineWidth: 0.8, penProfileID: PenProfileID(UUID()))
    let program = try DrawingProgramCatalog.program(for: .line, style: style)
    let value = try Drawing(program: program, input: .none, parent: .none,
      producer: DrawingProducerReceipt(id: "example.projection-race", version: "1", recordJSON: Data("{}".utf8)))
    let first = try await library.retain(value, reason: "explicit-save")
    let second = try await library.retain(value, reason: "explicit-save")
    return try await (library.drawing(first.reference), library.drawing(second.reference))
  }

  private func unsupportedExchange(program: DrawingProgram, at bag: URL) throws -> DrawingRef {
    let value = try Drawing(program: program, input: .none, parent: .none,
      producer: DrawingProducerReceipt(id: "example.projection-feature", version: "1", recordJSON: Data("{}".utf8)))
    let frozen = try DrawingExchangeCodec.freeze(value, identity: .init(issuer: UUID()), createdAt: Date())
    var record = try #require(JSONSerialization.jsonObject(with: frozen.originalJSON) as? [String: Any])
    record["requiredFeatures"] = ["example.unsupported-plot/1"]
    let bytes = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys, .withoutEscapingSlashes])
    let reference = DrawingRef(issuer: frozen.reference.issuer, revision: frozen.reference.revision, digest: .hash(bytes))
    let programAsset = try ExchangeAsset(bytes: frozen.originalProgramJSON, mediaType: "application/json", encoding: DrawingExchangeCodec.strokeProfile)
    let receiptAsset = try ExchangeAsset(bytes: value.producer.originalJSON, mediaType: "application/json", encoding: "utf8-json")
    let encoder = DrawingArtifactCoding.encoder()
    let index: [String: Any] = ["profile": "adaptiveplotter.exchange/1", "requiredFeatures": [String](),
      "kind": "drawing", "roots": try JSONSerialization.jsonObject(with: encoder.encode([reference])),
      "includedAsOf": ISO8601DateFormatter().string(from: Date()),
      "assets": try JSONSerialization.jsonObject(with: encoder.encode([ExchangeAssetDescriptor(asset: programAsset), ExchangeAssetDescriptor(asset: receiptAsset)])),
      "attempts": [String](), "assessments": [String]()]
    let files: [String: Data] = ["data/exchange.json": try JSONSerialization.data(withJSONObject: index, options: [.sortedKeys, .withoutEscapingSlashes]),
      "data/drawings/" + reference.issuer.uuidString.lowercased() + "/" + reference.revision.uuidString.lowercased() + "/drawing.json": bytes,
      "data/objects/sha256/" + programAsset.object.description: frozen.originalProgramJSON,
      "data/objects/sha256/" + receiptAsset.object.description: value.producer.originalJSON]
    for (path, bytes) in files {
      let url = bag.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try bytes.write(to: url)
    }
    let bagit = Data("BagIt-Version: 1.0\nTag-File-Character-Encoding: UTF-8\n".utf8)
    let manifest = Data(files.keys.sorted().map { DrawingArtifactCoding.sha256(files[$0]!) + "  " + $0 + "\n" }.joined().utf8)
    try bagit.write(to: bag.appendingPathComponent("bagit.txt"))
    try manifest.write(to: bag.appendingPathComponent("manifest-sha256.txt"))
    try Data((DrawingArtifactCoding.sha256(bagit) + "  bagit.txt\n" + DrawingArtifactCoding.sha256(manifest) + "  manifest-sha256.txt\n").utf8)
      .write(to: bag.appendingPathComponent("tagmanifest-sha256.txt"))
    return reference
  }

  @Test("Unsupported per-record plot requirements remain inspectable but cannot be sent")
  func unsupportedPlotCannotPublish() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("drawing-unsupported-projection-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("library"))
    let (prior, _) = try await pair(library)
    let model = DrawingLibraryBrowserModel(sketches: PortraitSketchCollection(library: library))
    await model.select(prior.reference).value
    let request = try #require(model.makeHandoffRequest())
    let bag = root.appendingPathComponent("unsupported-exchange")
    let reference = try unsupportedExchange(program: prior.program, at: bag)
    #expect(try await library.importDrawings(from: bag) == [reference])
    let exact = try await library.drawing(reference)
    #expect(exact.program == prior.program && exact.capabilities.supported.isEmpty)
    #expect(try await library.drawings().entries.contains { $0.reference == reference })
    await model.select(reference).value
    #expect(model.sketches.selected?.reference == reference)
    #expect(!request.isCurrent && !model.canSendSelected)
    #expect(model.makeHandoffRequest() == nil)
    var callbackWasInvoked = false
    await model.sendSelected { _, _ in callbackWasInvoked = true; return nil }
    #expect(!callbackWasInvoked)
    try await library.exportDrawing(reference, to: root.appendingPathComponent("preserved.zip"))
    #expect(try await library.drawing(reference).requiredFeatures == ["example.unsupported-plot/1"])
    model.close()
    await model.sketches.shutdown()
    await library.closeLibrary()
  }

  @Test("An interrupted Library read cannot overwrite a newer exact selection, clear or close",
    arguments: ["selection", "save", "clear", "collection", "cancel", "shutdown", "close"])
  func newerSelectionWins(mode: String) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("drawing-projection-race-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (first, second) = try await pair(library)
    #expect(first.program == second.program && first.reference != second.reference)
    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel(sketches: sketches)
    let saved = try await sketches.retain(second, reason: "save")
    let gate = DrawingEditCommitGate()
    let blocker = Task.detached { try await library.holdSelectionRead(gate) }
    defer { gate.release() }
    try #require(await gate.waitUntilHeld())
    let old = browser.select(first.reference)
    while sketches.inFlight == 0 { await Task.yield() }
    var expected: DrawingRef?
    var pending: Task<Void, Never>?
    switch mode {
    case "selection":
      pending = browser.select(second.reference)
      expected = second.reference
    case "save":
      try sketches.selectLoaded(saved)
      expected = saved.reference
    case "clear": sketches.clearSelection()
    case "collection":
      try sketches.selectLoaded(second)
      expected = second.reference
    case "cancel": old.cancel()
    case "shutdown":
      pending = Task { await sketches.shutdown() }
      while !sketches.isClosing { await Task.yield() }
    default: browser.close()
    }
    gate.release()
    try await blocker.value
    await old.value
    await pending?.value
    #expect(sketches.selected?.reference == expected)
    browser.close()
    await sketches.shutdown()
    await library.closeLibrary()
  }
}
