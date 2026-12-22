import Drawing
import Foundation
import PlotterModel
import PortraitCore

/// Type-erased registration, not an alternate artist protocol. The factory
/// receives the host-verified crop and settings. Only ArtistHost can compile
/// the resulting Stroke document, and only StudioArtists.draw can issue a draft.
package struct StudioFixedArtist: Identifiable, Sendable {
  package let descriptor: StudioArtists.Descriptor
  let includeInDrawAll: Bool
  package var id: String { descriptor.id }
  package var title: String { descriptor.title }
  package var help: String { descriptor.help }
  package var symbol: String { descriptor.symbol }

  private let invoke: @Sendable (StudioPreparedPhoto, StrokeStyle, Size2<MachineSpace>?, UUID)
    async throws -> StudioArtistDraft<ArtistArtwork>

  package init<A: Artist>(_ name: String, _ title: String, _ symbol: String, _ help: String,
    revision: String = "1", modelRevision: String? = nil, seed: UInt64? = nil,
    includeInDrawAll: Bool = true, settings: @escaping @Sendable (StrokeStyle) -> A.Settings,
    make: @escaping @Sendable (StudioPreparedPhoto) -> A) {
    self.includeInDrawAll = includeInDrawAll
    let identity = ArtistIdentity(artist: "studio.fixed." + name, revision: revision, modelRevision: modelRevision)
    descriptor = .init(id: identity.artist, revision: revision, title: title, help: help, symbol: symbol,
      accessibilityID: "drawing." + identity.artist, input: .photo)
    invoke = { photo, style, size, attempt in
      try Task.checkCancellation()
      if let size, !photo.field.preservesAspect(at: size) {
        throw ArtistArtwork.Refusal.scale
      }
      let request = ArtistRequest(input: .image(photo.input), requestedSize: size,
        settings: settings(style), identity: identity, seed: seed, attempt: .sample(attempt), budget: .comparison)
      return try await StudioArtists.draw(make(photo), request: request, style: style, input: photo)
    }
  }

  package func draw(photo: StudioPreparedPhoto, style: StrokeStyle, size: Size2<MachineSpace>?,
    attempt: UUID) async throws -> StudioArtistDraft<ArtistArtwork> {
    try await invoke(photo, style, size, attempt)
  }
}

/// The native tracers propose normalized paths in top-left crop coordinates.
/// Resolution and budgeting operate on proposals, before any Stroke IDs exist.
/// After compilation, admission must accept or refuse the entire program.
struct CropArtist: Artist {
  let photo: StudioPreparedPhoto
  let paths: @Sendable (ArtistRequest<StrokeStyle>, Double, Double) async throws -> [[CGPoint]]

  func draw(_ request: ArtistRequest<StrokeStyle>, using context: ArtistContext) async throws -> StrokeDocument {
    let field = photo.field
    let aspect = field.width / field.height
    let style = request.settings
    guard let policy = PortraitPlotEstimate.Policy(requestedHeightMM: request.requestedSize?.height,
      requestedWidthMM: request.requestedSize?.width, referencePenWidthMM: style.nominalLineWidth)
    else { throw ArtistArtwork.Refusal.scale }
    let proposed = try await paths(request, aspect, policy.penWidthMM * 100 / policy.heightMM)
    let resolved = try PortraitMarkGeometry.resolve(proposed, aspect: aspect, policy: policy)
    let identity = request.identity
    let source = [
      identity.artist, identity.revision, identity.modelRevision ?? "",
      "crop=\(photo.frozen.record.raster.object)", "analysis=\(ExchangeDigest.hash(Data(photo.raster.provenance.utf8)))",
      "field=\(field.width),\(field.height)", "heightMM=\(policy.heightMM)",
      "pen=\(style.penProfileID),\(style.nominalLineWidth)"
    ].joined(separator: "|")
    var document = StrokeDocumentBuilder(id: ProgramID(PortraitVectorizer.stableID(source)), fieldExtent: field,
      source: try DrawingSourceProvenance(kind: "portrait", sourceIdentifier: source))
    var count = 0, remaining = request.budget.maximumPoints
    for path in resolved {
      try Task.checkCancellation()
      if count == request.budget.maximumStrokes || remaining < 2 { break }
      guard path.count <= remaining else { continue }
      let points = try path.map { try Point2<FieldSpace>(x: $0.x * field.width, y: (1 - $0.y) * field.height) }
      try document.appendStroke(points, style: style)
      count += 1
      remaining -= points.count
    }
    guard count > 0 else { throw PortraitDrawingError.noLines }
    return document.document()
  }
}

private extension StudioFixedArtist {
  static func trace(_ name: String, _ title: String, _ symbol: String, _ help: String,
    preparing preparation: PortraitMarkField.Preparation,
    paths: @escaping @Sendable (PortraitMarkField, Double, Double) throws -> [[CGPoint]]) -> Self {
    .init(name, title, symbol, help, settings: { $0 }) { photo in
      CropArtist(photo: photo) { _, aspect, pen in
        try paths(PortraitMarkField(photo.raster, preparing: preparation), aspect, pen)
      }
    }
  }

  static func portrait(_ name: String, _ style: PortraitStyle, _ symbol: String, _ help: String) -> Self {
    .trace(name, style.rawValue, symbol, help, preparing: .portrait) { field, _, _ in
      try field.portraitPaths(style: style).map(\.points)
    }
  }
}

extension StudioArtists {
  package static let referenceStyle = try! StrokeStyle(
    nominalLineWidth: DrawingMaterialGeometryPolicy.referencePenWidthMM,
    penProfileID: PenProfileID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!))

  package static let drawAll = gallery.filter(\.includeInDrawAll)
  package static let individualOnly = gallery.filter { !$0.includeInDrawAll }

  /// Registration is inert. Any local artist can require an explicit invocation.
  package static let gallery: [StudioFixedArtist] = [
    .trace("flow", "Flow Edge", "scribble",
      "Follow ridges with continuous contrast, retaining finer marks around facial features.",
      preparing: .flow) { field, _, _ in
        try field.selectiveFlow(limit: 900).map(\.points)
      },
    .portrait("contour", .contours, "square.stack.3d.up", "Trace the boundaries between six levels of brightness."),
    .portrait("sketch", .sketch, "pencil", "Use short lines to trace local changes in brightness."),
    .portrait("hatch", .hatch, "line.diagonal", "Lay parallel lines along the shadows."),
    .trace("rightangle", "Right-angle Flow", "point.topleft.down.to.point.bottomright.curvepath",
      "Fit an individual grid to each Flow curve and draw it with horizontal and vertical segments.",
      preparing: .flow) { field, aspect, pen in
        try field.rightAngleFlow(field.selectiveFlow(limit: 900), aspect: aspect, width: pen)
      },
    .trace("lostedges", "Lost edges", "pencil.and.scribble",
      "Lift the pen across quiet sections of Flow outlines, keeping the original bends and facial details.",
      preparing: .flow) { field, aspect, pen in
        try field.lostEdges(field.selectiveFlow(limit: 900), aspect: aspect, width: pen)
      },
    .trace("flowtone", "Flow tone", "water.waves",
      "Draw shadow curves along the local orientation of the crop with a light layer of structural lines.",
      preparing: .flow) { field, _, _ in
        let structure = try field.selectiveFlow(limit: 900).filter { $0.rank < ($0.region == .features ? 0.9 : 0.16) }
        let tone = try field.finish(field.describe(field.flowLayers.tone, tonal: true), limit: 900)
        return (structure + tone).map(\.points)
      },
    .trace("fineflow", "Fine Flow", "pencil.tip",
      "Sharpen local contrast to bring out faint edges and small details.",
      preparing: .crop) { field, _, _ in
        try field.alternateFlow(fine: true, limit: 900).map(\.points)
      },
    .trace("broadflow", "Broad Flow", "paintbrush.pointed",
      "Smooth the crop and lift the shadows to favor longer outlines.",
      preparing: .crop) { field, _, _ in
        try field.alternateFlow(fine: false, limit: 900).map(\.points)
      },
    .trace("sweep", "Swept ink", "wind", "Draw curved bands closer together in darker areas.",
      preparing: .crop) { field, _, _ in
        try field.sweptInk(limit: 850).map(\.points)
      },
    .trace("planes", "Cut planes", "triangle", "Reduce brightness contours to long chords and sharp turns.",
      preparing: .portrait) { field, aspect, pen in
        try field.portraitPaths(style: .contours).map { mark in
          let points = mark.points.map { CGPoint(x: $0.x * aspect, y: $0.y) }
          let tolerance = pen * (mark.region == .features ? 0.9 : 2.2) / 100
          return try PortraitVectorizer.simplify(points, tolerance: tolerance)
            .map { CGPoint(x: $0.x / aspect, y: $0.y) }
        }
      },
    .portrait("crosshatch", .crosshatch, "number", "Cross a second family of lines through deeper shadows."),
    .portrait("sketchhatch", .sketchHatch, "pencil.and.outline", "Pair short edge marks with hatched shadows."),
    SwiftSketchArtist.registration()
  ]
}
