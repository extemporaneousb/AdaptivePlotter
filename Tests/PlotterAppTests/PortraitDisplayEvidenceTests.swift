@testable import PortraitArtists
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Foundation
import PlotterModel
import Testing

@testable import PlotterApp

@Suite("Portrait display evidence", .serialized)
@MainActor
struct PortraitDisplayEvidenceTests {
  @Test("legacy presentation reencodes without added fields or a renderer revision change")
  func legacyEncoding() throws {
    let bytes = Data(#"{"drawingHeightMM":73,"inkWidthIsMeasured":false,"inkWidthMM":0.3,"objective":"screenAesthetic","prompt":"Legacy preview","rendererRevision":"portrait-preview-v1"}"#.utf8)
    let context = try JSONDecoder().decode(PortraitPresentationContext.self, from: bytes)
    #expect(context.displayEvidence == nil)
    #expect(context.rendererRevision == "portrait-preview-v1")
    #expect(try PortraitCandidateCoding.encoder().encode(context) == bytes)
    #expect(try PortraitCandidateCoding.encoder().encode(PortraitPresentationContext(
      drawingHeightMM: 73, inkWidthMM: 0.3, prompt: "Legacy preview")) == bytes)
  }



  @Test("planned presentation retains exact transform and validates candidate height and identity")
  func plannedContext() throws {
    let candidate = try portraitPersistenceCandidate()
    let placement = try DrawingPlacement(
      fieldAnchor: Point2<FieldSpace>(x: 0, y: 0), machineAnchor: Point2<MachineSpace>(x: 20, y: 30),
      uniformScale: 0.4, rotationRadians: .pi / 2)
    let region = try DrawableMachineRegion(bounds: AxisAlignedBounds<MachineSpace>(minX: 0, minY: 0, maxX: 200, maxY: 100))
    let evidence = try PortraitDisplayEvidence(mode: .planned,
      programContentHash: candidate.program.contentHash.description, region: region, placement: placement,
      planContentHash: String(repeating: "a", count: 64), widthSource: .applicableMaterial)
    let context = try PortraitPresentationContext(
      drawingHeightMM: candidate.program.fieldExtent.height * placement.uniformScale,
      inkWidthMM: 0.8, materialRevision: "measured-profile-revision", displayEvidence: evidence)
    try context.validateDisplayEvidence(program: candidate.program)
    let restored = try JSONDecoder().decode(PortraitPresentationContext.self,
      from: PortraitCandidateCoding.encoder().encode(context))
    #expect(restored == context)
    #expect(restored.displayEvidence?.placement == placement)
    #expect(restored.displayEvidence?.region == region)
    let wrongHeight = try PortraitPresentationContext(drawingHeightMM: context.drawingHeightMM + 1,
      inkWidthMM: 0.8, displayEvidence: evidence)
    #expect(throws: PortraitCandidateError.self) {
      try wrongHeight.validateDisplayEvidence(program: candidate.program)
    }
    let wrongProgram = try PortraitDisplayEvidence(mode: .reference,
      programContentHash: String(repeating: "b", count: 64), widthSource: .nominalProgram)
    #expect(throws: PortraitCandidateError.self) {
      try PortraitPresentationContext(displayEvidence: wrongProgram).validateDisplayEvidence(program: candidate.program)
    }
  }

  @Test("invalid or contradictory new evidence is rejected without treating reference size as actual")
  func invalidEvidence() throws {
    let hash = String(repeating: "a", count: 64)
    #expect(throws: PortraitCandidateError.self) {
      _ = try PortraitDisplayEvidence(mode: .planned, programContentHash: hash, widthSource: .nominalProgram)
    }
    #expect(throws: PortraitCandidateError.self) {
      _ = try PortraitDisplayEvidence(mode: .reference, programContentHash: hash,
        planContentHash: hash, widthSource: .nominalProgram)
    }
    #expect(throws: PortraitCandidateError.self) {
      _ = try PortraitDisplayEvidence(mode: .reference, programContentHash: "not-a-digest", widthSource: .nominalProgram)
    }
    let reference = try PortraitDisplayEvidence(mode: .reference, programContentHash: hash, widthSource: .nominalProgram)
    #expect(throws: PortraitCandidateError.self) {
      _ = try PortraitPresentationContext(drawingHeightMM: 150, displayEvidence: reference)
    }
    #expect(throws: PortraitCandidateError.self) {
      _ = try PortraitPresentationContext(objective: .physicalRealization, physicalAttemptID: UUID(),
        physicalRecordID: UUID(), physicalMediaSHA256s: [hash], displayEvidence: reference)
    }
    var object = try #require(JSONSerialization.jsonObject(with: PortraitCandidateCoding.encoder().encode(reference)) as? [String: Any])
    object["mode"] = "planned"
    let tampered = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    #expect(throws: PortraitCandidateError.self) {
      _ = try JSONDecoder().decode(PortraitDisplayEvidence.self, from: tampered)
    }
  }
  @Test("Shared render evidence rejects inconsistent width, source, material and measurement claims")
  func sharedAppearanceCrossValidation() throws {
    let program = try portraitPersistenceCandidate().program
    func evidence(_ source: PortraitDisplayEvidence.WidthSource) throws -> PortraitDisplayEvidence {
      try PortraitDisplayEvidence(mode: .reference,
        programContentHash: program.contentHash.description, widthSource: source)
    }
    let material = try evidence(.applicableMaterial)
    let marker = DrawingStrokeAppearance(source: .applicableMeasured, widthMM: 0.8,
      materialRevision: "pen-measured", measurementEvidenceID: UUID())
    let valid = try PortraitPresentationContext(inkWidthMM: 0.8, inkWidthIsMeasured: true,
      materialRevision: "pen-measured", displayEvidence: material, usesSharedPlane: true, strokeAppearance: marker)
    let encoded = try PortraitCandidateCoding.encoder().encode(valid)
    #expect(try JSONDecoder().decode(PortraitPresentationContext.self, from: encoded) == valid)

    for (width, measured, revision, claims) in [
      (0.7, true, "pen-measured", material),
      (0.8, false, "pen-measured", material),
      (0.8, true, "other-pen", material),
      (0.8, true, "pen-measured", try evidence(.nominalProgram)),
      (0.8, true, "pen-measured", try evidence(.unknown))
    ] {
      #expect(throws: PortraitCandidateError.self) {
        try PortraitPresentationContext(inkWidthMM: width, inkWidthIsMeasured: measured,
          materialRevision: revision, displayEvidence: claims, usesSharedPlane: true, strokeAppearance: marker)
      }
    }
    let edits: [(String, Any?)] = [
      ("inkWidthMM", 0.7), ("inkWidthMM", nil), ("inkWidthIsMeasured", false),
      ("materialRevision", "other-pen"), ("materialRevision", nil), ("strokeAppearance", nil),
      ("physicalAttemptID", UUID().uuidString)
    ]
    for (key, value) in edits {
      try rejectsTampering(encoded) { $0[key] = value }
    }
    for source in ["nominalProgram", "unknown"] {
      try rejectsTampering(encoded) { json in
        var display = try #require(json["displayEvidence"] as? [String: Any])
        display["widthSource"] = source
        json["displayEvidence"] = display
      }
    }
    try rejectsTampering(encoded) { json in
      var appearance = try #require(json["strokeAppearance"] as? [String: Any])
      appearance.removeValue(forKey: "measurementEvidenceID")
      json["strokeAppearance"] = appearance
    }

    let unknown = try PortraitPresentationContext(inkWidthMM: nil, displayEvidence: evidence(.unknown),
      usesSharedPlane: true, strokeAppearance: .unknown)
    let unknownBytes = try PortraitCandidateCoding.encoder().encode(unknown)
    #expect(try JSONDecoder().decode(PortraitPresentationContext.self, from: unknownBytes) == unknown)
    for (key, value) in [("inkWidthMM", 0.4 as Any), ("inkWidthIsMeasured", true as Any),
      ("materialRevision", "pen-measured" as Any)] {
      try rejectsTampering(unknownBytes) { $0[key] = value }
    }
    try rejectsTampering(unknownBytes) { json in
      var appearance = try #require(json["strokeAppearance"] as? [String: Any])
      appearance["widthMM"] = 0.4
      json["strokeAppearance"] = appearance
    }

    let inconsistentSummary = try PortraitPresentationContext(inkWidthMM: 8, displayEvidence: evidence(.nominalProgram),
      usesSharedPlane: true)
    #expect(throws: PortraitCandidateError.self) {
      try inconsistentSummary.validateDisplayEvidence(program: program)
    }
  }

  @Test("Legacy physical objectives require the same evidence at construction and decode")
  func physicalObjectiveCrossValidation() throws {
    let motion = UUID(), record = UUID(), digest = String(repeating: "a", count: 64)
    let valid = try PortraitPresentationContext(objective: .physicalRealization,
      physicalAttemptID: motion, physicalRecordID: record, physicalMediaSHA256s: [digest])
    let bytes = try PortraitCandidateCoding.encoder().encode(valid)
    #expect(try JSONDecoder().decode(PortraitPresentationContext.self, from: bytes) == valid)
    #expect(throws: PortraitCandidateError.self) {
      try PortraitPresentationContext(objective: .physicalRealization, physicalRecordID: record,
        physicalMediaSHA256s: [digest])
    }
    for key in ["physicalAttemptID", "physicalRecordID", "physicalMediaSHA256s"] {
      try rejectsTampering(bytes) { $0[key] = nil }
    }
    try rejectsTampering(bytes) { $0["physicalMediaSHA256s"] = ["broken"] }
    try rejectsTampering(bytes) { $0["physicalMediaSHA256s"] = [String]() }
    try rejectsTampering(bytes) { $0["objective"] = "screenAesthetic" }
  }

  private func rejectsTampering(_ bytes: Data, change: (inout [String: Any]) throws -> Void) throws {
    var json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
    try change(&json)
    let tampered = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(PortraitPresentationContext.self, from: tampered)
    }
  }

}
