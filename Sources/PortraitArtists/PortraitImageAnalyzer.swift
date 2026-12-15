import Accelerate
import CoreGraphics
import CoreVideo
import CryptoKit
import Foundation
import ImageIO
import PlotterModel
import PortraitCore
import UniformTypeIdentifiers
import Vision

/// A selection in the oriented original photograph, normalized from its top-left.
/// This is a render input; it never replaces or re-identifies the original Photo.
package struct PortraitNormalizedRegion: Codable, Hashable, Sendable {
  package let x: Double
  package let y: Double
  package let width: Double
  package let height: Double

  package init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x; self.y = y; self.width = width; self.height = height
  }

  package var bounded: Self {
    guard [x, y, width, height].allSatisfy(\.isFinite), width > 0, height > 0 else {
      return .init(x: 0, y: 0, width: 1, height: 1)
    }
    let left = min(0.999, max(0, x)), top = min(0.999, max(0, y))
    return .init(x: left, y: top, width: min(1 - left, max(0.001, width)),
      height: min(1 - top, max(0.001, height)))
  }
}

package struct PortraitAnalysisOptions: Codable, Hashable, Sendable {
  package var manualRegion: PortraitNormalizedRegion? = nil
  package var cropToFace = true
  package var removeBackground = true
  /// Padding around the detected face, as a fraction of its width. Smaller
  /// margins allocate more of the portrait to the head; no facial warp occurs.
  package var faceCropMargin = 0.35

  package var boundedFaceCropMargin: Double {
    faceCropMargin.isFinite ? min(0.8, max(0.05, faceCropMargin)) : 0.35
  }

  package init(cropToFace: Bool = true, removeBackground: Bool = true, faceCropMargin: Double = 0.35,
    manualRegion: PortraitNormalizedRegion? = nil) {
    self.manualRegion = manualRegion?.bounded
    self.cropToFace = cropToFace
    self.removeBackground = removeBackground
    self.faceCropMargin = faceCropMargin
  }
}

/// Invoked on a worker task only after capture/import or an analysis option
/// changes. No continuous Vision requests run on either camera's preview path.
package struct PortraitRenderRequest: Sendable {
  package let data: Data
  package let pose: PortraitPose
  package let style: PortraitStyle
  package let options: PortraitAnalysisOptions
  package let cachedRaster: PortraitRaster?
  package let strokeStyle: PlotterModel.StrokeStyle
  package var vectorOptions = PortraitVectorOptions()
  package var sourcePixelExtent: PortraitSourceCropExtent? = nil
  /// Ephemeral worker preparation; never part of a saved photo or candidate.
  package var flowWorkspace: PortraitFlowRenderer.Workspace? = nil
  package var preparedSource: PortraitSourcePreparation? = nil
  package var requestedSize: Size2<MachineSpace>? = nil
  package var target: DrawingTarget? = nil
  package var inputReference: SourceLink<ImageInputRef> = .none
  package var nominalPenWidthMM: Double? = nil
  package var capture: ArtistCapture? = nil
  package var budget: ArtistBudget = .standard

  package init(
    data: Data,
    pose: PortraitPose,
    style: PortraitStyle,
    options: PortraitAnalysisOptions,
    cachedRaster: PortraitRaster? = nil,
    strokeStyle: PlotterModel.StrokeStyle,
    vectorOptions: PortraitVectorOptions = PortraitVectorOptions(),
    sourcePixelExtent: PortraitSourceCropExtent? = nil,
    flowWorkspace: PortraitFlowRenderer.Workspace? = nil,
    preparedSource: PortraitSourcePreparation? = nil,
    requestedSize: Size2<MachineSpace>? = nil,
    target: DrawingTarget? = nil,
    inputReference: SourceLink<ImageInputRef> = .none,
    nominalPenWidthMM: Double? = nil,
    capture: ArtistCapture? = nil,
    budget: ArtistBudget = .standard
  ) {
    self.data = data
    self.pose = pose
    self.style = style
    self.options = options
    self.cachedRaster = cachedRaster
    self.strokeStyle = strokeStyle
    self.vectorOptions = vectorOptions
    self.sourcePixelExtent = sourcePixelExtent
    self.flowWorkspace = flowWorkspace
    self.preparedSource = preparedSource
    self.requestedSize = requestedSize
    self.target = target
    self.inputReference = inputReference
    self.nominalPenWidthMM = nominalPenWidthMM
    self.capture = capture
    self.budget = budget
  }
}

package struct PortraitRenderResult: Sendable {
  package let raster: PortraitRaster
  package let program: PlotterModel.DrawingProgram
  package var transformationSummary: String? = nil
  package var warpManifest: PortraitHeadWarpManifest? = nil
  package var flowWorkspace: PortraitFlowRenderer.Workspace? = nil
  package var preparedSource: PortraitSourcePreparation? = nil
  package var timings: PortraitRenderTimings? = nil
  package var drawingInput: FrozenImageInputRecord? = nil
  package var artistProvenance: ArtistProvenance? = nil

  package init(
    raster: PortraitRaster,
    program: PlotterModel.DrawingProgram,
    transformationSummary: String? = nil,
    warpManifest: PortraitHeadWarpManifest? = nil,
    flowWorkspace: PortraitFlowRenderer.Workspace? = nil,
    preparedSource: PortraitSourcePreparation? = nil,
    timings: PortraitRenderTimings? = nil
  ) {
    self.raster = raster
    self.program = program
    self.transformationSummary = transformationSummary
    self.warpManifest = warpManifest
    self.flowWorkspace = flowWorkspace
    self.preparedSource = preparedSource
    self.timings = timings
  }
}

/// A valid source remains reusable even when a recipe yields no strokes. The
/// Studio may retain it only after checking the failed request is still current.
/// Cancellation never carries publishable preparation.
package struct PortraitPreparedRenderFailure: Error, LocalizedError {
  package let underlyingError: any Error
  package let artistFailure: ArtistInvocationFailure?
  package let preparedSource: PortraitSourcePreparation
  package let timings: PortraitRenderTimings
  package var errorDescription: String? { underlyingError.localizedDescription }

  package init(
    underlyingError: any Error,
    preparedSource: PortraitSourcePreparation,
    timings: PortraitRenderTimings
  ) {
    let artistFailure = underlyingError as? ArtistInvocationFailure
    self.underlyingError = artistFailure?.underlyingError ?? underlyingError
    self.artistFailure = artistFailure
    self.preparedSource = preparedSource
    self.timings = timings
  }
}

package protocol PortraitRendering: Sendable {
  func render(_ request: PortraitRenderRequest) async throws -> PortraitRenderResult
}

package enum PortraitPhotoInput: Sendable {
  case frame(StampedFrame)
  case file(URL)
}

package struct PortraitAcquiredPhoto: Sendable {
  package let data: Data
  package var sourcePixelExtent: PortraitSourceCropExtent? = nil

  package init(data: Data, sourcePixelExtent: PortraitSourceCropExtent? = nil) {
    self.data = data
    self.sourcePixelExtent = sourcePixelExtent
  }
}

package protocol PortraitPhotoAcquiring: Sendable {
  func acquire(_ input: PortraitPhotoInput) async throws -> PortraitAcquiredPhoto
}

package struct PortraitImageAnalyzer: PortraitRendering, PortraitPhotoAcquiring {
  let artistHost: ArtistHost

  package init(artistHost: ArtistHost = .shared) { self.artistHost = artistHost }

  package static func analysisMaximumDimension(for style: PortraitStyle) -> Int {
    style == .flowEdges ? 320 : 160
  }

  package static func cachedRasterIsCompatible(_ raster: PortraitRaster, with style: PortraitStyle) -> Bool {
    // Unknown legacy/synthetic geometry may intentionally use another lattice.
    // A Flow edit must still acquire its higher-resolution image evidence.
    if style != .flowEdges { return raster.analysisGeometry == nil || max(raster.width, raster.height) <= 160 }
    return max(raster.width, raster.height) == analysisMaximumDimension(for: style)
  }

  package func acquire(_ input: PortraitPhotoInput) async throws -> PortraitAcquiredPhoto {
    try Task.checkCancellation()
    let image: CGImage
    let sourcePixelExtent: PortraitSourceCropExtent
    switch input {
    case .frame(let frame):
      guard let captured = FrameImageFactory.image(from: frame) else {
        throw PortraitDrawingError.unreadableImage
      }
      sourcePixelExtent = try PortraitSourceCropExtent(
        widthPixels: Double(captured.width), heightPixels: Double(captured.height))
      image = try Self.scaledImage(captured, maximumDimension: 1200)
    case .file(let url):
      let accessed = url.startAccessingSecurityScopedResource()
      defer { if accessed { url.stopAccessingSecurityScopedResource() } }
      let data = try Data(contentsOf: url)
      try Task.checkCancellation()
      let decoded = try Self.decodedImage(from: data)
      image = decoded.image
      sourcePixelExtent = decoded.sourcePixelExtent
    }
    try Task.checkCancellation()
    let data = try Self.encodedImage(image)
    try Task.checkCancellation()
    return PortraitAcquiredPhoto(data: data, sourcePixelExtent: sourcePixelExtent)
  }

  package func render(_ request: PortraitRenderRequest) async throws -> PortraitRenderResult {
    try Task.checkCancellation()
    let clock = ContinuousClock()
    var started = clock.now
    var timings = PortraitRenderTimings()
    let cached = request.cachedRaster.flatMap {
      Self.cachedRasterIsCompatible($0, with: request.style) ? $0 : nil
    }
    let retainedSource = request.preparedSource.flatMap { source in
      source.key == PortraitSourcePreparation.Key(data: request.data,
        sourcePixelExtent: request.sourcePixelExtent) ? source : nil
    }
    let prepared: PortraitSourcePreparation?
    let raster: PortraitRaster
    if let cached {
      raster = cached
      prepared = retainedSource
      timings.rasterCacheHit = true
    } else {
      if let retained = retainedSource {
        prepared = retained
        timings.sourceCacheHit = true
      } else {
        prepared = try Self.prepareSource(data: request.data, sourcePixelExtent: request.sourcePixelExtent)
      }
      timings.sourceMS = Self.milliseconds(started.duration(to: clock.now))
      started = clock.now
      raster = try Self.analyze(preparedSource: prepared!, options: request.options,
        maximumDimension: Self.analysisMaximumDimension(for: request.style))
      timings.cropMS = Self.milliseconds(started.duration(to: clock.now))
    }
    try Task.checkCancellation()
    var vectorStage = false
    do {
      started = clock.now
      var workspace: PortraitFlowRenderer.Workspace?
      var flowLayers: PortraitFlowRenderer.Layers?
      if request.style == .flowEdges {
        var prepared = request.flowWorkspace ?? .init()
        let effective = try request.vectorOptions.resolved(for: raster, style: request.style,
          requestedSize: request.requestedSize, target: request.target,
          nominalPenWidthMM: request.nominalPenWidthMM)
        flowLayers = try PortraitFlowRenderer.layers(from: raster, options: effective, workspace: &prepared)
        workspace = prepared
      }
      timings.flowMS = Self.milliseconds(started.duration(to: clock.now))
      started = clock.now
      vectorStage = true
      let field = try PortraitVectorizer.fieldExtent(for: raster)
      let input = try PortraitDrawingImages.artistInput(data: request.data, raster: raster, fieldExtent: field,
        reference: request.inputReference)
      let settings = PortraitVectorArtist.Settings(pose: request.pose, style: request.style, analysis: request.options,
        stroke: request.strokeStyle, vectors: request.vectorOptions, nominalPenWidthMM: request.nominalPenWidthMM)
      let identity = request.style == .flowEdges
        ? ArtistIdentity(artist: PortraitFlowProducerClaim.producerID,
          revision: PortraitFlowRenderer.revision(for: request.vectorOptions))
        : ArtistIdentity(artist: "adaptiveplotter.portrait-vectorizer", revision: "portrait-v3")
      if let capture = request.capture, let analysis = try? PortraitCandidateCoding.encoder().encode(raster) {
        await capture.record(.artifact(.analysis, analysis))
      }
      let result = try await artistHost.draw(PortraitVectorArtist(raster: raster, layers: flowLayers),
        request: .init(input: input, requestedSize: request.requestedSize, target: request.target,
          settings: settings, identity: identity, budget: request.budget, capture: request.capture))
      let program = try result.requireProgram()
      timings.vectorMS = Self.milliseconds(started.duration(to: clock.now))
      let transformSummary: String?
      let warpManifest = request.vectorOptions.bounded.semanticHead.map {
        PortraitHeadTransform(raster: raster, parameters: $0).manifest
      }
      if let warpManifest {
        transformSummary = warpManifest.summary
      } else if request.vectorOptions.bounded.headScale > 1 {
        transformSummary = PortraitHeadTransform.validFaceBounds(raster.faceBounds) == nil
          ? "No face located; head enlargement skipped"
          : String(format: "Head emphasis %.2f×", request.vectorOptions.bounded.headScale)
      } else { transformSummary = nil }
      var rendered = PortraitRenderResult(raster: raster, program: program, transformationSummary: transformSummary,
        warpManifest: warpManifest, flowWorkspace: workspace, preparedSource: prepared, timings: timings)
      rendered.artistProvenance = result.provenance
      return rendered
    } catch is CancellationError { throw CancellationError() }
    catch {
      try Task.checkCancellation()
      if vectorStage { timings.vectorMS = Self.milliseconds(started.duration(to: clock.now)) }
      else { timings.flowMS = Self.milliseconds(started.duration(to: clock.now)) }
      if let prepared {
        throw PortraitPreparedRenderFailure(underlyingError: error, preparedSource: prepared, timings: timings)
      }
      throw error
    }
  }

  private static func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
  }

  package static func image(from data: Data) throws -> CGImage {
    try decodedImage(from: data).image
  }

  /// Read the full source metric before the thumbnail rounds either axis.
  /// ImageIO applies EXIF orientation to the thumbnail, so its source metric
  /// must use the same oriented axes. Decoding work remains bounded at 1200 px.
  package static func decodedImage(from data: Data) throws
    -> (image: CGImage, sourcePixelExtent: PortraitSourceCropExtent) {
    try Task.checkCancellation()
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
      let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 1200,
      ] as CFDictionary)
    else { throw PortraitDrawingError.unreadableImage }
    let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    let swapsAxes = (5...8).contains(orientation)
    let sourcePixelExtent = try PortraitSourceCropExtent(
      widthPixels: swapsAxes ? height : width, heightPixels: swapsAxes ? width : height)
    return (image, sourcePixelExtent)
  }

  package static func encodedImage(_ image: CGImage) throws -> Data {
    try Task.checkCancellation()
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { throw PortraitDrawingError.unreadableImage }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw PortraitDrawingError.unreadableImage }
    return data as Data
  }

  /// Store camera frames at the same bounded resolution as imported photos.
  /// The gallery also imposes a total byte bound; this avoids retaining a full
  /// camera-resolution PNG for every candidate in a portrait burst.
  package static func scaledImage(_ image: CGImage, maximumDimension: Int) throws -> CGImage {
    try Task.checkCancellation()
    guard maximumDimension > 0 else { throw PortraitDrawingError.unreadableImage }
    guard max(image.width, image.height) > maximumDimension else { return image }
    let scale = Double(maximumDimension) / Double(max(image.width, image.height))
    let width = max(1, Int((Double(image.width) * scale).rounded()))
    let height = max(1, Int((Double(image.height) * scale).rounded()))
    guard let context = CGContext(data: nil, width: width, height: height,
      bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw PortraitDrawingError.unreadableImage }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    try Task.checkCancellation()
    guard let result = context.makeImage() else { throw PortraitDrawingError.unreadableImage }
    return result
  }

  package static func faceCrop(bounds: CGRect, imageWidth: Int, imageHeight: Int, margin: Double) -> CGRect {
    let padding = margin.isFinite ? min(0.8, max(0.05, margin)) : 0.35
    let padded = bounds.insetBy(dx: -bounds.width * padding, dy: -bounds.height * padding * 9 / 7)
    let full = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
    return CGRect(x: padded.minX * Double(imageWidth), y: (1 - padded.maxY) * Double(imageHeight),
      width: padded.width * Double(imageWidth), height: padded.height * Double(imageHeight))
      .intersection(full).integral.intersection(full)
  }

  private static func selectedCrop(imageWidth: Int, imageHeight: Int, face: CGRect?,
    options: PortraitAnalysisOptions) -> CGRect {
    let full = CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight)
    if let region = options.manualRegion?.bounded {
      return CGRect(x: region.x * full.width, y: region.y * full.height,
        width: region.width * full.width, height: region.height * full.height)
        .integral.intersection(full)
    }
    guard options.cropToFace, let face else { return full }
    // The retained observation uses top-left pixels. faceCrop accepts Vision's
    // normalized lower-left box, without rounding the landmarks.
    let bounds = CGRect(x: face.minX / full.width, y: 1 - face.maxY / full.height,
      width: face.width / full.width, height: face.height / full.height)
    return faceCrop(bounds: bounds, imageWidth: imageWidth, imageHeight: imageHeight,
      margin: options.boundedFaceCropMargin)
  }

  static func validateRetainedOptions(_ options: PortraitAnalysisOptions, raster: PortraitRaster) throws {
    guard let geometry = raster.analysisGeometry,
      (1...DrawingArtifactLimits.maximumImageDimension).contains(geometry.decodedWidth),
      (1...DrawingArtifactLimits.maximumImageDimension).contains(geometry.decodedHeight),
      ["portrait-analysis-v1", "portrait-analysis-v2"].contains(geometry.preprocessingRevision),
      options.manualRegion != nil || !options.cropToFace || raster.faceAnalysis != nil else {
      throw DrawingExchangeError.unsupportedFeature("Retained Flow framing evidence")
    }
    let face = raster.faceAnalysis?.boundingBox.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
    let selected = selectedCrop(imageWidth: geometry.decodedWidth, imageHeight: geometry.decodedHeight,
      face: face, options: options)
    let crop = geometry.crop
    let retained = CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height)
    let claims = raster.provenance.split(separator: "|")
    func recorded(_ key: String, as value: String) -> Bool {
      let values = claims.filter { $0.hasPrefix(key + "=") }
      return values.count == 1 && values[0] == key + "=" + value
    }
    guard selected == retained,
      (options.manualRegion != nil) == raster.analysisSummary.hasPrefix("Selected photo region"),
      ((raster.personMask?.status ?? .notRequested) != .notRequested) == options.removeBackground,
      recorded("face", as: String(options.cropToFace)),
      recorded("faceMargin", as: String(options.boundedFaceCropMargin)),
      recorded("mask", as: String(options.removeBackground)) else {
      throw DrawingExchangeError.invalidProducer("Retained Flow crop or analysis options")
    }
  }

  package static func analyze(data: Data, options: PortraitAnalysisOptions,
    sourcePixelExtent: PortraitSourceCropExtent? = nil,
    maximumDimension: Int = 160) throws -> PortraitRaster {
    try Task.checkCancellation()
    let prepared = try prepareSource(data: data, sourcePixelExtent: sourcePixelExtent)
    return try analyze(preparedSource: prepared, options: options, maximumDimension: maximumDimension)
  }

  package static func analyze(preparedSource: PortraitSourcePreparation, options: PortraitAnalysisOptions,
    maximumDimension: Int = 160) throws -> PortraitRaster {
    try Task.checkCancellation()
    let image = preparedSource.image
    let originalExtent = preparedSource.sourcePixelExtent
    let faceAnalysis = preparedSource.faceAnalysis
    let detectedFace = faceAnalysis.boundingBox.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
    let crop = selectedCrop(imageWidth: image.width, imageHeight: image.height,
      face: detectedFace, options: options)
    var notes: [String] = []
    if detectedFace != nil {
      notes.append(options.cropToFace && options.manualRegion == nil ? "Face crop" : "Full photo")
      if let reason = faceAnalysis.unavailableReason { notes.append(reason) }
    } else if faceAnalysis.status == .noFace {
      notes.append("No face located; full photo")
    } else {
      notes.append("Face analysis unavailable (\(faceAnalysis.unavailableReason ?? "unknown reason")); full photo")
    }
    if options.manualRegion != nil {
      notes = ["Selected photo region"] + notes.filter { $0 != "Full photo" }
        .map { $0.replacingOccurrences(of: "; full photo", with: "") }
    }
    try Task.checkCancellation()
    guard let cropped = image.cropping(to: crop) else { throw PortraitDrawingError.unreadableImage }
    let sourceCropExtent = try cropMetric(sourcePixelExtent: originalExtent,
      decodedWidth: image.width, decodedHeight: image.height,
      cropWidth: cropped.width, cropHeight: cropped.height)
    let ratio = sourceCropExtent.aspectRatio
    let dimension = Double(min(512, max(8, maximumDimension)))
    let width = Int(min(dimension, max(8, dimension * ratio)))
    let height = Int(min(dimension, max(8, dimension / ratio)))
    let sampled = try preparedSource.sample(crop: crop, width: width, height: height)
    var luminance = sampled.values
    // Normalize illumination before whitening the background; the matte must
    // not bias the contrast percentiles toward white.
    // Only percentile values are needed. The native numeric sort avoids a
    // Swift comparison callback for every element pair in an unoptimized app.
    var sorted = luminance
    sorted.withUnsafeMutableBufferPointer {
      vDSP_vsortD($0.baseAddress!, vDSP_Length($0.count), 1)
    }
    let low = sorted[sorted.count / 50], high = sorted[sorted.count * 49 / 50]
    if high - low > 0.05 {
      luminance = luminance.map { min(1, max(0, ($0-low)/(high-low))) }
    }
    var maskStatus: PortraitPersonMaskStatus = .notRequested
    var maskRevision: Int?
    var maskWidth: Int?
    var maskHeight: Int?
    var retainedMaskCrop: PortraitAnalysisCrop?
    var retainedAlpha: [Double]?
    var maskUnavailableReason: String?
    if options.removeBackground {
      let preparedMask = preparedSource.personMask
      maskRevision = preparedMask.requestRevision
      maskStatus = preparedMask.status
      maskUnavailableReason = preparedMask.unavailableReason
      if let mask = preparedMask.image {
        maskWidth = mask.width
        maskHeight = mask.height
        let maskCrop = CGRect(
          x: crop.minX / Double(image.width) * Double(mask.width),
          y: crop.minY / Double(image.height) * Double(mask.height),
          width: crop.width / Double(image.width) * Double(mask.width),
          height: crop.height / Double(image.height) * Double(mask.height))
          .integral.intersection(CGRect(x: 0, y: 0, width: mask.width, height: mask.height))
        if let croppedMask = mask.cropping(to: maskCrop) {
          retainedMaskCrop = PortraitAnalysisCrop(x: maskCrop.minX, y: maskCrop.minY,
            width: Double(croppedMask.width), height: Double(croppedMask.height))
          let alpha = try grayscale(croppedMask, width: width, height: height)
          retainedAlpha = alpha
          if alpha.contains(where: { $0 > 0.5 }) {
            luminance = zip(luminance, alpha).map { value, mask in 1 - mask*(1-value) }
            maskStatus = .applied
            maskUnavailableReason = nil
            notes.append("Person background removed")
          } else {
            maskStatus = .noPerson
            maskUnavailableReason = "No foreground alpha above 0.5"
            notes.append("No person mask; background retained")
          }
        } else {
          maskStatus = .cropUnavailable
          maskUnavailableReason = "The Vision mask could not be cropped to the analyzed image"
          notes.append("Mask crop unavailable; background retained")
        }
      } else if maskStatus == .noPerson {
        notes.append("No person mask; background retained")
      } else {
        notes.append("Person masking unavailable (\(maskUnavailableReason ?? "unknown reason")); background retained")
      }
    }
    try Task.checkCancellation()
    let digest = preparedSource.key.contentDigest
    let rasterDigest = SHA256.hash(data: Data(luminance.map { UInt8(($0*255).rounded()) }))
      .map { String(format: "%02x", $0) }.joined()
    let geometry = PortraitAnalysisGeometry(sourcePixelExtent: originalExtent,
      decodedWidth: image.width, decodedHeight: image.height,
      crop: PortraitAnalysisCrop(x: crop.minX, y: crop.minY,
        width: Double(cropped.width), height: Double(cropped.height)),
      rasterWidth: width, rasterHeight: height, preprocessingRevision: "portrait-analysis-v2",
      contrastLow: low, contrastHigh: high, contrastApplied: high - low > 0.05)
    let personMask = PortraitPersonMask(status: maskStatus, requestRevision: maskRevision,
      platformVersion: ProcessInfo.processInfo.operatingSystemVersionString,
      width: width, height: height, sourceMaskWidth: maskWidth, sourceMaskHeight: maskHeight,
      sourceMaskCrop: retainedMaskCrop, alpha: retainedAlpha, unavailableReason: maskUnavailableReason)
    let result = PortraitRaster(
      width: width, height: height, luminance: luminance,
      provenance: "image=\(digest)|raster=\(rasterDigest)|sourcePixels=\(originalExtent.widthPixels)x\(originalExtent.heightPixels)|decodedPixels=\(image.width)x\(image.height)|crop=\(crop)|size=\(width)x\(height)|face=\(options.cropToFace)|faceMargin=\(options.boundedFaceCropMargin)|mask=\(options.removeBackground)|analysisSchema=3|sourcePreparationRevision=\(preparedSource.key.revision)|sourceEvidence=\(sampled.levelWidth)x\(sampled.levelHeight)|sourceSampling=area-pixel-centers-v1|faceAnalysisRevision=\(faceAnalysis.algorithmRevision)|faceRequestRevision=\(faceAnalysis.requestRevision)|faceConstellation=\(faceAnalysis.constellation)|faceAnalysisStatus=\(faceAnalysis.status.rawValue)|maskStatus=\(maskStatus.rawValue)|maskRevision=\(maskRevision.map(String.init) ?? "none")",
      analysisSummary: notes.joined(separator: " · "),
      faceBounds: detectedFace.map { face in
        CGRect(x: (face.minX-crop.minX)/crop.width, y: (face.minY-crop.minY)/crop.height,
          width: face.width/crop.width, height: face.height/crop.height)
      }, sourceCropExtent: sourceCropExtent, analysisGeometry: geometry, personMask: personMask,
      faceAnalysis: faceAnalysis)
    try result.validateAnalysisEvidence()
    return result
  }

  /// An integer crop of a rounded thumbnail occupies fractional original pixels.
  package static func cropMetric(sourcePixelExtent: PortraitSourceCropExtent,
    decodedWidth: Int, decodedHeight: Int, cropWidth: Int, cropHeight: Int) throws -> PortraitSourceCropExtent {
    guard decodedWidth > 0, decodedHeight > 0, cropWidth > 0, cropHeight > 0,
      cropWidth <= decodedWidth, cropHeight <= decodedHeight else { throw PortraitDrawingError.unreadableImage }
    return try PortraitSourceCropExtent(
      widthPixels: sourcePixelExtent.widthPixels * (Double(cropWidth) / Double(decodedWidth)),
      heightPixels: sourcePixelExtent.heightPixels * (Double(cropHeight) / Double(decodedHeight)))
  }

  package static func grayscale(_ image: CGImage, width: Int, height: Int) throws -> [Double] {
    try grayscaleBytes(image, width: width, height: height).map { Double($0) / 255 }
  }

  package static func grayscaleBytes(_ image: CGImage, width: Int, height: Int) throws -> [UInt8] {
    try Task.checkCancellation()
    var bytes = [UInt8](repeating: 255, count: width*height)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                    bitsPerComponent: 8, bytesPerRow: width,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return false }
      context.interpolationQuality = .high
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { throw PortraitDrawingError.unreadableImage }
    return bytes
  }

  package static func maskImage(_ buffer: CVPixelBuffer) throws -> CGImage {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let address = CVPixelBufferGetBaseAddress(buffer) else { throw PortraitDrawingError.unreadableImage }
    let rowBytes = CVPixelBufferGetBytesPerRow(buffer), height = CVPixelBufferGetHeight(buffer)
    let data = Data(bytes: address, count: rowBytes*height)
    guard let provider = CGDataProvider(data: data as CFData),
      let image = CGImage(width: CVPixelBufferGetWidth(buffer), height: height,
                          bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: rowBytes,
                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                          provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    else { throw PortraitDrawingError.unreadableImage }
    return image
  }
}
