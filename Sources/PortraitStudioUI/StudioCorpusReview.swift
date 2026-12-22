import AppKit
import Darwin
import DrawingLibrary
import Foundation
import Observation
import PortraitCore
import SwiftUI

@MainActor @Observable
package final class StudioCorpusReviewModel {
  package struct Verification: Sendable {
    package let digest: ExchangeDigest
    package let manifest: CorpusSnapshotManifest
    package let recordCount: Int

    fileprivate static func read(_ directory: URL, pin: ExchangeDigest) throws -> Self {
      let checked = try CorpusSnapshot.verify(directory: directory, expected: pin, materializeRecords: false)
      return Self(digest: checked.digest, manifest: checked.manifest, recordCount: checked.recordCount)
    }
  }

  package enum ExportCheckpoint: Equatable, Sendable {
    case firstRecordWritten
    case manifestPublished
  }

  private let library: DrawingLibrary
  private let exportCheckpoint: (@Sendable (ExportCheckpoint) async -> Void)?
  package private(set) var enabled: Bool?
  package private(set) var summaries: [CorpusRecordSummary] = []
  package private(set) var exports: [CorpusManagedExport] = []
  package private(set) var detail: CorpusRecord?
  package private(set) var detailUnavailable = false
  package private(set) var isBusy = false
  package private(set) var isExporting = false
  package private(set) var result: String?
  package private(set) var verified: Verification?
  package var selected: UUID? {
    didSet { if oldValue != selected { invalidateDetail() } }
  }
  @ObservationIgnored private var detailRequest = UUID()
  @ObservationIgnored private var exportTask: Task<Verification, any Error>?
  package var cutoff = Date()
  package var exclusions = Set<UUID>()
  package var expectedDigest = ""

  package init(library: DrawingLibrary, exportCheckpoint: (@Sendable (ExportCheckpoint) async -> Void)? = nil) {
    self.library = library
    self.exportCheckpoint = exportCheckpoint
  }

  private func invalidateDetail() {
    detailRequest = UUID()
    detail = nil
    detailUnavailable = false
  }

  package func dismissReview() {
    selected = nil
    invalidateDetail()
    exportTask?.cancel()
  }

  package func loadSelection() async {
    invalidateDetail()
    guard let selected, summaries.contains(where: { $0.id == selected }) else { return }
    let request = detailRequest
    let loaded = try? await library.corpusRecord(selected)
    guard !Task.isCancelled, request == detailRequest, self.selected == selected else { return }
    detail = loaded
    detailUnavailable = loaded == nil
  }

  private func reload() async -> Bool {
    var complete = true
    do { enabled = try await library.corpusConsent() != nil }
    catch { enabled = nil; complete = false }
    do { summaries = Array(try await library.corpusSummaries().reversed()) }
    catch { summaries = []; complete = false }
    do { exports = try await library.managedCorpusExports() }
    catch { exports = []; complete = false }
    let available = Set(summaries.map(\.id))
    exclusions.formIntersection(available)
    if let selected, !available.contains(selected) { self.selected = nil }
    return complete
  }

  private func perform(_ failure: String, _ operation: () async throws -> Void) async {
    guard !isBusy else { return }
    isBusy = true
    result = nil
    defer { isBusy = false }
    do { try await operation() }
    catch { result = failure }
  }

  package func refresh() async {
    await perform("Private corpus review is unavailable.") {
      invalidateDetail()
      verified = nil
      if !(await reload()) { result = "Some private corpus information is unavailable." }
      await loadSelection()
    }
  }

  package func setRetention(_ enabled: Bool) async {
    await perform("Studio could not change private corpus retention.") {
      selected = nil
      invalidateDetail()
      do { _ = try await library.setCorpusRetentionEnabled(enabled) }
      catch {
        _ = await reload()
        throw error
      }
      if !(await reload()) { result = "Retention changed. Some review information is unavailable." }
    }
  }

  package func erase(_ id: UUID?) async {
    await perform("Studio could not complete private corpus deletion.") {
      enabled = nil
      selected = nil
      invalidateDetail()
      summaries = []
      exports = []
      verified = nil
      expectedDigest = ""
      do {
        if let id { try await library.eraseCorpusRecord(id) }
        else { try await library.eraseCorpus() }
      } catch {
        // The writer may already have revoked retention before a cleanup failure.
        _ = await reload()
        throw error
      }
      if !(await reload()) { result = "Deletion completed. Some review information is unavailable." }
    }
  }

  package func freeze() async {
    await perform("Studio could not freeze a private corpus snapshot.") {
      let omitted = Dictionary(uniqueKeysWithValues: exclusions.map { ($0, "Excluded by operator for this snapshot.") })
      let frozen = try await library.freezeCorpus(includedAsOf: cutoff, excluding: omitted)
      verified = nil
      expectedDigest = frozen.digest.description
      exports = try await library.managedCorpusExports()
      result = "Frozen \(frozen.manifest.entries.count) records."
    }
  }

  package func verify(at directory: URL, pin expected: ExchangeDigest? = nil) async {
    await perform("Snapshot verification failed for that directory and checksum.") {
      verified = nil
      let pin = try expected ?? ExchangeDigest(expectedDigest.trimmingCharacters(in: .whitespacesAndNewlines))
      let task = Task.detached(priority: .userInitiated) { try Verification.read(directory, pin: pin) }
      let value = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
      verified = value
      result = "Verified \(value.recordCount) records against the supplied checksum."
    }
  }

  package func exportSnapshot(_ digest: ExchangeDigest, to destination: URL) async {
    guard let snapshot = exports.first(where: { $0.digest == digest }), let manifest = snapshot.manifest else { return }
    await perform("Studio could not complete the export. A newly created folder may contain an incomplete private copy.") {
      verified = nil
      let libraryDirectory = library.directoryURL
      let checkpoint = exportCheckpoint
      let task = Task.detached(priority: .userInitiated) {
        try await StudioManualCorpusExport.copy(snapshot.directory, to: destination, outside: libraryDirectory,
          manifest: manifest, pin: digest, checkpoint: checkpoint)
      }
      exportTask = task
      isExporting = true
      defer { exportTask = nil; isExporting = false }
      do {
        let checked = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        verified = checked
        expectedDigest = digest.description
        result = "Exported and verified \(checked.recordCount) records."
      } catch is CancellationError {
        result = "Export canceled. Check the selected location for any export folder that remains."
      }
    }
  }

  package func cancelExport() { exportTask?.cancel() }

  package func eraseSnapshot(_ digest: ExchangeDigest) async {
    await perform("Studio could not erase the managed snapshot.") {
      if verified?.digest == digest { verified = nil }
      if expectedDigest == digest.description { expectedDigest = "" }
      try await library.eraseCorpusExport(digest)
      exports = try await library.managedCorpusExports()
      result = "Erased the managed snapshot."
    }
  }
}

/// The user chooses the final directory. Until its manifest is present and its
/// pin verifies, the directory is an explicitly incomplete manual export.
private enum StudioManualCorpusExport {
  static func copy(_ source: URL, to destination: URL, outside library: URL,
    manifest: CorpusSnapshotManifest, pin: ExchangeDigest,
    checkpoint: (@Sendable (StudioCorpusReviewModel.ExportCheckpoint) async -> Void)?) async throws
    -> StudioCorpusReviewModel.Verification {
    try Task.checkCancellation()
    let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
    let library = library.resolvingSymlinksInPath().standardizedFileURL
    let name = destination.lastPathComponent
    guard !name.isEmpty, name != ".", name != "..",
      parent.pathComponents.prefix(library.pathComponents.count) != library.pathComponents[...] else {
      throw CorpusError.invalid("Manual exports need a new directory outside the Drawing Library.")
    }
    let sourceFD = open(source.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard sourceFD >= 0 else { throw CorpusError.invalid("Managed snapshot is unavailable.") }
    defer { close(sourceFD) }
    let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard parentFD >= 0 else { throw CorpusError.invalid("Export parent directory is unavailable.") }
    defer { close(parentFD) }
    guard mkdirat(parentFD, name, 0o700) == 0 else {
      throw CorpusError.invalid("The export destination must be new.")
    }
    let destinationFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard destinationFD >= 0 else { throw CorpusError.invalid("The export directory changed.") }
    defer { close(destinationFD) }
    var info = stat()
    guard fstat(destinationFD, &info) == 0, info.st_mode & 0o077 == 0 else {
      throw CorpusError.invalid("The new export directory is not private.")
    }

    var created: [(name: String, identity: FileIdentity)] = []
    do {
      for entry in manifest.entries {
        try Task.checkCancellation()
        guard let digest = entry.digest, let count = entry.byteCount else { continue }
        let copied = try autoreleasepool {
          let name = "record-" + entry.id.uuidString.lowercased() + ".json"
          let bytes = try read(name, from: sourceFD, bound: count, digest: digest)
          guard bytes.count == count else { throw CorpusError.invalid("The source payload length changed.") }
          return (name, try write(bytes, to: destinationFD, name: name))
        }
        created.append(copied)
        if created.count == 1 { await checkpoint?(.firstRecordWritten) }
      }
      // A process interruption leaves a visible directory with no complete
      // manifest. Only an ordinary cancellation can run ownership cleanup.
      try Task.checkCancellation()
      let manifestName = "manifest.json"
      let bytes = try read(manifestName, from: sourceFD, bound: 32 << 20, digest: pin)
      try Task.checkCancellation()
      created.append((manifestName, try write(bytes, to: destinationFD, name: manifestName)))
      guard fsync(destinationFD) == 0, fsync(parentFD) == 0 else {
        throw CorpusError.invalid("The export directory could not be synchronized.")
      }
      await checkpoint?(.manifestPublished)
      try Task.checkCancellation()
      let checked = try StudioCorpusReviewModel.Verification.read(destination, pin: pin)
      try Task.checkCancellation()
      return checked
    } catch is CancellationError {
      removeCanceledFiles(created, from: destinationFD, identity: FileIdentity(info), parent: parentFD, name: name)
      throw CancellationError()
    }
  }

  private struct FileIdentity: Equatable {
    let device: dev_t
    let inode: ino_t

    init(_ value: stat) {
      device = value.st_dev
      inode = value.st_ino
    }
  }

  private static func removeCanceledFiles(_ files: [(name: String, identity: FileIdentity)],
    from directory: Int32, identity: FileIdentity, parent: Int32, name: String) {
    // Inspect and unlink only files created exclusively through the still-open
    // destination. A moved or replaced directory and unknown entries survive.
    var info = stat()
    guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
      info.st_mode & S_IFMT == S_IFDIR, FileIdentity(info) == identity else { return }
    for file in files {
      guard fstatat(directory, file.name, &info, AT_SYMLINK_NOFOLLOW) == 0,
        info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, FileIdentity(info) == file.identity else { continue }
      _ = unlinkat(directory, file.name, 0)
    }
    // Removing only an empty directory preserves other files placed here
    // after the export started. Check the original directory identity again.
    if fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
      info.st_mode & S_IFMT == S_IFDIR, FileIdentity(info) == identity {
      _ = unlinkat(parent, name, AT_REMOVEDIR)
    }
    _ = fsync(directory)
    _ = fsync(parent)
  }

  private static func read(_ name: String, from directory: Int32, bound: Int, digest: ExchangeDigest) throws -> Data {
    let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw CorpusError.invalid("A managed export file is unavailable.") }
    let reader = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard bound > 0, bound <= 48 << 20, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_nlink == 1, (1...Int64(bound)).contains(info.st_size),
      let bytes = try reader.read(upToCount: Int(info.st_size) + 1),
      bytes.count == Int(info.st_size), ExchangeDigest.hash(bytes) == digest else {
      throw CorpusError.invalid("A managed export file does not match its recorded checksum.")
    }
    return bytes
  }

  private static func write(_ bytes: Data, to directory: Int32, name: String) throws -> FileIdentity {
    let fd = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw CorpusError.invalid("An export file could not be created exclusively.") }
    let writer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try writer.write(contentsOf: bytes)
    try writer.synchronize()
    var info = stat()
    guard fstat(fd, &info) == 0 else { throw CorpusError.invalid("The new export file could not be identified.") }
    return FileIdentity(info)
  }
}

package struct StudioCorpusReview: View {
  @Environment(\.dismiss) private var dismiss
  @Bindable private var model: StudioCorpusReviewModel
  @State private var confirmsEraseAll = false
  @State private var erasesRecord: UUID?

  package init(model: StudioCorpusReviewModel) { self.model = model }

  package var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Private corpus").font(.title2.weight(.semibold))
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      if model.enabled == nil {
        Button("Turn off retention") { Task { await model.setRetention(false) } }
          .disabled(model.isBusy).accessibilityIdentifier("portrait.corpusTurnOff")
      } else {
        Toggle("Retain new drawing attempts and feedback", isOn: Binding(
          get: { model.enabled == true }, set: { enabled in Task { await model.setRetention(enabled) } }))
          .disabled(model.isBusy).accessibilityIdentifier("portrait.corpusRetention")
      }
      Text("Retention is local to this Library. Records can contain source images, instructions and drawing alternatives.")
        .foregroundStyle(.secondary)
      HSplitView {
        List(model.summaries, selection: $model.selected) { record in
          VStack(alignment: .leading) {
            Text(record.title)
            Text(record.retainedAt, format: .dateTime.year().month().day().hour().minute())
              .font(.caption).foregroundStyle(.secondary)
          }.tag(record.id)
        }.frame(minWidth: 220)
          .disabled(model.isBusy)
          .accessibilityIdentifier("portrait.corpusRecords")
        detail.frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
      }.frame(minHeight: 250)
      HStack {
        Button("Refresh") { Task { await model.refresh() } }
        Button("Erase selected…") { erasesRecord = model.selected }.disabled(model.selected == nil)
        Button("Erase all records…", role: .destructive) { confirmsEraseAll = true }
          .accessibilityIdentifier("portrait.corpusEraseAll")
        Spacer()
      }.disabled(model.isBusy)
      Divider()
      HStack {
        DatePicker("Include through", selection: $model.cutoff)
        Button("Use now") { model.cutoff = Date() }
        Spacer()
        Button("Freeze snapshot") { Task { await model.freeze() } }
          .disabled(model.summaries.isEmpty).accessibilityIdentifier("portrait.corpusFreeze")
      }.disabled(model.isBusy)
      managedExports
      if model.isExporting {
        Button("Cancel export") { model.cancelExport() }.accessibilityIdentifier("portrait.corpusCancelExport")
      }
      HStack {
        TextField("Expected manifest SHA-256", text: $model.expectedDigest)
          .font(.callout.monospaced()).accessibilityIdentifier("portrait.corpusDigest")
        Button("Verify directory…") { chooseSnapshot() }
          .disabled(model.expectedDigest.trimmingCharacters(in: .whitespacesAndNewlines).count != 64)
      }.disabled(model.isBusy)
      if let result = model.result { Text(result).font(.callout).foregroundStyle(.secondary) }
    }.padding(18)
      .frame(minWidth: 820, minHeight: 570)
      .task { await model.refresh() }
      .task(id: model.selected) { await model.loadSelection() }
      .onDisappear { model.dismissReview() }
      .confirmationDialog("Erase the selected private record?", isPresented: Binding(
        get: { erasesRecord != nil }, set: { if !$0 { erasesRecord = nil } }), titleVisibility: .visible) {
          Button("Erase record", role: .destructive) {
            guard let id = erasesRecord else { return }
            Task { await model.erase(id) }
          }
        } message: {
          Text("Deletion pauses retention and invalidates managed snapshots. Exported copies are separate.")
        }
      .confirmationDialog("Erase all private corpus records?", isPresented: $confirmsEraseAll, titleVisibility: .visible) {
        Button("Erase all records", role: .destructive) { Task { await model.erase(nil) } }
      } message: {
        Text("Deletion pauses retention and invalidates managed snapshots. Exported copies are separate.")
      }
  }

  @ViewBuilder private var detail: some View {
    if let record = model.detail, let summary = model.summaries.first(where: { $0.id == record.id }) {
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          Text(summary.title).font(.headline)
          switch record {
          case .attempt(let value):
            if let model = value.provenance?.identity.modelRevision { Text("Model \(model)") }
            if let program = value.program { Text("\(program.strokes.count) strokes") }
            if let preview = value.preview {
              StudioArtworkCanvas(record: value.program, recipe: value.previewRecipe,
                target: value.provenance?.target, pixels: preview.bytes)
                .frame(height: 150).accessibilityLabel("Drawing preview")
            }
            ForEach(value.missing, id: \.fact) { fact in
              Text(fact.reason).font(.callout).foregroundStyle(.secondary)
            }
          case .comparison(let value):
            Text(value.prompt)
            if !value.conditions.isEmpty {
              DisclosureGroup("Presentation conditions") {
                ForEach(value.conditions.keys.sorted(), id: \.self) { key in
                  Text(key + " · " + (value.conditions[key] ?? "")).font(.caption)
                    .textSelection(.enabled)
                }
              }
            }
            ForEach(Array(value.candidates.enumerated()), id: \.element.id) { index, candidate in
              Text("Alternative \(index + 1)")
              if let preview = candidate.preview {
                StudioArtworkCanvas(record: candidate.program, recipe: candidate.previewRecipe,
                  target: value.matched?.target, pixels: preview.bytes)
                  .frame(height: 150).accessibilityLabel("Alternative \(index + 1)")
              }
              else if let missing = candidate.missing { Text(missing).foregroundStyle(.secondary) }
              if let attemptUnavailable = candidate.attemptUnavailable { Text(attemptUnavailable).foregroundStyle(.secondary) }
            }
          case .assessment(let value):
            Text(assessmentDetail(value)).font(.callout)
            if let proof = value.resultProof {
              switch proof.provenance {
              case .softwareFixture: Text("Software test fixture")
              case .admittedExchange: Text("Admitted Drawing Exchange result")
              }
            }
            if case let .agent(model, revision, rubric) = value.author {
              Text(model + " · " + revision).font(.callout)
              Text(rubric).font(.callout).foregroundStyle(.secondary)
            }
            if let previous = value.supersedes {
              Text("Supersedes " + previous.uuidString).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
          }
          if let entry = model.verified?.manifest.entries.first(where: { $0.id == record.id }) {
            Text(snapshotDisposition(entry)).font(.caption).foregroundStyle(.secondary)
          }
          Toggle("Exclude from next snapshot", isOn: Binding(get: { model.exclusions.contains(record.id) }, set: {
            if $0 { model.exclusions.insert(record.id) }
            else { model.exclusions.remove(record.id) }
          })).disabled(model.isBusy)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
      }
    } else if model.detailUnavailable {
      ContentUnavailableView("The selected record is unavailable", systemImage: "exclamationmark.lock")
    } else if model.selected != nil {
      ProgressView("Loading selected record…")
    } else {
      ContentUnavailableView("Select a retained record", systemImage: "lock.doc")
    }
  }

  private var managedExports: some View {
    DisclosureGroup("Managed snapshots (\(model.exports.count)/8)") {
      if model.exports.isEmpty {
        Text("No managed snapshots").font(.callout).foregroundStyle(.secondary)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 6) {
            ForEach(model.exports, id: \.digest) { snapshot in
              managedRow(snapshot)
            }
          }
        }.frame(maxHeight: 160)
      }
    }.accessibilityIdentifier("portrait.corpusManagedSnapshots").disabled(model.isBusy)
  }

  private func managedRow(_ snapshot: CorpusManagedExport) -> some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        if let manifest = snapshot.manifest {
          Text(manifest.includedAsOf, format: .dateTime.year().month().day().hour().minute())
        } else {
          Text("Manifest unavailable").foregroundStyle(.secondary)
        }
        Text(snapshot.digest.description).font(.caption.monospaced()).textSelection(.enabled).lineLimit(1)
      }
      Spacer()
      Button("Export…") { saveSnapshot(snapshot.digest) }.disabled(snapshot.manifest == nil)
      Button("Verify") { Task { await model.verify(at: snapshot.directory, pin: snapshot.digest) } }
      Button("Erase", role: .destructive) { Task { await model.eraseSnapshot(snapshot.digest) } }
        .accessibilityLabel("Erase managed snapshot " + snapshot.digest.description)
    }
  }

  private func assessmentDetail(_ assessment: CorpusAssessment) -> String {
    let candidates: [UUID]
    if case .comparison(let id) = assessment.target {
      candidates = model.summaries.first(where: { $0.id == id })?.candidateIDs ?? []
    } else { candidates = [] }
    func alternatives(_ ids: [UUID]) -> String {
      ids.map { id in
        if let index = candidates.firstIndex(of: id) { return "Alternative \(index + 1)" }
        return id.uuidString
      }.joined(separator: ", ")
    }
    switch assessment.answer {
    case .ranking(let groups, let unranked):
      let tied = groups.map(alternatives).joined(separator: " › ")
      return [tied, unranked.isEmpty ? "" : "Unranked: " + alternatives(unranked)].filter { !$0.isEmpty }.joined(separator: "\n")
    case .selected(let id):
      return [alternatives([id]), assessment.agentRationale].compactMap { $0 }.joined(separator: "\n")
    case .approved(let ids), .rejected(let ids), .restored(let ids): return alternatives(ids)
    case let .correction(from, to): return from.uuidString + " → " + to.uuidString
    case .abstained(let reason): return reason
    case .agentFailure(let code): return "Agent failed (" + code + ")"
    case .diagnostics(let items):
      return items.isEmpty ? "The compiler returned no diagnostics." : items.map(\.detail).joined(separator: "\n")
    case let .controllerCompletion(state, dispatch): return state + " · " + dispatch
    case .inkObservation(let state, _): return state
    }
  }

  private func snapshotDisposition(_ entry: CorpusSnapshotEntry) -> String {
    switch entry.disposition {
    case .included(let split): return "Snapshot split " + split.rawValue
    case .inspection(let reason): return reason
    case .excluded(let reason): return reason
    }
  }

  private func saveSnapshot(_ digest: ExchangeDigest) {
    let panel = NSSavePanel()
    panel.title = "Export private corpus snapshot"
    panel.nameFieldStringValue = "Private Stroke Corpus"
    panel.message = "Choose a new folder. An interrupted export may leave a visible partial copy at that location."
    guard panel.runModal() == .OK, let location = panel.url else { return }
    Task { await model.exportSnapshot(digest, to: location) }
  }

  private func chooseSnapshot() {
    let panel = NSOpenPanel()
    panel.title = "Verify private corpus snapshot"
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK, let location = panel.url else { return }
    Task { await model.verify(at: location) }
  }
}
