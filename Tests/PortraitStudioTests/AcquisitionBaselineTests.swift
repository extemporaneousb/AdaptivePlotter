import CoreGraphics
import DrawingLibrary
import Foundation
import ImageIO
import PlotterModel
@testable import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
import Testing

/// Exercise wire preservation without exposing a legacy model in production.
struct LegacyPopulationScores: Decodable, Equatable {
  struct Archive: Decodable, Equatable { let weights: [String: Double] }
  let preference: Archive?
  let breederPreference: Archive?
  var absent: Bool { preference == nil && breederPreference == nil }

  init(_ value: PopulationSearch) throws {
    self = try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(value))
  }
}

/// Neutral writer and cold reader for both the frozen and current formats. Never reopen the frozen directory in place.
@Suite("Acquisition and population compatibility")
struct AcquisitionBaselineTests {
  private struct RoundPin: Codable, Equatable {
    let id: UUID
    let manifest: ExchangeDigest
    let review: ExchangeDigest
    let poolSearchAndBlocks: [ExchangeDigest]
  }

  private struct Pins: Codable {
    let libraryOnly: PhotoRef
    let captures: [PhotoRef]
    let captured: PortraitPhoto
    let imported: [PhotoRef]
    let original: ExchangeDigest
    let collection: ExchangeDigest
    let rounds: [RoundPin]
    let saved: DrawingRef
    let input: ImageInputRef
    let mask: ExchangeDigest
    let program: ExchangeDigest
    let strokeIDs: [StrokeID]
    let producer: ExchangeDigest
  }

  @Test("Closed catalog preserves acquisition identity, scored branches, corrected votes and a shared save")
  func closedCatalog() async throws {
    let scratch = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: scratch) }
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    let destination = try ProcessInfo.processInfo.environment["STUDIO_BASELINE_ROOT"].map { output in
      try #require(output.hasPrefix("/"))
      return URL(fileURLWithPath: output, isDirectory: true).appendingPathComponent("population")
    }
    let root = destination ?? scratch.appendingPathComponent("population")
    let expected = root.appendingPathComponent("expected.json")
    let digest = root.appendingPathComponent("expected.sha256")
    if destination == nil {
      let staging = scratch.appendingPathComponent("staging")
      try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
      let pins = try await writeCatalog(to: staging)
      let bytes = try DrawingArtifactCoding.encoder().encode(pins)
      try bytes.write(to: staging.appendingPathComponent("expected.json"), options: .withoutOverwriting)
      try Data(DrawingArtifactCoding.sha256(bytes).utf8).write(
        to: staging.appendingPathComponent("expected.sha256"), options: .withoutOverwriting)
      try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
      try FileManager.default.copyItem(at: staging, to: root)
    }
    let bytes = try Data(contentsOf: expected)
    let pin = try String(contentsOf: digest, encoding: .utf8)
    try #require(DrawingArtifactCoding.sha256(bytes) == pin)
    if destination != nil {
      try #require(pin == "e5837c8fef2a129aabcff8fc51575100dace3bd704f4b58c30e592b2bd2f11fd")
    }
    let copy = scratch.appendingPathComponent("reopened")
    try FileManager.default.copyItem(at: root.appendingPathComponent("Library"), to: copy)
    try await verify(JSONDecoder().decode(Pins.self, from: bytes), copy: copy,
      collection: root.appendingPathComponent("Source.flowphotos"))
    if destination != nil { print("Acquisition/population fixture SHA-256 \(pin)") }
  }

  private func writeCatalog(to root: URL) async throws -> Pins {
    let store = StudioPhotoStore(library: .init(directoryURL: root.appendingPathComponent("Library")))
    let library = store.library
    let standalone = try PortraitDrawingImages.photo(data: FlowAuthoringFixture.image(2),
      issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: Date())
    try await library.commitRecords([], closure: .init(photo: standalone))
    let source = try rotatedJPEG()
    let session = UUID()
    func capture(_ offset: UInt64) throws -> PortraitPhoto {
      PortraitPhoto(id: UUID(), data: source, label: "Synthetic frame", capturedAt: Date(timeIntervalSince1970: 123456 + Double(offset)),
        frameID: FrameID(), captureNanoseconds: 7654321 + offset, pose: .front,
        sourcePixelExtent: try .init(widthPixels: 40, heightPixels: 36), captureSessionID: session,
        selectionProvenance: .init(capturedFrameCount: 8, evaluatedFrameCount: 6, method: .sharpnessAndExposure,
          selectedSharpness: 0.04, selectedMeanLuminance: 0.5, selectedClippedFraction: 0.01))
    }
    let first = try capture(0)
    let a = try await store.addCapturedPhoto(first, title: "Capture A")
    let b = try await store.addCapturedPhoto(capture(1), title: "Capture B")
    let photo = a
    let captures = [photo, b]
    let collection = try makeCollection(root.appendingPathComponent("Source.flowphotos"), source: source)
    let entries = try await store.importPhotoCollection(collection)
    let imported = entries
    try #require(Set(captures + imported).count == 4)
    try await store.rename(entries[0], title: "Curated")
    let revision = try await library.recordRevision()
    #expect(try await store.importPhotoCollection(collection) == imported)
    #expect(try await library.recordRevision() == revision)

    let populations = StudioPopulationStore(library: library)
    let prepared = try PortraitImageAnalyzer.prepareSource(data: source, faceAnalyzer: { image in
      PortraitFaceLandmarkAnalyzer.retain(observations: [], width: image.width, height: image.height)
    }, personMaskAnalyzer: { image in
      let width = image.width, height = image.height
      let alpha = Data((0..<(width * height)).map { $0 % width < 4 ? UInt8(0) : UInt8(255) })
      let provider = try #require(CGDataProvider(data: alpha as CFData))
      let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
        bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
      return .init(image: image, status: .applied, requestRevision: 1)
    })
    try #require(prepared.image.width == 40 && prepared.image.height == 36)
    var original = try await publishRoot(prepared, photo: photo, options: .init(cropToFace: false, removeBackground: true), store: populations)
    let crop = try await publishRoot(prepared, photo: photo, options: .init(cropToFace: false, removeBackground: false,
      manualRegion: .init(x: 0.1, y: 0.1, width: 0.8, height: 0.8)), store: populations)
    try #require(original.pool.raster.analysisGeometry?.crop != crop.pool.raster.analysisGeometry?.crop)
    let pair = Array(original.review.offered.prefix(2))
    let earlier = PopulationDecision(.preferFirst, pair, date: Date(timeIntervalSince1970: 100))
    let revised = PopulationDecision(.preferSecond, pair, date: Date(timeIntervalSince1970: 101))
    original.review = try await populations.recordDecision(earlier, in: original)
    original.review = try await populations.recordDecision(revised, in: original)
    original.review = try await populations.recordDecision(revised, in: original)
    try #require(original.review.events == [earlier, revised])
    let left = try await branch(original, seed: 311, store: populations)
    let right = try await branch(original, seed: 312, store: populations)
    let member = left.search.members[1]
    let draft = try await PopulationNativeDrawing.draft(in: library, record: left, member: member, source: source,
      style: StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID()))
    let retention = try await PopulationNativeDrawing.prepare(in: library, draft: draft, title: member.name)
    let saved = retention.reference
    _ = try await populations.retainPopulationMember(member.id, prepared: retention, eventID: UUID(), eventDate: Date(), in: left)
    let reused = try await populations.reusePopulationSave(member.id, in: right)
    try #require(reused?.savedDrawing(for: member.id) == saved)
    let drawing = try await library.drawing(saved)
    guard case .present(let input) = drawing.input else { throw PopulationError.invalidHistory }
    let frozen = try await library.input(input)
    let mask = try #require(frozen.record.mask)
    var rounds: [RoundPin] = []
    for record in [original, crop, left, right] { rounds.append(try await pinRound(record.summary.id, in: library)) }
    await library.closeLibrary()
    return Pins(libraryOnly: standalone.reference, captures: captures, captured: first, imported: imported, original: .hash(source),
      collection: .hash(collection.manifestData), rounds: rounds, saved: saved, input: input, mask: mask.object,
      program: .hash(try DrawingArtifactCoding.encoder().encode(drawing.program)), strokeIDs: drawing.program.strokes.map(\.id),
      producer: .hash(drawing.producer.originalJSON))
  }

  private func publishRoot(_ source: PortraitSourcePreparation, photo: PhotoRef, options: PortraitAnalysisOptions,
    store: StudioPopulationStore) async throws -> PopulationRecord {
    let raster = try PortraitImageAnalyzer.analyze(preparedSource: source, options: options, maximumDimension: 320)
    let pool = try PortraitLinePool(raster: raster)
    let asset = try StudioPopulationStore.populationAsset(pool)
    let index = try pool.indexed()
    var engine = PortraitEvolution(index: index, seed: 47)
    let search = try engine.initialPopulation(study: .styles, rounds: 0)
    let summary = PopulationSummary(id: UUID(), photo: photo, title: "A0 crop", previous: nil, createdAt: Date(), options: options)
    let result = PopulationRecord(summary: summary, pool: pool, index: index, poolDigest: asset.descriptor.asset.object,
      search: search, decisionIDs: [], review: .init(round: summary.id, search: search, previous: nil))
    try await store.publishPopulation(result, newPool: asset)
    return result
  }

  /// Exercise two full immutable blocks and the compact tail without 65 expensive UI births.
  private func branch(_ original: PopulationRecord, seed: UInt64,
    store: StudioPopulationStore) async throws -> PopulationRecord {
    let members = original.search.members
    let reserve = (0..<65).map { index in
      let parent = members[index % members.count]
      return PopulationMember(id: UUID(), name: "Reserve \(index)", lines: parent.lines, parents: [parent.id], metrics: parent.metrics)
    }
    let fresh = PopulationSearch(seed: seed, study: .styles, steps: [members])
    #expect(try LegacyPopulationScores(fresh).absent)
    // Synthetic pre-cutover bytes exercise both private historical keys.
    var fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(fresh)) as? [String: Any])
    fields["preference"] = ["weights": ["lifts": 0.25], "count": 1] as [String: Any]
    fields["breederPreference"] = fields["preference"]
    var search = try JSONDecoder().decode(PopulationSearch.self, from: JSONSerialization.data(withJSONObject: fields))
    search.lineage = .init(slot: 0, anchors: members, eligibleIDs: (members + reserve).map(\.id),
      migrated: false, sparseChoices: 0, reserve: reserve)
    let summary = PopulationSummary(id: UUID(), photo: original.summary.photo, title: "A0 sibling",
      previous: original.summary.id, createdAt: Date(), options: original.summary.options, depth: 1, root: original.summary.id)
    let result = PopulationRecord(summary: summary, pool: original.pool, index: original.index,
      poolDigest: original.poolDigest, search: search, decisionIDs: original.review.events.map(\.id),
      review: .init(round: summary.id, search: search, previous: original.review))
    try await store.publishPopulation(result, newPool: nil)
    return result
  }

  private func pinRound(_ id: UUID, in library: DrawingLibrary) async throws -> RoundPin {
    let manifest = try #require(try await library.record(.init(kind: "adaptiveplotter.portrait-population/1", id: id)))
    let review = try #require(try await library.record(.init(kind: "adaptiveplotter.portrait-review/1", id: id)))
    return .init(id: id, manifest: .hash(manifest.payload), review: .hash(review.payload), poolSearchAndBlocks: manifest.assets)
  }

  private func verify(_ pins: Pins, copy: URL, collection: URL) async throws {
    let probe = DrawingLibrary(directoryURL: copy)
    try await probe.open()
    let needsUpgrade = try await !probe.recordRevision().isFresh
    await probe.closeLibrary()
    let store = StudioPhotoStore(library: .init(directoryURL: copy))
    let library = store.library
    if needsUpgrade {
      let source = copy.appendingPathExtension("source")
      try FileManager.default.copyItem(at: copy, to: source)
      let reader = StudioPhotoStore(library: .init(directoryURL: source))
      let index = copy.appendingPathExtension("json")
      try await reader.exportAcquisitionIndex(to: index)
      await reader.library.closeLibrary()
      try await store.adoptAcquisitionIndex(from: index)
    } else {
      try await library.open()
    }
    let snapshot = try await library.recordRevision()
    #expect(try await library.photo(pins.libraryOnly).reference == pins.libraryOnly)
    let retry = try await store.addCapturedPhoto(pins.captured, title: "Capture A")
    #expect(retry == pins.captures.first)
    let input = try StudioPhotoCollection.load(directory: collection)
    try #require(ExchangeDigest.hash(input.manifestData) == pins.collection)
    let restored = try await store.importPhotoCollection(input)
    #expect(restored == pins.imported)
    #expect(try await store.load(restored[0]).metadata.title == "Curated")
    #expect(try await library.recordRevision() == snapshot)
    for photo in pins.captures + pins.imported {
      let source = try await library.photo(photo)
      #expect(source.record.original.object == pins.original)
      #expect(source.assets.contains { $0.bytes == pins.captured.data })
    }
    try #require(pins.rounds.count == 4)
    let populations = StudioPopulationStore(library: library)
    let photo = try #require(pins.captures.first)
    let history = try await populations.populationHistory(for: photo)
    try #require(history.unavailable == 0 && history.summaries.count == 4)
    // Replay a pinned, pre-index catalog through the explicit upgrade on
    // this disposable clone. The old manifest and review pins still apply.
    if try await library.recordRevision().isFresh == false {
      await #expect(throws: StudioPopulationHistoryError.indexRequired) {
        try await populations.populationHistory(for: photo, limit: 2)
      }
      #expect(try await populations.indexPopulationHistory(for: photo, limit: 2) == false)
      #expect(try await populations.indexPopulationHistory(for: photo, limit: 2))
      let first = try await populations.populationHistory(for: photo, limit: 2)
      let cursor = try #require(first.next)
      let second = try await populations.populationHistory(for: photo, limit: 2, after: cursor)
      #expect(second.next == nil)
      #expect(first.summaries + second.summaries == history.summaries)
    }
    var records: [PopulationRecord] = []
    for pin in pins.rounds {
      #expect(try await pinRound(pin.id, in: library) == pin)
      let summary = try #require(history.summaries.first { $0.id == pin.id })
      records.append(try await populations.population(summary))
    }
    let original = records[0]
    #expect(original.summary.photo == pins.captures.first)
    #expect(records[1].summary.photo == original.summary.photo)
    #expect(original.review.events.map(\.vote) == [.preferFirst, .preferSecond])
    #expect(original.poolDigest != records[1].poolDigest)
    #expect(original.pool.raster.personMask?.status == .applied)
    let member = original.search.members[1].id
    for child in records.suffix(2) {
      #expect(child.summary.photo == original.summary.photo)
      #expect(child.summary.previous == original.summary.id && child.summary.root == original.summary.id)
      let scores = try LegacyPopulationScores(child.search)
      let archived = try #require(scores.preference)
      #expect(child.search.reserve.count == 65 && archived.weights.values.contains { $0 != 0 })
      #expect(scores.breederPreference == archived)
      #expect(child.decisionIDs == original.review.events.map(\.id))
      #expect(child.review.savedDrawing(for: member) == pins.saved)
      #expect(child.review.events.count == 1)
    }
    #expect(try await library.drawings(in: .photo(original.summary.photo)).entries.map(\.reference) == [pins.saved])
    let drawing = try await library.drawing(pins.saved)
    #expect(drawing.input == .present(pins.input) && drawing.parent == .none && drawing.units.nominalPenWidthMM == nil)
    #expect(try ExchangeDigest.hash(DrawingArtifactCoding.encoder().encode(drawing.program)) == pins.program)
    #expect(drawing.program.strokes.map(\.id) == pins.strokeIDs)
    #expect(ExchangeDigest.hash(drawing.producer.originalJSON) == pins.producer)
    let frozen = try await library.input(pins.input)
    #expect(frozen.record.mask?.object == pins.mask)
    #expect(frozen.photo.reference == original.summary.photo)
    #expect(frozen.record.sourceToInput.values[0] == 0)

    // On the disposable copy only, append a modern event after the old
    // sibling's save. Both old score fields and the pinned review survive.
    let branch = records[2]
    let direct = PopulationDecision(.reject, [branch.search.members[0].id])
    let expected = branch.review.events + [direct]
    #expect(try await populations.recordDecision(direct, in: branch).events == expected)
    #expect(try await pinRound(branch.summary.id, in: library) == pins.rounds[2])
    await library.closeLibrary()
    let cold = DrawingLibrary(directoryURL: copy)
    let mixed = try await StudioPopulationStore(library: cold).population(branch.summary)
    #expect(mixed.review.events == expected)
    #expect(mixed.review.savedDrawing(for: member) == pins.saved)
    #expect(try LegacyPopulationScores(mixed.search) == LegacyPopulationScores(branch.search))
    let decisions = try await StudioDecisionStore(library: cold).history(for: photo, verifying: true)
    #expect(decisions.eligible.isEmpty)
    #expect(decisions.events.last?.id == direct.id)
    #expect(try await pinRound(branch.summary.id, in: cold) == pins.rounds[2])
    await cold.closeLibrary()
  }

  private func rotatedJPEG() throws -> Data {
    let source = try PortraitImageAnalyzer.image(from: FlowAuthoringFixture.image(3))
    let image = try #require(source.cropping(to: CGRect(x: 0, y: 0, width: 36, height: 40)))
    let output = NSMutableData()
    let writer = try #require(CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(writer, image, [kCGImagePropertyOrientation: 6] as CFDictionary)
    try #require(CGImageDestinationFinalize(writer))
    return output as Data
  }

  private func makeCollection(_ folder: URL, source: Data) throws -> StudioPhotoCollection {
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("images"), withIntermediateDirectories: true)
    let digest = DrawingArtifactCoding.sha256(source), file = "images/" + digest + ".asset"
    try source.write(to: folder.appendingPathComponent(file))
    let entries = (0..<2).map { index in
      StudioPhotoCollectionEntry(id: "item-\(index)", title: "Entry \(index)", filename: file, sha256: digest,
        byteCount: source.count, sessionID: "fixture-session", provenanceJSON: Data(#"{"fixture":true}"#.utf8))
    }
    let manifest = StudioPhotoCollectionManifest(schemaVersion: 1, id: "a0-collection", title: "A0", entries: entries)
    try DrawingArtifactCoding.encoder().encode(manifest).write(to: folder.appendingPathComponent("photo-collection.json"))
    return try StudioPhotoCollection.load(directory: folder)
  }
}
