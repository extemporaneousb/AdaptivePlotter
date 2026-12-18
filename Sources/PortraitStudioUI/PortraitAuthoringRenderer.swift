import PortraitArtists
import PortraitCore

/// One off-main worker retains expensive source analysis across a round.
package actor PortraitAuthoringRenderer {
  package nonisolated static let analysisOptions = PortraitAnalysisOptions(cropToFace: true, removeBackground: true, faceCropMargin: 0.18)
  let preparationCache = PortraitFlowPreparationCache()
  var populationCache: PopulationCropCache?

  package init() {}
}
