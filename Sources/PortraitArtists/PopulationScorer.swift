import Foundation
import PlotterModel
import PortraitCore

/// A ranker sees only proposals that have already passed the bank's common
/// geometry and ancestry checks. Nothing in this API can request another draw.
package enum PopulationScorer: Sendable {
  case unscored, fixed, learned(StudioRanking.Model)

  package func scores(_ candidates: [PopulationMember], index: PopulationIndex) throws -> [Double] {
    let image: StudioRanking.Image?
    if case .learned = self { image = try StudioRanking.Image(raster: index.raster) }
    else { image = nil }
    let result: [Double] = try candidates.map { candidate in
      try Task.checkCancellation()
      let artwork = try index.artwork(for: candidate)
      switch self {
      case .unscored: return 0
      case .fixed:
        return try index.metrics(for: artwork, member: candidate).score
      case .learned(let model):
        guard let image else { throw PopulationError.invalidHistory }
        return try model.score(StudioRanking.features(image: image,
          paths: artwork.program.strokes.map(\.path.points), field: artwork.program.fieldExtent))
      }
    }
    guard result.allSatisfy(\.isFinite) else { throw PopulationError.invalidHistory }
    return result
  }

  func winner(_ candidates: [PopulationMember], index: PopulationIndex) throws -> Int {
    let values = try scores(candidates, index: index)
    guard var best = values.indices.first else { throw PopulationError.noVariation }
    for i in values.indices.dropFirst() where values[i] > values[best] { best = i }
    return best
  }
}
