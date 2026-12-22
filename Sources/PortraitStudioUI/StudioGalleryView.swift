import DrawingLibrary
import PortraitArtists
import PortraitCore
import PortraitLibrary
import SwiftUI

extension StudioDrawingTools {
  @ViewBuilder package func galleryStatus(inGallery: Bool, open: @escaping (UUID) -> Void) -> some View {
    let gallery = authoring.gallery
    if let review = gallery.review, !(inGallery && gallery.showing(route.photo)) {
      HStack {
        if gallery.running { ProgressView().controlSize(.small) }
        Text(gallery.running ? "Artists are drawing…" : "Artist gallery")
        Text("\(review.cards.filter { $0.draft != nil }.count) of \(review.cards.count) ready")
          .foregroundStyle(.secondary)
        Spacer()
        if gallery.running { Button("Cancel") { gallery.cancel() } }
        Button("Return to gallery") { open(review.id) }.accessibilityIdentifier("studio.gallery.return")
      }.padding(10)
      Divider()
    }
  }
}

struct StudioGalleryView: View {
  let model: PortraitAuthoringModel
  @Bindable var gallery: StudioGallery
  let tools: StudioDrawingTools?
  let open: (PhotoRef, DrawingRef) -> Void
  @State private var preview = StudioCropPreview()
  @State private var replacement: [StudioFixedArtist]?
  @State private var first: UUID?
  @State private var enlarged: StudioGallery.Card?
  @State private var comparison: Match?
  @State private var historyVisible = false
  @State private var history: [StudioBallot] = []
  @State private var saved: [DrawingLibraryEntry] = []
  @State private var selectedSaved: DrawingRef?
  @State private var failure: String?

  private struct Reload: Equatable {
    let photo: PhotoRef?
    let revision: UInt64
  }

  private struct Match: Identifiable {
    let id = UUID()
    let source: StudioComparisonSession.Source
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Explore Artists").font(.title2.bold())
        if gallery.showing(model.currentPhotoRef) {
          Button("Edit crop") { gallery.editCrop() }.accessibilityIdentifier("studio.gallery.crop")
        }
        Spacer()
        if model.currentPhotoRef != nil {
          Button("History") { historyVisible = true }
            .popover(isPresented: $historyVisible) { historyList }
          tools
        }
      }
      if let failure { Text(failure).foregroundStyle(.red).textSelection(.enabled) }
      if gallery.showing(model.currentPhotoRef), let review = gallery.review {
        results(review)
      } else if model.loadedPhoto != nil {
        HStack(spacing: 16) {
          StudioCropView(model: model, options: $gallery.options, preview: preview)
          Divider()
          controls.frame(width: 270)
        }
      } else {
        ContentUnavailableView("Choose a photo", systemImage: "photo",
          description: Text("Select a photo from the library or add one to start drawing."))
      }
    }
    .task(id: Reload(photo: model.currentPhotoRef, revision: gallery.retentionRevision)) { await refresh() }
    .onChange(of: gallery.review?.id) { first = nil }
    .confirmationDialog("Replace the current gallery?", isPresented: Binding(
      get: { replacement != nil }, set: { if !$0 { replacement = nil } }), presenting: replacement) { artists in
      Button("Replace", role: .destructive) { gallery.draw(artists, model: model, replacing: true) }
    } message: { _ in Text("Unsaved drafts will be discarded. Saved drawings and choices stay in the library.") }
    .sheet(item: $comparison, onDismiss: { Task { await refresh() } }) { match in
      if let library = model.drawingLibrary {
        StudioComparisonView(library: library, source: match.source, close: { comparison = nil },
          retained: { gallery.retentionRevision &+= 1 }).frame(width: 940, height: 550)
      }
    }
    .sheet(item: $enlarged) { card in
      VStack {
        HStack {
          Text(card.artist.title).font(.headline)
          Spacer()
          Button("Close") { enlarged = nil }.keyboardShortcut(.cancelAction)
        }
        StudioArtworkCanvas(artwork: card.draft?.artifacts)
        Text(card.draft?.artifacts.estimate.details ?? "").font(.caption).foregroundStyle(.secondary)
      }.padding().frame(width: 740, height: 620)
    }
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Height")
        TextField("Height", text: $gallery.heightText).labelsHidden().frame(width: 105)
          .accessibilityIdentifier("studio.gallery.height")
        Text("mm")
      }
      Text(gallery.height == nil ? "Enter a height above 0 and up to 100,000 mm." :
        "Width follows the crop. \(model.strokeStyle.nominalLineWidth.formatted()) mm pen.")
        .font(.caption).foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 10) {
        Button("Draw All") { draw(StudioArtists.drawAll) }
          .buttonStyle(.borderedProminent).accessibilityIdentifier("studio.gallery.drawAll")
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(StudioArtists.drawAll) { artist in action(artist) }
            if !StudioArtists.individualOnly.isEmpty {
              Divider()
              Text("Run individually").font(.caption).foregroundStyle(.secondary)
              ForEach(StudioArtists.individualOnly) { artist in action(artist) }
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .disabled(gallery.running || model.isBusy || model.needsRecovery || gallery.height == nil || !preview.isReady(for: model))
    }
  }

  private func action(_ artist: StudioFixedArtist) -> some View {
    Button { draw([artist]) } label: {
      Label(artist.title, systemImage: artist.symbol).frame(maxWidth: .infinity, alignment: .leading)
    }.help(artist.help).accessibilityIdentifier(artist.descriptor.accessibilityID)
  }

  private func draw(_ artists: [StudioFixedArtist]) {
    if gallery.review?.hasUnsaved == true { replacement = artists }
    else { gallery.draw(artists, model: model) }
  }

  private func results(_ review: StudioGallery.Review) -> some View {
    VStack(alignment: .leading) {
      HStack {
        if let prepared = review.prepared {
          PortraitAuthoringImage(data: prepared.png, identity: prepared.frozen.reference.digest.description, maximumDimension: 320)
            .frame(width: 66, height: 60).accessibilityLabel("Prepared crop")
        }
        if gallery.running { ProgressView().controlSize(.small) }
        Text("\(review.cards.compactMap(\.draft).count) of \(review.cards.count) ready · \(review.height.formatted()) mm high")
        Spacer()
        if first != nil { Button("Cancel comparison") { first = nil } }
      }.foregroundStyle(.secondary)
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 16)], spacing: 16) {
          ForEach(review.cards) { card in
            VStack(alignment: .leading, spacing: 8) {
              HStack {
                Text(card.artist.title).font(.headline)
                Spacer()
                if let draft = card.draft { Text("≈ " + draft.artifacts.estimate.durationText).foregroundStyle(.secondary) }
              }
              if let draft = card.draft {
                Button { enlarged = card } label: {
                  StudioArtworkCanvas(artwork: draft.artifacts).frame(height: 254).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Enlarge \(card.artist.title)")
                HStack {
                  if let ref = card.saved {
                    Button("View saved") { open(review.photo, ref) }
                      .accessibilityIdentifier("studio.gallery.view." + card.artist.id)
                  } else {
                    Button("Save") { Task { await gallery.save(card.id, model: model) } }
                      .disabled(model.isBusy || model.needsRecovery)
                      .accessibilityIdentifier("studio.gallery.save." + card.artist.id)
                  }
                  Spacer()
                  if let other = review.cards.first(where: { $0.id == first }), let otherDraft = other.draft {
                    Button(card.id == first ? "Selected" : "Compare here") {
                      switch (other.saved, card.saved) {
                      case let (.some(a), .some(b)): comparison = Match(source: .drawings([a, b]))
                      case let (.some(a), nil): comparison = Match(source: .mixed(saved: a, draft: draft))
                      case let (nil, .some(b)): comparison = Match(source: .mixed(saved: b, draft: otherDraft))
                      case (nil, nil): comparison = Match(source: .drafts([otherDraft, draft]))
                      }
                      first = nil
                    }.disabled(card.id == first)
                  } else {
                    Button("Compare") { first = card.id }.disabled(review.cards.compactMap(\.draft).count < 2)
                    if !saved.isEmpty {
                      Menu {
                        ForEach(saved) { entry in
                          Button(label(entry)) {
                            if let ref = card.saved {
                              comparison = Match(source: .drawings([ref, entry.reference]))
                            } else { comparison = Match(source: .mixed(saved: entry.reference, draft: draft)) }
                          }.disabled(entry.reference == card.saved)
                        }
                      } label: { Image(systemName: "rectangle.on.rectangle") }
                        .fixedSize().help("Compare with a saved drawing of this photo")
                    }
                  }
                }
              } else {
                Text(card.failure ?? "Waiting for drawing…").textSelection(.enabled)
                  .frame(maxWidth: .infinity, minHeight: 282).foregroundStyle(.secondary)
              }
            }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
          }
        }.padding(.trailing, 8)
      }
    }
  }

  private func label(_ entry: DrawingLibraryEntry) -> String {
    "\(entry.title ?? "Drawing") · \(entry.strokeCount) strokes · \(entry.reference.revision.uuidString.prefix(6))"
  }

  private var historyList: some View {
    VStack(alignment: .leading) {
      Text("Choices for this photo").font(.headline)
      if saved.count >= 2 {
        Picker("Saved drawing", selection: $selectedSaved) {
          Text("Choose a drawing").tag(DrawingRef?.none)
          ForEach(saved) { entry in Text(label(entry)).tag(Optional(entry.reference)) }
        }
        if let selectedSaved {
          Menu("Compare with…") {
            ForEach(saved) { entry in
              Button(label(entry)) {
                historyVisible = false
                comparison = Match(source: .drawings([selectedSaved, entry.reference]))
              }.disabled(entry.reference == selectedSaved)
            }
          }
          Text("Choose the same crop, scale and pen. Studio verifies both records before showing the pair.")
            .font(.caption).foregroundStyle(.secondary)
        }
        Divider()
      }
      if history.isEmpty { Text("Compare two drawings to record a choice.") }
      else {
        List(history) { entry in
          VStack(alignment: .leading) {
            Text(entry.summary)
            Text(entry.date.formatted() + " · Crop " + String(describing: entry.crop).prefix(10))
              .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
    }.padding().frame(width: 360, height: 290)
  }

  private func refresh() async {
    history = []
    saved = []
    selectedSaved = nil
    failure = nil
    guard let photo = model.currentPhotoRef, let library = model.drawingLibrary else { return }
    do {
      let decisions = try await StudioDecisionStore(library: library).history(for: photo)
      var entries = [DrawingLibraryEntry]()
      var cursor: DrawingLibraryCursor?
      repeat {
        try Task.checkCancellation()
        let page = try await library.drawings(in: .photo(photo), limit: 100, after: cursor)
        entries.append(contentsOf: page.entries)
        cursor = page.next
      } while cursor != nil
      guard !Task.isCancelled, model.currentPhotoRef == photo else { return }
      history = decisions.ballots
      saved = entries
    } catch {
      guard !Task.isCancelled, model.currentPhotoRef == photo else { return }
      failure = error.localizedDescription
    }
  }
}
