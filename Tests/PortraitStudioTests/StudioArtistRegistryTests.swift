import DrawingLibrary
import Foundation
import PlotterModel
@testable import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
@testable import PortraitStudioUI
import SwiftUI
import Testing

@Suite("Studio artist registration and draft admission", .serialized)
struct StudioArtistRegistryTests {
  @Test("Discovering the guide and commands is passive")
  @MainActor func discovery() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let transport = DrawingToolsTransport()
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: .init(library: library), codexTransport: transport)
    let actions = StudioDraftActions(model: browser, route: .constant(.init()), authoring: nil, target: nil, presented: {})
    let before = DrawingWorkDiagnostics.snapshot()
    let storage = DrawingLibraryDiagnostics.shared.snapshot()
    let guide = try StudioArtists.guide()
    let commands = actions.actions
    #expect(commands.map(\.id) == [StudioArtists.codex.descriptor.id, StudioArtists.stroke.descriptor.id])
    #expect(commands.allSatisfy { $0.artist.availability($0.context).ready })
    #expect(Set(StudioArtists.artwork) == Set(StudioArtists.gallery.map(\.descriptor) + [
      StudioArtists.flow.descriptor, StudioArtists.codex.descriptor, StudioArtists.stroke.descriptor]))
    for route in StudioArtists.artwork {
      #expect(guide.contains(route.title))
      #expect(route.availability(.verifying) == .pending)
      for invalid in [StudioArtists.Context.missing, .missingRuntime, .staleTarget] {
        guard case .unavailable(let reason) = route.availability(invalid), !reason.isEmpty else {
          Issue.record("Missing refusal reason for \(route.id)")
          continue
        }
      }
    }
    #expect(!StudioArtists.flow.descriptor.availability(.blank).ready)
    for artist in StudioArtists.gallery {
      #expect(!artist.descriptor.availability(.blank).ready)
      #expect(artist.descriptor.availability(.photo).ready)
    }
    #expect(!StudioArtists.stroke.descriptor.availability(.photo).ready)
    #expect(StudioArtists.codex.descriptor.availability(.photo).ready)
    #expect(throws: DrawingExchangeError.self) {
      try StudioArtists.validate(StudioArtists.artwork + [StudioArtists.flow.descriptor])
    }
    #expect(await transport.requests.isEmpty)
    #expect(DrawingWorkDiagnostics.snapshot() == before)
    #expect(DrawingLibraryDiagnostics.shared.delta(since: storage).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: root.path))
    await library.closeLibrary()
  }

  private struct Fixture: Artist {
    typealias Settings = HandAuthoredStroke.Settings
    let bytes: Data
    func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) throws -> StrokeDocument {
      try request.settings.parse(bytes)
    }
  }

  @Test("Repeated geometry can reuse compilation while each authoring attempt remains distinct")
  func substitute() async throws {
    let host = ArtistHost()
    let registration = StudioArtists.stroke
    let artist = registration.make(host: host)
    let fixture = Fixture(bytes: Data(StrokeAuthoring.example.utf8))
    let settings = HandAuthoredStroke.Settings(programID: ProgramID(),
      style: try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID()))
    func request(_ input: ArtistInput = .blank, _ id: String? = nil) -> ArtistRequest<HandAuthoredStroke.Settings> {
      .init(input: input, settings: settings, identity: .init(artist: id ?? registration.descriptor.id,
        revision: registration.descriptor.revision), attempt: .sample(UUID()))
    }
    let first = try await artist.draw(fixture, request: request())
    let second = try await artist.draw(fixture, request: request())
    #expect(first.provenance.attempt != second.provenance.attempt)
    #expect(try first.requireProgram() == second.requireProgram())
    guard case .compilerReplay = second.use else { Issue.record("Missing compiler replay"); return }
    await #expect(throws: DrawingExchangeError.self) {
      try await artist.draw(fixture, request: request(.unavailable(reason: "Missing selection")))
    }
    await #expect(throws: DrawingExchangeError.self) {
      try await artist.draw(fixture, request: request(.blank, StudioArtists.codex.descriptor.id))
    }
    let counts = await host.statistics()
    #expect(counts.compilations == 1 && counts.cacheHits == 1)
    let wrongProducer = try Drawing(program: first.requireProgram(), input: .none, parent: .none,
      producer: .init(id: "example.other", version: "1", recordJSON: Data("{}".utf8)))
    #expect(!wrongProducer.capabilities.producerVerified)
    #expect(throws: DrawingExchangeError.self) {
      _ = try DrawingAdmission.produced(program: wrongProducer.program, input: .none, parent: .none,
        producer: wrongProducer.producer, units: wrongProducer.units, validator: { _, _ in })
    }
    #expect(throws: DrawingExchangeError.self) {
      _ = try StudioArtistDraft(drawing: wrongProducer, artifacts: (), provenance: first.provenance)
    }
  }
}
