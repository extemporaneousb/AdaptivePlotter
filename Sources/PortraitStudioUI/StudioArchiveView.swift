import AppKit
import DrawingLibrary
import Foundation
import PortraitCore
import PortraitLibrary
import SwiftUI

/// Created only by the File command. Closing the sheet releases the page,
/// selected closure and its preview. Ordinary photo navigation owns none of it.
package struct StudioArchiveView: View {
  private let reader: StudioFlowArchive
  private let model: PortraitAuthoringModel
  private let openDrawing: (DrawingRef, PhotoRef?) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var archive: UUID?
  @State private var page: StudioFlowArchive.Page?
  @State private var selected: UUID?
  @State private var inspected: StudioFlowArchive.Selection?
  @State private var preview: NSImage?
  @State private var issue: String?
  @State private var loading = false
  @State private var recovering = false

  package init(library: DrawingLibrary, model: PortraitAuthoringModel,
    openDrawing: @escaping (DrawingRef, PhotoRef?) -> Void) {
    reader = StudioFlowArchive(library: library)
    self.model = model
    self.openDrawing = openDrawing
  }

  package var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Flow archive").font(.title2.bold())
      if let archive {
        Text("Archive " + archive.uuidString).font(.caption.monospaced()).textSelection(.enabled)
      }
      HStack(spacing: 16) {
        VStack {
          List(page?.entries ?? [], selection: $selected) { candidate in
            VStack(alignment: .leading) {
              Text(candidate.title ?? "Drawing \(candidate.slot + 1)").lineLimit(1)
              Text(candidate.createdAt.formatted()).font(.caption).foregroundStyle(.secondary)
            }.tag(candidate.id)
          }
          HStack {
            Button("First page") { Task { await load(nil) } }
            Button("Next page") { if let next = page?.next { Task { await load(next) } } }
              .disabled(page?.next == nil)
          }
        }.frame(width: 240).disabled(loading || recovering)
        VStack(spacing: 8) {
          if let preview, inspected?.candidate.id == selected {
            Image(nsImage: preview).resizable().scaledToFit().background(.white)
          } else if loading || (selected != nil && inspected?.canRecover != false && issue == nil) {
            ProgressView()
          } else if inspected == nil && issue == nil {
            Text("Select a drawing to verify its original and latest edits.")
          }
          if let inspected, inspected.candidate.id == selected {
            Text(inspected.source.title).font(.headline)
            Text("\(inspected.candidate.strokeCount) original strokes · \(inspected.removedIndices.count) removed")
            if !inspected.canRecover {
              Text("No visible strokes remain. This edit can be inspected only.")
            }
          }
          if let issue { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      HStack {
        Text("Recovery keeps the archive unchanged.").foregroundStyle(.secondary)
        Spacer()
        Button("Close") { dismiss() }.disabled(recovering).keyboardShortcut(.cancelAction)
        Button(inspected?.saved == nil ? "Recover Drawing" : "Open saved Drawing") {
          guard let inspected, inspected.candidate.id == selected, preview != nil, !recovering else { return }
          recovering = true
          Task {
            defer { recovering = false }
            if let ref = await model.recoverDrawing(inspected, with: reader) {
              if case .present = inspected.drawing.input { openDrawing(ref, inspected.photo) }
              else { openDrawing(ref, nil) }
              dismiss()
            } else {
              issue = model.error ?? "The selection changed. Reopen this archive."
            }
          }
        }.keyboardShortcut(.defaultAction)
          .disabled(preview == nil || inspected?.canRecover != true || inspected?.candidate.id != selected ||
            recovering || loading || model.isBusy || model.needsRecovery || !model.acceptsChanges)
      }
    }
    .padding(20).frame(width: 780, height: 550)
    .interactiveDismissDisabled(recovering)
    .task { await load(nil) }
    .task(id: selected) {
      inspected = nil
      preview = nil
      guard let selected, let archive else { return }
      issue = nil
      do {
        let verified = try await reader.inspect(archive: archive, candidate: selected)
        try Task.checkCancellation()
        guard self.selected == selected else { return }
        inspected = verified
        guard verified.canRecover else { return }
        let work = Task.detached(priority: .userInitiated) {
          try Task.checkCancellation()
          return try ArtistArtwork(drawing: verified.drawing,
            removed: Set(verified.removedIndices)).referencePNG()
        }
        let bytes = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
        guard self.selected == selected else { return }
        guard let image = NSImage(data: bytes) else { throw DrawingLibraryError.invalidIdentity }
        preview = image
      } catch {
        if !Task.isCancelled, self.selected == selected { issue = error.localizedDescription }
      }
    }
  }

  private func load(_ cursor: DrawingLibraryRecordCursor?) async {
    guard !loading else { return }
    loading = true
    selected = nil
    inspected = nil
    preview = nil
    issue = nil
    defer { loading = false }
    do {
      guard let id = try await reader.archiveID() else {
        issue = "This Library contains no Flow session."
        return
      }
      let next = try await reader.candidates(in: id, after: cursor)
      try Task.checkCancellation()
      page = next
      archive = id
      if next.entries.isEmpty { issue = "No drawings on this page." }
    } catch {
      page = nil
      issue = error.localizedDescription
    }
  }
}

extension PortraitAuthoringModel {
  func recoverDrawing(_ selection: StudioFlowArchive.Selection, with reader: StudioFlowArchive) async -> DrawingRef? {
    guard acceptsChanges, !needsRecovery, !isBusy, selection.canRecover else { return nil }
    population.stopClock()
    var saved: DrawingRef?
    await perform("Recovering archived drawing…") {
      saved = try await reader.recover(selection)
      self.population.retentionRevision &+= 1
    }
    return acceptsChanges ? saved : nil
  }
}
