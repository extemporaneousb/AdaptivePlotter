import Foundation
import DrawingLibrary
import PlotterModel
import PortraitArtists
import PortraitCore

extension StudioFlowArchive {
  static func historicalDrawing(candidateID: UUID, program: DrawingProgram, programSHA256: String,
    raster: PortraitRaster, data: Data, photo: FrozenPhotoRecord) throws -> (drawing: Drawing, input: FrozenImageInputRecord?) {
    let input = try PortraitDrawingImages.input(result: .init(raster: raster, program: program),
      data: data, photo: photo, identity: .init(issuer: photo.reference.issuer, revision: candidateID))
    // Reproduce the archived producer receipt byte for byte. Its historical
    // limitation text is evidence, not permission to execute a feature extractor.
    let receipt: [String: Any] = ["profile": "adaptiveplotter.recovered-flow-producer/1", "candidateID": candidateID.uuidString.lowercased(),
      "originalProgramSHA256": programSHA256, "recordedProgramHash": program.contentHash.description,
      "limitations": "Original bytes verified. Features extracted during explicit recovery with the current extractor; original native producer capability is unverified."]
    let drawing = try Drawing(program: program,
      input: input.map { .present($0.reference) } ?? .unavailable(reason: "Historical preparation mapping was not recorded", knownRef: nil),
      parent: .unavailable(reason: "Historical ancestry remains in the recovered domain graph", knownRef: nil),
      producer: .init(id: "adaptiveplotter.recovered-flow", version: "1",
        recordJSON: JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys, .withoutEscapingSlashes])))
    return (drawing, input)
  }

  private func bytes(_ blob: FlowPortfolioBlob) async throws -> Data {
    try Task.checkCancellation()
    try Self.validate(blob)
    let data = try await library.asset(ExchangeDigest(blob.sha256), maximumBytes: blob.byteCount)
    guard data.count == blob.byteCount else { throw FlowPortfolioError.invalid("Historical artifact size mismatch.") }
    return data
  }

  static func sameDrawing(_ a: Drawing, _ b: Drawing) throws {
    guard a.program == b.program, a.producer == b.producer, a.input == b.input, a.parent == b.parent,
      a.units == b.units, a.requiredFeatures == b.requiredFeatures else { throw DrawingExchangeError.mismatchedParent }
  }

  func original(_ candidate: FlowPortfolioCandidate, archive: UUID, source: FlowPortfolioSource, round: FlowPortfolioRound,
    photo: FrozenPhotoRecord, data: Data) async throws -> (drawing: Drawing, input: FrozenImageInputRecord?) {
    try Task.checkCancellation()
    var original: Drawing?
    var input: FrozenImageInputRecord?
    if candidate.authoringClosure != nil {
      let history = FlowAuthoringHistory(directory: library.directoryURL)
      let material = try await history.read(archive: archive, candidate: candidate, source: source, round: round, sourceBytes: data, library: library)
      if let ref = material.originalReference, ref != candidate.drawing { throw DrawingExchangeError.mismatchedParent }
      original = material.drawing
      input = material.input
    } else if let row = try await library.record(.init(kind: "adaptiveplotter.flow-historical-candidate/1",
      id: candidate.id), maximumPayloadBytes: 1 << 20) {
      DrawingWorkDiagnostics.record("archiveCandidateReads")
      _ = try ExchangeJSON.validate(row.payload)
      let value = try JSONDecoder().decode(FlowHistoricalCandidate.self, from: row.payload)
      guard value.id == candidate.id, value.raster == candidate.raster, value.preview == candidate.preview,
        row.inputs.isEmpty, row.drawings.isEmpty, row.photos.isEmpty,
        row.assets == (try [value.program, value.raster, value.preview].map { try ExchangeDigest($0.sha256) })
      else { throw FlowPortfolioError.invalid("Historical candidate references disagree.") }
      let program = try JSONDecoder().decode(DrawingProgram.self, from: await bytes(value.program))
      let raster = try JSONDecoder().decode(PortraitRaster.self, from: await bytes(value.raster))
      _ = try await bytes(value.preview)
      (original, input) = try Self.historicalDrawing(candidateID: candidate.id, program: program,
        programSHA256: value.program.sha256, raster: raster, data: data, photo: photo)
    }
    if let ref = candidate.drawing {
      let saved = try await library.drawing(ref)
      if let original { try Self.sameDrawing(original, saved) }
      original = saved
      if case .present(let inputRef) = saved.input {
        let retained = try await library.input(inputRef)
        guard retained.photo.reference == photo.reference else { throw DrawingExchangeError.mismatchedParent }
        input = retained
      }
    }
    guard let original, original.program.contentHash.description == candidate.programHash,
      original.program.strokes.count == candidate.strokeCount else {
      throw FlowPortfolioError.unavailable("The exact archived geometry is unavailable.")
    }
    return (original, input)
  }
}
