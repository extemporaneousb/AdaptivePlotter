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
    let fail = DrawingExchangeError.invalidProducer(drawing.producer.id)
    let program = drawing.program
    guard let route = StudioArtists.artwork.first(where: { $0.id == provenance.identity.artist }),
      drawing.producer.id == route.id, drawing.producer.version == route.revision,
      drawing.reference == nil, !program.strokes.isEmpty, Set(dependencies).count == dependencies.count else { throw fail }
    if route == StudioArtists.flow.descriptor {
      guard drawing.capabilities.producerVerified,
        [PortraitFlowRenderer.legacyRevision, PortraitFlowRenderer.markRevision].contains(provenance.identity.revision)
        else { throw fail }
    } else if route.revision != provenance.identity.revision { throw fail }
    switch drawing.parent {
    case .present(let parent): guard dependencies.first == parent else { throw fail }
    case .none: guard dependencies.isEmpty else { throw fail }
    case .unavailable: throw fail
    }
    let budget = provenance.budget
    let target = provenance.target
    guard program.strokes.count <= min(budget.maximumStrokes, target?.budget.maximumStrokes ?? Int.max),
      program.strokes.reduce(0, { $0 + $1.path.points.count }) <= min(budget.maximumPoints, target?.budget.maximumPoints ?? Int.max)
      else { throw fail }
    if let target {
      guard target.field == program.fieldExtent, provenance.requestedSize == target.intendedSize else { throw fail }
    }
    switch provenance.input {
    case .blank:
      guard route.availability(.blank).ready, drawing.input == .none, pendingInput == nil else { throw fail }
    case .image(let digest, let geometry, let reference):
      guard route.availability(.photo).ready, drawing.input == reference else { throw fail }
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

  private static func document<Settings>(_ descriptor: Descriptor) -> Route<Document<Settings>> {
    .init(descriptor: descriptor) { Document(descriptor: descriptor, host: $0) }
  }

  package static let stroke: Route<Document<HandAuthoredStroke.Settings>> = document(.init(
    id: HandAuthoredStroke.producer, revision: "1", title: "Author Stroke",
    help: "Type Stroke text or open a .stroke file on a blank field.",
    symbol: "chevron.left.forwardslash.chevron.right", accessibilityID: "drawing.library.stroke.author", input: .blank))
  package static let codex: Route<Document<CodexStrokeProfile.Settings>> = document(.init(
    id: CodexStrokeProfile.producer, revision: CodexStrokeProfile.revision, title: "Prompt Codex",
    help: "Draft a drawing from a blank field or a prepared crop. Review each request before sending.",
    symbol: "text.bubble", accessibilityID: "drawing.codex.author", input: .either))
  package static let flow = Route(descriptor: Descriptor(
    id: PortraitFlowProducerClaim.producerID, revision: PortraitFlowProducerClaim.version, title: "Native Flow",
    help: "Trace a prepared crop for comparison or redraw a verified Flow recipe at a new size.",
    symbol: "scribble", accessibilityID: "drawing.flow", input: .photo)) { PortraitFlowDrawingProducer(host: $0) }
  package static let population = Route(descriptor: Descriptor(
    id: "adaptiveplotter.population", revision: "1", title: "Generate population",
    help: "Combine marks in a study. Save the exact lines of a selected member.",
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
    return (["# Portrait Studio artist guide"] + rows + ["# Population mark sources", try PopulationArtist.guide()])
      .joined(separator: "\n\n")
  }
}
