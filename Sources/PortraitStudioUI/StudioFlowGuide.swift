import CoreGraphics
import DrawingLibrary
import Foundation
import ImageIO
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary

/// The visual reference and its coordinates share one program or one verified crop.
/// Neither the source asset nor a Library ID is exported.
package struct StudioFlowGuide: Sendable {
  package let png: Data
  package let geometry: String
  package let strokeCount: Int
  package let pointCount: Int

  package static func make(photo: StudioPreparedPhoto, style: StrokeStyle, requestedSize: Size2<MachineSpace>? = nil,
    target: DrawingTarget? = nil, budget: ArtistBudget = StudioComparisonContext.limits) async throws -> Self {
    let flow = try await StudioArtists.flow.make().matchedFlow(retainedInput: photo.frozen, raster: photo.raster,
      style: style, size: requestedSize, target: target, budget: budget)
    try Task.checkCancellation()
    let drawing = flow.drawing, program = drawing.program
    guard drawing.input == .present(photo.frozen.reference), program.fieldExtent == photo.field else {
      throw StudioCropError.cropGeometry
    }
    let appearance = target.map {
      DrawingStrokeAppearance.placed(style, targetMaterial: $0.material, unknownAuthoredWidth: true)
    } ?? .unknown
    let recipe = target == nil && requestedSize == nil ? CorpusPreviewRecipe(drawing)
      : CorpusPreviewRecipe(physicalHeightMM: requestedSize?.height ?? CorpusPreviewRecipe(drawing).physicalHeightMM,
        appearance: appearance)
    return try make(drawing: drawing, preview: recipe)
  }

  /// The same route also accepts a prior artist draft for visual revision.
  package static func make(drawing: Drawing, preview: CorpusPreviewRecipe? = nil) throws -> Self {
    try Task.checkCancellation()
    try drawing.capabilities.require(.preview)
    let program = drawing.program, summary = drawing.cachedSummary
    let png = try preparedPNG(program, preview: preview ?? CorpusPreviewRecipe(drawing))
    let geometry = try reference(program, pointCount: summary.pointCount)
    try Task.checkCancellation()
    return Self(png: png, geometry: geometry, strokeCount: summary.strokeCount, pointCount: summary.pointCount)
  }

  /// The ordinary preview includes a renderer text tag. Only send freshly
  /// encoded, opaque luminance pixels from that exact full-field preview.
  private static func preparedPNG(_ program: DrawingProgram, preview: CorpusPreviewRecipe) throws -> Data {
    let rendered = try preview.render(program)
    guard let source = CGImageSourceCreateWithData(rendered as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let gray = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { throw PortraitDrawingError.unreadableImage }
    gray.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard let pixels = gray.makeImage() else { throw PortraitDrawingError.unreadableImage }
    return try PortraitImageAnalyzer.encodedImage(pixels)
  }

  static let maximumGeometryBytes = 16 * 1024

  private static func reference(_ program: DrawingProgram, pointCount: Int) throws -> String {
    try Task.checkCancellation()
    // Even " 0 0" requires four bytes. A multi-style reference may not
    // project to single-pen Stroke, but still has usable path landmarks.
    if pointCount <= maximumGeometryBytes / 4, let canonical = try? StrokeText.writeCanonical(program).data,
      canonical.count <= maximumGeometryBytes { return String(decoding: canonical, as: UTF8.self) }

    // Preserve the complete PNG. For dense drawings quote actual vertices
    // along entire paths, including both endpoints. Never cut a text stream
    // mid-path or represent the landmarks as a complete Stroke document.
    let field = program.fieldExtent
    var text = """
      Path landmarks only. The image shows all \(program.strokes.count) paths.
      Each row gives a path number and sampled x y pairs in order, lower-left origin.
      Field width \(field.width), height \(field.height). Longer paths have priority.

      """
    let paths = program.strokes.enumerated().map { (index: $0.offset, path: $0.element.path, length: $0.element.path.length) }
    let ranked = paths.sorted { $0.length == $1.length ? $0.index < $1.index : $0.length > $1.length }
    // Reserve room for two full-precision numbers per point. Give sparse
    // drawings more landmarks and keep densely packed rows brief.
    let sampleLimit = max(5, (maximumGeometryBytes - text.utf8.count) / 52 / ranked.count)
    for item in ranked {
      try Task.checkCancellation()
      let points = item.path.points
      let last = min(points.count, sampleLimit) - 1
      var row = "#\(item.index + 1)"
      for i in 0...last {
        let point = points[i * (points.count - 1) / last]
        row += " \(point.x) \(point.y)"
      }
      row += "\n"
      if text.utf8.count + row.utf8.count <= maximumGeometryBytes { text += row }
    }
    return text
  }
}
