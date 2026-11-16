import SwiftUI
import PortraitLibrary
import PortraitCore
import DrawingLibrary

package struct FlowAuthoringSidebar: View {
  @Bindable var model: FlowAuthoringModel
  package var photoSelected: (PhotoRef) -> Void = { _ in }
  package init(model: FlowAuthoringModel, photoSelected: @escaping (PhotoRef) -> Void = { _ in }) {
    self.model = model; self.photoSelected = photoSelected
  }
  @State private var expansion = FlowExplorationExpansion()
  @State private var groupByDate = false
  @State private var renaming: RenameTarget?
  @State private var photos: [DrawingLibraryPhotoEntry] = []
  @State private var photoCursor: DrawingLibraryPhotoCursor?
  @State private var photoFailure: String?
  @State private var loadingPhotos = false
  @State private var photoLoadEpoch: UInt64 = 0

  private var tree: FlowExplorationTree { .init(photos: photos, document: model.document, groupByDate: groupByDate) }
  private struct Selection: Equatable { let photo: PhotoRef?; let round: UUID?; let drawing: UUID? }
  private var selection: Selection { .init(photo: model.currentPhotoRef, round: model.round?.id, drawing: model.candidate?.id) }
  private var selectedNode: FlowExplorationTree.ID? {
    if let id = model.candidate?.id { return .drawing(id) }
    if let id = model.round?.id { return .round(id) }
    return model.currentPhotoRef.map { .photo($0) }
  }

  package func openPhoto(_ reference: PhotoRef) async {
    if await model.selectPhoto(reference, preservingPreviousPhotoOnFailure: true) == nil, model.currentPhotoRef == reference { photoSelected(reference) }
  }
  package func openRound(_ round: FlowPortfolioRound) async {
    let intent = model.generationIntentRevision &+ 1
    let presentation = model.photoPresentationRevision &+ 1
    let reference = model.presentationIndex?.sources[round.sourceID]?.photo
    await model.selectRound(round.id)
    guard !Task.isCancelled, model.photoPresentationRevision == presentation,
      model.generationIntentRevision == intent, model.round?.id == round.id, model.error == nil,
      let reference, model.currentPhotoRef == reference else { return }
    photoSelected(reference)
  }
  package func openDrawing(_ candidate: FlowPortfolioCandidate) async {
    let intent = model.generationIntentRevision &+ 1
    let presentation = model.photoPresentationRevision &+ 1
    let reference = model.presentationIndex?.sources[candidate.sourceID]?.photo
    await model.browseCandidate(candidate.id, prune: true)
    guard !Task.isCancelled, model.photoPresentationRevision == presentation,
      model.generationIntentRevision == intent, model.candidate?.id == candidate.id,
      model.error == nil, model.candidateLoadError == nil, model.program != nil,
      let reference, model.currentPhotoRef == reference else { return }
    photoSelected(reference)
  }

  package var body: some View {
    let tree = tree
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Photos & Branches").font(.headline)
        Spacer(minLength: 4)
        Button("Collapse all") { expansion.collapseAll(intent: model.navigationIntentRevision) }
          .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
          .accessibilityIdentifier("flowAuthoring.collapseAll")
          .help("Collapse every exploration to its photo. This does not change your selection.")
      }.padding(.horizontal, 10)
      Toggle("Group by date", isOn: $groupByDate).toggleStyle(.checkbox).padding(.horizontal, 10)
        .keyboardShortcut("g", modifiers: [.command, .option])
        .accessibilityIdentifier("flowAuthoring.groupByDate")
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(tree.rows(expanded: expansion.expanded)) { row in
              treeRow(row).id(row.id)
            }
            if photoCursor != nil {
              Button("More Photos") { Task { await loadPhotos(more: true) } }.disabled(loadingPhotos)
            }
            if loadingPhotos { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
            if let photoFailure {
              Text(photoFailure).font(.caption).foregroundStyle(.orange)
              Button("Reload photos") { Task { await loadPhotos() } }
            }
            if tree.roots.isEmpty, !loadingPhotos, photoFailure == nil {
              Text("Import or capture a photo to start its exploration tree.").font(.callout).foregroundStyle(.secondary).padding(10)
            }
          }.padding(10)
        }
        .accessibilityIdentifier("flowAuthoring.explorationTree")
        .onChange(of: selection, initial: true) { _, _ in
          guard expansion.reveal(selectedNode, in: tree, automaticIntent: model.navigationIntentRevision) else { return }
          let target = selectedNode
          Task { @MainActor in
            await Task.yield()
            guard target == selectedNode, let target else { return }
            proxy.scrollTo(target, anchor: .center)
          }
        }
        .onChange(of: loadingPhotos) { _, loading in
          guard !loading, let target = selectedNode,
            tree.rows(expanded: expansion.expanded).contains(where: { $0.id == target }) else { return }
          Task { @MainActor in
            await Task.yield()
            guard target == selectedNode,
              self.tree.rows(expanded: expansion.expanded).contains(where: { $0.id == target }) else { return }
            proxy.scrollTo(target, anchor: .center)
          }
        }
      }
    }.padding(.top, 10)
      .task(id: model.document?.sources.map(\.id)) { await loadPhotos() }
      .onDisappear { model.invalidatePhotoAcquisition() }
      .sheet(item: $renaming) { target in
        FlowAuthoringNameEditor(name: target.name, title: "Drawing name", changed: { name in
          model.queueName(target.id, photo: false, title: name)
        }, flush: { await model.flushMetadataEdits() }, close: { renaming = nil })
      }
  }

  @ViewBuilder private func treeRow(_ row: FlowExplorationTree.Row) -> some View {
    if case .day(let day) = row.node.value {
      Text(day?.formatted(date: .abbreviated, time: .omitted) ?? "Date unknown")
        .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 8)
    } else {
      HStack(alignment: .center, spacing: 6) {
        if !row.node.children.isEmpty {
          Button { expansion.toggle(row.id) } label: {
            Image(systemName: expansion.expanded.contains(row.id) ? "chevron.down" : "chevron.right")
              .frame(width: 18, height: 32).contentShape(Rectangle())
          }.buttonStyle(.plain)
            .accessibilityLabel((expansion.expanded.contains(row.id) ? "Collapse " : "Expand ") + nodeTitle(row.node))
            .accessibilityIdentifier("flowAuthoring.disclosure." + nodeKey(row.id))
        } else { Color.clear.frame(width: 18).accessibilityHidden(true) }
        nodeButton(row.node)
      }.padding(.leading, CGFloat(row.depth) * 8)
    }
  }

  @ViewBuilder private func nodeButton(_ node: FlowExplorationTree.Node) -> some View {
    switch node.value {
    case .photo(let photo):
      Button {
        let disclosure = expansion.collapseRevision
        Task {
        await openPhoto(photo.reference)
        if model.currentPhotoRef == photo.reference { expansion.reveal(.photo(photo.reference), in: tree, afterCollapseRevision: disclosure) }
        }
      } label: {
        HStack(spacing: 10) {
          if let library = model.drawingLibrary {
            DrawingLibraryThumbnail(library: library, source: .photo(photo.reference)).frame(width: 88, height: 96)
          }
          VStack(alignment: .leading, spacing: 4) {
            Text(photo.title).font(.headline).lineLimit(2)
            if !groupByDate { Text(photo.date?.formatted(date: .abbreviated, time: .omitted) ?? "Date unknown").font(.caption).foregroundStyle(.secondary) }
          }
          Spacer(minLength: 0)
        }.padding(5).contentShape(Rectangle())
          .background(model.currentPhotoRef == photo.reference ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 5))
      }.buttonStyle(.plain).disabled(!model.canNavigateExploration)
        .accessibilityIdentifier("flowAuthoring." + nodeKey(.photo(photo.reference)))
        .help("Open this exact Photo. " + (photo.date?.formatted(date: .abbreviated, time: .shortened) ?? "Date unknown"))
    case .round(let round):
      Button {
        let disclosure = expansion.collapseRevision
        Task { await openRound(round); if model.round?.id == round.id { expansion.reveal(.round(round.id), in: tree, afterCollapseRevision: disclosure) } }
      } label: {
        HStack(spacing: 10) {
          FlowRoundThumbnail(model: model, round: round).frame(width: 76, height: 76)
          VStack(alignment: .leading, spacing: 3) {
            Text(model.roundName(round)).fontWeight(model.round?.id == round.id ? .semibold : .regular)
            Text("\(round.candidateIDs.count) drawings" + (round.status == .generating ? " · generating" : ""))
              .font(.caption).foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
        }.padding(5).contentShape(Rectangle())
      }.buttonStyle(.plain).disabled(!model.canNavigateExploration)
        .accessibilityIdentifier("flowAuthoring.round." + round.id.uuidString)
        .help("Open this exploration set without recording a preference.")
    case .drawing(let candidate):
      Button {
        let disclosure = expansion.collapseRevision
        Task { await openDrawing(candidate); if model.candidate?.id == candidate.id { expansion.reveal(.drawing(candidate.id), in: tree, afterCollapseRevision: disclosure) } }
      } label: {
        HStack(spacing: 10) {
          FlowCandidateThumbnail(model: model, candidate: candidate).frame(width: 72, height: 76)
          VStack(alignment: .leading, spacing: 3) {
            Text(model.drawingName(candidate)).lineLimit(2)
            if model.candidateUnavailableReason(candidate) != nil { Text("Preview only").font(.caption).foregroundStyle(.secondary) }
            else if let edit = model.presentationIndex?.latestPrunes[candidate.id] {
              Text("\(edit.removedIndices.count) removed" + (edit.action == .completeTarget ? " · target" : "")).font(.caption).foregroundStyle(.secondary)
            } else { Text("Generated").font(.caption).foregroundStyle(.secondary) }
          }
          Spacer(minLength: 0)
        }.padding(5).contentShape(Rectangle())
          .background(model.candidate?.id == candidate.id ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 5))
      }.buttonStyle(.plain).disabled(!model.canNavigateExploration || model.candidateUnavailableReason(candidate) != nil)
        .accessibilityIdentifier("flowAuthoring.drawing." + candidate.id.uuidString)
        .help(model.candidateUnavailableReason(candidate) ?? "Open this exact drawing without recording a preference.")
        .contextMenu { Button("Rename drawing…") { renaming = .init(id: candidate.id, name: model.drawingName(candidate)) } }
    case .day: EmptyView()
    }
  }
  private func nodeTitle(_ node: FlowExplorationTree.Node) -> String {
    switch node.value {
    case .photo(let photo): photo.title
    case .round(let round): model.roundName(round)
    case .drawing(let candidate): model.drawingName(candidate)
    case .day: "date"
    }
  }
  private func nodeKey(_ id: FlowExplorationTree.ID) -> String {
    switch id {
    case .photo(let ref): "photo." + ref.issuer.uuidString + "." + ref.revision.uuidString + "." + ref.digest.description
    case .round(let id): "round." + id.uuidString
    case .drawing(let id): "drawing." + id.uuidString
    case .day: "date"
    }
  }
  private func loadPhotos(more: Bool = false) async {
    photoLoadEpoch &+= 1; let epoch = photoLoadEpoch
    loadingPhotos = true; photoFailure = nil
    defer { if epoch == photoLoadEpoch { loadingPhotos = false } }
    do {
      guard let library = model.drawingLibrary else { return }
      let page = try await library.photos(after: more ? photoCursor : nil)
      let references = Array(Set(model.document?.sources.compactMap(\.photo) ?? []))
      var known: [DrawingLibraryPhotoEntry] = []
      for start in stride(from: 0, to: references.count, by: 200) {
        try Task.checkCancellation()
        known += try await library.photoEntries(Array(references[start..<min(start + 200, references.count)]))
      }
      guard !Task.isCancelled, epoch == photoLoadEpoch else { return }
      let merged = (more ? photos : []) + page.entries + known
      photos = Array(Dictionary(merged.map { ($0.reference, $0) }, uniquingKeysWith: { _, latest in latest }).values)
      photoCursor = page.next
    } catch DrawingLibraryError.staleSelection {
      if more, !Task.isCancelled, epoch == photoLoadEpoch { await loadPhotos() }
      else if epoch == photoLoadEpoch { photoFailure = "The photo library changed. Reload photos." }
    } catch is CancellationError { }
    catch { if epoch == photoLoadEpoch { photoFailure = error.localizedDescription } }
  }
  private struct RenameTarget: Identifiable { let id: UUID; let name: String }
}

private struct FlowAuthoringNameEditor: View {
  @State var name: String
  let title: String
  let changed: (String) -> Void
  let flush: () async -> Void
  let close: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title).font(.headline)
      TextField(title, text: $name).onChange(of: name) { _, value in changed(value) }
      Text("Names are saved automatically. Original images and drawing identities stay unchanged.").font(.caption).foregroundStyle(.secondary)
      HStack { Spacer(); Button("Done") { Task { await flush(); close() } }.keyboardShortcut(.defaultAction) }
    }.padding(20).frame(width: 400).onDisappear { Task { await flush() } }
  }
}
