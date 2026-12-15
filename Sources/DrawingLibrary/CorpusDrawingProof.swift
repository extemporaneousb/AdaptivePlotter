import Foundation
import PlotterModel
import PortraitCore

/// These are the exact selected DX record and its program and producer assets.
/// The snapshot verifies the binding. Full producer-specific replay still
/// requires the ordinary DX package with source and ancestry dependencies.
public struct CorpusDrawingProof: Codable, Equatable, Sendable {
  public let record: CorpusBlob
  public let program: CorpusBlob
  public let producer: CorpusBlob
  public let parent: SourceLink<DrawingRef>
  public let input: SourceLink<ImageInputRef>

  func producerIdentifier() throws -> String {
    struct Header: Decodable { struct Producer: Decodable { let id: String }; let producer: Producer }
    return try JSONDecoder().decode(Header.self, from: record.bytes).producer.id
  }

  func verify(reference: DrawingRef) throws -> DrawingProgram {
    try record.verify(); try program.verify(); try producer.verify()
    struct Wire: Decodable {
      struct Representation: Decodable { let kind: String; let object: ExchangeDigest; let programHash: ExchangeDigest }
      struct Producer: Decodable { let record: ExchangeDigest }
      let profile: String
      let ref: ExchangeIdentity
      let representation: Representation
      let producer: Producer
      let parent: SourceLink<DrawingRef>
      let input: SourceLink<ImageInputRef>
    }
    _ = try ExchangeJSON.validate(record.bytes)
    _ = try ExchangeJSON.validate(program.bytes, maximumBytes: CorpusLimits.blobBytes)
    _ = try ExchangeJSON.validate(producer.bytes)
    let wire = try JSONDecoder().decode(Wire.self, from: record.bytes)
    let geometry = try JSONDecoder().decode(DrawingProgram.self, from: program.bytes)
    guard record.digest == reference.digest, wire.ref == reference.identity,
      wire.profile == DrawingExchangeCodec.drawingProfile, wire.representation.kind == DrawingExchangeCodec.strokeProfile,
      wire.representation.object == program.digest, wire.representation.programHash == ExchangeDigest(geometry.contentHash),
      wire.producer.record == producer.digest, wire.parent == parent, wire.input == input else {
      throw CorpusError.invalid("The Drawing record does not bind the exact compiled program, producer and lineage.")
    }
    return geometry
  }
}

extension DrawingLibrary {
  func corpusDrawingProof(_ reference: DrawingRef) throws -> (Drawing, CorpusDrawingProof)? {
    let selected: (drawing: Drawing, files: VerifiedExchangeFiles)
    do { selected = try drawingWithSelectedFiles(reference) }
    catch DrawingLibraryError.missing, DrawingLibraryError.deleted, DrawingLibraryError.unsupportedFeature { return nil }
    let drawing = selected.drawing
    let path = "data/drawings/\(reference.issuer.corpusKey)/\(reference.revision.corpusKey)/drawing.json"
    let bytes = try selected.files.record(at: path)
    let record = try ExchangeJSON.validate(bytes)
    guard let repr = record["representation"] as? [String: Any], let object = repr["object"] as? String else {
      throw CorpusError.invalid("Selected Drawing is missing the original program asset reference.")
    }
    let program = try selected.files.record(ExchangeDigest(object), maximumBytes: CorpusLimits.blobBytes)
    let proof = CorpusDrawingProof(record: .init(bytes), program: .init(program), producer: .init(drawing.producer.originalJSON),
      parent: drawing.parent, input: drawing.input)
    return (drawing, proof)
  }
}
