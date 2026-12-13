import SwiftUI
import PortraitLibrary
import PortraitCore
import DrawingLibrary

package struct PortraitAuthoringSidebar: View {
  @Bindable var model: PortraitAuthoringModel
  package var photoSelected: (PhotoRef) -> Void = { _ in }
  private let retainedDrawing: DrawingRef?
  private let retainedPhoto: PhotoRef?
  private let retainedName: (DrawingRef) -> String?
  private let retainedSelectionValidated: Bool
  private let retainedSelected: ((PhotoRef, DrawingLibraryEntry) -> Void)?
  package init(model: PortraitAuthoringModel, photoSelected: @escaping (PhotoRef) -> Void = { _ in },
    retainedDrawing: DrawingRef? = nil, retainedPhoto: PhotoRef? = nil,
    retainedName: @escaping (DrawingRef) -> String? = { _ in nil }, retainedSelectionValidated: Bool = false,
    retainedSelected: ((PhotoRef, DrawingLibraryEntry) -> Void)? = nil) {
    self.model = model; self.photoSelected = photoSelected
    self.retainedDrawing = retainedDrawing; self.retainedPhoto = retainedPhoto; self.retainedSelected = retainedSelected
    self.retainedName = retainedName; self.retainedSelectionValidated = retainedSelectionValidated
  }
  @AppStorage("portraitNavigator.thumbnailSize") private var storedThumbnailSize = 96.0
  private var thumbnailSize: CGFloat { CGFloat(min(160, max(48, storedThumbnailSize.isFinite ? storedThumbnailSize : 96))) }
  @State private var drawingCounts: [PhotoRef: Int] = [:]
  @State private var countFailure: String?
  @State private var countLoadEpoch: UInt64 = 0
  @State private var expansion = FlowExplorationExpansion()
  @State private var groupByDate = false
  @State private var hierarchical = false
  @State private var renaming: RenameTarget?
  @State private var photos: [DrawingLibraryPhotoEntry] = []
  @State private var photoCursor: DrawingLibraryPhotoCursor?
  @State private var photoFailure: String?
  @State private var loadingPhotos = false
  @State private var initialPhotosLoaded = false
  @State private var photoLoadEpoch: UInt64 = 0
  @State private var tree = FlowExplorationTree(photos: [], document: nil, groupByDate: false)

  private struct Topology: Equatable {
    let sources: [FlowPortfolioSource]
    let rounds: [FlowPortfolioRound]
    let drawings: [FlowPortfolioCandidate]
    let populations: [PopulationSummary]
    let memberCounts: [UUID: Int]
    let hierarchical: Bool
    let groupByDate: Bool
  }
  private var topology: Topology {
    .init(sources: model.document?.sources ?? [], rounds: hierarchical ? model.document?.rounds ?? [] : [],
      drawings: model.document?.candidates ?? [], populations: model.population.rounds,
      memberCounts: model.population.memberCounts, hierarchical: hierarchical, groupByDate: groupByDate)
  }
  private var photoReferences: Set<PhotoRef> {
    var refs = Set(model.document?.sources.compactMap(\.photo) ?? [])
    refs.formUnion(model.population.rounds.map(\.photo))
    if let retainedPhoto { refs.insert(retainedPhoto) }
    return refs
  }
  private struct CountKey: Equatable {
    let photos: Set<PhotoRef>
    let excluded: Set<DrawingRef>
    let counterpartReferences: Set<DrawingRef>
    let retentionRevision: UInt64
    let selectedDrawing: DrawingRef?
  }
  private func retainedExclusions(_ photo: PhotoRef) -> Set<DrawingRef> {
    let counterparts = model.presentationIndex?.latestRetainedDrawingsByPhoto[photo] ?? [:]
    return Set(counterparts.compactMap { id, reference in
      if retainedPhoto == photo, retainedDrawing == reference { return nil }
      return model.candidateUnavailableReasons[id] != nil
        || (model.candidate?.id == id && model.candidateLoadError != nil) ? nil : reference
    })
  }
  private var countKey: CountKey {
    let references = photoReferences.union(photos.map(\.reference))
    return .init(photos: references, excluded: references.reduce(into: Set<DrawingRef>()) {
      $0.formUnion(retainedExclusions($1))
    }, counterpartReferences: references.reduce(into: Set<DrawingRef>()) { result, photo in
      // An unavailable legacy candidate is deliberately not excluded above.
      // Its newly saved revision must still invalidate the retained total.
      result.formUnion(model.presentationIndex?.latestRetainedDrawingsByPhoto[photo]?.values.map { $0 } ?? [])
    }, retentionRevision: model.population.retentionRevision, selectedDrawing: retainedDrawing)
  }
  private var selectedNode: FlowExplorationTree.ID? {
    if retainedDrawing != nil { return retainedPhoto.map(FlowExplorationTree.ID.retained) }
    if model.stage == .explore {
      if let generation = model.population.sheet?.record.summary, generation.photo == model.currentPhotoRef {
        return .population(generation.id)
      }
      // Source adoption can restore an old Flow candidate. It is not the
      // active selection while framing this photo or reviewing a population.
      return model.currentPhotoRef.map { .photo($0) }
    }
    if hierarchical, model.stage == .history, let id = model.round?.id { return .round(id) }
    if let id = model.candidate?.id { return .drawing(id) }
    if hierarchical, let id = model.round?.id { return .round(id) }
    return model.currentPhotoRef.map { .photo($0) }
  }

  private var selectedPath: [FlowExplorationTree.ID]? {
    guard initialPhotosLoaded, let selectedNode else { return nil }
    return tree.path(to: selectedNode)
  }

  package func openPhoto(_ reference: PhotoRef) async {
    guard await model.selectPhoto(reference, preservingPreviousPhotoOnFailure: true) == nil,
      !Task.isCancelled, model.hasLoadedPhoto(reference) else { return }
    photoSelected(reference)
  }
  package func openPopulation(_ generation: PopulationSummary) async {
    // Keep the route and the source in sync even if the saved pool fails
    // verification. The new photo remains usable for a fresh population.
    guard !Task.isCancelled else { return }
    let switching = !model.hasLoadedPhoto(generation.photo)
    if switching {
      guard await model.selectPhoto(generation.photo, preservingPreviousPhotoOnFailure: true) == nil,
        !Task.isCancelled, model.hasLoadedPhoto(generation.photo) else { return }
      photoSelected(generation.photo)
    }
    guard await model.openPopulation(generation.id, photo: generation.photo), !Task.isCancelled,
      model.currentPhotoRef == generation.photo, model.population.selectedID == generation.id else { return }
    if !switching { photoSelected(generation.photo) }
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
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Photos & Drawings").font(.headline)
        Spacer(minLength: 4)
        Button {
          rebuildTree()
          expansion.expandAll(in: tree)
        } label: {
          Label("Expand all", systemImage: "chevron.down.2").labelStyle(.iconOnly)
        }.help("Expand all photos and visible branches")
          .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
          .accessibilityIdentifier("flowAuthoring.expandAll")
        Button { expansion.collapseAll(intent: model.navigationIntentRevision) } label: {
          Label("Collapse all", systemImage: "chevron.up.2").labelStyle(.iconOnly)
        }.help("Collapse all photos")
          .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
          .accessibilityIdentifier("flowAuthoring.collapseAll")
      }.buttonStyle(.borderless).padding(.horizontal, 14)
      HStack(spacing: 8) {
        Toggle("Hierarchy", systemImage: "list.bullet.indent", isOn: $hierarchical)
          .keyboardShortcut("h", modifiers: [.command, .option])
          .accessibilityIdentifier("flowAuthoring.hierarchy")
          .help("Show population ancestry, earlier Flow sets and saved revisions.")
        Toggle("Group by date", systemImage: "calendar", isOn: $groupByDate)
          .keyboardShortcut("g", modifiers: [.command, .option])
          .accessibilityIdentifier("flowAuthoring.groupByDate")
      }.toggleStyle(.button).controlSize(.small).padding(.horizontal, 12)
      HStack(spacing: 8) {
        Image(systemName: "photo").foregroundStyle(.secondary).accessibilityHidden(true)
        Slider(value: $storedThumbnailSize, in: 48...160, step: 8)
          .accessibilityLabel("Navigator thumbnail size")
          .accessibilityIdentifier("flowAuthoring.thumbnailSize")
          .help("Resize navigator thumbnails")
        Image(systemName: "photo.fill").foregroundStyle(.secondary).accessibilityHidden(true)
      }.controlSize(.small).padding(.horizontal, 14)
      Divider()
      if let countFailure {
        VStack(alignment: .leading, spacing: 4) {
          Text(countFailure).font(.caption).foregroundStyle(.orange)
          Button("Reload drawing counts") { Task { await loadDrawingCounts(countKey) } }
            .buttonStyle(.borderless)
        }.padding(.horizontal, 10)
      }
      if retainedDrawing != nil, let error = model.error {
        Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, 10)
      }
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
              Text("Import or capture a photo to get started.").font(.callout).foregroundStyle(.secondary).padding(10)
            }
          }.padding(10)
        }
        .accessibilityIdentifier("flowAuthoring.explorationTree")
        .onChange(of: topology, initial: true) { rebuildTree() }
        .onChange(of: selectedPath, initial: true) { _, path in
          guard let target = path?.last else { return }
          if case .population = target {
            // Generating or selecting a generation cannot open a closed Photo.
            guard tree.rows(expanded: expansion.expanded).contains(where: { $0.id == target }) else { return }
          } else {
            guard expansion.reveal(target, in: tree, automaticIntent: model.navigationIntentRevision) else { return }
          }
          let disclosure = expansion.collapseRevision
          Task {
            await Task.yield()
            guard path == selectedPath, disclosure == expansion.collapseRevision else { return }
            proxy.scrollTo(target, anchor: .center)
          }
        }
      }
    }.padding(.top, 10)
      .task(id: photoReferences) { await loadPhotos() }
      .task(id: countKey) { await loadDrawingCounts(countKey) }
      .onDisappear { model.invalidatePhotoAcquisition() }
      .sheet(item: $renaming) { target in
        FlowAuthoringNameEditor(name: target.name, changed: { name in
          model.queueDrawingName(target.id, title: name)
        }, flush: { await model.flushMetadataEdits() }, close: { renaming = nil })
      }
  }

  @ViewBuilder private func treeRow(_ row: FlowExplorationTree.Row) -> some View {
    if case .day(let day) = row.node.value {
      Text(day?.formatted(date: .abbreviated, time: .omitted) ?? "Date unknown")
        .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 8)
    } else if case .retained(let ref) = row.node.value, let library = model.drawingLibrary, let retainedSelected {
      let counterparts = model.presentationIndex?.latestRetainedDrawingsByPhoto[ref] ?? [:]
      FlowRetainedDrawingRows(library: library, photo: ref, selection: retainedPhoto == ref ? retainedDrawing : nil,
        selectionValidated: retainedSelectionValidated, revisions: Set(counterparts.values), excluded: retainedExclusions(ref),
        retentionRevision: model.population.retentionRevision, showsEmptyState: false,
        thumbnailSize: thumbnailSize, editedName: retainedName, selected: { retainedSelected(ref, $0) })
        .padding(.leading, indentation(row) + 24)
    } else {
      HStack(alignment: .center, spacing: 6) {
        if row.node.descendantDrawingCount > 0 {
          Button { expansion.toggle(row.node, intent: model.navigationIntentRevision) } label: {
            Text((expansion.expanded.contains(row.id) ? "−" : "+") + String(row.node.descendantDrawingCount))
              .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
              .foregroundStyle(Color.primary)
              .padding(.horizontal, 6).padding(.vertical, 4)
              .background(.quaternary, in: Capsule())
              .frame(minWidth: 36, minHeight: 38).contentShape(Rectangle())
          }.buttonStyle(.plain)
            .accessibilityLabel((expansion.expanded.contains(row.id) ? "Collapse " : "Expand ") + nodeTitle(row.node) + ", \(row.node.descendantDrawingCount) drawings")
            .accessibilityIdentifier("flowAuthoring.disclosure." + nodeKey(row.id))
        } else if case .drawing = row.node.value {
          Color.clear.frame(width: 8, height: 1).accessibilityHidden(true)
        } else { Color.clear.frame(width: 36, height: 1).accessibilityHidden(true) }
        nodeButton(row.node)
      }.padding(.leading, indentation(row))
    }
  }

  private func indentation(_ row: FlowExplorationTree.Row) -> CGFloat {
    // Deep refinements still need space for the thumbnail and name.
    CGFloat(min(row.depth, 7)) * 12
  }

  @ViewBuilder private func nodeButton(_ node: FlowExplorationTree.Node) -> some View {
    switch node.value {
    case .photo(let photo):
      Button {
        Task { await openPhoto(photo.reference) }
      } label: {
        Group {
          if let library = model.drawingLibrary {
            DrawingLibraryThumbnail(library: library, source: .photo(photo.reference), maximumDimension: 560)
          } else { Image(systemName: "photo").foregroundStyle(.secondary) }
        }.frame(width: thumbnailSize, height: thumbnailSize).contentShape(Rectangle())
          .clipShape(RoundedRectangle(cornerRadius: 8))
          .overlay {
            if (retainedPhoto ?? model.currentPhotoRef) == photo.reference {
              RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2)
            }
          }
      }.buttonStyle(.plain).disabled(!model.canNavigateExploration)
        .accessibilityLabel(photo.title)
        .help(photo.title + " • Select to frame a new portrait")
        .accessibilityIdentifier("flowAuthoring." + nodeKey(.photo(photo.reference)))
    case .population(let generation):
      Button {
        Task { await openPopulation(generation) }
      } label: {
        HStack(spacing: 10) {
          Image(systemName: generation.previous == nil ? "square.grid.2x2" : "arrow.triangle.branch")
            .foregroundStyle(Color.accentColor).frame(width: 20)
          VStack(alignment: .leading, spacing: 2) {
            Text(generation.title).lineLimit(2)
            if let count = model.population.memberCounts[generation.id] ?? generation.drawingCount {
              Text(count == 1 ? "1 drawing" : "\(count) drawings").font(.caption).foregroundStyle(.secondary)
            }
            Text(generation.createdAt.formatted(date: .abbreviated, time: .standard))
              .font(.caption).foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
        }.padding(7).contentShape(Rectangle())
          .background(selectedNode == node.id ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
      }.buttonStyle(.plain).disabled(!model.canNavigateExploration)
        .accessibilityIdentifier("flowAuthoring." + nodeKey(node.id))
        .help("Open this generation without recording a preference.")
    case .saved:
      Button {
        expansion.toggle(node, intent: model.navigationIntentRevision)
      } label: {
        Label("Saved drawings", systemImage: "folder")
          .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }.buttonStyle(.plain).help("Show saved revisions and drawings outside the Flow sets.")
    case .round(let round):
      Button {
        Task { await openRound(round) }
      } label: {
        HStack(spacing: 10) {
          FlowRoundThumbnail(model: model, round: round).frame(width: thumbnailSize, height: thumbnailSize)
          VStack(alignment: .leading, spacing: 3) {
            Text(model.roundName(round)).fontWeight(selectedNode == node.id ? .semibold : .regular)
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
        Task { await openDrawing(candidate) }
      } label: {
        let thumbnail = FlowCandidateThumbnail(model: model, candidate: candidate)
          .frame(width: thumbnailSize, height: thumbnailSize)
        let caption = VStack(alignment: .leading, spacing: 3) {
          Text(model.drawingName(candidate)).lineLimit(2)
          if model.candidateUnavailableReason(candidate) != nil { Text("Preview only").font(.caption).foregroundStyle(.secondary) }
          else if let edit = model.presentationIndex?.latestPrunes[candidate.id] {
            Text("\(edit.removedIndices.count) removed" + (edit.action == .completeTarget ? " · target" : "")).font(.caption).foregroundStyle(.secondary)
          }
        }
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 10) { thumbnail; caption.fixedSize(horizontal: true, vertical: false) }
          VStack(alignment: .leading, spacing: 5) { thumbnail; caption }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(5).contentShape(Rectangle())
          .background(selectedNode == node.id ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 5))
      }.buttonStyle(.plain).disabled(!model.canNavigateExploration || model.candidateUnavailableReason(candidate) != nil)
        .accessibilityIdentifier("flowAuthoring.drawing." + candidate.id.uuidString)
        .help(model.candidateUnavailableReason(candidate) ?? "Open this exact drawing without recording a preference.")
        .contextMenu { Button("Rename drawing…") { renaming = .init(id: candidate.id, name: model.drawingName(candidate)) } }
    case .day, .retained: EmptyView()
    }
  }
  private func nodeTitle(_ node: FlowExplorationTree.Node) -> String {
    switch node.value {
    case .photo(let photo): photo.title
    case .population(let generation): generation.title
    case .round(let round): model.roundName(round)
    case .drawing(let candidate): model.drawingName(candidate)
    case .day: "date"
    case .saved, .retained: "saved drawings"
    }
  }
  private func nodeKey(_ id: FlowExplorationTree.ID) -> String {
    switch id {
    case .photo(let ref): "photo." + ref.issuer.uuidString + "." + ref.revision.uuidString + "." + ref.digest.description
    case .population(let id): "population." + id.uuidString
    case .round(let id): "round." + id.uuidString
    case .drawing(let id): "drawing." + id.uuidString
    case .day: "date"
    case .saved(let ref), .retained(let ref): "saved." + ref.issuer.uuidString + "." + ref.revision.uuidString + "." + ref.digest.description
    }
  }
  private func rebuildTree() {
    tree = .init(photos: photos, document: model.document, groupByDate: groupByDate,
      hierarchical: hierarchical, includesRetainedDrawings: retainedSelected != nil, populations: model.population.rounds,
      populationMemberCounts: model.population.memberCounts, retainedDrawingCounts: drawingCounts)
    expansion.reconcile(in: tree)
  }
  private func loadDrawingCounts(_ key: CountKey) async {
    countLoadEpoch &+= 1; let epoch = countLoadEpoch
    do {
      guard let library = model.drawingLibrary else { return }
      let next = try await library.drawingCountsByPhoto(Array(key.photos), excluding: key.excluded)
      guard !Task.isCancelled, epoch == countLoadEpoch, key == countKey else { return }
      drawingCounts = next; countFailure = nil; rebuildTree()
    } catch is CancellationError { }
    catch {
      if !Task.isCancelled, epoch == countLoadEpoch { countFailure = "Drawing counts unavailable: " + error.localizedDescription }
    }
  }
  private func loadPhotos(more: Bool = false) async {
    photoLoadEpoch &+= 1; let epoch = photoLoadEpoch
    loadingPhotos = true; photoFailure = nil
    defer {
      if epoch == photoLoadEpoch {
        loadingPhotos = false
        if !Task.isCancelled { initialPhotosLoaded = true }
      }
    }
    do {
      guard let library = model.drawingLibrary else { return }
      let page = try await library.photos(after: more ? photoCursor : nil)
      let references = more ? [] : Array(photoReferences.subtracting(page.entries.map(\.reference)))
      var known: [DrawingLibraryPhotoEntry] = []
      for start in stride(from: 0, to: references.count, by: 200) {
        try Task.checkCancellation()
        known += try await library.photoEntries(Array(references[start..<min(start + 200, references.count)]))
      }
      guard !Task.isCancelled, epoch == photoLoadEpoch else { return }
      let merged = (more ? photos : []) + page.entries + known
      photos = Array(Dictionary(merged.map { ($0.reference, $0) }, uniquingKeysWith: { _, latest in latest }).values)
      photoCursor = page.next; rebuildTree()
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
  let changed: (String) -> Void
  let flush: () async -> Void
  let close: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      TextField("Drawing name", text: $name).onChange(of: name) { _, value in changed(value) }
      HStack { Spacer(); Button("Done") { Task { await flush(); close() } }.keyboardShortcut(.defaultAction) }
    }.padding(20).frame(width: 400).onDisappear { Task { await flush() } }
  }
}
