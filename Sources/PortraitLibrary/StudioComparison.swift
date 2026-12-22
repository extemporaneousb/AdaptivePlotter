import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore

/// A prepared pair does not imply an exposure or a save. Only the compact
/// presentation crosses the ordinary evidence boundary. Saved revisions can
/// replay cold. Unsaved trials remain in memory until the gallery is closed.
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

  package typealias Draft = StudioArtistDraft<ArtistArtwork>

  package static func prepare(in library: DrawingLibrary, drafts: [Draft], epoch: UUID) async throws -> Self {
    guard drafts.count == 2 else { throw mismatch }
    return try await prepare(in: library, choices: drafts.map(Choice.draft), epoch: epoch)
  }

  package static func prepare(in library: DrawingLibrary, saved: DrawingRef, draft: Draft, epoch: UUID) async throws -> Self {
    try await prepare(in: library, choices: [.saved(saved), .draft(draft)], epoch: epoch)
  }

  package static func prepare(in library: DrawingLibrary, drawings: [DrawingRef], epoch: UUID) async throws -> Self {
    guard drawings.count == 2, drawings[0] != drawings[1] else { throw mismatch }
    return try await prepare(in: library, choices: drawings.map(Choice.saved), epoch: epoch)
  }

  /// Explicit comparison with a native Flow baseline, never a fallback for a
  /// missing, refused, or unapproved second selection.
  package static func prepare(in library: DrawingLibrary, drawing: DrawingRef, epoch: UUID, flowFirst: Bool) async throws -> Self {
    try await prepare(in: library, choices: [.saved(drawing)], epoch: epoch, flowFirst: flowFirst)
  }

  package static func replay(in library: DrawingLibrary, presentation: StudioPresentation) async throws -> Self {
    try Task.checkCancellation()
    try presentation.validate()
    guard presentation.purpose != .privateOnly else { throw mismatch }
    var choices = [Choice]()
    var flowFirst: Bool?
    for (index, candidate) in presentation.candidates.enumerated() {
      switch candidate.source {
      case .saved(let ref): choices.append(.saved(ref))
      case .flow: flowFirst = index == 0
      // A vote does not keep the unsaved ink. A digest cannot reconstruct it.
      case .draft, .member: throw mismatch
      }
    }
    let result = try await prepare(in: library, choices: choices, epoch: presentation.epoch,
      flowFirst: flowFirst, replay: presentation)
    guard result.presentation == presentation else { throw mismatch }
    return result
  }

  private enum Choice {
    case saved(DrawingRef)
    case draft(Draft)
  }

  private static func prepare(in library: DrawingLibrary, choices: [Choice], epoch: UUID,
    flowFirst: Bool? = nil, replay: StudioPresentation? = nil) async throws -> Self {
    guard choices.count == (flowFirst == nil ? 2 : 1) else { throw mismatch }
    var sides = [Side]()
    var first: StudioArtistProof.Verified?
    for choice in choices {
      try Task.checkCancellation()
      let value: StudioArtistProof.Verified
      let candidate: StudioPresentation.Candidate
      switch choice {
      case .saved(let reference):
        value = try await StudioArtistProof.resolve(in: library, drawing: reference)
        guard value.input.record.supportsSourceProjection, value.drawing.reference == reference else { throw mismatch }
        let producer = value.drawing.producer
        let legacy = replay.map { $0.rubric != StudioPresentation.questionRevision } ?? false
        candidate = .init(id: reference.revision, attempt: value.attempt,
          source: .saved(reference), priorPreview: true,
          artist: legacy ? nil : ArtistIdentity(artist: producer.id, revision: producer.version),
          receipt: legacy ? nil : producer.record)
      case .draft(let draft):
        value = try await StudioArtistProof.resolve(in: library, draft: draft)
        candidate = .init(id: value.attempt, attempt: value.attempt,
          source: .draft, priorPreview: true, artist: draft.provenance.identity, receipt: value.drawing.producer.record)
      }
      if let first {
        guard value.context == first.context, value.png == first.png else { throw mismatch }
      } else { first = value }
      sides.append(.init(candidate: candidate, drawing: value.drawing, input: value.input))
    }
    guard let first else { throw mismatch }
    if let replay, replay.context != first.context { throw mismatch }
    if let flowFirst {
      try await addFlow(to: &sides, context: first.context, raster: first.raster, input: first.input,
        first: flowFirst, replay: replay)
    }
    let pair = try render(sides, in: library, context: first.context, raster: first.raster, epoch: epoch, replay: replay)
    guard pair.referencePNG == first.png else { throw mismatch }
    return pair
  }

  /// Only a sealed comparison can issue a ballot. Recheck replaceable Library
  /// evidence in the same actor turn that commits the exposure and decision.
  func validateForDecision(in library: isolated DrawingLibrary) throws {
    guard self.library === library else { throw StudioDecisionError.invalidProof }
    do {
      for side in sides {
        switch side.candidate.source {
        case .saved(let ref):
          let proof = try StudioArtistProof.approval(ref, in: library)
          guard proof.attempt == side.candidate.attempt, proof.context == presentation.context,
            proof.drawing.programDigest == side.drawing.programDigest else { throw Self.mismatch }
        case .draft:
          guard side.drawing.reference == nil, side.drawing.producer.record == side.candidate.receipt,
            side.input.photo.reference == presentation.context.photo else { throw Self.mismatch }
          try StudioArtists.validateInvocation(side.drawing, input: side.input.reference, attempt: side.candidate.attempt,
            budget: presentation.context.budget, size: presentation.context.requestedSize)
        case .member: throw Self.mismatch
        case .flow: break
        }
      }
    } catch { throw StudioDecisionError.invalidProof }
  }

  private static func addFlow(to sides: inout [Side], context: StudioComparisonContext, raster: PortraitRaster,
    input: FrozenImageInputRecord, first: Bool, replay: StudioPresentation?) async throws {
    let previous = replay?.candidates[first ? 0 : 1]
    let attempt = previous?.attempt ?? UUID()
    let revision: String
    if let previous {
      guard case .flow(let recorded) = previous.source else { throw mismatch }
      revision = recorded
    } else { revision = try PortraitFlowDrawingProducer.matchedRevision }
    let draft = try await StudioArtists.flow.make().matchedFlow(retainedInput: input, raster: raster,
      style: context.style, size: context.requestedSize, target: context.target, budget: context.budget,
      attempt: .sample(attempt), replayRevision: revision)
    let candidate = StudioPresentation.Candidate(id: attempt, attempt: attempt,
      source: .flow(revision: revision), priorPreview: previous?.priorPreview ?? false)

    let request = draft.provenance
    guard request.attempt == .sample(candidate.attempt), request.budget == context.budget,
      request.target == context.target, request.requestedSize == context.requestedSize else {
      throw mismatch
    }
    sides.insert(Side(candidate: candidate, drawing: draft.drawing, input: input), at: first ? 0 : 1)
  }

  private static func render(_ sides: [Side], in library: DrawingLibrary, context: StudioComparisonContext, raster: PortraitRaster,
    epoch: UUID, replay: StudioPresentation? = nil, purpose: StudioPresentation.Purpose = .ordinary) throws -> Self {
    try Task.checkCancellation()
    // Bind each revision to the question before handing the compiled programs
    // to the common comparison gate. No source can supply its own display size.
    let units = try context.units
    for side in sides {
      try side.drawing.capabilities.requireArtworkReview()
      guard side.drawing.input == .present(side.input.reference), side.drawing.units == units else { throw mismatch }
    }
    let rendered = try StudioPresentation.make(context: context, epoch: epoch, candidates: sides.map(\.candidate),
      programs: sides.map(\.drawing.program), inputs: sides.map(\.input),
      id: replay?.id ?? UUID(), purpose: replay?.purpose ?? purpose, replaying: replay)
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
        source: original.source, priorPreview: true, artist: original.artist, receipt: original.receipt)
      return Side(candidate: candidate, drawing: side.drawing, input: side.input)
    }
    return try Self.render(repeated, in: library, context: presentation.context, raster: raster, epoch: epoch,
      purpose: diagnostic ? .diagnostic : .ordinary)
  }

  package func saveFlow(in library: DrawingLibrary, intent: DrawingLibraryRetentionIntent,
    title: String) async throws -> DrawingRef {
    guard library === self.library, presentation.purpose == .ordinary, let flow = sides.first(where: {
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
