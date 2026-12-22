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
    let scope = "library:" + library.directoryURL.path + ":"
    switch source {
    case .photo(let ref): identity = scope + "photo:" + ref.digest.description
    case .input(let ref): identity = scope + "input:" + ref.digest.description
    case .drawing(let ref): identity = scope + "drawing:" + PortraitDrawingPreview.artworkRenderer + ":" + ref.digest.description
    }
  }
  @State private var pixels: Data?
  @State private var loaded: String?
  package var body: some View {
    PortraitAuthoringImage(data: loaded == identity ? pixels : nil, identity: identity, maximumDimension: maximumDimension)
      .background(.white, in: RoundedRectangle(cornerRadius: 3))
      .accessibilityLabel("Thumbnail")
      .task(id: identity) {
        pixels = nil; loaded = nil
        do {
          let library = library, requested = source
          let data = try await StudioThumbnailCache.shared.load(key: identity) {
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
              return try PortraitDrawingPreview.png(drawing)
            }
          }
          guard !Task.isCancelled else { return }
          pixels = data; loaded = identity
        } catch { /* An unavailable original remains an explicit empty thumbnail. */ }
      }
  }
  nonisolated package static func displayPixels(_ asset: DrawingImageAsset) throws -> Data {
    try DrawingPreparedRaster.pngOrEncodedOriginal(asset)
  }
}
