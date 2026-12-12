import Foundation

extension PopulationMarkField {
  /// Tensor-guided native tonal streamlines, traced alongside Flow structure.
  /// These are complete centerlines, never hatch scans or dot approximations.
  func flowTone() throws -> [PopulationMark] {
    try finish(describe(flowLayers.tone, tonal: true), limit: PopulationArtist.tone.limit)
  }
}
