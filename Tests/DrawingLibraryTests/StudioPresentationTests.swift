import DrawingLibrary
import Foundation
import PlotterModel
import PortraitCore
import Testing

@Suite("Studio ordered reference presentation")
struct StudioPresentationTests {
  private struct Fixture {
    let photo: FrozenPhotoRecord
    let input: FrozenImageInputRecord
    let context: StudioComparisonContext
    let epoch = UUID()
    let member = UUID(), attempt = UUID()
    let style: StrokeStyle
    let field: Size2<FieldSpace>

    init() throws {
      let fixture = try DrawingLibraryPhotoFixture()
      photo = fixture.photo
      input = fixture.input
      style = try .init(nominalLineWidth: 0.006, penProfileID: PenProfileID())
      field = try .init(width: 1, height: 1)
      context = try .init(input: input, field: field, style: style, requestedSize: nil)
    }

    var candidates: [StudioPresentation.Candidate] {
      [.init(id: member, attempt: UUID(), source: .member(round: UUID(), member: member,
        pool: .hash(Data([0x12])), indices: [17]), priorPreview: true),
       .init(id: attempt, attempt: attempt, source: .flow(revision: "flow-edge-v1"), priorPreview: false)]
    }

    func inputCopy(shift: Double = 0, alpha: UInt8 = 255, luma: UInt8 = 64) throws -> FrozenImageInputRecord {
      try DrawingImageRecords.input(identity: .init(issuer: photo.reference.issuer), photo: photo,
        raster: .gray8(Data([0, luma, 128, 255]), width: 2, height: 2), width: 2, height: 2,
        orientation: "up", sourceToInput: ExchangeTransform([1,0,shift,0,1,0,0,0,1]),
        inputToField: input.record.inputToField, mask: .present(.gray8(Data([alpha,0,255,0]), width: 2, height: 2)),
        operations: [.init(kind: "identity", parametersJSON: Data("{}".utf8)),
          .init(kind: "mask", parametersJSON: Data(#"{"coverage":"alternating synthetic mask"}"#.utf8))],
        preparation: .init(id: "example.dx07-preparation", version: "1",
          recordJSON: Data(#"{"profile":"example.dx07-preparation/1"}"#.utf8)))
    }

    func program(_ id: UUID, y: Double, style: StrokeStyle? = nil, count: Int = 1, points: Int = 2) throws -> DrawingProgram {
      let path = try Polyline<FieldSpace>(points: (0..<points).map {
        try Point2(x: Double($0) / Double(points - 1), y: y)
      })
      let strokes = (0..<count).map {
        LogicalStroke(id: StrokeID(), path: path, style: style ?? self.style, ordering: UInt32($0))
      }
      return try DrawingProgram(id: ProgramID(id), fieldExtent: field, strokes: strokes,
        source: .init(kind: "fixture", sourceIdentifier: "synthetic-mark"))
    }
  }

  @Test("Only the occurrence may differ across identical prepared inputs")
  func exactCrop() throws {
    let f = try Fixture()
    let copy = try f.inputCopy()
    #expect(copy.reference != f.input.reference)
    try f.context.validate(input: copy)
    for changed in [try f.inputCopy(alpha: 127), try f.inputCopy(shift: 0.5), try f.inputCopy(luma: 127)] {
      #expect(throws: CorpusError.self) { try f.context.validate(input: changed) }
    }
    #expect(throws: CorpusError.self) {
      try StudioComparisonContext(input: f.input, field: .init(width: 2, height: 1), style: f.style, requestedSize: nil)
    }
    let bytes = try DrawingArtifactCoding.encoder().encode(f.context)
    let object = try ExchangeJSON.validate(bytes)
    #expect(object["prompt"] == nil && object["assets"] == nil)
    #expect(f.context.target == nil && f.context.appearance == .unknown)
    #expect(f.context.budget == ArtistBudget(maximumStrokes: 1500, maximumPoints: 20000, maximumFeedbackCalls: 0))
  }

  @Test("Exposure pins ordered decoded pixels, exact geometry, stable identity and selection epoch")
  func exposure() throws {
    let f = try Fixture(), candidates = f.candidates
    let programs = try [f.program(f.member, y: 0.25), f.program(UUID(), y: 0.75)]
    let inputs = try [f.input, f.inputCopy()]
    let pair = try StudioPresentation.make(context: f.context, epoch: f.epoch, candidates: candidates,
      programs: programs, inputs: inputs)
    let p = pair.presentation
    #expect(!p.aliases)
    let exposure = try p.displayed(images: pair.images, reference: pair.reference, epoch: f.epoch)
    let bytes = try DrawingArtifactCoding.encoder().encode(p)
    let reopened = try JSONDecoder().decode(StudioPresentation.self, from: bytes)
    #expect(reopened == p && bytes.count < 8_192)
    try reopened.validate(exposure: exposure, epoch: f.epoch)
    var receipt = try ExchangeJSON.validate(DrawingArtifactCoding.encoder().encode(exposure))
    receipt["id"] = UUID().uuidString
    let forged = try JSONDecoder().decode(StudioPresentation.Exposure.self,
      from: JSONSerialization.data(withJSONObject: receipt))
    #expect(throws: CorpusError.self) { try p.validate(exposure: forged, epoch: f.epoch) }
    #expect(throws: CorpusError.self) { try p.validate(exposure: exposure, epoch: UUID()) }
    #expect(throws: CorpusError.self) { try p.displayed(images: pair.images, reference: Data(), epoch: f.epoch) }
    #expect(throws: CorpusError.self) { try p.displayed(images: Array(pair.images.reversed()), reference: pair.reference, epoch: f.epoch) }
    #expect(throws: CorpusError.self) { try p.displayed(images: pair.images, reference: pair.reference, epoch: UUID()) }
    let reversed = try StudioPresentation.make(context: f.context, epoch: f.epoch,
      candidates: Array(candidates.reversed()), programs: Array(programs.reversed()), inputs: Array(inputs.reversed()),
      id: p.id, purpose: .diagnostic)
    #expect(throws: CorpusError.self) { try reversed.presentation.validate(exposure: exposure, epoch: f.epoch) }
    let substituted = try StudioPresentation.make(context: f.context, epoch: f.epoch, candidates: candidates,
      programs: [programs[0], f.program(UUID(), y: 0.6)], inputs: inputs, id: p.id)
    #expect(throws: CorpusError.self) { try substituted.presentation.validate(exposure: exposure, epoch: f.epoch) }
    var object = try ExchangeJSON.validate(bytes)
    var facts = try #require(object["facts"] as? [String: Any])
    facts["candidates"] = Array(try #require(facts["candidates"] as? [Any]).reversed())
    object["facts"] = facts
    let changed = try JSONDecoder().decode(StudioPresentation.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(throws: CorpusError.self) { try changed.validate() }
  }

  @Test("Aliases follow rendered marks across distinct stroke and attempt identities")
  func aliasesAndBudget() throws {
    let f = try Fixture(), first = try f.program(f.member, y: 0.25)
    func pair(_ other: DrawingProgram) throws -> StudioPresentation {
      try StudioPresentation.make(context: f.context, epoch: f.epoch, candidates: f.candidates,
        programs: [first, other], inputs: [f.input, f.input]).presentation
    }
    let same = try pair(f.program(UUID(), y: 0.25))
    #expect(same.aliases && same.commitments[0].program != same.commitments[1].program)
    #expect(same.commitments[0].geometry != same.commitments[1].geometry)
    let otherPen = try StrokeStyle(nominalLineWidth: f.style.nominalLineWidth, penProfileID: PenProfileID())
    #expect(throws: CorpusError.self) { try pair(f.program(UUID(), y: 0.5, style: otherPen)) }
    #expect(throws: CorpusError.self) { try pair(f.program(UUID(), y: 0.5, count: 1501)) }
    #expect(throws: CorpusError.self) { try pair(f.program(UUID(), y: 0.5, points: 20001)) }
  }
}
