import Foundation
@testable import DrawingLibrary
import PlotterModel
import PortraitCore
import Testing

private enum InjectedPublicationFailure: Error { case boundary }
private final class RetentionValidationCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  func increment() { lock.lock(); defer { lock.unlock() }; count += 1 }
  var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
private extension DrawingLibrary {
  func preparedPaths(_ prepared: DrawingLibraryPreparedRetention) throws -> Set<String> {
    guard let files = pendingRetentions[prepared.token]?.publication?.files else { throw DrawingLibraryError.invalidQuery }
    return Set(files.entries.keys)
  }
  func corruptPreparedInput(_ intent: DrawingLibraryRetentionIntent, reference: ImageInputRef) throws {
    guard let files = pendingRetentions[intent.id]?.publication?.files else { throw DrawingLibraryError.invalidQuery }
    let path = files.stagingURL.appendingPathComponent("data/inputs/" + reference.issuer.uuidString.lowercased()
      + "/" + reference.revision.uuidString.lowercased() + "/input.json")
    var bytes = try Data(contentsOf: path); bytes[bytes.startIndex] ^= 1
    try bytes.write(to: path, options: .atomic)
  }
  func failAt(_ boundary: LibraryExchangeCatalogBoundary?) throws {
    guard let expected = boundary else {
      cachedExchangeCatalog?.injectFault = nil
      return
    }
    let catalog = try commonCatalog()
    catalog.injectFault = { actual in
      if actual == expected { throw InjectedPublicationFailure.boundary }
    }
  }
  func committedDrawingCount() throws -> Int {
    guard let db = try commonReadDatabase(), try tableExists("dx_record", in: db) else { return 0 }
    return Int(try db.scalar("SELECT COUNT(*) FROM dx_record WHERE kind='drawing'") ?? "0") ?? 0
  }
}

@Suite("Drawing-first atomic selected paths", .serialized)
struct DrawingLibraryAtomicRetentionTests {
  private func value() throws -> Drawing {
    let style = try StrokeStyle(nominalLineWidth: 0.8, penProfileID: PenProfileID(UUID()))
    let line = try DrawingProgramCatalog.program(for: .line, style: style)
    let second = LogicalStroke(id: StrokeID(UUID()), path: line.strokes[0].path, style: style, ordering: 1)
    let program = try DrawingProgram(id: ProgramID(UUID()), fieldExtent: line.fieldExtent,
      strokes: [line.strokes[0], second], source: line.source)
    return try Drawing(program: program, input: .none, parent: .none,
      producer: DrawingProducerReceipt(id: "example.atomic", version: "1", recordJSON: Data("{}".utf8)))
  }
  @Test("Projected input links cannot publish if prepared source bytes change after admission")
  func preparedInputMutation() async throws {
    let root = DrawingLibraryPhotoFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try DrawingLibraryPhotoFixture(), library = DrawingLibrary(directoryURL: root)
    let intent = DrawingLibraryRetentionIntent()
    let prepared = try await library.prepareRetention(fixture.drawing(), reason: "save",
      closure: .init(input: fixture.input), intent: intent)
    try await library.corruptPreparedInput(intent, reference: fixture.input.reference)
    await #expect(throws: (any Error).self) { try await library.commitRetention(prepared) }
    #expect(try await library.committedDrawingCount() == 0)
    await library.closeLibrary()
  }
  @Test("A warm retained parent needs one final publication admission for a new edit")
  func boundedEditAdmission() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("drawing-edit-admission-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let counter = RetentionValidationCounter()
    let validators = DrawingProducerValidators([.init(id: "example.atomic", version: "1"): { _, _ in counter.increment() }])
    let library = DrawingLibrary(directoryURL: root, validators: validators)
    let parent = try await library.retain(value(), reason: "save")
    let base = try await library.drawing(parent.reference)
    let childValue = try base.applying(.remove([base.program.strokes[0].id]),
      to: parent.reference, programID: ProgramID())
    let bytes = Data(#"{"feature":1}"#.utf8)
    let asset = try ExchangeAsset(bytes: bytes, mediaType: "application/json", encoding: "utf8-json")
    let support = DrawingLibraryClosureAsset(descriptor: .init(asset: asset), bytes: bytes)
    let intent = DrawingLibraryRetentionIntent()
    let before = counter.value
    let child = try await library.prepareRetention(childValue, reason: "committed-edit",
      publicationAssets: [support], intent: intent)
    // Count actual producer entries, not a timing threshold dependent on CI load.
    #expect(counter.value - before == 1)
    await #expect(throws: DrawingLibraryError.self) {
      try await library.prepareRetention(childValue, reason: "committed-edit", intent: intent)
    }
    _ = try await library.commitRetentions([child], assets: [support])
    #expect(counter.value - before == 1)
    await library.closeLibrary()
    let reopened = DrawingLibrary(directoryURL: root, validators: validators)
    let saved = try await reopened.drawing(child.reference)
    #expect(saved.program == childValue.program)
    #expect(saved.parent == .present(parent.reference))
    #expect(saved.input == base.input)
    #expect(saved.producer.originalJSON == childValue.producer.originalJSON)
    #expect(saved.capabilities.producerVerified)
    #expect(try await reopened.asset(asset.object, maximumBytes: 1024) == bytes)
    await reopened.closeLibrary()
  }
  @Test("Pure preparation writes no active library; parent and child publish together or neither")
  func atomicParentChild() async throws {
    for boundary in [LibraryExchangeCatalogBoundary.beforeSQLPublication, .afterSQLCommit] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent("drawing-atomic-" + UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let library = DrawingLibrary(directoryURL: root)
      let parentValue = try value()
      let parent = try await library.prepareRetention(parentValue, reason: "committed-prune-parent")
      let childValue = try parent.drawing.applying(.remove([parentValue.program.strokes[0].id]),
        to: parent.reference, programID: ProgramID(UUID()))
      let child = try await library.prepareRetention(childValue, reason: "committed-prune")
      #expect(!FileManager.default.fileExists(atPath: root.path))
      try await library.failAt(boundary)
      await #expect(throws: InjectedPublicationFailure.self) {
        try await library.commitRetentions([parent, child])
      }
      // This independent readonly query must observe only committed SQL, not
      // clear the injector by entering the recovering writer accessor.
      #expect(try await library.committedDrawingCount() == (boundary == .beforeSQLPublication ? 0 : 2))
      try await library.failAt(nil)
      try await library.recover()
      #expect(Set(try await library.drawings().entries.map(\.reference)) == Set([parent.reference, child.reference]))
      let committed = try await library.commitRetentions([parent, child])
      #expect(Set(committed.map(\.reference)) == Set([parent.reference, child.reference]))
      #expect(try await library.committedDrawingCount() == 2)
      await library.closeLibrary()
      let reopened = DrawingLibrary(directoryURL: root)
      #expect(try await reopened.drawings().entries.count == 2)
      #expect(try await reopened.drawing(child.reference).parent == .present(parent.reference))
      #expect(try await reopened.drawing(parent.reference).program == parentValue.program)
      await reopened.closeLibrary()
    }
  }
  @Test("A multi-root current-format import publishes every root atomically")
  func importAllRoots() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("drawing-import-atomic-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = DrawingLibrary(directoryURL: root.appendingPathComponent("source"))
    let parent = try await source.prepareRetention(value(), reason: "save")
    let childValue = try parent.drawing.applying(.remove([parent.drawing.program.strokes[0].id]),
      to: parent.reference, programID: ProgramID(UUID()))
    let child = try await source.prepareRetention(childValue, reason: "committed-prune")
    _ = try await source.commitRetentions([parent, child])
    let package = root.appendingPathComponent("selected.zip")
    try await source.exportDrawing(child.reference, to: package)
    await source.closeLibrary()
    let multiRoot = root.appendingPathComponent("multi-root")
    try Self.multiRootPackage(package, roots: [parent.reference, child.reference], destination: multiRoot)
    let targetRoot = root.appendingPathComponent("target")
    let target = DrawingLibrary(directoryURL: targetRoot)
    try await target.failAt(.beforeSQLCommit)
    await #expect(throws: InjectedPublicationFailure.self) {
      try await target.importDrawings(from: multiRoot)
    }
    #expect(try await target.committedDrawingCount() == 0)
    try await target.failAt(nil)
    try await target.recover()
    #expect(try await target.committedDrawingCount() == 2)
    let imported = try await target.importDrawings(from: multiRoot)
    #expect(Set(imported) == Set([parent.reference, child.reference]))
    #expect(try await target.drawings().entries.count == 2)
    await target.closeLibrary()
    let reopened = DrawingLibrary(directoryURL: targetRoot)
    #expect(try await reopened.drawing(child.reference).parent == .present(parent.reference))
    #expect(try await reopened.drawing(parent.reference).program == parent.drawing.program)
    await reopened.closeLibrary()
  }

  @Test("Editing an imported pending ancestor trims its unselected descendant and transport tags")
  func pendingAncestorClosure() async throws {
    let root = DrawingLibraryPhotoFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = DrawingLibrary(directoryURL: root.appendingPathComponent("source"))
    let parent = try await source.prepareRetention(value(), reason: "save")
    let firstEdit = try parent.drawing.applying(.remove([parent.drawing.program.strokes[0].id]),
      to: parent.reference, programID: ProgramID())
    let child = try await source.prepareRetention(firstEdit, reason: "edit")
    _ = try await source.commitRetentions([parent, child])
    let zip = root.appendingPathComponent("child.zip")
    try await source.exportDrawing(child.reference, to: zip)
    await source.closeLibrary()
    let staged = try DrawingExchangeCarrier.stageZIP(zip, stagingParent: root)
    let package = try ExchangeAdmission.validate(staged)
    guard case .materialized(let original) = try #require(package.drawings[parent.reference]) else {
      Issue.record("Missing original parent"); return
    }
    let target = DrawingLibrary(directoryURL: root.appendingPathComponent("target"))
    _ = try await target.prepareRetention(original.drawing, reason: "selected-ancestor", closure: .init(publication: package))
    let edited = try original.drawing.applying(.remove([original.drawing.program.strokes[1].id]),
      to: parent.reference, programID: ProgramID())
    let prepared = try await target.prepareRetention(edited, reason: "edit")
    _ = try await target.commitRetention(prepared)
    #expect(try await target.drawing(prepared.reference).program == edited.program)
    #expect(try await target.drawing(parent.reference).program == original.drawing.program)
    await #expect(throws: DrawingLibraryError.self) { try await target.drawing(child.reference) }
    await target.closeLibrary()
  }

  @Test("A stored blob's unselected typed role is not inherited by a membership edit")
  func aliasedDependencyRoles() async throws {
    let root = DrawingLibraryPhotoFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let identity = ExchangeIdentity(issuer: UUID(), revision: UUID())
    let receiptBytes = try DrawingLibraryPhotoFixture.json([
      "profile": "example.opaque-photo/1", "ref": DrawingLibraryPhotoFixture.wire(identity)])
    let receipt = try DrawingProducerReceipt(id: "example.atomic", version: "1", recordJSON: receiptBytes)
    let drawing = try Drawing(program: value().program, input: .none, parent: .none, producer: receipt)
    let frozen = try DrawingExchangeCodec.freeze(drawing, identity: .init(issuer: UUID()), createdAt: Date())
    let program = try ExchangeAsset(bytes: frozen.originalProgramJSON, mediaType: "application/json", encoding: DrawingExchangeCodec.strokeProfile)
    let producer = try ExchangeAsset(bytes: receiptBytes, mediaType: "application/json", encoding: "utf8-json")
    let alias = "data/photos/" + identity.issuer.uuidString.lowercased() + "/" + identity.revision.uuidString.lowercased() + "/photo.json"
    let producerPath = "data/objects/sha256/" + producer.object.description
    let payload: [String: Data] = [
      "data/drawings/" + frozen.reference.issuer.uuidString.lowercased() + "/" + frozen.reference.revision.uuidString.lowercased() + "/drawing.json": frozen.originalJSON,
      "data/objects/sha256/" + program.object.description: frozen.originalProgramJSON,
      producerPath: receiptBytes, alias: receiptBytes,
      "data/exchange.json": try DrawingLibraryPhotoFixture.json([
        "profile": "adaptiveplotter.exchange/1", "requiredFeatures": [String](), "kind": "drawing",
        "roots": DrawingLibraryPhotoFixture.wire([frozen.reference]),
        "assets": DrawingLibraryPhotoFixture.wire([ExchangeAssetDescriptor(asset: program), .init(asset: producer)]),
        "attempts": [String](), "assessments": [String](), "includedAsOf": ISO8601DateFormatter().string(from: Date())]),
    ]
    let bag = root.appendingPathComponent("bag")
    try DrawingLibraryPhotoFixture.write(payload, to: bag)
    let staged = try DrawingExchangeCarrier.stageDirectory(bag, stagingParent: root)
    let package = try ExchangeAdmission.validate(staged)
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("library"))
    _ = try await library.retain(frozen.drawing, reason: "import", closure: .init(publication: package))
    let base = try await library.drawing(frozen.reference)
    let child = try base.applying(.remove([base.program.strokes[0].id]), to: frozen.reference, programID: ProgramID())
    let prepared = try await library.prepareRetention(child, reason: "edit")
    let paths = try await library.preparedPaths(prepared)
    #expect(!paths.contains(alias))
    #expect(paths.contains(producerPath))
    _ = try await library.commitRetention(prepared)
    #expect(try await library.drawing(prepared.reference).program == child.program)
    await library.closeLibrary()
  }

  static func multiRootPackage(_ zip: URL, roots: [DrawingRef], destination: URL) throws {
    let staging = destination.deletingLastPathComponent().appendingPathComponent("stage-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: staging) }
    let selected = try DrawingExchangeCarrier.stageZIP(zip, stagingParent: staging)
    var files: [String: Data] = [:]
    for entry in selected.files.entries.values { files[entry.path] = try selected.files.record(at: entry.path) }
    guard var index = try JSONSerialization.jsonObject(with: selected.indexJSON) as? [String: Any] else { throw DrawingExchangeError.malformed("Fixture index") }
    index["roots"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(roots))
    files["data/exchange.json"] = try JSONSerialization.data(withJSONObject: index, options: [.sortedKeys])
    files["manifest-sha256.txt"] = Data(files.keys.filter { $0.hasPrefix("data/") }.sorted().map {
      ExchangeDigest.hash(files[$0]!).description + "  " + $0 + "\n"
    }.joined().utf8)
    files["tagmanifest-sha256.txt"] = Data(files.keys.filter {
      !$0.hasPrefix("data/") && $0 != "tagmanifest-sha256.txt"
    }.sorted().map { ExchangeDigest.hash(files[$0]!).description + "  " + $0 + "\n" }.joined().utf8)
    for (path, bytes) in files {
      let file = destination.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try bytes.write(to: file)
    }
  }

}

extension DrawingLibraryAtomicRetentionTests {
  @Test("Cold restart replays the same save intent without duplicating the drawing",
    arguments: [LibraryExchangeCatalogBoundary.beforeSQLPublication, .afterSQLCommit])
  func restartSave(boundary: LibraryExchangeCatalogBoundary) async throws {
    let directory = DrawingLibraryPhotoFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let writer = DrawingLibrary(directoryURL: directory)
    let original = try value()
    let intent = DrawingLibraryRetentionIntent()
    let prepared = try await writer.prepareRetention(original, reason: "save", intent: intent)
    try await writer.failAt(boundary)
    await #expect(throws: InjectedPublicationFailure.self) {
      try await writer.commitRetentions([prepared])
    }
    await writer.closeLibrary()
    let owner = DrawingLibrary(directoryURL: directory)
    try await owner.open()
    let retry = try await owner.prepareRetention(original, reason: "save", intent: intent)
    let receipts = try await owner.commitRetentions([retry])
    #expect(receipts.map(\.reference) == [prepared.reference])
    #expect(try await owner.drawings().entries.map(\.reference) == [prepared.reference])
    #expect(try await owner.drawing(prepared.reference).program == original.program)
    await owner.closeLibrary()
  }
}
