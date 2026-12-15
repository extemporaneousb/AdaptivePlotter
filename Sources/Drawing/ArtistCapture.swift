import Foundation
import PlotterModel

/// An optional request-owned sink for private capture. The host and artists
/// deliver values inline. Capture is excluded from compilation and replay keys.
public struct ArtistCapture: Sendable {
  public enum Use: Sendable { case executed, compilerReplay, workerReplay, workerJoin, retainedMarkBankReuse }
  public enum Artifact: Hashable, Sendable {
    case rawOutput, preparedInput, analysis, workerInput, workerPreview, workerProvenance, workerResponse, modelReceipt, targetObservation
  }

  public enum Event: Sendable {
    case started(ArtistProvenance, ArtistInput)
    case candidate(StrokeDocument)
    case evaluated(ArtistResult, use: Use)
    case feedback(ArtistResult)
    case prepared(StrokeDocument)
    case failed(ArtistInvocationFailure)
    case cancelled
    case reused(Use)
    case artifact(Artifact, Data)
  }

  private let receive: @Sendable (Event) async -> Void

  public init(receive: @escaping @Sendable (Event) async -> Void) { self.receive = receive }

  public func record(_ event: Event) async { await receive(event) }
}

/// Studio's text artist and the corpus verifier share this retained request profile.
package enum HandAuthoredStroke {
  package static let producer = "adaptiveplotter.hand-authored-stroke"
  package static let source = try! DrawingSourceProvenance(kind: producer, sourceIdentifier: "portrait-studio-stroke-v1")

  package struct Settings: Codable, Sendable {
    package let programID: ProgramID
    package let style: StrokeStyle

    package init(programID: ProgramID, style: StrokeStyle) {
      self.programID = programID
      self.style = style
    }

    package func parse(_ bytes: Data) throws -> StrokeDocument {
      try StrokeText.parse(bytes, id: programID, source: HandAuthoredStroke.source, style: style)
    }
  }
}
