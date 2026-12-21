import PortraitArtists
import SwiftUI

struct PopulationArtistGuideButton: View {
  let model: PortraitAuthoringModel
  let crop: PopulationCropPreview
  let choose: (UUID) -> Void
  @State private var presented = false

  var body: some View {
    Button("Explore Artists", systemImage: "paintbrush") {
      model.population.pause()
      model.population.guidePresented = true
      presented = true
    }
    .help("Compare drawings by one artist on this crop.")
    .accessibilityIdentifier("population.artists")
    .onDisappear { if presented { model.population.guidePresented = false } }
    .onChange(of: model.population.revealSwiftSketch, initial: true) { _, id in
      guard let id, model.currentSwiftSketch?.id == id else { return }
      model.population.revealSwiftSketch = nil
      model.population.guidePresented = true
      presented = true
    }
    .sheet(isPresented: $presented, onDismiss: { model.population.guidePresented = false }) {
      PopulationArtistGuide(model: model, crop: crop, choose: choose,
        artist: model.currentSwiftSketch == nil ? .flow : .swiftSketch)
    }
  }
}

extension PortraitAuthoringModel {
  /// Changing the study returns to setup. It must never relabel a stored search,
  /// cast a vote, run an external model or generate without an explicit action.
  @discardableResult
  func setUpStudy(_ study: PopulationStudy, using artist: PopulationMarkSource) -> Bool {
    guard acceptsChanges, !isBusy, !needsRecovery, currentPhotoRef != nil,
      StudioArtists.studies.contains(study),
      PopulationMarkSource.catalog.first(where: { $0.id == artist.id })?.studies.contains(study) == true else { return false }
    newPopulation()
    population.study = study
    population.customStudy = study == .audition ? nil : study
    return true
  }
}

struct PopulationArtistGuide: View {
  @Environment(\.dismiss) private var dismiss
  let model: PortraitAuthoringModel
  let crop: PopulationCropPreview
  let choose: (UUID) -> Void
  @State var artist: PopulationMarkSource = .flow
  @State private var localPreview: PopulationSheet?
  @State private var selection: UUID?
  @State private var issue: String?
  @State private var committing = false

  private var preview: PopulationSheet? {
    artist == .swiftSketch ? model.currentSwiftSketch?.sheet : localPreview
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Explore Artists").font(.title2.bold())
        Spacer()
        Menu("Other studies") {
          ForEach(artist.studies, id: \.self) { study in
            Button(study.title) {
              if model.setUpStudy(study, using: artist) { dismiss() }
            }
            .help(study.setupDescription)
            .accessibilityIdentifier("population.artist.study.\(study.rawValue)")
          }
        }.fixedSize()
        Button(model.population.swiftSketch == nil ? "Cancel" : "Close") { dismiss() }.keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("population.artist.cancel")
      }
      Divider()
      HStack(alignment: .top, spacing: 16) {
        List(PopulationMarkSource.catalog, id: \.self, selection: Binding<PopulationMarkSource?>(
          get: { artist }, set: { if let next = $0, next != artist {
            artist = next
            localPreview = nil
            selection = nil
            issue = nil
          } })) { item in
          Text(item.title).padding(.vertical, 4).tag(item)
            .accessibilityIdentifier("population.artist.\(item.id)")
        }.listStyle(.inset).frame(width: 178)
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text(artist.title).font(.title3.bold())
            Spacer()
            Text(artist.usesFlowSupport ? "With Flow structure" : artist.roleDescription)
              .font(.callout).foregroundStyle(.secondary)
          }
          Text(artist.method).fixedSize(horizontal: false, vertical: true)
          if let preview { Text(preview.referenceLabel).font(.caption).foregroundStyle(.secondary) }
          Group {
            if let preview, preview.record.search.selectedArtist == artist {
              examples(preview)
            } else if artist == .swiftSketch {
              swiftSketchControls
            } else if let issue {
              Text(issue).foregroundStyle(.secondary)
            } else {
              ProgressView("Drawing with \(artist.title)…")
            }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
          Divider()
          HStack {
            if artist == .lostEdges {
              Button("Set up comparison with Flow") {
                if model.setUpStudy(.omission, using: artist) { dismiss() }
              }
              .help("Draw one matched pair, then choose Review tools and Compare A/B.")
              .accessibilityIdentifier("population.artist.omission")
            } else {
              Text("Choose a drawing, then use More like this to refine it.")
                .foregroundStyle(.secondary)
            }
            Spacer()
            if committing { ProgressView().controlSize(.small) }
            Button("Use drawing", action: useSelection)
              .disabled(selection == nil).accessibilityIdentifier("population.artist.use")
          }
        }
      }
    }
    .padding(20).frame(width: 900, height: 620)
    .disabled(committing)
    .interactiveDismissDisabled(committing)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("population.artistGuide")
    .task(id: artist) { [requested = artist] in
      guard requested != .swiftSketch else { return }
      do {
        let result = try await model.previewArtist(requested)
        if !Task.isCancelled, requested == artist { localPreview = result }
      } catch {
        if !Task.isCancelled, requested == artist { issue = error.localizedDescription }
      }
    }
  }

  @ViewBuilder private var swiftSketchControls: some View {
    VStack(spacing: 12) {
      if let run = model.currentSwiftSketch {
        if case .failure(let error) = run.result {
          Text(error.localizedDescription).foregroundStyle(.secondary)
          Button("Retry SwiftSketch") {
            model.population.discardSwiftSketch()
            model.startSwiftSketch()
          }.accessibilityIdentifier("population.swiftSketch.retry")
        } else {
          ProgressView("SwiftSketch is drawing…")
          Text("You can switch artists or close this panel. SwiftSketch will keep drawing.")
            .foregroundStyle(.secondary)
          Button("Cancel SwiftSketch") { model.population.discardSwiftSketch() }
            .accessibilityIdentifier("population.swiftSketch.stop")
        }
      } else if model.population.swiftSketch != nil {
        Text("SwiftSketch has a request for another crop. Close this panel to return to it or discard it.")
          .foregroundStyle(.secondary)
      } else if model.population.swiftSketchTask != nil {
        ProgressView("Stopping SwiftSketch…")
      } else {
        Button("Run local SwiftSketch") { model.startSwiftSketch() }
          .help(artist.requirements).accessibilityIdentifier("population.swiftSketch.run")
      }
    }
  }

  private func examples(_ sheet: PopulationSheet) -> some View {
    GeometryReader { bounds in
      let height = max(140, (bounds.size.height - 16) / 2)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
        if case .ready(let frame) = crop.phase(for: .init(model)) {
          VStack(spacing: 6) {
            Image(nsImage: frame.thumbnail(sheet.record.summary.options))
              .resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
              .clipShape(RoundedRectangle(cornerRadius: 8))
            Text("Source crop").font(.callout).foregroundStyle(.secondary)
          }.frame(height: height)
        }
        ForEach(Array(sheet.record.search.members.enumerated()), id: \.element.id) { i, member in
          let picked = selection == member.id
          Button { selection = member.id } label: {
            VStack(spacing: 6) {
              StudioArtworkCanvas(artwork: sheet.artwork(for: member))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                  RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(picked ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: picked ? 3 : 1)
                }
              HStack {
                Text(member.name).fontWeight(.medium)
                Spacer()
                Text("\(member.lines.count) strokes").foregroundStyle(.secondary)
              }.font(.callout)
            }.frame(height: height).contentShape(Rectangle())
          }.buttonStyle(.plain)
            .accessibilityIdentifier("population.artist.example.\(i)")
            .accessibilityAddTraits(picked ? .isSelected : [])
        }
      }
    }
  }

  private func useSelection() {
    guard !committing, let preview, let selection else { return }
    committing = true
    Task {
      if await model.useArtist(preview, selection: selection) {
        choose(selection)
      }
      committing = false
      dismiss()
    }
  }
}

extension StudioDrawingTools {
  /// Available from every destination, including when the guide has gone away.
  @ViewBuilder package func swiftSketchStatus(show: @escaping (UUID) -> Void) -> some View {
    if let run = authoring.population.swiftSketch {
      HStack(spacing: 12) {
        switch run.result {
        case nil:
          ProgressView().controlSize(.small)
          Text("SwiftSketch is drawing…")
        case .success:
          Label("SwiftSketch drawings ready", systemImage: "pencil.and.outline")
        case .failure:
          Label("SwiftSketch needs attention", systemImage: "exclamationmark.circle")
        }
        if let title = run.title { Text(title).lineLimit(1).foregroundStyle(.secondary) }
        Spacer()
        Button("Show") { show(run.id) }
          .help("Return to the original crop in Explore Artists.")
          .disabled(model.isBusy || authoring.isBusy || model.isAuthoringStroke || model.editor != nil)
          .accessibilityIdentifier("population.swiftSketch.show")
        Button(run.result == nil ? "Cancel" : "Discard") { authoring.population.discardSwiftSketch() }
          .accessibilityIdentifier("population.swiftSketch.discard")
      }
      .padding(.horizontal, 20).padding(.vertical, 8).background(.bar)
      Divider()
    }
  }
}
