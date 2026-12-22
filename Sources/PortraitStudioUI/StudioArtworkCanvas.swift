import DrawingLibrary
import PlotterModel
import PortraitCore
import SwiftUI

/// Only checked Stroke geometry can supply the image. An async result is
/// visible only for the exact program, placement assumptions and pen.
struct StudioArtworkCanvas: View {
  enum Source: Sendable {
    case admitted(ArtistArtwork)
    case drawing(Drawing, DrawingTarget?)
    case record(DrawingProgram, CorpusPreviewRecipe?, DrawingTarget?, Data)

    enum Key: Equatable {
      case admitted(Digest, Double, Double)
      case drawing(Digest, DrawingUnits, DrawingTarget?, Bool)
      case record(Digest, CorpusPreviewRecipe?, DrawingTarget?, Data)
    }

    var key: Key {
      switch self {
      case .admitted(let artwork):
        let policy = artwork.estimate.policy
        return .admitted(artwork.program.contentHash, policy.heightMM, policy.penWidthMM)
      case .drawing(let drawing, let target):
        return .drawing(drawing.programDigest, drawing.units, target, drawing.capabilities.supportsArtworkReview)
      case .record(let program, let recipe, let target, let bytes):
        return .record(program.contentHash, recipe, target, bytes)
      }
    }

    func resolve() throws -> ArtistArtwork {
      switch self {
      case .admitted(let artwork): return artwork
      case .drawing(let drawing, let target): return try ArtistArtwork(drawing: drawing, target: target)
      case .record(let program, let recipe, let target, let bytes):
        let artwork = try recipe?.artwork(program, target: target) ?? ArtistArtwork(program, target: target)
        guard try artwork.referencePNG() == bytes else {
          throw DrawingExchangeError.digestMismatch("Recorded preview and current Stroke artwork differ.")
        }
        return artwork
      }
    }
  }

  private let source: Source?
  init(artwork: ArtistArtwork?) { source = artwork.map(Source.admitted) }
  init(drawing: Drawing, target: DrawingTarget? = nil) { source = .drawing(drawing, target) }
  init(record program: DrawingProgram?, recipe: CorpusPreviewRecipe?, target: DrawingTarget?, pixels: Data) {
    source = program.map { .record($0, recipe, target, pixels) }
  }

  @State private var rendered: (key: Source.Key, result: Result<CGImage, Error>)?

  var body: some View {
    let key = source?.key
    ZStack {
      Color.white
      if let rendered, rendered.key == key {
        switch rendered.result {
        case .success(let image):
          Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
        case .failure(let error):
          Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
            .font(.caption).foregroundStyle(.black).padding()
        }
      } else if source == nil {
        Text("No verified artwork to display.").font(.caption).foregroundStyle(.black)
      } else {
        ProgressView().controlSize(.small)
      }
    }
    .task(id: key) {
      rendered = nil
      guard let source, let key else { return }
      let work = Task.detached(priority: .userInitiated) { try source.resolve().referenceImage() }
      let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
      guard !Task.isCancelled else { return }
      rendered = (key, result)
    }
  }
}
