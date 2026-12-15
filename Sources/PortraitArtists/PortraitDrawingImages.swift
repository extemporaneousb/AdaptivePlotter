import Foundation
import ImageIO
import PortraitCore
import PlotterModel

/// Header facts and preparation facts supplied by the actual image producer.
package enum PortraitDrawingImages {
  package struct Encoded: Sendable { package let asset: DrawingImageAsset; package let width: Int; package let height: Int; package let orientation: Int; package var mediaType: String { asset.descriptor.asset.mediaType } }
  package static func sourceAsset(_ data: Data) throws -> Encoded {
    guard !data.isEmpty, data.count <= DrawingArtifactLimits.sourceBytes,
      let image = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      CGImageSourceGetCount(image) == 1,
      let type = CGImageSourceGetType(image) as String?, ["public.png", "public.jpeg"].contains(type),
      let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0, width <= DrawingArtifactLimits.maximumImageDimension,
      height <= DrawingArtifactLimits.maximumImageDimension, width <= DrawingArtifactLimits.maximumImagePixels / height else {
      throw DrawingExchangeError.malformed("Choose a bounded PNG or JPEG photograph.")
    }
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    guard (1...8).contains(orientation) else { throw DrawingExchangeError.malformed("Image orientation") }
    let names = ["up", "up-mirrored", "down", "down-mirrored", "left-mirrored", "right", "right-mirrored", "left"]
    let asset = try ExchangeAsset(bytes: data, mediaType: type == "public.png" ? "image/png" : "image/jpeg", encoding: type == "public.png" ? "png" : "jpeg")
    return Encoded(asset: try .init(descriptor: .init(asset: asset, dimensions: .init(width: width, height: height), orientation: names[orientation - 1], containerType: type), bytes: data), width: width, height: height, orientation: orientation)
  }
  package static func photo(data: Data, issuer: UUID, captureID: UUID, capturedAt: Date?, importedAt: Date,
    facts: Data? = nil) throws -> FrozenPhotoRecord {
    let image = try sourceAsset(data)
    let acquired: DrawingImageDatedFact = try capturedAt.map { .known(try ExchangeTimestamp(wallTime: ISO8601DateFormatter().string(from: $0)), provenance: "owning-camera-capture") } ?? .unknown(provenance: "import-has-no-acquisition-time")
    return try DrawingImageRecords.photo(identity: .init(issuer: issuer, revision: captureID), original: image.asset,
      width: image.width, height: image.height, acquired: acquired,
      imported: .known(ExchangeTimestamp(wallTime: ISO8601DateFormatter().string(from: importedAt)), provenance: "Flow-source-import"), captureFactsJSON: facts)
  }
  package static func input(result: PortraitRenderResult, data: Data, photo: FrozenPhotoRecord, identity: ExchangeIdentity) throws -> FrozenImageInputRecord? {
    let raster = result.raster
    let source = try sourceAsset(data)
    guard source.asset.descriptor.asset.object == photo.record.original.object,
      source.asset.descriptor.asset.byteLength == photo.record.original.byteLength,
      source.width == photo.record.width, source.height == photo.record.height else {
      throw DrawingExchangeError.digestMismatch("Prepared source does not match exact Photo")
    }
    guard let geometry = raster.analysisGeometry else { return nil }
    try geometry.validate(width: raster.width, height: raster.height)
    let basis = try imageGeometry(width: source.width, height: source.height, orientation: source.orientation,
      raster: raster, geometry: geometry, field: result.program.fieldExtent)
    guard let sourceToInput = basis.encodedSourceToInput, let inputToField = basis.inputToField else {
      throw DrawingExchangeError.unsupportedFeature("Flow source transforms")
    }
    func array(_ values: [Double], units: String) throws -> DrawingImageAsset {
      var bytes = Data(); bytes.reserveCapacity(values.count * 8)
      for value in values { var bits = value.bitPattern.littleEndian; withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) } }
      let asset = try ExchangeAsset(bytes: bytes, mediaType: "application/octet-stream", encoding: "array-float64")
      let layout = try ExchangeArrayLayout(shape: [raster.height, raster.width], dtype: "float64", layout: "row-major", byteOrder: "little", units: units)
      return try .init(descriptor: .init(asset: asset, dimensions: .init(width: raster.width, height: raster.height), arrayLayout: layout), bytes: bytes)
    }
    let pixels = try array(raster.luminance, units: "normalized-luminance")
    let mask: DrawingInputMask
    if let alpha = raster.personMask?.alpha { mask = .present(try array(alpha, units: "normalized-alpha")) }
    else { mask = .none }
    let evidence = try DrawingArtifactCoding.encoder().encode(raster)
    let preparation = try DrawingProducerReceipt(id: "adaptiveplotter.portrait-preparation", version: geometry.preprocessingRevision, recordJSON: evidence)
    let parameters = try DrawingArtifactCoding.encoder().encode(geometry)
    var operations = [try DrawingImageOperation(kind: "crop", parametersJSON: parameters),
      try DrawingImageOperation(kind: "scale", parametersJSON: parameters)]
    if source.orientation != 1 {
      operations.append(try DrawingImageOperation(kind: "rotate", parametersJSON: JSONSerialization.data(withJSONObject: ["exifOrientation": source.orientation], options: [.sortedKeys])))
    }
    if geometry.contrastApplied { operations.append(try DrawingImageOperation(kind: "contrast", parametersJSON: parameters)) }
    if case .present = mask { operations.append(try DrawingImageOperation(kind: "mask", parametersJSON: DrawingArtifactCoding.encoder().encode(raster.personMask))) }
    return try DrawingImageRecords.input(identity: identity, photo: photo, raster: pixels, width: raster.width, height: raster.height,
      orientation: "up", sourceToInput: sourceToInput, inputToField: inputToField, mask: mask, operations: operations, preparation: preparation)
  }

  package static func artistInput(data: Data, raster: PortraitRaster, fieldExtent: Size2<FieldSpace>,
    reference: SourceLink<ImageInputRef> = .none) throws -> ArtistInput {
    guard let geometry = raster.analysisGeometry else {
      return .unavailable(reason: "The raster did not retain an exact source crop")
    }
    try geometry.validate(width: raster.width, height: raster.height)
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0 else {
      return .unavailable(reason: "The exact original image bytes are unavailable")
    }
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    guard (1...8).contains(orientation) else {
      return .unavailable(reason: "The original orientation is unsupported")
    }
    let basis = try imageGeometry(width: width, height: height, orientation: orientation,
      raster: raster, geometry: geometry, field: fieldExtent)
    let input = ArtistImageInput(bytes: data, geometry: basis, reference: reference)
    guard raster.provenance.hasPrefix("image=\(input.digest)|") else {
      return .unavailable(reason: "The raster does not bind the supplied original image")
    }
    return .image(input)
  }

  private static func imageGeometry(width: Int, height: Int, orientation exif: Int,
    raster: PortraitRaster, geometry: PortraitAnalysisGeometry, field: Size2<FieldSpace>)
    throws -> ArtistImageGeometry {
    let w = Double(width), h = Double(height)
    let orientation: [Double]
    switch exif {
    case 1: orientation = [1,0,0,0,1,0,0,0,1]
    case 2: orientation = [-1,0,w,0,1,0,0,0,1]
    case 3: orientation = [-1,0,w,0,-1,h,0,0,1]
    case 4: orientation = [1,0,0,0,-1,h,0,0,1]
    case 5: orientation = [0,1,0,1,0,0,0,0,1]
    case 6: orientation = [0,-1,h,1,0,0,0,0,1]
    case 7: orientation = [0,-1,h,-1,0,w,0,0,1]
    default: orientation = [0,1,0,-1,0,w,0,0,1]
    }
    let orientedWidth = exif >= 5 ? h : w, orientedHeight = exif >= 5 ? w : h
    let sx = Double(geometry.decodedWidth) / orientedWidth * Double(raster.width) / geometry.crop.width
    let sy = Double(geometry.decodedHeight) / orientedHeight * Double(raster.height) / geometry.crop.height
    let tx = -geometry.crop.x * Double(raster.width) / geometry.crop.width
    let ty = -geometry.crop.y * Double(raster.height) / geometry.crop.height
    let sourceToInput = try ExchangeTransform([sx*orientation[0],sx*orientation[1],sx*orientation[2]+tx,sy*orientation[3],sy*orientation[4],sy*orientation[5]+ty,0,0,1])
    let inputToField = try ExchangeTransform([field.width / Double(raster.width),0,0,0,-field.height / Double(raster.height),field.height,0,0,1])

    let left = geometry.crop.x / Double(geometry.decodedWidth) * orientedWidth
    let top = geometry.crop.y / Double(geometry.decodedHeight) * orientedHeight
    let right = (geometry.crop.x + geometry.crop.width) / Double(geometry.decodedWidth) * orientedWidth
    let bottom = (geometry.crop.y + geometry.crop.height) / Double(geometry.decodedHeight) * orientedHeight
    return try ArtistImageGeometry(sourceWidth: orientedWidth, sourceHeight: orientedHeight,
      cropX: left, cropY: top, cropWidth: min(orientedWidth - left, right - left),
      cropHeight: min(orientedHeight - top, bottom - top),
      orientedSourceToInput: ExchangeTransform([sx,0,tx,0,sy,ty,0,0,1]),
      encodedSourceToInput: sourceToInput, encodedEXIFOrientation: exif, inputToField: inputToField)
  }
}
