import Foundation
import DrawingLibrary
import PlotterModel
import PortraitCore
import Testing
import os

@Suite("Authored Drawing Exchange integrity", .serialized)
struct DrawingExchangeAuthoredIntegrityTests {
  private static let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  private static let golden = repository.appendingPathComponent("Tests/Fixtures/DrawingExchange/v1/source-free.zip")
  private static let indexPath = "data/exchange.json"
  private static let objectPrefix = "data/objects/sha256/"

  private struct Control: Decodable {
    let name: String
    let role: String
    let mediaType: String
    let encoding: String
    let dimensions: ExchangeDimensions?
    let error: String
  }

  private struct CatalogCurveControl: Decodable {
    let entries: [DrawingCatalogEntryID]
    let policy: CurveTessellationPolicy
  }

  private struct Bag {
    var index: [String: Any]
    var payload: [String: Data]
    let reference: DrawingRef
    let drawingPath: String
    let programObject: String
    let producerObject: String

    init(_ root: URL) throws {
      let staged = try DrawingExchangeCarrier.stageZIP(golden, stagingParent: root)
      index = try ExchangeJSON.validate(staged.indexJSON)
      reference = try #require(ExchangeIndex(originalJSON: staged.indexJSON).roots.first)
      drawingPath = Self.path(reference.identity)
      let drawing = try ExchangeJSON.validate(staged.files.record(at: drawingPath))
      let representation = try #require(drawing["representation"] as? [String: Any])
      let producer = try #require(drawing["producer"] as? [String: Any])
      programObject = try #require(representation["object"] as? String)
      producerObject = try #require(producer["record"] as? String)
      payload = try Dictionary(uniqueKeysWithValues: staged.files.entries.keys.filter {
        $0.hasPrefix("data/") && $0 != indexPath
      }.map { ($0, try staged.files.record(at: $0)) })
    }

    static func path(_ identity: ExchangeIdentity) -> String {
      "data/drawings/\(identity.issuer.uuidString.lowercased())/\(identity.revision.uuidString.lowercased())/drawing.json"
    }

    mutating func mislabel(_ control: Control) throws {
      let object = control.role == "program" ? programObject : producerObject
      var assets = try #require(index["assets"] as? [[String: Any]])
      let position = try #require(assets.firstIndex { $0["object"] as? String == object })
      assets[position]["mediaType"] = control.mediaType
      assets[position]["encoding"] = control.encoding
      if let dimensions = control.dimensions {
        assets[position]["dimensions"] = ["width": dimensions.width, "height": dimensions.height]
      }
      index["assets"] = assets
    }

    mutating func replaceCatalogClaim(entry: DrawingCatalogEntryID, policy: CurveTessellationPolicy) throws -> DrawingRef {
      let originalReceipt = payload.removeValue(forKey: objectPrefix + producerObject)
      var receipt = try ExchangeJSON.validate(#require(originalReceipt))
      receipt["entry"] = entry.rawValue
      receipt["tessellation"] = try JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(policy))
      let receiptBytes = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
      let newObject = ExchangeDigest.hash(receiptBytes).description
      payload[objectPrefix + newObject] = receiptBytes
      var assets = try #require(index["assets"] as? [[String: Any]])
      let position = try #require(assets.firstIndex { $0["object"] as? String == producerObject })
      assets[position]["object"] = newObject
      assets[position]["byteLength"] = receiptBytes.count
      index["assets"] = assets

      var drawing = try ExchangeJSON.validate(#require(payload[drawingPath]))
      var producer = try #require(drawing["producer"] as? [String: Any])
      producer["record"] = newObject
      drawing["producer"] = producer
      let drawingBytes = try JSONSerialization.data(withJSONObject: drawing, options: [.sortedKeys])
      let changed = DrawingRef(issuer: reference.issuer, revision: reference.revision, digest: .hash(drawingBytes))
      payload[drawingPath] = drawingBytes
      index["roots"] = try JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode([changed]))
      return changed
    }

    mutating func changeProgram(_ bytes: Data, kind: String? = nil, mediaType: String = "application/json",
      encoding: String = DrawingExchangeCodec.strokeProfile, addSibling: Bool = false) throws -> DrawingRef {
      var drawing = try ExchangeJSON.validate(#require(payload[drawingPath]))
      var representation = try #require(drawing["representation"] as? [String: Any])
      let object = ExchangeDigest.hash(bytes).description
      representation["object"] = object
      if let kind {
        representation["kind"] = kind
        representation["programHash"] = ["method": "example.future-digest/1"]
        representation["nominalPenWidthMillimeters"] = NSNull()
      }
      drawing["representation"] = representation
      let identity = addSibling ? ExchangeIdentity(issuer: reference.issuer) : reference.identity
      drawing["ref"] = try JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(identity))
      let record = try JSONSerialization.data(withJSONObject: drawing, options: [.sortedKeys])
      let newReference = DrawingRef(issuer: identity.issuer, revision: identity.revision, digest: .hash(record))
      payload[Self.path(identity)] = record
      payload[objectPrefix + object] = bytes
      var assets = try #require(index["assets"] as? [[String: Any]])
      var roots = try #require(index["roots"] as? [[String: Any]])
      if !addSibling {
        assets.removeAll { $0["object"] as? String == programObject }
        payload.removeValue(forKey: objectPrefix + programObject)
        roots.removeAll()
      }
      assets.append(["object": object, "byteLength": bytes.count, "mediaType": mediaType, "encoding": encoding])
      roots.append(try #require(JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(newReference)) as? [String: Any]))
      index["assets"] = assets
      index["roots"] = roots
      return newReference
    }

    func stage(_ destination: URL, under root: URL) throws -> StagedExchangePackage {
      var files = payload
      files[indexPath] = try JSONSerialization.data(withJSONObject: index, options: [.sortedKeys])
      for (path, data) in files {
        let file = destination.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
      }
      try DrawingExchangeCarrier.writeManifests(for: files.mapValues(ExchangeDigest.hash), in: destination)
      return try DrawingExchangeCarrier.stageDirectory(destination, stagingParent: root)
    }
  }

  private static func temp() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("authored-exchange-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
  }

  @Test("Resealed descriptor-only mismatches fail import and selected catalog admission")
  func rejectsResealedDescriptorMismatches() async throws {
    let controls = try JSONDecoder().decode([Control].self, from: Data(contentsOf: Self.repository
      .appendingPathComponent("Resources/DrawingExchange/v1/authored-descriptor-controls.json")))
    let root = try Self.temp()
    defer { try? FileManager.default.removeItem(at: root) }
    let goldenBytes = try Data(contentsOf: Self.golden)
    let original = try Bag(root)
    for control in controls {
      var bag = original
      var sibling: DrawingRef?
      if control.name == "combined-program-mislabel" {
        var siblingBytes = try #require(bag.payload[Self.objectPrefix + bag.programObject])
        siblingBytes.append(10)
        sibling = try bag.changeProgram(siblingBytes, addSibling: true)
      }
      try bag.mislabel(control)
      let directory = root.appendingPathComponent(control.name)
      let staged = try bag.stage(directory, under: root)
      let zip = root.appendingPathComponent(control.name + ".zip")
      try DrawingExchangeCarrier.preserveZIP(staged.files, to: zip)
      let inventory = staged.files.entries.values.map {
        ExchangeCatalogFile(path: $0.path, storagePath: $0.path, digest: $0.digest, byteLength: $0.byteLength)
      }
      let catalog = try VerifiedExchangeFiles(catalogRoot: staged.files.stagingURL, inventory: inventory)
      do {
        _ = try ExchangeAdmission.selectDrawing(originalIndexJSON: staged.indexJSON, selected: bag.reference, files: catalog)
        Issue.record("Selected catalog admitted \(control.name)")
      } catch let error as DrawingExchangeError {
        #expect(error == .malformed(control.error))
      }
      if let sibling {
        let selected = try ExchangeAdmission.selectDrawing(originalIndexJSON: staged.indexJSON, selected: sibling, files: catalog)
        guard case .materialized(let frozen) = selected.admission else {
          Issue.record("Valid sibling was not admitted by selected closure"); return
        }
        #expect(frozen.drawing.capabilities.supported.contains(.plot))
      }
      for source in [directory, zip] {
        let store = root.appendingPathComponent("library-" + UUID().uuidString)
        let library = DrawingLibrary(directoryURL: store)
        do {
          _ = try await library.importDrawings(from: source)
          Issue.record("Library import admitted \(control.name) from \(source.lastPathComponent)")
        } catch let error as DrawingExchangeError {
          #expect(error == .malformed(control.error))
        }
        #expect(!FileManager.default.fileExists(atPath: store.path))
        await library.closeLibrary()
        let reopened = DrawingLibrary(directoryURL: store)
        #expect(try await reopened.drawings().entries.isEmpty)
        await reopened.closeLibrary()
      }
    }
    #expect(try Data(contentsOf: Self.golden) == goldenBytes)
  }

  @Test("The golden v1 and a valid program above 8 MiB import and reopen with exact bytes")
  func reopensKnownPrograms() async throws {
    let root = try Self.temp()
    defer { try? FileManager.default.removeItem(at: root) }
    var bag = try Bag(root)
    let original = try #require(bag.payload[Self.objectPrefix + bag.programObject])
    var large = original
    large.append(Data(repeating: 32, count: ExchangeJSON.maximumRecordBytes + 1 - original.count))
    let largeReference = try bag.changeProgram(large)
    let directory = root.appendingPathComponent("large")
    _ = try bag.stage(directory, under: root)
    for (source, reference, bytes) in [(Self.golden, bag.reference, original), (directory, largeReference, large)] {
      let store = root.appendingPathComponent("library-" + UUID().uuidString)
      let writer = DrawingLibrary(directoryURL: store)
      #expect(try await writer.importDrawings(from: source) == [reference])
      await writer.closeLibrary()
      let reopened = DrawingLibrary(directoryURL: store)
      let drawing = try await reopened.drawing(reference)
      #expect(drawing.units.nominalPenWidthMM == nil)
      #expect(drawing.capabilities.producerVerified)
      #expect(drawing.capabilities.supported.contains(.plot))
      #expect(try await reopened.asset(.hash(bytes)) == bytes)
      await reopened.closeLibrary()
    }
  }

  @Test("A tiny resealed curve claim refuses before speculative catalog reconstruction")
  func rejectsUnboundedCatalogCurveClaims() async throws {
    let control = try JSONDecoder().decode(CatalogCurveControl.self, from: Data(contentsOf: Self.repository
      .appendingPathComponent("Resources/DrawingExchange/v1/catalog-curve-control.json")))
    let root = try Self.temp()
    defer { try? FileManager.default.removeItem(at: root) }
    let golden = try Bag(root)
    let error = DrawingExchangeError.invalidProducer("Catalog tessellation point count")
    for entry in control.entries {
      let curvePointCount = try DrawingProgramCatalog.curvePointCount(for: entry, tessellation: control.policy)
      let claimed = try #require(curvePointCount)
      #expect(claimed > 1_000_000_000)
      var bag = golden
      let changed = try bag.replaceCatalogClaim(entry: entry, policy: control.policy)
      let directory = root.appendingPathComponent(entry.rawValue)
      let staged = try bag.stage(directory, under: root)
      let zip = root.appendingPathComponent(entry.rawValue + ".zip")
      try DrawingExchangeCarrier.preserveZIP(staged.files, to: zip)
      let inventory = staged.files.entries.values.map {
        ExchangeCatalogFile(path: $0.path, storagePath: $0.path, digest: $0.digest, byteLength: $0.byteLength)
      }
      let catalog = try VerifiedExchangeFiles(catalogRoot: staged.files.stagingURL, inventory: inventory)
      #expect(throws: error) {
        try ExchangeAdmission.selectDrawing(originalIndexJSON: staged.indexJSON, selected: changed, files: catalog)
      }
      let library = DrawingLibrary(directoryURL: root.appendingPathComponent(entry.rawValue + "-library"))
      for source in [directory, zip] {
        await #expect(throws: error) { try await library.importDrawings(from: source) }
      }
      #expect(try await library.drawings().entries.isEmpty)
      await library.closeLibrary()
    }
  }

  @Test("A sealed carrier and selected resolver require the known program descriptor")
  func missingProgramDescriptor() throws {
    let root = try Self.temp()
    defer { try? FileManager.default.removeItem(at: root) }
    var bag = try Bag(root)
    var assets = try #require(bag.index["assets"] as? [[String: Any]])
    assets.removeAll { $0["object"] as? String == bag.programObject }
    bag.index["assets"] = assets
    let staged = try bag.stage(root.appendingPathComponent("unindexed"), under: root)
    let missing = DrawingExchangeError.missingAsset("Object descriptor " + bag.programObject)
    #expect(throws: missing) { try ExchangeAdmission.validate(staged) }
    let inventory = staged.files.entries.values.map {
      ExchangeCatalogFile(path: $0.path, storagePath: $0.path, digest: $0.digest, byteLength: $0.byteLength)
    }
    let catalog = try VerifiedExchangeFiles(catalogRoot: staged.files.stagingURL, inventory: inventory)
    #expect(throws: missing) {
      try ExchangeAdmission.selectDrawing(originalIndexJSON: staged.indexJSON, selected: bag.reference, files: catalog)
    }
    let drawingBytes = try #require(bag.payload[bag.drawingPath])
    let raw = try #require(bag.payload[Self.objectPrefix + bag.programObject])
    let producer = try #require(bag.payload[Self.objectPrefix + bag.producerObject])
    let receiptDigest = ExchangeDigest.hash(producer)
    let programDigest = ExchangeDigest.hash(raw)
    let direct = try DrawingExchangeCodec.decode(drawingBytes, objects: [programDigest: raw, receiptDigest: producer])
    guard case .materialized = direct else { Issue.record("Descriptorless legacy record did not decode"); return }
    #expect(throws: DrawingExchangeError.limit("Object bytes")) {
      try DrawingExchangeCodec.decode(drawingBytes,
        objects: [programDigest: Data(count: DrawingExchangeLimits.maximumProgramBytes + 1), receiptDigest: producer])
    }
  }

  @Test("An unknown representation remains preservable and receives no Drawing admission")
  func preservesOpaqueFutureProgram() async throws {
    let root = try Self.temp()
    defer { try? FileManager.default.removeItem(at: root) }
    var bag = try Bag(root)
    let bytes = Data([0xff, 0x01])
    let reference = try bag.changeProgram(bytes, kind: "example.future/1", encoding: "example.future/1")
    let directory = root.appendingPathComponent("future")
    let staged = try bag.stage(directory, under: root)
    let admitted = try ExchangeAdmission.validate(staged)
    guard case .opaque(let record, let profile)? = admitted.drawings[reference] else {
      Issue.record("Future program was not admitted as opaque"); return
    }
    #expect(profile == "example.future/1")
    #expect(record == bag.payload[bag.drawingPath])
    #expect(admitted.capabilities.supported.contains(.preserve))
    #expect(!admitted.capabilities.supported.contains(.drawing))
    #expect(try admitted.files.record(.hash(bytes)) == bytes)
    let writer = DrawingLibrary(directoryURL: root.appendingPathComponent("library"))
    await #expect(throws: DrawingLibraryError.self) { try await writer.importDrawings(from: directory) }
    #expect(try await writer.drawings().entries.isEmpty)
    await writer.closeLibrary()
  }

  @Test("All Swift catalog v2 programs export, import and reopen",
        arguments: DrawingCatalogEntryID.allCases)
  func currentCatalogRoundTrip(_ entry: DrawingCatalogEntryID) async throws {
    let root = try Self.temp()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root.appendingPathComponent("producer"))
    let style = try StrokeStyle(nominalLineWidth: 0.75, penProfileID: PenProfileID())
    let width: Double? = entry == .line ? nil : 0.35
    let tessellation = try CurveTessellationPolicy(maximumChordError: 0.2, maximumSegments: 512)
    // Simulate a v2 external file. Only the DX verifier can attest this receipt.
    let program = try DrawingProgramCatalog.program(for: entry, style: style, tessellation: tessellation)
    struct Receipt: Encodable {
      let profile = "adaptiveplotter.catalog-receipt/2"
      let entry: String
      let sourceIdentifier: String
      let tessellation: CurveTessellationPolicy
      let nominalPenWidthMillimeters: Double?
    }
    let bytes = try DrawingArtifactCoding.encoder().encode(Receipt(entry: entry.rawValue,
      sourceIdentifier: program.source.sourceIdentifier, tessellation: tessellation, nominalPenWidthMillimeters: width))
    let receipt = try DrawingProducerReceipt(id: "adaptiveplotter.catalog", version: "2", recordJSON: bytes)
    let units = try DrawingUnits(nominalPenWidthMM: width)
    let drawing = try Drawing(program: program, input: .none, parent: .none, producer: receipt, units: units)
    let reference = try await library.retain(drawing, reason: "test").reference
    let zip = root.appendingPathComponent(entry.rawValue + ".zip")
    try await library.exportDrawing(reference, to: zip)
    await library.closeLibrary()
    let destination = root.appendingPathComponent("destination")
    let writer = DrawingLibrary(directoryURL: destination)
    #expect(try await writer.importDrawings(from: zip) == [reference])
    await writer.closeLibrary()
    let reader = DrawingLibrary(directoryURL: destination)
    let derivations = OSAllocatedUnfairLock(initialState: 0)
    let retained = try await DrawingProgramCatalog.$observeDirectCompilation.withValue({
      derivations.withLock { $0 += 1 }
    }) { try await reader.drawing(reference) }
    #expect(derivations.withLock { $0 } == 1)
    #expect(retained.program == drawing.program)
    #expect(retained.producer.originalJSON == drawing.producer.originalJSON)
    #expect(retained.capabilities.producerVerified)
    #expect(retained.units.nominalPenWidthMM == width)
    await reader.closeLibrary()
    if let path = ProcessInfo.processInfo.environment["DRAWING_EXCHANGE_CATALOG_FIXTURE_OUTPUT"] {
      let directory = URL(fileURLWithPath: path, isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: zip, to: directory.appendingPathComponent(zip.lastPathComponent))
    }
  }
}
