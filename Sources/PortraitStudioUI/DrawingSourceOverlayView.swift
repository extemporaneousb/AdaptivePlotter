import DrawingLibrary
import ImageIO
import PlotterModel
import PortraitCore
import PortraitArtists
import SwiftUI

package enum DrawingSourcePixelSpace: Sendable {}
private enum DrawingInputPixelSpace: Sendable {}

/// A read-only snapshot of the current drawing surface. The nonce also
/// changes for mask-only edits and undo, without recompiling the program.
package struct DrawingSourceArtwork: Sendable {
  let program: DrawingProgram
  let excluded: Set<StrokeID>
  let draftRevision: UUID?
}

/// Proves only geometric correspondence to the exact admitted source. The
/// future artist host still needs to admit the crop and preparation semantics
/// that its producer consumes.
struct DrawingSourceProjection: Sendable {
  let bounds: AxisAlignedBounds<DrawingSourcePixelSpace>
  private let sourceToInput: AffineTransform2<DrawingSourcePixelSpace, DrawingInputPixelSpace>
  private let inputToField: AffineTransform2<DrawingInputPixelSpace, FieldSpace>
  private let fieldToInput: AffineTransform2<FieldSpace, DrawingInputPixelSpace>
  private let inputToSource: AffineTransform2<DrawingInputPixelSpace, DrawingSourcePixelSpace>
  private let sourceFieldExtent: Size2<FieldSpace>

  init(drawing: Drawing, input: FrozenImageInputRecord) throws {
    guard drawing.capabilities.supported.contains(.preview),
      case .present(let expected) = drawing.input, expected == input.reference,
      input.record.supportsSourceProjection, input.photo.record.supportsSourceProjection,
      input.record.photo == input.photo.reference
    else { throw DrawingExchangeError.unsupportedFeature("Verified source-photo projection") }

    sourceToInput = try Self.affine(input.record.sourceToInput)
    inputToField = try Self.affine(input.record.inputToField)
    fieldToInput = try inputToField.inverted()
    inputToSource = try sourceToInput.inverted()
    bounds = try AxisAlignedBounds(minX: 0, minY: 0, maxX: Double(input.photo.record.width),
      maxY: Double(input.photo.record.height))
    sourceFieldExtent = drawing.sourceFieldExtent
    let field = try AxisAlignedBounds<FieldSpace>(minX: 0, minY: 0,
      maxX: sourceFieldExtent.width, maxY: sourceFieldExtent.height)
    let prepared = try AxisAlignedBounds<DrawingInputPixelSpace>(minX: 0, minY: 0,
      maxX: Double(input.record.preparedSize.width), maxY: Double(input.record.preparedSize.height))
    for corner in field.corners {
      let inputPoint = try fieldToInput.applying(to: corner)
      let rawPoint = try inputToSource.applying(to: inputPoint)
      guard prepared.contains(inputPoint, tolerance: 1e-6), bounds.contains(rawPoint, tolerance: 1e-6)
      else { throw GeometryError.outsideDomain }
    }
    _ = try widthScale(for: drawing.program.fieldExtent)
  }

  // A conservative scalar envelope for an affine mapping with unequal axes.
  func widthScale(for extent: Size2<FieldSpace>) throws -> Double {
    let scaleX = sourceFieldExtent.width / extent.width, scaleY = sourceFieldExtent.height / extent.height
    let m11 = (inputToSource.m11 * fieldToInput.m11 + inputToSource.m12 * fieldToInput.m21) * scaleX
    let m12 = (inputToSource.m11 * fieldToInput.m12 + inputToSource.m12 * fieldToInput.m22) * scaleY
    let m21 = (inputToSource.m21 * fieldToInput.m11 + inputToSource.m22 * fieldToInput.m21) * scaleX
    let m22 = (inputToSource.m21 * fieldToInput.m12 + inputToSource.m22 * fieldToInput.m22) * scaleY
    let scale = hypot(m11 + m22, m21 - m12) / 2 + hypot(m11 - m22, m21 + m12) / 2
    guard scale.isFinite, scale > 0 else { throw GeometryError.singularTransform }
    return scale
  }

  func fieldPoint(_ source: Point2<DrawingSourcePixelSpace>, extent: Size2<FieldSpace>) throws -> Point2<FieldSpace> {
    let basePoint = try inputToField.applying(to: sourceToInput.applying(to: source))
    return try DrawingArtworkRevision.remap(basePoint, from: sourceFieldExtent, to: extent)
  }

  func sourcePoint(_ field: Point2<FieldSpace>, extent: Size2<FieldSpace>) throws -> Point2<DrawingSourcePixelSpace> {
    let basePoint = try DrawingArtworkRevision.remap(field, from: extent, to: sourceFieldExtent)
    return try inputToSource.applying(to: fieldToInput.applying(to: basePoint))
  }

  private static func affine<From, To>(_ record: ExchangeTransform) throws -> AffineTransform2<From, To> {
    let m = record.values
    guard m[6] == 0, m[7] == 0, m[8] == 1 else {
      throw DrawingExchangeError.unsupportedFeature("Non-affine source-photo projection")
    }
    return try AffineTransform2(m11: m[0], m12: m[1], m21: m[3], m22: m[4], tx: m[2], ty: m[5])
  }
}

/// The decoded thumbnail stays in the raw source orientation. Draft changes
/// reuse the pixels and projection proof while projecting only visible paths.
fileprivate struct DrawingSourcePhoto: Sendable {
  let image: CGImage
  let projection: DrawingSourceProjection

  init(drawing: Drawing, input: FrozenImageInputRecord) throws {
    projection = try DrawingSourceProjection(drawing: drawing, input: input)
    guard let original = input.photo.assets.first(where: { $0.descriptor.asset == input.photo.record.original }),
      let source = CGImageSourceCreateWithData(original.bytes as CFData, nil),
      let header = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      header[kCGImagePropertyPixelWidth] as? Int == input.photo.record.width,
      header[kCGImagePropertyPixelHeight] as? Int == input.photo.record.height
    else { throw DrawingExchangeError.unsupportedFeature("Verified source-photo pixels") }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: false,
      kCGImageSourceThumbnailMaxPixelSize: 1600,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    else { throw DrawingExchangeError.malformed("Source pixels could not be decoded.") }
    self.image = image
  }
}

package struct DrawingSourceOverlay: Sendable {
  private let photo: DrawingSourcePhoto
  private let fieldExtent: Size2<FieldSpace>
  package var image: CGImage { photo.image }
  package var bounds: AxisAlignedBounds<DrawingSourcePixelSpace> { photo.projection.bounds }
  package let artwork: DrawingRenderGeometry<DrawingSourcePixelSpace>

  package init(drawing: Drawing, input: FrozenImageInputRecord, draft: DrawingSourceArtwork? = nil) throws {
    try self.init(drawing: drawing, photo: DrawingSourcePhoto(drawing: drawing, input: input),
      artwork: draft ?? .init(program: drawing.program, excluded: [], draftRevision: nil))
  }

  fileprivate init(drawing: Drawing, photo: DrawingSourcePhoto, artwork: DrawingSourceArtwork) throws {
    self.photo = photo
    let extent = artwork.program.fieldExtent
    fieldExtent = extent
    let sourceArtwork = DrawingRenderGeometry.authored(artwork.program,
      physicalHeightMM: drawing.units.intendedPhysicalFieldMM?.height ?? 100,
      appearance: drawing.units.nominalPenWidthMM == nil ? .unknown : nil, excluding: artwork.excluded)
    var projectedPoints = 0
    self.artwork = try sourceArtwork.projected(using: { point in
      projectedPoints += 1
      if projectedPoints.isMultiple(of: 1024) { try Task.checkCancellation() }
      return try photo.projection.sourcePoint(point, extent: extent)
    }, widthScale: photo.projection.widthScale(for: extent))
  }

  package func fieldPoint(_ source: Point2<DrawingSourcePixelSpace>) throws -> Point2<FieldSpace> {
    try photo.projection.fieldPoint(source, extent: fieldExtent)
  }

  package func sourcePoint(_ field: Point2<FieldSpace>) throws -> Point2<DrawingSourcePixelSpace> {
    try photo.projection.sourcePoint(field, extent: fieldExtent)
  }
}

package struct DrawingSourceOverlayCanvas: View {
  package let overlay: DrawingSourceOverlay

  package init(overlay: DrawingSourceOverlay) { self.overlay = overlay }

  package var body: some View {
    GeometryReader { geometry in
      if let transform = DrawingViewportTransform(source: overlay.bounds,
        in: CGRect(origin: .zero, size: geometry.size), verticalAxis: .down) {
        Image(decorative: overlay.image, scale: 1)
          .resizable().frame(width: transform.rect.width, height: transform.rect.height)
          .position(x: transform.rect.midX, y: transform.rect.midY)
        Canvas { context, _ in
          DrawingViewportPaint(transform.project(overlay.artwork)).draw(in: context, color: .cyan)
        }
      }
    }.accessibilityLabel("Drawing aligned with its source photo")
  }
}

package struct DrawingSourceOverlayView: View {
  package let drawing: Drawing
  package let library: DrawingLibrary
  private let artwork: DrawingSourceArtwork
  @State private var photo: (reference: DrawingRef, value: DrawingSourcePhoto)?
  @State private var failedReference: DrawingRef?

  package init(drawing: Drawing, library: DrawingLibrary, draft: DrawingSourceArtwork? = nil) {
    self.drawing = drawing
    self.library = library
    artwork = draft ?? .init(program: drawing.program, excluded: [], draftRevision: nil)
  }

  package var body: some View {
    Group {
      if let photo, photo.reference == drawing.reference {
        DrawingSourceArtworkProjectionView(drawing: drawing, photo: photo.value, artwork: artwork).id(photo.reference)
      } else if drawing.reference == nil || failedReference == drawing.reference {
        Text("Verified source alignment unavailable").foregroundStyle(.secondary)
      } else {
        ProgressView("Loading source alignment…")
      }
    }.task(id: drawing.reference) {
      photo = nil
      failedReference = nil
      guard let reference = drawing.reference, case .present(let inputRef) = drawing.input else { return }
      do {
        let input = try await library.input(inputRef)
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) { [drawing, input] in
          try Task.checkCancellation()
          return try DrawingSourcePhoto(drawing: drawing, input: input)
        }
        let loaded = try await withTaskCancellationHandler {
          try await worker.value
        } onCancel: {
          worker.cancel()
        }
        try Task.checkCancellation()
        photo = (reference, loaded)
      } catch {
        if !Task.isCancelled { failedReference = reference }
      }
    }
  }
}

private struct DrawingSourceArtworkProjectionView: View {
  let drawing: Drawing
  let photo: DrawingSourcePhoto
  let artwork: DrawingSourceArtwork
  @State private var result: (draftRevision: UUID?, overlay: DrawingSourceOverlay?)?

  var body: some View {
    Group {
      if let result, result.draftRevision == artwork.draftRevision {
        if let overlay = result.overlay { DrawingSourceOverlayCanvas(overlay: overlay) }
        else { Text("Verified source alignment unavailable").foregroundStyle(.secondary) }
      } else {
        ProgressView("Aligning artwork…")
      }
    }.task(id: artwork.draftRevision) {
      let worker = Task.detached(priority: .userInitiated) { [drawing, photo, artwork] in
        try Task.checkCancellation()
        return try DrawingSourceOverlay(drawing: drawing, photo: photo, artwork: artwork)
      }
      do {
        let overlay = try await withTaskCancellationHandler {
          try await worker.value
        } onCancel: {
          worker.cancel()
        }
        try Task.checkCancellation()
        result = (artwork.draftRevision, overlay)
      } catch {
        if !Task.isCancelled { result = (artwork.draftRevision, nil) }
      }
    }
  }
}
