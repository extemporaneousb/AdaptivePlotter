import Darwin
import DrawingLibrary
import Foundation
import PlotterModel
import PortraitCore
import Testing

private let scaleKind = "example.studio-scale/1"
private let scalePageSize = 30

private extension DrawingLibrary {
  /// One current-format admission per 100 retained siblings, all sharing a
  /// synthetic photo, prepared input, mask, producer and four program assets.
  func seedScaleBatch(start: Int) throws {
    let fixture = try DrawingLibraryPhotoFixture()
    var files = try fixture.packagePayload()
    var index = try ExchangeJSON.validate(try #require(files["data/exchange.json"]))
    var assets = try #require(index["assets"] as? [Any])
    func addAsset(_ data: Data, encoding: String) throws {
      let asset = try ExchangeAsset(bytes: data, mediaType: "application/json", encoding: encoding)
      files["data/objects/sha256/" + asset.object.description] = data
      assets.append(try DrawingLibraryPhotoFixture.wire(ExchangeAssetDescriptor(asset: asset)))
    }
    let producer = try DrawingProducerReceipt(id: "example.studio-scale", version: "1",
      recordJSON: Data(#"{"profile":"example.studio-scale/1"}"#.utf8))
    try addAsset(producer.originalJSON, encoding: "utf8-json")
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID(UUID()))
    let templates = try [DrawingCatalogEntryID.line, .triangle, .square, .star].map { id in
      try Drawing(program: DrawingProgramCatalog.program(for: id, style: style),
        input: .present(fixture.input.reference), parent: .none, producer: producer)
    }
    let issuer = UUID()
    var roots = [DrawingRef]()
    for offset in 0..<100 {
      let frozen = try DrawingExchangeCodec.freeze(templates[offset % templates.count], identity: .init(issuer: issuer),
        createdAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(start + offset)))
      let ref = frozen.reference
      roots.append(ref)
      files["data/drawings/\(issuer.uuidString.lowercased())/\(ref.revision.uuidString.lowercased())/drawing.json"] = frozen.originalJSON
      if offset < templates.count { try addAsset(frozen.originalProgramJSON, encoding: DrawingExchangeCodec.strokeProfile) }
    }
    index["kind"] = "drawing"
    index["roots"] = try DrawingLibraryPhotoFixture.wire(roots)
    index["assets"] = assets
    files["data/exchange.json"] = try DrawingLibraryPhotoFixture.json(index)
    let temp = DrawingLibraryPhotoFixture.root()
    defer { try? FileManager.default.removeItem(at: temp) }
    let bag = temp.appendingPathComponent("bag")
    try DrawingLibraryPhotoFixture.write(files, to: bag)
    let package = try ExchangeAdmission.validate(DrawingExchangeCarrier.stageDirectory(bag, stagingParent: temp))
    let prepared = try roots.enumerated().map { offset, ref in
      guard case .materialized(let value)? = package.drawings[ref] else { throw DrawingLibraryError.invalidIdentity }
      return try prepareRetention(value.drawing, title: "Studio drawing \(start + offset)", reason: "scale",
        closure: .init(publication: package))
    }
    let record = DrawingLibraryRecord(kind: scaleKind, id: UUID(), payload: producer.originalJSON, drawings: [roots[0]])
    let saved = try commitRetentions(prepared, records: [record])
    try #require(saved.map(\.reference) == roots)
  }

  /// Verify the entire keyset walk, then use its cursor for the second-to-last
  /// full page. The timed owner never inherits this connection or its cache.
  func scaleCursor(total: Int) throws -> DrawingLibraryCursor {
    var visited = Set<DrawingRef>(), programs = Set<ExchangeDigest>()
    var cursor: DrawingLibraryCursor?, deep: DrawingLibraryCursor?
    repeat {
      let page = try drawings(limit: scalePageSize, after: cursor)
      let prior = visited.count
      visited.formUnion(page.entries.map(\.reference))
      programs.formUnion(page.entries.map(\.programDigest))
      try #require(visited.count == prior + page.entries.count && visited.count <= total)
      cursor = page.next
      if visited.count == (total / scalePageSize - 2) * scalePageSize { deep = cursor }
    } while cursor != nil
    try #require(visited.count == total)
    try #require(programs.count > 1 && programs.count <= total / 25)
    return try #require(deep)
  }

  func traceControl(total: Int) throws -> [String: UInt64] {
    let before = DrawingLibraryDiagnostics.shared.snapshot()
    let all = try records(kind: scaleKind)
    try #require(all.count == total / 100)
    let key = try #require(all.first?.key)
    let single = try #require(try record(key))
    let ref = try #require(single.drawings.first)
    let linked = try records(kind: scaleKind, for: ref)
    try #require(linked.entries.first?.key == key)
    let selected = try drawing(ref)
    try #require(selected.reference == ref)
    let data = try asset(ref.digest)
    try #require(ExchangeDigest.hash(data) == ref.digest)
    let counts = DrawingLibraryDiagnostics.shared.delta(since: before)
    try #require(counts["domainQueries." + scaleKind] == 3)
    try #require(counts["domainRows." + scaleKind] == UInt64(all.count + 2))
    try #require(counts["assetReads"] == 1 && counts["assetReadBytes"] == UInt64(data.count))
    try #require(counts["verifiedFileOpens", default: 0] > 1 && counts["verifiedReadBytes", default: 0] > UInt64(data.count))
    return counts
  }

  func scaleSample(after cursor: DrawingLibraryCursor?) throws -> ScaleSample {
    let diagnostics = DrawingLibraryDiagnostics.shared
    let before = diagnostics.snapshot()
    let start = DispatchTime.now().uptimeNanoseconds
    let page = try drawings(limit: scalePageSize, after: cursor)
    let elapsed = DispatchTime.now().uptimeNanoseconds - start
    let counts = diagnostics.delta(since: before)
    let cache = try #require(readDatabase?.readCacheBytes)
    var usage = rusage()
    try #require(getrusage(RUSAGE_SELF, &usage) == 0)
    try #require(page.entries.count == scalePageSize && page.next != nil)
    try #require(page.entries.allSatisfy { $0.title?.isEmpty == false })
    try #require(counts["drawingPageEntries"] == UInt64(scalePageSize))
    try #require(counts["drawingPageRows"] == UInt64(scalePageSize + 1))
    try #require(counts["sqlDecodeCalls"] == UInt64(scalePageSize))
    try #require(counts["drawingPageVMSteps", default: 0] > 0 && counts["drawingPageVMSteps", default: 0] < 2_000)
    try #require(counts["drawingPageFullscanSteps", default: 0] <= UInt64(scalePageSize + 1))
    try #require(selectedDrawingCache.isEmpty && cache > 0)
    for name in ["assetReads", "verifiedFileOpens", "verifiedReadBytes", "storageReadOpens",
      "storageReadBytes", "storageWriteCalls", "storageWriteBytes", "storageObjectReads", "storageFileVerifications"] {
      try #require(counts[name, default: 0] == 0)
    }
    try #require(!counts.keys.contains { $0.hasPrefix("domain") })
    let titleBytes = page.entries.reduce(0) { $0 + ($1.title?.utf8.count ?? 0) }
    let pageBytes = (MemoryLayout<DrawingLibraryEntry>.stride + 2 * 64) * page.entries.count + titleBytes
    return .init(milliseconds: Double(elapsed) / 1e6, sqliteCacheBytes: cache, pagePayloadBytes: pageBytes,
      processPeakRSSBytes: Int64(usage.ru_maxrss), counters: counts)
  }
}

private struct ScaleSample: Encodable {
  let milliseconds: Double
  let sqliteCacheBytes: Int
  let pagePayloadBytes: Int
  let processPeakRSSBytes: Int64
  let counters: [String: UInt64]
}

private struct ScaleCondition: Encodable {
  let drawingCount: Int
  let position: String
  let cold: Bool
  let samples: [ScaleSample]
  let p50MS: Double
  let p95MS: Double
  let maxPageAndCacheBytes: Int

  init(directory: URL, total: Int, cursor: DrawingLibraryCursor?, cold: Bool) async throws {
    drawingCount = total
    position = cursor == nil ? "first" : "deep"
    self.cold = cold
    var trials = [ScaleSample]()
    for _ in 0..<(cold ? 5 : 1) {
      let library = DrawingLibrary(directoryURL: directory)
      do {
        if !cold {
          for _ in 0..<5 { _ = try await library.drawings(limit: scalePageSize, after: cursor) }
        }
        for _ in 0..<(cold ? 1 : 30) { trials.append(try await library.scaleSample(after: cursor)) }
      } catch { await library.closeLibrary(); throw error }
      await library.closeLibrary()
    }
    samples = trials
    let ordered = trials.map(\.milliseconds).sorted()
    p50MS = ordered[Int(ceil(Double(ordered.count) * 0.5)) - 1]
    p95MS = ordered[Int(ceil(Double(ordered.count) * 0.95)) - 1]
    maxPageAndCacheBytes = trials.map { $0.pagePayloadBytes + $0.sqliteCacheBytes }.max()!
  }
}

private struct ScaleReport: Encodable {
  let format = "studio-drawing-scale/1"
  let pageSize = scalePageSize
  let fixture = "100 DX-retained revisions per synthetic 2x2 grayscale input and mask, four program templates per batch. Artwork directory withheld while timing."
  let timing = "Library actor metadata read. Cold uses a fresh owner/SQLite connection, warm follows five warmups. No OS cache flush, UI or renderer."
  let memory = "Darwin process lifetime peak includes setup. Live bytes combine SQLite pager and statements with entry strides and digest/title payloads, excluding allocator overhead."
  let io = "Library SQL, authority marker, storage and verified file access. Excludes SQLite VFS bytes and unrelated file APIs. Unchanged counters omitted."
  var controls = [String: [String: UInt64]]()
  var conditions = [ScaleCondition]()
}

struct DrawingLibraryScaleTests {
  @Test("Publicly retained Drawing summaries at 1k and 10k", .enabled(if:
    ProcessInfo.processInfo.environment["STUDIO_BASELINE_ROOT"]?.isEmpty == false))
  func retainedMetadata() async throws {
    let output = try #require(ProcessInfo.processInfo.environment["STUDIO_BASELINE_ROOT"])
    try #require(output.hasPrefix("/"))
    let destination = URL(fileURLWithPath: output, isDirectory: true)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let root = DrawingLibraryPhotoFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("library")
    var report = ScaleReport(), seeded = 0
    for total in [1_000, 10_000] {
      let library = DrawingLibrary(directoryURL: directory)
      let deep: DrawingLibraryCursor
      do {
        let before = DrawingLibraryDiagnostics.shared.snapshot()
        let start = DispatchTime.now().uptimeNanoseconds
        for offset in stride(from: seeded, to: total, by: 100) {
          try await library.seedScaleBatch(start: offset)
        }
        let counts = DrawingLibraryDiagnostics.shared.delta(since: before)
        try #require(counts["domainWrites." + scaleKind] == UInt64((total - seeded) / 100))
        for name in ["storageReadOpens", "storageReadBytes", "storageWriteCalls", "storageWriteBytes"] {
          try #require(counts[name, default: 0] > 0)
        }
        let seconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        print("STUDIO_METADATA_SCALE retained=\(total) added=\(total - seeded) seedSeconds=\(seconds)")
        report.controls["seedTo\(total)"] = counts
        seeded = total
        deep = try await library.scaleCursor(total: total)
        report.controls["selectedRead\(total)"] = try await library.traceControl(total: total)
      } catch { await library.closeLibrary(); throw error }
      await library.closeLibrary()
      let objects = directory.appendingPathComponent("objects")
      let held = root.appendingPathComponent("withheld")
      try FileManager.default.moveItem(at: objects, to: held)
      for cursor in [nil, deep] {
        for cold in [true, false] {
          report.conditions.append(try await ScaleCondition(directory: directory, total: total, cursor: cursor, cold: cold))
        }
      }
      try FileManager.default.moveItem(at: held, to: objects)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try encoder.encode(report).write(to: destination.appendingPathComponent("studio-scale.json"), options: .atomic)
    }
  }
}
