import DrawingLibrary
import PortraitCore
import SwiftUI

struct StudioSavedDrawingRows: View {
  let library: DrawingLibrary
  let photo: PhotoRef
  let selection: DrawingRef?
  let selectionValidated: Bool
  let retentionRevision: UInt64
  let thumbnailSize: CGFloat
  let editedName: (DrawingRef) -> String?
  let selected: (DrawingLibraryEntry) -> Void
  @State private var entries: [DrawingLibraryEntry] = []
  @State private var cursor: DrawingLibraryCursor?
  @State private var failure: String?
  @State private var loading = false
  @State private var requestRevision: UInt64 = 0
  private struct LoadKey: Equatable {
    let photo: PhotoRef
    let retentionRevision: UInt64
  }

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 3) {
      if selectionValidated, let selection, !entries.contains(where: { $0.reference == selection }) {
        drawingRow(selection, title: nil)
          .accessibilityAddTraits(.isSelected)
      }
      ForEach(entries) { entry in
        Button { selected(entry) } label: { drawingRow(entry.reference, title: entry.title) }
          .buttonStyle(.plain)
          .accessibilityAddTraits(entry.reference == selection ? .isSelected : [])
          .accessibilityIdentifier("studioNavigator.retainedDrawing." + entry.reference.revision.uuidString)
      }
      if let failure {
        Text(failure).font(.caption).foregroundStyle(.orange)
        Button("Reload drawings") { Task { await load() } }.disabled(loading)
      } else if cursor != nil {
        Button("More drawings") { Task { await load(more: true) } }.disabled(loading)
      }
      if loading { ProgressView().controlSize(.small) }
    }.task(id: LoadKey(photo: photo, retentionRevision: retentionRevision)) { await load() }
      .onChange(of: selection) {
        if let selection, !entries.contains(where: { $0.reference == selection }) { Task { await load() } }
      }
  }

  private func drawingRow(_ reference: DrawingRef, title: String?) -> some View {
    let name = editedName(reference) ?? title ?? ""
    return HStack(spacing: 8) {
      DrawingLibraryThumbnail(library: library, source: .drawing(reference)).frame(width: thumbnailSize, height: thumbnailSize)
      Text(name.isEmpty ? "Saved drawing" : name).lineLimit(2)
      Spacer(minLength: 0)
    }.padding(3).contentShape(Rectangle())
      .background(selection == reference ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 5))
  }

  private func load(more: Bool = false) async {
    requestRevision &+= 1
    let request = requestRevision
    loading = true; failure = nil
    defer { if request == requestRevision { loading = false } }
    do {
      var append = more
      let page: DrawingLibraryPage
      do { page = try await library.drawings(in: .photo(photo), after: more ? cursor : nil) }
      catch DrawingLibraryError.staleSelection where more {
        append = false
        page = try await library.drawings(in: .photo(photo))
      }
      guard !Task.isCancelled, request == requestRevision else { return }
      entries = append ? entries + page.entries : page.entries
      cursor = page.next
    } catch { if !Task.isCancelled, request == requestRevision { failure = error.localizedDescription } }
  }
}
