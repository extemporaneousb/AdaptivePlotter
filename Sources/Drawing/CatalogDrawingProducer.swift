import Foundation
import PlotterModel

/// A source-free capability exercising the same authored contract as image producers.
public struct CatalogDrawingProducer: DrawingProducing {
  public typealias Input = DrawingCatalogEntryID
  public struct Settings: Codable, Sendable {
    public let style: StrokeStyle
    public let nominalPenWidthMM: Double?
    public let tessellation: CurveTessellationPolicy
    public init(style: StrokeStyle, nominalPenWidthMM: Double? = nil, tessellation: CurveTessellationPolicy = .catalogDefault) {
      self.style = style; self.nominalPenWidthMM = nominalPenWidthMM; self.tessellation = tessellation
    }
  }
  public typealias Artifacts = Data
  private let host: ArtistHost

  public init() { host = .shared }

  package init(host: ArtistHost) { self.host = host }

  private struct CatalogArtist: Artist {
    let entry: DrawingCatalogEntryID

    func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) async throws -> StrokeDocument {
      try DrawingProgramCatalog.document(for: entry, style: request.settings.style,
        tessellation: request.settings.tessellation)
    }
  }

  public func produce(input: Input, settings: Settings) async throws -> DrawingProduction<Data> {
    let result = try await host.draw(CatalogArtist(entry: input), request: .init(input: .blank,
      settings: settings, identity: .init(artist: "adaptiveplotter.catalog",
        revision: DrawingProgramCatalog.entry(for: input).sourceIdentifier)))
    let program = try result.requireProgram()
    struct Receipt: Encodable {
      let profile = "adaptiveplotter.catalog-receipt/2"
      let entry: String
      let sourceIdentifier: String
      let tessellation: CurveTessellationPolicy
      let nominalPenWidthMillimeters: Double?
    }
    let bytes = try DrawingArtifactCoding.encoder().encode(Receipt(entry: input.rawValue,
      sourceIdentifier: program.source.sourceIdentifier, tessellation: settings.tessellation, nominalPenWidthMillimeters: settings.nominalPenWidthMM))
    let receipt = try DrawingProducerReceipt(id: "adaptiveplotter.catalog", version: "2", recordJSON: bytes)
    let units = try DrawingUnits(nominalPenWidthMM: settings.nominalPenWidthMM)
    // This actor invocation already built and compiled the exact catalog
    // document. DX admission of an external receipt still derives it afresh.
    let drawing = try DrawingAdmission.produced(program: program, input: .none, parent: .none, producer: receipt,
      units: units) { supplied, context in
        guard supplied == receipt, context.program == program, context.input == .none,
          context.parent == .none, context.units == units else {
          throw DrawingExchangeError.invalidProducer(receipt.id)
        }
      }
    return .init(drawing: drawing, artifacts: bytes)
  }
}
