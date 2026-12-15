import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore

package enum PopulationNativeDrawing {
  /// Prepare an explicit selection so the caller can publish the Drawing
  /// and its review event together. A retry uses the same candidate ID and
  /// stable JSON provenance bytes.
  /// Reuse the founding generation ID as inputID across descendants sharing the
  /// same immutable photo and raster so they occupy one Library photo variant.
  package static func prepare(in library: DrawingLibrary, photo: PhotoRef, source: Data,
    raster: PortraitRaster, paths: [[CGPoint]], style: StrokeStyle, nominalPenWidthMM: Double? = nil,
    title: String, provenance: Data, candidateID: UUID, inputID: UUID? = nil,
    populationSeed: UInt64? = nil, host: ArtistHost = .shared, capture: ArtistCapture? = nil)
    async throws -> DrawingLibraryPreparedRetention {
    let original = try await library.photo(photo)
    let production = try await PopulationNativeProducer(host: host).produce(
      input: .init(photo: original, source: source, raster: raster, paths: paths, inputID: inputID),
      settings: .init(candidateID: candidateID, style: style, nominalPenWidthMM: nominalPenWidthMM,
        provenance: provenance, populationSeed: populationSeed), capture: capture)
    try Task.checkCancellation()
    return try await library.prepareRetention(production.drawing, title: title, reason: "population-selection",
      closure: .init(input: production.artifacts), intent: .init(id: candidateID))
  }
}
