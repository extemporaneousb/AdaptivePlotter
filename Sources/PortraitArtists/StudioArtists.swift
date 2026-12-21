import Foundation
import PlotterModel
import PortraitCore

/// An in-memory handoff. Private request fields never become an ordinary
/// Library record by encoding this object. Retention takes only the Drawing,
/// its concrete dependencies and, when necessary, the exact prepared input.
package struct StudioArtistDraft<Evidence: Sendable>: Sendable {
  package let drawing: Drawing
  package let artifacts: Evidence
  package let provenance: ArtistProvenance
  package let pendingInput: FrozenImageInputRecord?
  package let dependencies: [DrawingRef]
  package let use: ArtistCapture.Use

  package init(drawing: Drawing, artifacts: Evidence, provenance: ArtistProvenance,
    pendingInput: FrozenImageInputRecord? = nil, dependencies: [DrawingRef] = [],
    use: ArtistCapture.Use = .executed) throws {
    guard let route = StudioArtists.artwork.first(where: { $0.id == provenance.identity.artist }) else {
      throw DrawingExchangeError.invalidProducer(drawing.producer.id)
    }
    try self.init(drawing: drawing, artifacts: artifacts, provenance: provenance, route: route,
      pendingInput: pendingInput, dependencies: dependencies, use: use)
  }

  fileprivate init(drawing: Drawing, artifacts: Evidence, provenance: ArtistProvenance,
    route: StudioArtists.Descriptor?, pendingInput: FrozenImageInputRecord?, dependencies: [DrawingRef],
    use: ArtistCapture.Use) throws {
    let fail = DrawingExchangeError.invalidProducer(drawing.producer.id)
    let program = drawing.program
    guard drawing.producer.id == provenance.identity.artist,
      drawing.producer.version == (route?.revision ?? provenance.identity.revision),
      drawing.reference == nil, !program.strokes.isEmpty, Set(dependencies).count == dependencies.count else { throw fail }
    if route == StudioArtists.flow.descriptor {
      guard drawing.capabilities.producerVerified,
        [PortraitFlowRenderer.legacyRevision, PortraitFlowRenderer.markRevision].contains(provenance.identity.revision)
        else { throw fail }
    } else if drawing.producer.version != provenance.identity.revision { throw fail }
    switch drawing.parent {
    case .present(let parent): guard dependencies.first == parent else { throw fail }
    case .none: guard dependencies.isEmpty else { throw fail }
    case .unavailable: throw fail
    }
    let budget = provenance.budget
    let target = provenance.target
    try ArtistHost.validateBudget(StrokeCompiler.decompile(program), budget: budget, target: target)
    if let target {
      guard target.field == program.fieldExtent, provenance.requestedSize == target.intendedSize else { throw fail }
    }
    switch provenance.input {
    case .blank:
      guard route?.availability(.blank).ready != false, drawing.input == .none, pendingInput == nil else { throw fail }
    case .image(let digest, let geometry, let reference):
      guard route?.availability(.photo).ready != false, drawing.input == reference else { throw fail }
      if case .present = reference {} else {
        guard route == StudioArtists.flow.descriptor, case .unavailable(_, nil) = reference else { throw fail }
      }
      if let pendingInput {
        guard reference == .present(pendingInput.reference),
          pendingInput.photo.record.original.object == digest,
          pendingInput.record.photo == pendingInput.photo.reference,
          geometry.encodedSourceToInput == pendingInput.record.sourceToInput,
          geometry.inputToField == pendingInput.record.inputToField else { throw fail }
      }
    case .unavailable: throw fail
    }
    self.drawing = drawing
    self.artifacts = artifacts
    self.provenance = provenance
    self.pendingInput = pendingInput
    self.dependencies = dependencies
    self.use = use
  }
}

package enum StudioArtists {
  package enum Context: Sendable, Equatable {
    case blank, photo, verifying, missing, staleTarget, missingRuntime
  }
  package enum Availability: Equatable, Sendable {
    case ready, pending, unavailable(String)
    package var ready: Bool { self == .ready }
  }

  package struct Descriptor: Identifiable, Hashable, Sendable {
    package let id: String
    package let revision: String
    package let title: String
    package let help: String
    package let symbol: String
    package let accessibilityID: String
    enum Input { case blank, photo, either }
    let input: Input

    package func availability(_ context: Context) -> Availability {
      switch context {
      case .blank: input == .photo ? .unavailable("Select a prepared photo first.") : .ready
      case .photo: input == .blank ? .unavailable("This action needs a blank field.") : .ready
      case .verifying: .pending
      case .missing: .unavailable("The selected photo is unavailable.")
      case .staleTarget: .unavailable("Refresh the drawing target before continuing.")
      case .missingRuntime: .unavailable("The required artist runtime is unavailable.")
      }
    }
  }

  /// Discovery enumerates descriptors only. Opening a registration creates
  /// its typed implementation and never falls back to a different artist.
  package struct Route<Handler: Sendable>: Sendable {
    package let descriptor: Descriptor
    let bind: @Sendable (ArtistHost) -> Handler
    package func make(host: ArtistHost = .shared) -> Handler { bind(host) }
  }

  /// The application supplies text bytes or an approved, bounded transport.
  /// The host, compilation and identity checks are common to both.
  package struct Document<Settings: Codable & Sendable>: Sendable {
    let descriptor: Descriptor
    let host: ArtistHost

    package func draw<A: Artist>(_ artist: A, request: ArtistRequest<Settings>) async throws -> ArtistResult
      where A.Settings == Settings {
      let context: Context
      switch request.input {
      case .blank: context = .blank
      case .image: context = .photo
      case .unavailable: context = .missing
      }
      guard descriptor.availability(context).ready, request.identity.artist == descriptor.id,
        request.identity.revision == descriptor.revision else {
        throw DrawingExchangeError.invalidProducer(descriptor.id)
      }
      try Task.checkCancellation()
      return try await host.draw(artist, request: request)
    }
  }

  /// New local artists need only the Artist contract. Catalog entries advertise
  /// built-in UI actions and carry special provenance for existing producers.
  /// Only the host may issue a draft. The portable receipt contains no source
  /// pixels, instructions, settings, target readback or application credentials.
  package static func draw<A: Artist>(_ artist: A, request: ArtistRequest<A.Settings>,
    input: StudioPreparedPhoto? = nil, host: ArtistHost = .shared) async throws -> StudioArtistDraft<ArtistArtwork> {
    let identity = request.identity
    guard isIndependent(identity) else { throw DrawingExchangeError.invalidProducer(identity.artist) }
    let link: SourceLink<ImageInputRef>
    switch (request.input, input) {
    case (.blank, nil): link = .none
    case (.image(let image), .some(let photo)):
      guard image.reference == .present(photo.frozen.reference), image.digest == photo.input.digest,
        image.geometry == photo.input.geometry else { throw DrawingExchangeError.mismatchedParent }
      link = image.reference
    default: throw DrawingExchangeError.mismatchedParent
    }
    let result = try await host.draw(artist, request: request)
    let program = try result.requireProgram()
    if let input, program.fieldExtent != input.field { throw DrawingExchangeError.mismatchedParent }
    if let size = request.requestedSize {
      guard abs(size.width - size.height * program.fieldExtent.width / program.fieldExtent.height) <= 1e-8
        else { throw ArtistArtwork.Refusal.scale }
    }
    let artwork = try ArtistArtwork(program, heightMM: request.requestedSize?.height, target: request.target)
    let units = try DrawingUnits(intendedPhysicalFieldMM: request.requestedSize.map {
      try Size2<FieldSpace>(width: $0.width, height: $0.height)
    })
    let receipt = try artistReceipt(result.provenance, program: program)
    let drawing = try Drawing(program: program, input: link, parent: .none, producer: receipt, units: units)
    return try StudioArtistDraft(drawing: drawing, artifacts: artwork, provenance: result.provenance,
      route: nil, pendingInput: input?.frozen, dependencies: [], use: result.use)
  }

  private static func isIndependent(_ identity: ArtistIdentity) -> Bool {
    // Menu changes must not invalidate a previously saved local artist.
    !identity.artist.isEmpty && !identity.artist.hasPrefix("adaptiveplotter.") && !identity.revision.isEmpty
  }

  /// A saved comparison must be able to recheck its original conditions
  /// without access to the private instructions or the artist implementation.
  private struct Invocation: Codable {
    let input: ImageInputRef
    let attempt: UUID
    let budget: ArtistBudget
    let size: Size2<MachineSpace>?

    var digest: ExchangeDigest {
      get throws { .hash(try DrawingArtifactCoding.encoder().encode(self)) }
    }
  }

  private struct Receipt: Codable {
    let request: ExchangeDigest
    let program: ExchangeDigest
    let invocation: ExchangeDigest?
  }

  /// Discovery hint only. No decision is accepted without a matching Library record.
  package static func carriesInvocation(_ drawing: Drawing) -> Bool {
    guard case .present = drawing.input, drawing.parent == .none,
      let receipt = try? JSONDecoder().decode(Receipt.self, from: drawing.producer.originalJSON) else { return false }
    return receipt.invocation != nil && receipt.program == ExchangeDigest(drawing.programDigest)
  }

  package static func validateInvocation(_ drawing: Drawing, input: ImageInputRef, attempt: UUID,
    budget: ArtistBudget, size: Size2<MachineSpace>?) throws {
    let producer = drawing.producer
    let receipt = try JSONDecoder().decode(Receipt.self, from: producer.originalJSON)
    let invocation = Invocation(input: input, attempt: attempt, budget: budget, size: size)
    guard isIndependent(.init(artist: producer.id, revision: producer.version)),
      receipt.program == ExchangeDigest(drawing.programDigest), receipt.invocation == (try invocation.digest)
    else { throw DrawingExchangeError.invalidProducer(producer.id) }
  }

  package static func artistReceipt(_ provenance: ArtistProvenance, program: DrawingProgram) throws -> DrawingProducerReceipt {
    guard isIndependent(provenance.identity) else { throw DrawingExchangeError.invalidProducer(provenance.identity.artist) }
    let encoder = DrawingArtifactCoding.encoder()
    var invocation: ExchangeDigest?
    if case .sample(let attempt) = provenance.attempt, case .image(_, _, .present(let input)) = provenance.input,
      provenance.target == nil, provenance.budget == .comparison {
      invocation = try Invocation(input: input, attempt: attempt, budget: provenance.budget, size: provenance.requestedSize).digest
    }
    let record = try Receipt(request: .hash(encoder.encode(provenance)), program: ExchangeDigest(program.contentHash),
      invocation: invocation)
    return try DrawingProducerReceipt(id: provenance.identity.artist, version: provenance.identity.revision,
      recordJSON: encoder.encode(record))
  }

  private static func document<Settings>(_ descriptor: Descriptor) -> Route<Document<Settings>> {
    .init(descriptor: descriptor) { Document(descriptor: descriptor, host: $0) }
  }

  package static let stroke: Route<Document<HandAuthoredStroke.Settings>> = document(.init(
    id: HandAuthoredStroke.producer, revision: "1", title: "Author Stroke",
    help: "Type Stroke text or open a .stroke file on a blank field.",
    symbol: "chevron.left.forwardslash.chevron.right", accessibilityID: "drawing.library.stroke.author", input: .blank))
  package static let codex: Route<Document<CodexStrokeProfile.Settings>> = document(.init(
    id: CodexStrokeProfile.producer, revision: CodexStrokeProfile.revision, title: "Prompt Agent",
    help: "Draft a drawing from a blank field or a prepared crop. Review each request before sending.",
    symbol: "text.bubble", accessibilityID: "drawing.codex.author", input: .either))
  package static let flow = Route(descriptor: Descriptor(
    id: PortraitFlowProducerClaim.producerID, revision: PortraitFlowProducerClaim.version, title: "Native Flow",
    help: "Trace a prepared crop for comparison or redraw a verified Flow recipe at a new size.",
    symbol: "scribble", accessibilityID: "drawing.flow", input: .photo)) { PortraitFlowDrawingProducer(host: $0) }
  package static let population = Route(descriptor: Descriptor(
    id: DrawingProducerReceipt.populationID, revision: "1", title: "Draw",
    help: "Draw different interpretations of this crop on this Mac.",
    symbol: "square.grid.3x2.fill", accessibilityID: "population.generate", input: .photo)) { PopulationNativeProducer(host: $0) }
  package static let artwork = [codex.descriptor, stroke.descriptor, flow.descriptor, population.descriptor]

  static func validate(_ descriptors: [Descriptor]) throws {
    let ids = descriptors.map(\.id) + components.map(\.id)
    guard Set(ids).count == ids.count,
      descriptors.allSatisfy({ !$0.id.isEmpty && !$0.revision.isEmpty }) else {
      throw DrawingExchangeError.malformed("Duplicate or incomplete Studio artist registration")
    }
    try validateComponents()
  }

  package static func guide() throws -> String {
    try validate(artwork)
    let rows = artwork.map { "**\($0.title)** · \($0.help)" }
    return (["# Portrait Studio artist guide"] + rows + ["# Population mark sources", try PopulationMarkSource.guide()])
      .joined(separator: "\n\n")
  }
}
