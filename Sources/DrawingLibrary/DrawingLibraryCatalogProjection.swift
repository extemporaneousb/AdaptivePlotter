import Foundation
import PortraitCore

extension LibraryExchangeCatalog {
  static func fileInventory(_ transaction: String, database: DrawingLibraryDatabase) throws -> [LibraryExchangeStorageEntry] {
    try database.rows("""
      SELECT f.path,f.digest,o.byte_length FROM dx_tx_file f JOIN dx_object o ON o.digest=f.digest
      WHERE f.transaction_id=? ORDER BY f.path
      """, [transaction]).map { row in
      guard let path = row[0], let hash = row[1], let length = row[2].flatMap(UInt64.init) else {
        throw LibraryExchangeCatalogError.invalidPublication("Publication file inventory invalid")
      }
      return .init(path: path, digest: try ExchangeDigest(hash), byteLength: length)
    }
  }

  package static func inventoryDigest(_ entries: [LibraryExchangeStorageEntry]) -> ExchangeDigest {
    let bytes = entries.sorted { $0.path < $1.path }.map { $0.path + "\0" + $0.digest.description + "\0" + String($0.byteLength) + "\n" }.joined()
    return .hash(Data(bytes.utf8))
  }

  static func references(_ package: ValidatedExchangePackage) throws -> [LibraryExchangeReference] {
    // The admitted v1 closure has checked every canonical record path, including
    // unselected records. Unknown index majors grant preservation only.
    guard package.index.known != nil else { return [] }
    var result: [LibraryExchangeReference] = []
    for file in package.files.entries.values.sorted(by: { $0.path < $1.path }) {
      let parts = file.path.split(separator: "/").map(String.init)
      guard parts.first == "data", parts.count >= 4 else { continue }
      func uuid(_ text: String) throws -> UUID {
        guard let id = UUID(uuidString: text), id.uuidString.lowercased() == text else { throw LibraryExchangeCatalogError.invalidPublication("Noncanonical admitted identity") }; return id
      }
      switch parts[1] {
      case "drawings", "photos", "inputs":
        guard parts.count == 5 else { throw LibraryExchangeCatalogError.invalidPublication("Record path") }
        let issuer = try uuid(parts[2]), revision = try uuid(parts[3])
        switch parts[1] {
        case "drawings": result.append(.drawing(.init(issuer: issuer, revision: revision, digest: file.digest)))
        case "photos": result.append(.photo(.init(issuer: issuer, revision: revision, digest: file.digest)))
        default: result.append(.input(.init(issuer: issuer, revision: revision, digest: file.digest)))
        }
      case "assessments", "rankings":
        guard parts.count == 4, parts[3].hasSuffix(".json") else { throw LibraryExchangeCatalogError.invalidPublication("Record path") }
        let issuer = try uuid(parts[2]), revision = try uuid(String(parts[3].dropLast(5)))
        if parts[1] == "assessments" { result.append(.assessment(.init(issuer: issuer, revision: revision, digest: file.digest))) }
        else { result.append(.ranking(.init(issuer: issuer, revision: revision, digest: file.digest))) }
      case "jobs":
        guard parts.count == 5 else { throw LibraryExchangeCatalogError.invalidPublication("Receipt path") }
        result.append(.receipt(.init(handle: .init(engine: try uuid(parts[2]), job: try uuid(parts[3])), receiptDigest: file.digest)))
      case "attempts":
        guard parts.count == 6, let sequence = UInt64(parts[4]) else { throw LibraryExchangeCatalogError.invalidPublication("Snapshot path") }
        result.append(.snapshot(try .init(archive: uuid(parts[2]), run: uuid(parts[3]), sequence: sequence, digest: file.digest)))
      default: break
      }
    }
    return result
  }
  static func links(_ package: ValidatedExchangePackage, sourceSummaries: [DrawingLibrarySourceSummary]) throws -> [LibraryExchangeLink] {
    var result: [LibraryExchangeLink] = []
    for (ref, value) in package.drawings {
      if case .materialized(let drawing) = value {
        if case .present(let parent) = drawing.drawing.parent { result.append(.init(source: .drawing(ref), target: .drawing(parent), relation: "parent")) }
        if case .present(let input) = drawing.drawing.input { result.append(.init(source: .drawing(ref), target: .input(input), relation: "input")) }
      }
    }
    // Source summaries already project the exact Photo reference from each
    // admitted input record. Re-admitting its raster receipt for SQL links
    // repeats semantic work; storage still verifies every file before commit.
    for summary in sourceSummaries {
      if case .input = summary.reference, let photo = summary.photo {
        result.append(.init(source: summary.reference, target: .photo(photo), relation: "photo"))
      }
    }
    for (ref, value) in package.assessments {
      for target in value.targets {
        switch target {
        case .drawing(let drawing): result.append(.init(source: .assessment(ref), target: .drawing(drawing), relation: "target"))
        case .attempt(let attempt): result.append(.init(source: .assessment(ref), target: .snapshot(attempt), relation: "target"))
        case .rankingCapsule(let ranking): result.append(.init(source: .assessment(ref), target: .ranking(ranking), relation: "target"))
        case .asset, .opaque: break // Preserved in exact assessment bytes and transaction object inventory.
        }
      }
      for prior in value.supersedes { result.append(.init(source: .assessment(ref), target: .assessment(prior), relation: "supersedes")) }
    }
    for (ref, value) in package.receipts { result.append(.init(source: .receipt(ref), target: .drawing(value.drawing), relation: "drawing")) }
    for (ref, value) in package.attempts {
      result.append(.init(source: .snapshot(ref), target: .drawing(value.drawing), relation: "drawing"))
      result.append(.init(source: .snapshot(ref), target: .receipt(value.job), relation: "job"))
      if let previous = value.previous, ref.sequence > 1,
        let prior = try? SnapshotRef(archive: ref.archive, run: ref.run, sequence: ref.sequence - 1, digest: previous) {
        result.append(.init(source: .snapshot(ref), target: .snapshot(prior), relation: "previous"))
      }
    }
    return result
  }
}
