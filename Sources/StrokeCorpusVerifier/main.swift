import Darwin
import DrawingLibrary
import Foundation
import PortraitCore

let args = Array(CommandLine.arguments.dropFirst())
guard !args.isEmpty, args.count.isMultiple(of: 2), args.count <= 16 else {
  FileHandle.standardError.write(Data("Usage: StrokeCorpusVerifier <freeze SHA-256> <snapshot directory> [<SHA-256> <directory> ...]\n".utf8))
  exit(64)
}

do {
  let snapshots = try stride(from: 0, to: args.count, by: 2).map { index in
    try CorpusSnapshot.verify(directory: URL(fileURLWithPath: args[index + 1], isDirectory: true),
      expected: ExchangeDigest(args[index]), materializeRecords: false)
  }
  try CorpusSnapshot.verifyCombined(snapshots)
  for snapshot in snapshots {
    let dispositions = snapshot.manifest.entries.map(\.disposition)
    let training = dispositions.filter { $0 == .included(.training) }.count
    let heldOut = dispositions.filter { $0 == .included(.heldOut) }.count
    let inspection = dispositions.filter { if case .inspection = $0 { return true }; return false }.count
    let excluded = dispositions.count - training - heldOut - inspection
    print("\(snapshot.digest)  training \(training)  held-out \(heldOut)  inspection \(inspection)  excluded \(excluded)")
  }
} catch {
  FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
  exit(1)
}
