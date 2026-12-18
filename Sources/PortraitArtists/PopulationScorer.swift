import Foundation
import PlotterModel
import PortraitCore

extension PopulationIndex {
  package func fieldPaths(for member: PopulationMember) throws -> [[Point2<FieldSpace>]] {
    let field = try PopulationNativeProducer.fieldExtent(for: raster)
    return try checkedPaths(for: member).map { try PopulationNativeProducer.fieldPath($0, field: field) }
  }
}

/// A ranker sees only proposals that have already passed the bank's common
/// geometry and ancestry checks. Nothing in this API can request another draw.
package enum PopulationScorer: Sendable {
  case unscored, fixed, learned(StudioRanking.Model)

  package func scores(_ candidates: [PopulationMember], index: PopulationIndex) throws -> [Double] {
    let result: [Double]
    switch self {
    case .unscored: return Array(repeating: 0, count: candidates.count)
    case .fixed:
      result = candidates.map { $0.metrics.score }
    case .learned(let model):
      let image = try StudioRanking.Image(raster: index.raster)
      let field = try PopulationNativeProducer.fieldExtent(for: index.raster)
      result = try candidates.map { candidate in
        try Task.checkCancellation()
        let paths = try index.fieldPaths(for: candidate)
        return try model.score(StudioRanking.features(image: image, paths: paths, field: field))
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
