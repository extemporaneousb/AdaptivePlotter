import Foundation
import PortraitCore

/// Binds a verified DX source and crop without duplicating the original photo,
/// prepared raster, mask or any other separately owned image asset.
public struct CorpusSourceProof: Codable, Equatable, Sendable {
  public let photo: CorpusBlob
  public let input: CorpusBlob?
  /// The private record pins a prepared crop even when the author discards
  /// it. The Library owns only the photo until an explicit Drawing save.
  public internal(set) var draftReference: ImageInputRef?

  func verify(photo reference: PhotoRef, input inputRef: ImageInputRef?,
    original: ExchangeDigest, geometry: ArtistImageGeometry?) throws {
    struct PhotoWire: Decodable {
      let profile: String
      let ref: ExchangeIdentity
      let original: ExchangeAssetDescriptor
      let dimensions: ExchangeDimensions
    }
    struct InputWire: Decodable {
      let profile: String
      let ref: ExchangeIdentity
      let photo: PhotoRef
      let sourceToInput: ExchangeTransform
      let inputToField: ExchangeTransform
    }
    try photo.verify()
    _ = try ExchangeJSON.validate(photo.bytes)
    let source = try JSONDecoder().decode(PhotoWire.self, from: photo.bytes)
    guard photo.digest == reference.digest, source.ref == reference.identity,
      source.profile == "adaptiveplotter.photo/1", source.original.asset.object == original else {
      throw CorpusError.invalid("Photo proof does not bind the exact original.")
    }
    if let geometry, let orientation = geometry.encodedEXIFOrientation {
      let width = orientation >= 5 ? source.dimensions.height : source.dimensions.width
      let height = orientation >= 5 ? source.dimensions.width : source.dimensions.height
      let orientations = ["up", "up-mirrored", "down", "down-mirrored", "left-mirrored", "right", "right-mirrored", "left"]
      guard geometry.sourceWidth == Double(width), geometry.sourceHeight == Double(height),
        source.original.orientation.map({ $0 == orientations[orientation - 1] }) ?? true else {
        throw CorpusError.invalid("The crop orientation or extent differs from the exact Photo original.")
      }
    }
    switch (input, inputRef) {
    case (nil, nil): break
    case let (.some(blob), .some(ref)):
      try blob.verify()
      _ = try ExchangeJSON.validate(blob.bytes)
      let prepared = try JSONDecoder().decode(InputWire.self, from: blob.bytes)
      guard blob.digest == ref.digest, prepared.ref == ref.identity,
        prepared.profile == "adaptiveplotter.image-input/1", prepared.photo == reference,
        geometry?.encodedSourceToInput.map({ $0 == prepared.sourceToInput }) ?? true,
        geometry?.inputToField.map({ $0 == prepared.inputToField }) ?? true else {
        throw CorpusError.invalid("Input proof does not bind exact prepared geometry and source.")
      }
    default: throw CorpusError.invalid("Exact prepared input reference and record disagree.")
    }
  }
}
