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
  @AppStorage("portraitNavigator.thumbnailSize") private var storedThumbnailSize = 112.0
  private var thumbnailSize: CGFloat { CGFloat(min(160, max(48, storedThumbnailSize.isFinite ? storedThumbnailSize : 112))) }
  @State private var drawingCounts: [PhotoRef: Int] = [:]
  @State private var countFailure: String?
  @State private var countLoadEpoch: UInt64 = 0
  @State private var expansion = StudioPhotoExpansion()
  @State private var scrollTarget: StudioPhotoTree.ID?
  @AppStorage("portraitNavigator.groupByDate") private var groupByDate = true
  @State private var photos: [DrawingLibraryPhotoEntry] = []
  @State private var photoCursor: DrawingLibraryPhotoCursor?
  @State private var photoFailure: String?
  @State private var loadingPhotos = false
  @State private var initialPhotosLoaded = false
  @State private var photoLoadEpoch: UInt64 = 0
  @State private var loadedCatalogRevision: UInt64?
  @State private var tree = StudioPhotoTree(photos: [], groupByDate: true)

  private struct PhotoLoadKey: Equatable {
    let library: ObjectIdentifier?
    let references: Set<PhotoRef>
    let catalogRevision: UInt64
  }
  private var photoLoadKey: PhotoLoadKey {
    .init(library: model.drawingLibrary.map(ObjectIdentifier.init),
      references: Set([model.currentPhotoRef, retainedPhoto].compactMap { $0 }),
      catalogRevision: model.photoCatalogRevision)
  }
  private struct CountKey: Equatable {
    let library: ObjectIdentifier?
    let photos: Set<PhotoRef>
    let retentionRevision: UInt64
    let selectedDrawing: DrawingRef?
  }
  private var countKey: CountKey {
    .init(library: photoLoadKey.library, photos: Set(photos.map(\.reference)),
      retentionRevision: model.population.retentionRevision, selectedDrawing: retainedDrawing)
  }
  private var selectedPath: [StudioPhotoTree.ID]? {
    guard initialPhotosLoaded else { return nil }
    if retainedDrawing != nil { return retainedPhoto.flatMap { tree.path(to: .retained($0)) } }
    return model.currentPhotoRef.flatMap { tree.path(to: .photo($0)) }
  }

  package func openPhoto(_ reference: PhotoRef) async {
    guard await model.selectPhoto(reference, preservingPreviousPhotoOnFailure: true) == nil,
      !Task.isCancelled, model.hasLoadedPhoto(reference) else { return }
    photoSelected(reference)
  }

  package var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("Photos & Drawings").font(.headline)
        Spacer(minLength: 4)
        Button {
          rebuildTree()
          expansion.expandAll(in: tree)
        } label: {
          Label("Expand all", systemImage: "chevron.down.2").labelStyle(.iconOnly)
        }.help("Expand all loaded dates and photos")
          .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
          .accessibilityIdentifier("studioNavigator.expandAll")
        Button { expansion.collapseAll(intent: model.navigationIntentRevision) } label: {
          Label("Collapse all", systemImage: "chevron.up.2").labelStyle(.iconOnly)
        }.help("Collapse all dates and photos")
          .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
          .accessibilityIdentifier("studioNavigator.collapseAll")
      }.buttonStyle(.borderless).padding(.horizontal, 10)
      HStack(spacing: 6) {
        Toggle("Group by date", isOn: $groupByDate)
          .controlSize(.regular).fixedSize()
          .keyboardShortcut("g", modifiers: [.command, .option])
          .accessibilityIdentifier("studioNavigator.groupByDate")
        Spacer(minLength: 0)
        Image(systemName: "photo").foregroundStyle(.secondary).accessibilityHidden(true)
        Slider(value: $storedThumbnailSize, in: 48...160)
          .accessibilityLabel("Navigator thumbnail size")
          .accessibilityIdentifier("studioNavigator.thumbnailSize")
          .help("Resize navigator thumbnails")
      }.controlSize(.small).padding(.horizontal, 10)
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
      GeometryReader { viewport in
        // Keep room for a caption and the saved-drawing disclosure at narrow widths.
        let size = min(thumbnailSize, max(48, viewport.size.width - 120))
        ScrollView {
          // Measure every loaded row. A lazy stack estimates photo heights
          // from the much shorter dates, missing distant selection targets.
          VStack(alignment: .leading, spacing: 3) {
            ForEach(tree.rows(expanded: expansion.expanded)) { node in
              treeRow(node, size: size).id(node.id)
            }
            if photoCursor != nil {
              Button("More Photos") { Task { await loadPhotos(more: true) } }.disabled(loadingPhotos)
            }
            if loadingPhotos { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
            if let photoFailure {
              Text(photoFailure).font(.caption).foregroundStyle(.orange)
              Button("Reload photos") { initialPhotosLoaded = false; Task { await loadPhotos() } }
            }
            if tree.roots.isEmpty, !loadingPhotos, photoFailure == nil {
              Text("Import or capture a photo to get started.").font(.callout).foregroundStyle(.secondary).padding(10)
            }
          }.scrollTargetLayout()
            .padding(.horizontal, 6).padding(.vertical, 3)
        }
        .scrollPosition(id: $scrollTarget, anchor: .center)
        .accessibilityIdentifier("studioNavigator.explorationTree")
      }
        .onChange(of: groupByDate) { rebuildTree() }
        .onChange(of: selectedPath, initial: true) { _, path in
          guard let target = path?.last,
            expansion.reveal(target, in: tree, automaticIntent: model.navigationIntentRevision) else { return }
          scrollTarget = target
        }
    }.padding(.top, 10)
      .task(id: photoLoadKey) { await loadPhotos() }
      .task(id: countKey) { await loadDrawingCounts(countKey) }
      .onDisappear { model.invalidatePhotoAcquisition() }
  }

  @ViewBuilder private func treeRow(_ node: StudioPhotoTree.Node, size: CGFloat) -> some View {
    switch node.value {
    case .day(let day):
      let label = day?.formatted(date: .abbreviated, time: .omitted) ?? "Date unknown"
      let count = node.children.count
      Button { expansion.toggle(node, intent: model.navigationIntentRevision) } label: {
        HStack(spacing: 6) {
          chevron(node)
          Text(label).fontWeight(.semibold)
          Spacer(minLength: 4)
          Text(count == 1 ? "1 photo" : "\(count) photos").font(.caption).foregroundStyle(.secondary)
        }.padding(.horizontal, 5).frame(minHeight: 28).contentShape(Rectangle())
      }.buttonStyle(.plain)
        .accessibilityValue(expansion.expanded.contains(node.id) ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("studioNavigator.day." + (day.map { String(Int($0.timeIntervalSince1970)) } ?? "unknown"))
    case .photo(let photo):
      photoRow(photo, node: node, size: size)
    case .retained(let ref):
      if let library = model.drawingLibrary, let retainedSelected {
        StudioSavedDrawingRows(library: library, photo: ref, selection: retainedPhoto == ref ? retainedDrawing : nil,
          selectionValidated: retainedSelectionValidated, retentionRevision: model.population.retentionRevision,
          thumbnailSize: size, editedName: retainedName, selected: { retainedSelected(ref, $0) })
          .padding(.leading, 16)
      }
    }
  }

  private func chevron(_ node: StudioPhotoTree.Node) -> some View {
    Image(systemName: expansion.expanded.contains(node.id) ? "chevron.down" : "chevron.right")
      .font(.caption.weight(.semibold)).frame(width: 12).foregroundStyle(.secondary)
      .accessibilityHidden(true)
  }

  private func photoRow(_ photo: StudioPhotoTree.Photo, node: StudioPhotoTree.Node,
    size: CGFloat) -> some View {
    let ref = photo.reference
    let key = "photo." + ref.issuer.uuidString + "." + ref.revision.uuidString + "." + ref.digest.description
    let active = retainedDrawing == nil ? model.currentPhotoRef : retainedPhoto
    let selected = active == ref && (retainedDrawing == nil || !expansion.expanded.contains(node.id))
    let background = selected ? Color.accentColor.opacity(0.14) : Color.clear
    return HStack(spacing: 4) {
      Button { Task { await openPhoto(ref) } } label: {
        photoLabel(photo, selected: selected, size: size)
      }.buttonStyle(.plain).disabled(!model.canNavigatePhotos)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(photo.title + " • Select to frame a new portrait")
        .accessibilityIdentifier("studioNavigator." + key)
      if node.drawingCount > 0 {
        drawingDisclosure(node, title: photo.title, key: key)
      }
    }.padding(3).background(background, in: RoundedRectangle(cornerRadius: 7))
  }

  private func photoLabel(_ photo: StudioPhotoTree.Photo, selected: Bool, size: CGFloat) -> some View {
    let dateStyle: Date.FormatStyle.DateStyle = groupByDate ? .omitted : .abbreviated
    return HStack(spacing: 8) {
      // Reserve the final footprint before pixels arrive so a decoded row
      // above the selection cannot push that selection out of the viewport.
      Group {
        if let library = model.drawingLibrary {
          SidebarPhotoThumbnail(library: library, photo: photo.reference)
        } else { Image(systemName: "photo").foregroundStyle(.secondary) }
      }.frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: 5))
      VStack(alignment: .leading, spacing: 3) {
        Text(photo.title).lineLimit(2).fontWeight(selected ? .semibold : .regular)
        if let date = photo.date {
          Text(date.formatted(date: dateStyle, time: .shortened))
            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.contentShape(Rectangle())
  }

  private func drawingDisclosure(_ node: StudioPhotoTree.Node, title: String, key: String) -> some View {
    let count = node.drawingCount == 1 ? "1 saved drawing" : "\(node.drawingCount) saved drawings"
    let action = expansion.expanded.contains(node.id) ? "Collapse" : "Expand"
    let help = action + " " + count
    return Button { expansion.toggle(node, intent: model.navigationIntentRevision) } label: {
      VStack(spacing: 1) {
        HStack(spacing: 3) {
          Text("\(node.drawingCount)").font(.callout.monospacedDigit())
          chevron(node)
        }
        Text("saved").font(.caption2).foregroundStyle(.secondary)
      }.frame(minWidth: 34, minHeight: 36).contentShape(Rectangle())
    }.buttonStyle(.plain).help(help)
      .accessibilityLabel(help + " for " + title)
      .accessibilityIdentifier("studioNavigator.disclosure." + key)
  }

  private func rebuildTree() {
    tree = .init(photos: photos, groupByDate: groupByDate,
      retainedDrawingCounts: drawingCounts)
    expansion.reconcile(in: tree)
  }
  private func loadDrawingCounts(_ key: CountKey) async {
    countLoadEpoch &+= 1; let epoch = countLoadEpoch
    do {
      guard let library = model.drawingLibrary, retainedSelected != nil else { return }
      let next = try await library.drawingCountsByPhoto(Array(key.photos))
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
      let key = photoLoadKey
      if !more, initialPhotosLoaded, key.catalogRevision == loadedCatalogRevision, !photos.isEmpty,
        key.references.isSubset(of: Set(photos.map(\.reference))) {
        let refreshed = try await library.photoEntries(Array(key.references))
        guard !Task.isCancelled, epoch == photoLoadEpoch, key == photoLoadKey else { return }
        photos = photos.filter { !key.references.contains($0.reference) } + refreshed
        rebuildTree()
        return
      }
      let page: (entries: [DrawingLibraryPhotoEntry], next: DrawingLibraryPhotoCursor?)
      if more {
        let additional = try await library.photos(after: photoCursor)
        page = (photos + additional.entries, additional.next)
      } else {
        page = try await StudioPhotoTree.firstPage(in: library, including: key.references)
      }
      guard !Task.isCancelled, epoch == photoLoadEpoch, key == photoLoadKey else { return }
      photos = Array(Dictionary(page.entries.map { ($0.reference, $0) }, uniquingKeysWith: { _, latest in latest }).values)
      loadedCatalogRevision = key.catalogRevision
      photoCursor = page.next; rebuildTree()
    } catch DrawingLibraryError.staleSelection {
      if more, !Task.isCancelled, epoch == photoLoadEpoch { initialPhotosLoaded = false; await loadPhotos() }
      else if epoch == photoLoadEpoch { photoFailure = "The photo library changed. Reload photos." }
    } catch is CancellationError { }
    catch { if epoch == photoLoadEpoch { photoFailure = error.localizedDescription } }
  }
}

/// Measure the row without decoding an original until it approaches the viewport.
private struct SidebarPhotoThumbnail: View {
  let library: DrawingLibrary
  let photo: PhotoRef
  @State private var nearViewport = false

  var body: some View {
    Color.clear.overlay {
      if nearViewport {
        DrawingLibraryThumbnail(library: library, source: .photo(photo), maximumDimension: 560)
      }
    }
    .onGeometryChange(for: Bool.self) { proxy in
      guard let viewport = proxy.bounds(of: .scrollView(axis: .vertical)) else { return false }
      let frame = CGRect(origin: .zero, size: proxy.size)
      return viewport.insetBy(dx: 0, dy: -frame.height).intersects(frame)
    } action: { nearViewport = $0 }
  }
}
