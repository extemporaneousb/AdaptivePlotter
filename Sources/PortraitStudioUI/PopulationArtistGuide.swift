import PortraitArtists
import SwiftUI

struct PopulationArtistGuideButton: View {
  let study: PopulationStudy
  var visibilityChanged: (Bool) -> Void = { _ in }
  @State private var presented = false

  var body: some View {
    Button("Artists", systemImage: "book") { visibilityChanged(true); presented = true }
      .help("See how the artists draw and which studies use them.")
      .accessibilityIdentifier("population.artists")
      .onDisappear { if presented { visibilityChanged(false) } }
      .sheet(isPresented: $presented, onDismiss: { visibilityChanged(false) }) { PopulationArtistGuide(study: study) }
  }
}

struct PopulationArtistGuide: View {
  @Environment(\.dismiss) private var dismiss
  let study: PopulationStudy
  @State private var allArtists = false

  private var artists: [PopulationArtist] {
    PopulationArtist.catalog.filter { allArtists || $0.studies.contains(study) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Artist guide").font(.title2.bold())
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      Picker("Scope", selection: $allArtists) {
        Text(study.title).tag(false)
        Text("All artists").tag(true)
      }.labelsHidden().pickerStyle(.segmented)
      if !allArtists {
        Text(study.setupDescription).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          ForEach(artists) { artist in
            Divider()
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                Text(artist.title).font(.headline)
                Spacer()
                Text(artist.input.rawValue).foregroundStyle(.secondary)
              }
              Text(artist.method).fixedSize(horizontal: false, vertical: true)
              Text("\(artist.availability)  ·  \(artist.requirements)")
                .font(.callout).foregroundStyle(.secondary)
            }.textSelection(.enabled)
          }
        }
      }.id(allArtists)
    }
    .padding(22).frame(width: 520, height: 540)
    .accessibilityIdentifier("population.artistGuide")
  }
}
