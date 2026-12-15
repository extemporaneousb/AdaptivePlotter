import DrawingLibrary
import Foundation
import PortraitCore
import PortraitArtists
import SwiftUI

/// Materializes only visible rows. Immutable references key loading and
/// cancellation; browsing never creates a publication or preference event.
package struct DrawingLibraryThumbnail: View {
  package enum Source: Hashable { case photo(PhotoRef), input(ImageInputRef), drawing(DrawingRef) }
  package let library: DrawingLibrary
  package let source: Source
  private let maximumDimension: Int
  private let identity: String
  package init(library: DrawingLibrary, source: Source, maximumDimension: Int = 160) {
    self.library = library; self.source = source; self.maximumDimension = maximumDimension
    switch source {
    case .photo(let ref): identity = "photo:" + ref.digest.description
    case .input(let ref): identity = "input:" + ref.digest.description
    case .drawing(let ref): identity = "drawing:" + PortraitDrawingPreview.rendererRevision + ":" + ref.digest.description
    }
  }
  @State private var pixels: Data?
  @State private var loaded: Source?
  package var body: some View {
    PortraitAuthoringImage(data: loaded == source ? pixels : nil, identity: identity, maximumDimension: maximumDimension)
      .background(.white, in: RoundedRectangle(cornerRadius: 3))
      .accessibilityLabel("Thumbnail")
      .task(id: source) {
        pixels = nil; loaded = nil
        do {
          let library = library, requested = source
          let key = "library:" + library.directoryURL.path + ":" + identity
          let data = try await FlowAuthoringThumbnailCache.shared.load(key: key) {
            switch requested {
            case .photo(let ref):
              let photo = try await library.photo(ref)
              guard let asset = photo.assets.first(where: { $0.descriptor.asset == photo.record.original }) else { throw DrawingExchangeError.malformed("Photo original unavailable") }
              return try Self.displayPixels(asset)
            case .input(let ref):
              let input = try await library.input(ref)
              guard let asset = input.assets.first(where: { $0.descriptor.asset == input.record.raster }) else { throw DrawingExchangeError.malformed("Input raster unavailable") }
              return try Self.displayPixels(asset)
            case .drawing(let ref):
              let drawing = try await library.drawing(ref)
              try drawing.capabilities.require(.preview)
              return try PortraitDrawingPreview.png(drawing)
            }
          }
          guard !Task.isCancelled else { return }
          pixels = data; loaded = source
        } catch { /* An unavailable original remains an explicit empty thumbnail. */ }
      }
  }
  nonisolated package static func displayPixels(_ asset: DrawingImageAsset) throws -> Data {
    try DrawingPreparedRaster.pngOrEncodedOriginal(asset)
  }
}
