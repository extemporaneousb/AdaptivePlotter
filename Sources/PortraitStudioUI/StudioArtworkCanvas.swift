import DrawingLibrary
import PlotterModel
import PortraitCore
import SwiftUI

/// The same raster supplies the resizable card, retained PNG and A/B review.
/// Render mounted cards only. A reused view must never show its prior member.
struct StudioArtworkCanvas: View {
  private let program: DrawingProgram?

  init(artwork: ArtistArtwork?) { program = artwork?.program }
  init(reference drawing: Drawing) { program = drawing.capabilities.supported.contains(.preview) ? drawing.program : nil }

  @State private var rendered: (hash: Digest, image: CGImage?)?

  var body: some View {
    ZStack {
      Color.white
      if let program, rendered?.hash != program.contentHash {
        ProgressView().controlSize(.small)
      } else if program != nil, let image = rendered?.image {
        Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
      } else {
        Label("Preview unavailable", systemImage: "exclamationmark.triangle")
          .font(.caption).foregroundStyle(.black)
      }
    }
    .task(id: program?.contentHash) {
      guard let program else { return }
      let image = await Task.detached(priority: .userInitiated) {
        try? PortraitDrawingPreview.referenceImage(program)
      }.value
      guard !Task.isCancelled else { return }
      rendered = (program.contentHash, image)
    }
  }
}

struct StudioArtworkPreview: View {
  let drawing: Drawing
  let recipe: CorpusPreviewRecipe

  var body: some View {
    if recipe.renderer == PortraitDrawingPreview.comparisonRenderer {
      StudioArtworkCanvas(reference: drawing)
    } else {
      PortraitPlaneProgramPreview(preview: .reference(drawing.program,
        physicalHeightMM: recipe.physicalHeightMM, appearance: recipe.appearance))
    }
  }
}
