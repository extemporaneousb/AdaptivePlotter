import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Comparison of locally authored Drawing revisions")
struct StudioSavedComparisonTests {
  private struct Rule: Artist {
    struct Settings: Codable, Sendable {
      let field: Size2<FieldSpace>
      let style: StrokeStyle
      let y: Double
    }

    func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) throws -> StrokeDocument {
      let settings = request.settings
      var document = try StrokeDocumentBuilder(id: ProgramID(), fieldExtent: settings.field,
        source: .init(kind: request.identity.artist, sourceIdentifier: "line"))
      try document.appendStroke([.init(x: 10, y: settings.y), .init(x: 75, y: settings.y)], style: settings.style)
      return document.document()
    }
  }

  func crop(_ index: Int, in library: DrawingLibrary) async throws -> StudioPreparedPhoto {
    let data = FlowAuthoringFixture.image(index)
    let ref = try await StudioPhotoStore(library: library).addPhoto(data: data, title: "Comparison fixture")
    let photo = try await library.photo(ref)
    return try await PortraitAuthoringRenderer().preparedCrop(photo: photo, data: data,
      options: .init(cropToFace: false, removeBackground: false), displayedRaster: nil)
  }

  func draft(_ y: Double, crop: StudioPreparedPhoto, style: StrokeStyle = StudioArtists.referenceStyle,
    artist: String = "example.rule", budget: ArtistBudget = StudioComparisonContext.limits,
    size: Size2<MachineSpace>? = nil) async throws -> StudioComparison.Draft {
    let request = ArtistRequest(input: .image(crop.input), requestedSize: size,
      settings: Rule.Settings(field: crop.field, style: style, y: y),
      identity: .init(artist: artist, revision: "1"), attempt: .sample(UUID()),
      budget: budget)
    return try await StudioArtists.draw(Rule(), request: request, style: style, input: crop)
  }

  func sample(_ library: DrawingLibrary) async throws -> (StudioPreparedPhoto, [StudioComparison.Draft]) {
    let photo = try await crop(4, in: library)
    let first = try await draft(20, crop: photo, artist: "example.first")
    let second = try await draft(60, crop: photo, artist: "example.second")
    return (photo, [first, second])
  }

  private func save(_ y: Double, crop: StudioPreparedPhoto, style: StrokeStyle, in library: DrawingLibrary,
    withProof: Bool = true, budget: ArtistBudget = StudioComparisonContext.limits,
    size: Size2<MachineSpace>? = nil) async throws -> DrawingRef {
    let draft = try await draft(y, crop: crop, style: style, budget: budget, size: size)
    if withProof {
      return try await StudioArtistProof.retain(draft, in: library, title: "Rule", intent: .init())
    }
    return try await library.retain(draft.drawing, reason: "unwitnessed", closure: .init(input: crop.frozen)).reference
  }

  @Test("A changed crop cannot claim a verified input using the original matrices and reference")
  func substitutedCrop() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let photo = try await crop(4, in: library)
    let g = photo.input.geometry
    let geometry = try ArtistImageGeometry(sourceWidth: g.sourceWidth, sourceHeight: g.sourceHeight,
      cropX: g.cropX, cropY: g.cropY, cropWidth: g.cropWidth / 2, cropHeight: g.cropHeight,
      orientedSourceToInput: g.orientedSourceToInput, encodedSourceToInput: g.encodedSourceToInput,
      encodedEXIFOrientation: g.encodedEXIFOrientation, inputToField: g.inputToField)
    let altered = ArtistImageInput(bytes: photo.input.bytes, geometry: geometry, reference: photo.input.reference)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let request = ArtistRequest(input: .image(altered), settings: Rule.Settings(field: photo.field, style: style, y: 20),
      identity: .init(artist: "example.rule", revision: "1"), attempt: .sample(UUID()), budget: .comparison)
    await #expect(throws: DrawingExchangeError.self) {
      try await StudioArtists.draw(Rule(), request: request, style: style, input: photo)
    }
    #expect(try await library.drawings().entries.isEmpty)
    await library.closeLibrary()
  }

  @Test("Both comparison positions enforce the same physical limits and render the requested size")
  func matchedSize() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let photo = try await crop(4, in: library)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let input = photo.frozen
    let reference = try StudioComparisonContext(input: input, field: photo.field, style: style, requestedSize: nil)
    let small = try StudioComparisonContext(input: input, field: photo.field, style: style,
      requestedSize: .init(width: photo.field.width / 2, height: photo.field.height / 2))
    let saved = try await save(40, crop: photo, style: style, in: library, size: small.requestedSize)
    let anchor = try await library.drawing(saved)
    let attempt = UUID()
    let baseline = StudioPresentation.Candidate(id: attempt, attempt: attempt,
      source: .flow(revision: "fixture"), priorPreview: false)
    let retained = StudioPresentation.Candidate(id: saved.revision, attempt: UUID(),
      source: .saved(saved), priorPreview: true,
      artist: .init(artist: anchor.producer.id, revision: anchor.producer.version), receipt: anchor.producer.record)
    func candidate(length: Double) throws -> DrawingProgram {
      var builder = try StrokeDocumentBuilder(id: ProgramID(), fieldExtent: photo.field,
        source: .init(kind: "fixture", sourceIdentifier: "stroke"))
      try builder.appendStroke([.init(x: 10, y: 10), .init(x: 10 + length, y: 10)], style: style)
      return try StrokeCompiler.compile(builder.document())
    }
    let short = try candidate(length: 0.6)
    _ = try StudioPresentation.geometry(short, context: reference)
    #expect(throws: ArtistArtwork.Refusal.detail(1)) {
      try StudioPresentation.geometry(short, context: small)
    }
    for first in [false, true] {
      #expect(throws: ArtistArtwork.Refusal.detail(1)) {
        try StudioPresentation.make(context: small, epoch: UUID(),
          candidates: first ? [baseline, retained] : [retained, baseline],
          programs: first ? [short, anchor.program] : [anchor.program, short], inputs: [input, input])
      }
    }
    let safe = try candidate(length: 50)
    let rendered = try StudioPresentation.make(context: small, epoch: UUID(),
      candidates: [baseline, retained], programs: [safe, anchor.program], inputs: [input, input])
    let expected = try ArtistArtwork(safe, heightMM: photo.field.height / 2)
    #expect(try rendered.images[0] == expected.referencePNG())
    #expect(try rendered.images[0] != ArtistArtwork(safe).referencePNG())
    #expect(try rendered.images[1] == ArtistArtwork(drawing: anchor).referencePNG())
    await library.closeLibrary()
  }

  @Test("A saved local drawing can anchor a matched Flow comparison through cold replay")
  func matchedFlow() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let photo = try await crop(4, in: library)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let ref = try await save(30, crop: photo, style: style, in: library)
    let drawing = try await library.drawing(ref)
    let pair = try await StudioComparison.prepare(in: library, drawing: ref, epoch: UUID(), flowFirst: true)
    await library.closeLibrary()
    guard case .flow = pair.presentation.candidates[0].source else {
      Issue.record("Missing matched Flow")
      return
    }
    #expect(pair.presentation.candidates[1].source == .saved(ref))
    #expect(pair.programs[1] == drawing.program)
    #expect(pair.referencePNG == photo.png)
    let cold = DrawingLibrary(directoryURL: root)
    try await cold.open()
    let replay = try await StudioComparison.replay(in: cold, presentation: pair.presentation)
    #expect(replay.programs == pair.programs && replay.images == pair.images)
    #expect(try await cold.drawings(in: .photo(pair.presentation.context.photo)).entries.map(\.reference) == [ref])
    await cold.closeLibrary()
  }

  @Test("A second saved side requires the same prepared input, pen and local context proof")
  func constraints() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let photo = try await crop(1, in: library), other = try await crop(2, in: library)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let otherStyle = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let a = try await save(10, crop: photo, style: style, in: library)
    let otherPen = try await save(25, crop: photo, style: otherStyle, in: library)
    let otherPhoto = try await save(25, crop: other, style: style, in: library)
    let unproven = try await save(50, crop: photo, style: style, in: library, withProof: false)
    let otherSize = try await save(40, crop: photo, style: style, in: library,
      size: .init(width: photo.field.width * 0.8, height: photo.field.height * 0.8))
    let otherBudget = try await save(35, crop: photo, style: style, in: library, budget: .standard)
    #expect(try await library.drawing(unproven).capabilities.supported.contains(.preview))
    for drawings in [[a], [a, a], [a, otherPen], [a, otherPhoto], [a, otherSize], [a, otherBudget],
      [a, unproven], [unproven, a]] {
      await #expect(throws: DrawingExchangeError.self) {
        try await StudioComparison.prepare(in: library, drawings: drawings, epoch: UUID())
      }
    }
    await library.closeLibrary()
  }

  @Test("Cold replay checks exact revision order and original attempts before accepting a decision")
  func replay() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let photo = try await crop(3, in: library)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let a = try await save(10, crop: photo, style: style, in: library)
    let b = try await save(75, crop: photo, style: style, in: library)
    let pair = try await StudioComparison.prepare(in: library, drawings: [b, a], epoch: UUID())
    let proof = pair.presentation
    #expect(proof.candidates.map(\.id) == [b.revision, a.revision])
    let exposure = try proof.displayed(images: pair.images, reference: pair.referencePNG, epoch: proof.epoch)
    let reverse = try pair.reversed(exposure: exposure, epoch: UUID())
    await library.closeLibrary()
    let cold = DrawingLibrary(directoryURL: root)
    try await cold.open()
    let repeated = try await StudioComparison.replay(in: cold, presentation: reverse.presentation)
    #expect(repeated.images == Array(pair.images.reversed()))
    let original = try await StudioComparison.replay(in: cold, presentation: proof)
    let store = StudioDecisionStore(library: cold)
    let decision = try await store.record(pair: original, exposure: exposure, vote: .preferSecond,
      predecessor: nil, id: UUID())
    #expect(decision.winner == a.revision)
    let history = try await store.history(for: proof.context.photo, verifying: true)
    #expect(history.eligible == [decision])
    let ballot = try #require(history.ballots.first)
    #expect(ballot.a != ballot.b && ballot.summary == "Preferred \(ballot.b) over \(ballot.a)")

    let first = proof.candidates[0]
    let changed = StudioPresentation.Candidate(id: first.id, attempt: UUID(), source: first.source,
      priorPreview: true, artist: first.artist, receipt: first.receipt)
    for (candidates, programs, purpose) in [
      ([changed, proof.candidates[1]], pair.programs, StudioPresentation.Purpose.ordinary),
      (proof.candidates, Array(pair.programs.reversed()), .ordinary),
      (proof.candidates, pair.programs, .privateOnly)
    ] {
      let substitution = try StudioPresentation.make(context: proof.context, epoch: proof.epoch,
        candidates: candidates, programs: programs, inputs: [photo.frozen, photo.frozen], id: proof.id,
        purpose: purpose)
      try substitution.presentation.validate()
      await #expect(throws: DrawingExchangeError.self) {
        try await StudioComparison.replay(in: cold, presentation: substitution.presentation)
      }
    }
    await cold.closeLibrary()
  }

  @Test("Replacing a local invocation cannot authorize a fresh pair or a vote on an open pair")
  func tamperedInvocation() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let photo = try await crop(4, in: library)
    let style = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID())
    let a = try await save(20, crop: photo, style: style, in: library)
    let b = try await save(60, crop: photo, style: style, in: library)
    let pair = try await StudioComparison.prepare(in: library, drawings: [a, b], epoch: UUID())
    let proof = pair.presentation
    let exposure = try proof.displayed(images: pair.images, reference: pair.referencePNG, epoch: proof.epoch)

    // Change only the attempt UUID. Preserve exact artwork, crop and receipt bytes.
    let rows = try await library.records(kind: "studio.artist.invocation.v1")
    let row = try #require(rows.first { $0.drawings == [a] })
    let original = String(decoding: row.payload, as: UTF8.self)
    let forged = original.replacingOccurrences(of: proof.candidates[0].attempt.uuidString, with: UUID().uuidString)
    try #require(forged != original)
    try await library.commitRecords([.init(kind: row.kind, id: row.id, payload: Data(forged.utf8),
      drawings: row.drawings, photos: row.photos, inputs: row.inputs)])
    await #expect(throws: DrawingExchangeError.self) {
      try await StudioComparison.prepare(in: library, drawings: [a, b], epoch: UUID())
    }
    let store = StudioDecisionStore(library: library)
    await #expect(throws: StudioDecisionError.self) {
      try await store.record(pair: pair, exposure: exposure, vote: .preferFirst, predecessor: nil, id: UUID())
    }
    #expect(try await store.history(for: proof.context.photo).events.isEmpty)
    await library.closeLibrary()
  }
}
