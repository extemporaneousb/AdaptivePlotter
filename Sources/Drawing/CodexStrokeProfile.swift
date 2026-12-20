import Foundation
import PlotterModel

/// The private request profile shared by Studio and the offline corpus reader.
package enum CodexStrokeProfile {
  package static let producer = "adaptiveplotter.codex-stroke"
  package static let revision = "1"
  package static let source = try! DrawingSourceProvenance(kind: producer, sourceIdentifier: "portrait-studio-codex-v1")

  package struct Settings: Codable, Sendable {
    package let programID: ProgramID
    package let field: Size2<FieldSpace>
    package let style: StrokeStyle
    package let correctionOf: UUID?
    package let refusedRaw: ExchangeDigest?
    package let refusedDiagnostics: ExchangeDigest?
    package let preparedPNG: ExchangeDigest?
    package let targetObservation: ExchangeDigest?
    package let reasoningEffort: String?

    package init(programID: ProgramID, field: Size2<FieldSpace>, style: StrokeStyle,
      correctionOf: UUID?, refusedRaw: ExchangeDigest?, refusedDiagnostics: ExchangeDigest?,
      preparedPNG: ExchangeDigest?, targetObservation: ExchangeDigest?, reasoningEffort: String? = nil) {
      self.programID = programID
      self.field = field
      self.style = style
      self.correctionOf = correctionOf
      self.refusedRaw = refusedRaw
      self.refusedDiagnostics = refusedDiagnostics
      self.preparedPNG = preparedPNG
      self.targetObservation = targetObservation
      self.reasoningEffort = reasoningEffort
    }

    package func parse(_ bytes: Data) throws -> StrokeDocument {
      let document = try StrokeText.parse(bytes, id: programID, source: CodexStrokeProfile.source, style: style)
      guard document.fieldExtent == field else { throw StrokeDiagnostic(.mismatchedField) }
      return document
    }
  }
}
