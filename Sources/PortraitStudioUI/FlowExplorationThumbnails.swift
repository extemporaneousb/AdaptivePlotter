import SwiftUI
import PortraitLibrary

/// Thumbnail keys include the exact latest edit mask. Expanding a tree only
/// reads previews; it never regenerates, retains, or votes for a drawing.
struct FlowCandidateThumbnail: View {
  let model: PortraitAuthoringModel
  let candidate: FlowPortfolioCandidate
  @State private var data: Data?
  @State private var loadedKey: String?
  var body: some View {
    let key = model.previewIdentity(candidate: candidate)
    PortraitAuthoringImage(data: loadedKey == key ? data : nil, identity: key, maximumDimension: 280)
      .background(.white, in: RoundedRectangle(cornerRadius: 3))
      .task(id: key) {
        data = nil; loadedKey = nil
        let pixels = await model.thumbnail(candidate: candidate)
        guard !Task.isCancelled, model.previewIdentity(candidate: candidate) == key else { return }
        data = pixels; loadedKey = key
      }
  }
}

struct FlowRoundThumbnail: View {
  let model: PortraitAuthoringModel
  let round: FlowPortfolioRound
  var body: some View {
    let candidates = round.candidateIDs.compactMap { model.presentationIndex?.candidates[$0] }
    GeometryReader { geometry in
      let columns = candidates.count > 4 ? 3 : 2
      let rows = max(1, (candidates.count + columns - 1) / columns)
      if candidates.isEmpty {
        Image(systemName: "square.stack").foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
      } else {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columns), spacing: 2) {
          ForEach(candidates) { candidate in
            FlowCandidateThumbnail(model: model, candidate: candidate)
              .frame(height: max(1, (geometry.size.height - CGFloat(rows - 1) * 2) / CGFloat(rows)))
          }
        }
      }
    }.clipped().accessibilityLabel("Exploration set thumbnails")
  }
}
