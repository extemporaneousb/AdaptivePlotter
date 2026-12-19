import PortraitArtists
import SwiftUI

struct PopulationArtistGuideButton: View {
  let model: PortraitAuthoringModel
  @State private var presented = false

  var body: some View {
    Button("Artists", systemImage: "paintbrush") {
      model.population.pause()
      model.population.guidePresented = true
      presented = true
    }
    .help("Choose a mark source and a study that uses it.")
    .accessibilityIdentifier("population.artists")
    .onDisappear { if presented { model.population.guidePresented = false } }
    .sheet(isPresented: $presented, onDismiss: { model.population.guidePresented = false }) {
      PopulationArtistGuide(model: model)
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
  @State private var artist: PopulationArtist = .flow

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Drawing artists").font(.title2.bold())
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      Text("Choose a source of strokes, then choose a study to combine it with other sources.")
        .foregroundStyle(.secondary)
      HStack(alignment: .top, spacing: 18) {
        List(PopulationArtist.catalog, id: \.self, selection: Binding<PopulationArtist?>(
          get: { artist }, set: { if let selection = $0 { artist = selection } })) { item in
          Text(item.title).padding(.vertical, 3)
            .accessibilityIdentifier("population.artist.\(item.id)")
        }
        .listStyle(.inset).frame(width: 190)
        VStack(alignment: .leading, spacing: 10) {
          Text(artist.title).font(.title3.bold())
          Text(artist.method).fixedSize(horizontal: false, vertical: true)
          Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
            GridRow { Text("Role").foregroundStyle(.secondary); Text(artist.roleDescription) }
            GridRow { Text("Input").foregroundStyle(.secondary); Text(artist.input.rawValue) }
            GridRow { Text("Runtime").foregroundStyle(.secondary); Text(artist.requirements) }
          }.font(.callout)
          Divider()
          Text("Set up a study").font(.headline)
          ScrollView {
            VStack(alignment: .leading, spacing: 5) {
              ForEach(artist.studies, id: \.self) { study in
                Button {
                  if model.setUpStudy(study, using: artist) { dismiss() }
                } label: {
                  HStack {
                    Text(study.title)
                    if study.paired { Text("Face required").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    if study == model.population.study { Text("Current").font(.caption).foregroundStyle(.secondary) }
                    Image(systemName: "chevron.right").font(.caption)
                  }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .help(study.setupDescription)
                .accessibilityIdentifier("population.artist.study.\(study.rawValue)")
              }
            }.padding(2)
          }.id(artist)
          Text("Choose a crop, then click Draw.")
            .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(20).frame(width: 660, height: 550)
    .accessibilityIdentifier("population.artistGuide")
  }
}
