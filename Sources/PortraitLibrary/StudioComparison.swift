import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore

/// A prepared pair does not imply an exposure or a save. Only the compact
/// presentation crosses the ordinary evidence boundary. Rebuild the artists
/// from immutable Library inputs before trusting its ordered commitments.
package struct StudioComparison: Sendable {
  let library: DrawingLibrary
  package let presentation: StudioPresentation
  package let images: [Data]
  package let referencePNG: Data
  package let raster: PortraitRaster
  package var programs: [DrawingProgram] { sides.map(\.drawing.program) }

  private struct Side: Sendable {
    let candidate: StudioPresentation.Candidate
    let drawing: Drawing
    let input: FrozenImageInputRecord
  }
  private let sides: [Side]

  private static var mismatch: DrawingExchangeError { .digestMismatch("Exact Studio comparison") }

  package static func prepare(in library: DrawingLibrary, record: PopulationRecord, member: PopulationMember,
    style: StrokeStyle, epoch: UUID, flowFirst: Bool) async throws -> Self {
    try await population(in: library, record: record, members: [member], style: style, epoch: epoch, flowFirst: flowFirst)
  }

  /// Preserve the operator's A/B order when both alternatives belong to one pool.
  package static func prepare(in library: DrawingLibrary, record: PopulationRecord, members: [PopulationMember],
    style: StrokeStyle, epoch: UUID) async throws -> Self {
    guard members.count == 2 else { throw PopulationError.invalidHistory }
    return try await population(in: library, record: record, members: members, style: style, epoch: epoch, flowFirst: false)
  }

  package static func prepare(in library: DrawingLibrary, drawing: DrawingRef, epoch: UUID, flowFirst: Bool) async throws -> Self {
    try await saved(in: library, drawings: [drawing], epoch: epoch, flowFirst: flowFirst)
  }

  /// Compare two explicit saves in the supplied order. Their producers need
  /// never run again. A transferable Drawing alone cannot prove how it was made.
  package static func prepare(in library: DrawingLibrary, drawings: [DrawingRef], epoch: UUID) async throws -> Self {
    guard drawings.count == 2 else { throw mismatch }
    return try await saved(in: library, drawings: drawings, epoch: epoch, flowFirst: false)
  }

  package static func replay(in library: DrawingLibrary, presentation: StudioPresentation) async throws -> Self {
    try Task.checkCancellation()
    try presentation.validate()
    let flowFirst = presentation.candidates.first.map { if case .flow = $0.source { true } else { false } } ?? false
    let anchors = presentation.candidates.filter { if case .flow = $0.source { false } else { true } }
    guard let first = anchors.first else { throw mismatch }
    let result: Self
    switch first.source {
    case .saved:
      let drawings = try anchors.map { candidate in
        guard case .saved(let ref) = candidate.source else { throw mismatch }
        return ref
      }
      result = try await saved(in: library, drawings: drawings, epoch: presentation.epoch,
        flowFirst: flowFirst, replay: presentation)
    case .member(let round, _, _, _):
      let store = StudioPopulationStore(library: library)
      let summary = try await store.populationSummary(id: round, photo: presentation.context.photo)
      let record = try await store.population(summary)
      let members = try anchors.map { candidate in
        guard case .member(let basis, let id, let digest, let indices) = candidate.source, basis == round,
          digest == record.poolDigest,
          let member = record.search.reviewable.first(where: { $0.id == id }), member.lines == indices else {
          throw mismatch
        }
        return member
      }
      result = try await population(in: library, record: record, members: members, style: presentation.context.style,
        epoch: presentation.epoch, flowFirst: flowFirst, replay: presentation)
    case .flow: throw mismatch
    }
    guard result.presentation == presentation else { throw mismatch }
    return result
  }

  private static func population(in library: DrawingLibrary, record: PopulationRecord, members: [PopulationMember],
    style: StrokeStyle, epoch: UUID, flowFirst: Bool, replay: StudioPresentation? = nil) async throws -> Self {
    try Task.checkCancellation()
    // The caller selects IDs. Neither a supplied search nor its index is an
    // authority for displayed geometry, even if it names a real round.
    let loaded: PopulationRecord
    if replay != nil { loaded = record }
    else { loaded = try await StudioPopulationStore(library: library).population(record.summary) }
    guard loaded.poolDigest == record.poolDigest, loaded.pool.fieldWidth == style.nominalLineWidth,
      Set(members.map(\.id)).count == members.count, members.allSatisfy(loaded.search.reviewable.contains),
      try ExchangeDigest.hash(DrawingArtifactCoding.encoder().encode(record.pool)) == loaded.poolDigest else {
      throw PopulationError.invalidHistory
    }
    let photo = try await library.photo(loaded.summary.photo)
    let raster = loaded.pool.raster
    let field = try PopulationNativeProducer.fieldExtent(for: raster)
    guard let original = photo.assets.first(where: { $0.descriptor.asset == photo.record.original })?.bytes,
      let input = try PortraitDrawingImages.input(raster: raster, field: field, data: original, photo: photo,
        identity: .init(issuer: photo.reference.issuer, revision: loaded.summary.root)) else { throw mismatch }
    let context = try StudioComparisonContext(input: input, field: field, style: style, requestedSize: nil)
    if let replay, replay.context != context { throw mismatch }
    var sides = [Side]()
    for member in members {
      let attempt = replay?.candidates.first(where: { $0.id == member.id })?.attempt ?? UUID()
      let draft = try await PopulationNativeDrawing.draft(in: library, record: loaded, member: member, source: original,
        style: context.style, budget: context.budget, attempt: .sample(attempt))
      guard let exact = draft.pendingInput, exact.reference == input.reference,
        draft.artifacts.candidateID == member.id, draft.artifacts.pool == loaded.poolDigest,
        draft.artifacts.marks.map(\.index) == member.lines,
        draft.artifacts.marks.map(\.stroke) == draft.drawing.program.strokes.map(\.id) else { throw mismatch }
      let source = StudioPresentation.Source.member(round: loaded.summary.id, member: member.id,
        pool: loaded.poolDigest, indices: member.lines)
      sides.append(try side(draft, candidate: .init(id: member.id, attempt: attempt, source: source, priorPreview: true),
        input: exact, context: context))
    }
    if sides.count == 1 {
      try await addFlow(to: &sides, context: context, raster: raster, input: input, first: flowFirst, replay: replay)
    }
    return try render(sides, in: library, context: context, raster: raster, epoch: epoch, replay: replay)
  }

  private static func saved(in library: DrawingLibrary, drawings: [DrawingRef], epoch: UUID,
    flowFirst: Bool, replay: StudioPresentation? = nil) async throws -> Self {
    guard (1...2).contains(drawings.count), Set(drawings.map(\.revision)).count == drawings.count,
      replay?.purpose != .privateOnly else { throw mismatch }
    var verified = [StudioArtistProof.Verified]()
    for reference in drawings {
      verified.append(try await StudioArtistProof.resolve(in: library, drawing: reference))
    }
    let first = verified[0]
    let context = first.context
    if let replay, replay.context != context { throw mismatch }
    let size = try context.requestedSize.map { try Size2<FieldSpace>(width: $0.width, height: $0.height) }
    let units = try DrawingUnits(intendedPhysicalFieldMM: size)
    var sides = try zip(drawings, verified).map { reference, saved in
      let drawing = saved.drawing
      try drawing.capabilities.require(.preview)
      // The native input verifier also proves supported contrast operations
      // that the generic exchange reader deliberately leaves opaque.
      guard saved.input.record.supportsSourceProjection, drawing.reference == reference,
        drawing.input == .present(saved.input.reference), drawing.units == units,
        saved.context == context, saved.png == first.png else { throw mismatch }
      _ = try ArtistArtwork(drawing.program, heightMM: context.requestedSize?.height)
      let candidate = StudioPresentation.Candidate(id: reference.revision, attempt: saved.attempt,
        source: .saved(reference), priorPreview: true)
      return Side(candidate: candidate, drawing: drawing, input: saved.input)
    }
    if sides.count == 1 {
      try await addFlow(to: &sides, context: context, raster: first.raster, input: first.input,
        first: flowFirst, replay: replay)
    }
    let pair = try render(sides, in: library, context: context, raster: first.raster, epoch: epoch, replay: replay)
    guard pair.referencePNG == first.png else { throw mismatch }
    return pair
  }

  private static func addFlow(to sides: inout [Side], context: StudioComparisonContext, raster: PortraitRaster,
    input: FrozenImageInputRecord, first: Bool, replay: StudioPresentation?) async throws {
    let attempt = replay?.candidates[first ? 0 : 1].attempt ?? UUID()
    let draft = try await StudioArtists.flow.make().matchedFlow(retainedInput: input, raster: raster,
      style: context.style, size: context.requestedSize, target: context.target, budget: context.budget,
      attempt: .sample(attempt))
    let recipe = try ExchangeDigest.hash(DrawingArtifactCoding.encoder().encode(FlowArtistRecipe.standard))
    let revision = [draft.provenance.identity.revision, FlowArtistRecipe.revision, recipe.description].joined(separator: "|")
    let candidate = StudioPresentation.Candidate(id: attempt, attempt: attempt,
      source: .flow(revision: revision), priorPreview: replay?.candidates[first ? 0 : 1].priorPreview ?? false)
    let flow = try side(draft, candidate: candidate, input: input, context: context)
    sides.insert(flow, at: first ? 0 : 1)
  }

  private static func side<E>(_ draft: StudioArtistDraft<E>, candidate: StudioPresentation.Candidate,
    input: FrozenImageInputRecord, context: StudioComparisonContext) throws -> Side {
    let request = draft.provenance
    guard request.attempt == .sample(candidate.attempt), request.budget == context.budget,
      request.target == context.target, request.requestedSize == context.requestedSize,
      draft.drawing.units.nominalPenWidthMM == nil, draft.drawing.input == .present(input.reference) else {
      throw mismatch
    }
    return Side(candidate: candidate, drawing: draft.drawing, input: input)
  }

  private static func render(_ sides: [Side], in library: DrawingLibrary, context: StudioComparisonContext, raster: PortraitRaster,
    epoch: UUID, replay: StudioPresentation? = nil, purpose: StudioPresentation.Purpose = .ordinary) throws -> Self {
    try Task.checkCancellation()
    let rendered = try StudioPresentation.make(context: context, epoch: epoch, candidates: sides.map(\.candidate),
      programs: sides.map(\.drawing.program), inputs: sides.map(\.input),
      id: replay?.id ?? UUID(), purpose: replay?.purpose ?? purpose)
    try Task.checkCancellation()
    return .init(library: library, presentation: rendered.presentation, images: rendered.images,
      referencePNG: rendered.reference, raster: raster, sides: sides)
  }

  /// A reliability check reverses the very same alternatives. It never
  /// produces a second independent sample or an ordinary preference.
  package func reversed(exposure: StudioPresentation.Exposure, epoch: UUID) throws -> Self {
    try presentation.validate(exposure: exposure, epoch: presentation.epoch)
    guard presentation.purpose == .ordinary, epoch != presentation.epoch else { throw Self.mismatch }
    return try repeated(epoch: epoch, diagnostic: true)
  }

  /// A correction keeps both occurrences and requires a new paint receipt.
  package func renewed(epoch: UUID) throws -> Self {
    guard presentation.purpose == .ordinary, epoch != presentation.epoch else { throw Self.mismatch }
    return try repeated(epoch: epoch, diagnostic: false)
  }

  private func repeated(epoch: UUID, diagnostic: Bool) throws -> Self {
    let repeated = (diagnostic ? Array(sides.reversed()) : sides).map { side in
      let original = side.candidate
      let candidate = StudioPresentation.Candidate(id: original.id, attempt: original.attempt,
        source: original.source, priorPreview: true)
      return Side(candidate: candidate, drawing: side.drawing, input: side.input)
    }
    return try Self.render(repeated, in: library, context: presentation.context, raster: raster, epoch: epoch,
      purpose: diagnostic ? .diagnostic : .ordinary)
  }

  package func saveFlow(in library: DrawingLibrary, intent: DrawingLibraryRetentionIntent,
    title: String) async throws -> DrawingRef {
    guard presentation.purpose == .ordinary, let flow = sides.first(where: {
      if case .flow = $0.candidate.source { true } else { false }
    }) else { throw Self.mismatch }
    return try await Self.retain(flow, in: library, intent: intent, title: title)
  }

  private static func retain(_ flow: Side, in library: isolated DrawingLibrary,
    intent: DrawingLibraryRetentionIntent, title: String) throws -> DrawingRef {
    try Task.checkCancellation()
    try library.open()
    _ = try library.photo(flow.input.photo.reference)
    try Task.checkCancellation()
    return try library.retain(flow.drawing, title: title, reason: "comparison-flow",
      closure: .init(input: flow.input), intent: intent).reference
  }
}
