import Foundation
import PlotterModel

/// An observed authoring reference to an existing Prepare, never issuance authority.
/// The exact local proof can include prior artwork geometry and must stay local.
public struct DrawingDestinationAuthoringTarget: Codable, Equatable, Sendable {
  package static let maximumPlanBytes = 512 * 1_024
  package static let maximumOptionsBytes = 4 * 1_024
  package static let maximumDrawingBytes = 64 * 1_024
  package static let maximumSourceProgramBytes = 512 * 1_024

  public let drawing: DrawingRef
  public let delivery: UUID
  public let client: UUID
  public let engine: UUID
  public let requestDigest: ExchangeDigest
  public let ticket: DrawingPreparedTicket
  public let ticketDigest: ExchangeDigest
  public let correlationDigest: ExchangeDigest
  public let planID: ExecutionPlanRevisionID
  public let planHash: ExchangeDigest
  public let placement: DrawingPlacement
  public let environment: DrawingDestinationEnvironment
  public let sourceField: Size2<FieldSpace>
  public let target: DrawingTarget
  private let optionsBytes: Data
  private let drawingBytes: Data
  private let sourceProgramBytes: Data

  package struct Basis {
    package let program: ProgramID
    package let programHash: ExchangeDigest
    package let input: SourceLink<ImageInputRef>
    package let parent: SourceLink<DrawingRef>
  }

  private struct DrawingHeader: Decodable {
    struct Representation: Decodable {
      let kind: String
      let object: ExchangeDigest
      let programHash: ExchangeDigest
    }
    let profile: String
    let ref: ExchangeIdentity
    let representation: Representation
    let input: SourceLink<ImageInputRef>
    let parent: SourceLink<DrawingRef>
  }

  private struct Correlation: Encodable {
    let drawing: DrawingRef
    let delivery: UUID
    let client: UUID
    let engine: UUID
    let request: ExchangeDigest
    let ticket: ExchangeDigest
    let target: DrawingTarget
    let field: Size2<FieldSpace>
  }

  package init(delivery: UUID, client: UUID, requestDigest: ExchangeDigest, ticket: DrawingPreparedTicket,
    sourceField: Size2<FieldSpace>, placement: DrawingPlacement, optionsBytes: Data, drawingBytes: Data,
    sourceProgramBytes: Data, target: DrawingTarget) throws {
    let options = try Self.decodeOptions(optionsBytes, ticket: ticket)
    guard let environment = options.environment else { throw DrawingDestinationRefusal.invalidDelivery }
    drawing = ticket.facts.drawing; engine = ticket.facts.destination
    self.delivery = delivery; self.client = client; self.requestDigest = requestDigest
    self.ticket = ticket; ticketDigest = try Self.digest(ticket)
    correlationDigest = try Self.digest(Correlation(drawing: drawing, delivery: delivery, client: client,
      engine: engine, request: requestDigest, ticket: ticketDigest, target: target, field: sourceField))
    planID = ticket.facts.planID; planHash = ticket.facts.planHash; self.placement = placement
    self.environment = environment; self.sourceField = sourceField; self.target = target
    self.optionsBytes = optionsBytes; self.drawingBytes = drawingBytes
    self.sourceProgramBytes = sourceProgramBytes
    _ = try verify(options: options)
  }

  package func matches(drawing: DrawingRef, delivery: UUID, client: UUID, engine: UUID, requestDigest: ExchangeDigest,
    ticket: DrawingPreparedTicket) throws -> Bool {
    guard self.drawing == drawing, self.delivery == delivery, self.client == client, self.engine == engine,
      self.requestDigest == requestDigest, self.ticket == ticket else { return false }
    _ = try verify()
    return true
  }

  package func verify() throws -> Basis {
    try verify(options: Self.decodeOptions(optionsBytes, ticket: ticket))
  }

  private func verify(options: DrawingDestinationOptions) throws -> Basis {
    guard ticket.authoringTargetDigest == (try Self.targetDigest(target)),
      drawing == ticket.facts.drawing, engine == ticket.facts.destination,
      ticketDigest == (try Self.digest(ticket)), correlationDigest == (try Self.digest(Correlation(drawing: drawing,
        delivery: delivery, client: client, engine: engine, request: requestDigest, ticket: ticketDigest,
        target: target, field: sourceField))),
      planID == ticket.facts.planID, planHash == ticket.facts.planHash, options.environment == environment,
      sourceField == target.field,
      try placement.controllerEdgeLengths(for: sourceField) == target.intendedSize else {
      throw DrawingDestinationRefusal.invalidDelivery
    }
    let header = try Self.decodeDrawing(drawingBytes, reference: drawing)
    guard sourceProgramBytes.count <= Self.maximumSourceProgramBytes,
      .hash(sourceProgramBytes) == header.representation.object else { throw DrawingDestinationRefusal.invalidDelivery }
    let authored = try JSONDecoder().decode(DrawingProgram.self, from: sourceProgramBytes)
    guard ExchangeDigest(authored.contentHash) == header.representation.programHash, authored.fieldExtent == sourceField else {
      throw DrawingDestinationRefusal.invalidDelivery
    }
    let artworkPlan = try DrawingPlanner.plan(program: authored, placement: placement,
      drawableRegion: target.drawableRegion, provenance: target.calibration)
    let execution: ExecutionPlanRevision
    if options.drawBorder {
      let framed = try DrawingPlanner.includingBorder(program: authored, artworkPlan: artworkPlan, region: target.drawableRegion)
      execution = try DrawingPlanner.plan(program: framed.program, placement: framed.placement,
        drawableRegion: target.drawableRegion, provenance: target.calibration)
    } else { execution = artworkPlan }
    let asset = ticket.facts.plan
    guard execution.revisionID == planID, ExchangeDigest(execution.contentHash) == planHash,
      asset.mediaType == "application/json", asset.encoding == "adaptiveplotter.local-prepared-plan/1" else {
      throw DrawingDestinationRefusal.invalidDelivery
    }
    let exactPlan = try DrawingArtifactCoding.encoder().encode(execution)
    try asset.validate(exactPlan, maximumBytes: Self.maximumPlanBytes)
    return .init(program: authored.id, programHash: header.representation.programHash, input: header.input, parent: header.parent)
  }

  package static func sourceProgramAsset(in drawingBytes: Data, reference: DrawingRef) throws -> ExchangeDigest {
    try decodeDrawing(drawingBytes, reference: reference).representation.object
  }

  private static func decodeDrawing(_ bytes: Data, reference: DrawingRef) throws -> DrawingHeader {
    guard bytes.count <= maximumDrawingBytes, ExchangeDigest.hash(bytes) == reference.digest else {
      throw DrawingDestinationRefusal.invalidDelivery
    }
    let header = try JSONDecoder().decode(DrawingHeader.self, from: bytes)
    guard header.ref == reference.identity, header.profile == DrawingExchangeCodec.drawingProfile,
      header.representation.kind == DrawingExchangeCodec.strokeProfile else { throw DrawingDestinationRefusal.invalidDelivery }
    return header
  }

  private static func decodeOptions(_ bytes: Data, ticket: DrawingPreparedTicket) throws -> DrawingDestinationOptions {
    let asset = ticket.facts.options
    guard asset.mediaType == "application/json", asset.encoding == "adaptiveplotter.local-medium-options/1" else {
      throw DrawingDestinationRefusal.invalidDelivery
    }
    try asset.validate(bytes, maximumBytes: maximumOptionsBytes)
    return try JSONDecoder().decode(DrawingDestinationOptions.self, from: bytes)
  }

  private static func digest(_ value: some Encodable) throws -> ExchangeDigest {
    .hash(try DrawingArtifactCoding.encoder().encode(value))
  }

  package static func targetDigest(_ target: DrawingTarget) throws -> ExchangeDigest { try digest(target) }

  public func evidenceDigest() throws -> ExchangeDigest { try Self.digest(self) }

  public var evidenceLabel: String {
    let source = target.resolutionEvidence.source == .simulation ? "simulated resolution" : "controller readback"
    return (environment == .simulation ? "simulation" : "live environment") + ", " + source
  }
}
