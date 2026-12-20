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
    .sheet(isPresented: $presented, onDismiss: { model.population.guidePresented = false }) {
      PopulationArtistGuide(model: model, crop: crop, choose: choose)
    }
  }
}

extension PortraitAuthoringModel {
  /// Changing the study returns to setup. It must never relabel a stored search,
  /// cast a vote, run an external model or generate without an explicit action.
  @discardableResult
  func setUpStudy(_ study: PopulationStudy, using artist: PopulationArtist) -> Bool {
    guard acceptsChanges, !isBusy, !needsRecovery, currentPhotoRef != nil,
      StudioArtists.studies.contains(study),
      PopulationArtist.catalog.first(where: { $0.id == artist.id })?.studies.contains(study) == true else { return false }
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
  @State private var artist: PopulationArtist = .flow
  @State private var preview: PopulationSheet?
  @State private var selection: UUID?
  @State private var issue: String?
  @State private var loadModel = false
  @State private var committing = false

  private var requested: PopulationArtist? {
    artist == .swiftSketch && !loadModel ? nil : artist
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
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
          .accessibilityIdentifier("population.artist.cancel")
      }
      Divider()
      HStack(alignment: .top, spacing: 16) {
        List(PopulationArtist.catalog, id: \.self, selection: Binding<PopulationArtist?>(
          get: { artist }, set: { if let next = $0, next != artist {
            artist = next
            loadModel = false
            preview = nil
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
          Group {
            if let preview, preview.record.search.selectedArtist == artist {
              examples(preview)
            } else if requested == nil {
              Button("Run local SwiftSketch") { loadModel = true }
                .help(artist.requirements)
            } else if let issue {
              Text(issue).foregroundStyle(.secondary)
            } else {
              ProgressView("Drawing with \(artist.title)…")
            }
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
          Divider()
          HStack {
            Text("Choose a drawing, then use More like this to refine it.")
              .foregroundStyle(.secondary)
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
    .task(id: requested) {
      guard let requested else { return }
      do {
        let result = try await model.previewArtist(requested)
        if !Task.isCancelled, requested == artist { preview = result }
      } catch {
        if !Task.isCancelled, requested == artist { issue = error.localizedDescription }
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
              StudioPopulationCanvas(geometry: sheet.geometry(for: member), field: sheet.field)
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
