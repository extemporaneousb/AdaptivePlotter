import Foundation
import Observation
import PlotterModel
import PortraitCore
import PortraitLibrary
import PortraitArtists
import SwiftUI

/// Source files and canonical projections never replace the retained Drawing.
package enum StrokeAuthoring {
  package static let producerID = StudioArtists.stroke.descriptor.id
  package static let source = HandAuthoredStroke.source
  package static let example = """
    FIELD 100 100
    STROKE 10 10 50 85 90 10
    STROKE 30 40 70 40

    """

  struct SourceFile: Sendable {
    let text: String
    let exactBytes: Data
  }

  private struct Receipt: Codable {
    let profile: String
    let originalUTF8: Data
  }

  enum FileError: LocalizedError {
    case wrongExtension
    case unreadableSource
    case sourceLimit
    case receiptLimit
    case unsupportedStyle

    var errorDescription: String? {
      switch self {
      case .wrongExtension: "Choose a .stroke file."
      case .unreadableSource: "Choose a regular Stroke text file."
      case .sourceLimit: "Stroke source exceeds \(StrokeText.maximumBytes / (1024 * 1024)) MiB."
      case .receiptLimit: "The original Stroke source exceeds the Drawing Exchange record limit."
      case .unsupportedStyle:
        "This drawing uses a different pen or width from Studio's Stroke style. Export Drawing to preserve its appearance."
      }
    }
  }

  static func message(for error: Error) -> String {
    if let stroke = (error as? StrokeDiagnostic)?.strokeID {
      return error.localizedDescription + " Stroke " + stroke.description + "."
    }
    return error.localizedDescription
  }

  static func read(_ url: URL) async throws -> SourceFile {
    try await background {
      guard url.pathExtension.lowercased() == "stroke" else { throw FileError.wrongExtension }
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
        throw FileError.unreadableSource
      }
      let file = try FileHandle(forReadingFrom: url)
      defer { try? file.close() }
      var data = Data()
      while data.count <= StrokeText.maximumBytes {
        try Task.checkCancellation()
        guard let chunk = try file.read(upToCount: min(64 * 1024, StrokeText.maximumBytes + 1 - data.count)),
          !chunk.isEmpty else { break }
        data.append(chunk)
      }
      guard data.count <= StrokeText.maximumBytes else { throw FileError.sourceLimit }
      // The editor displays replacement characters for malformed UTF-8.
      // Validation still sees the original bytes until the operator edits.
      return .init(text: String(decoding: data, as: UTF8.self), exactBytes: data)
    }
  }

  private struct TextArtist: Artist {
    typealias Settings = HandAuthoredStroke.Settings
    let bytes: Data

    func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) async throws -> StrokeDocument {
      try await StrokeAuthoring.background {
        try request.settings.parse(bytes)
      }
    }
  }

  static func compile(text: String, exactBytes: Data?, id: ProgramID, attempt: UUID = UUID(),
    capture: ArtistCapture? = nil) async throws -> StudioArtistDraft<Void> {
    guard (exactBytes?.count ?? text.utf8.count) <= StrokeText.maximumBytes else { throw FileError.sourceLimit }
    let original = exactBytes ?? Data(text.utf8)
    let settings = HandAuthoredStroke.Settings(programID: id, style: PortraitAuthoringModel.defaultStrokeStyle)
    let request = ArtistRequest(input: .blank, settings: settings,
      identity: ArtistIdentity(artist: producerID, revision: StudioArtists.stroke.descriptor.revision),
      attempt: .sample(attempt), capture: capture)
    await capture?.record(.artifact(.rawOutput, original))
    let program: DrawingProgram
    let result: ArtistResult
    do {
      result = try await StudioArtists.stroke.make().draw(TextArtist(bytes: original), request: request)
      program = try result.requireProgram()
    } catch let failure as ArtistInvocationFailure {
      throw failure.underlyingError
    } catch ArtistDiagnostic.stroke(let diagnostic) {
      throw diagnostic
    }
    return try await background {
      try Task.checkCancellation()
      let record = try DrawingArtifactCoding.encoder().encode(
        Receipt(profile: producerID + "/1", originalUTF8: original))
      guard record.count <= ExchangeJSON.maximumRecordBytes else { throw FileError.receiptLimit }
      let producer = try DrawingProducerReceipt(id: producerID, version: result.provenance.identity.revision, recordJSON: record)
      let drawing = try Drawing(program: program, input: .none, parent: .none, producer: producer)
      return try StudioArtistDraft(drawing: drawing, artifacts: (), provenance: result.provenance, use: result.use)
    }
  }

  static func canonicalText(_ drawing: Drawing) async throws -> Data {
    try await background {
      try drawing.capabilities.require(.preview)
      let projection = try StrokeText.writeCanonical(drawing.program)
      guard projection.style == PortraitAuthoringModel.defaultStrokeStyle else { throw FileError.unsupportedStyle }
      return projection.data
    }
  }

  static func write(_ data: Data, to url: URL) async throws {
    try await background {
      guard url.pathExtension.lowercased() == "stroke" else { throw FileError.wrongExtension }
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      try Task.checkCancellation()
      try data.write(to: url, options: .atomic)
    }
  }

  private static func background<Value: Sendable>(_ operation: @escaping @Sendable () throws -> Value) async throws -> Value {
    try Task.checkCancellation()
    let work = Task.detached(priority: .userInitiated, operation: operation)
    return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
  }
}

@Observable @MainActor
package final class StrokeAuthoringDraft {
  package private(set) var text = StrokeAuthoring.example
  private(set) var exactBytes: Data?
  package var isBusy = false
  package var diagnostic: StrokeDiagnostic?
  package var error: String?
  let programID = ProgramID()
  let intentID = UUID()
  /// Keep a validated submission retryable until the existing Library settles.
  var submitted: StudioArtistDraft<Void>?
  var corpus: (capture: PortraitCorpusCapture, id: UUID, parents: [UUID])?
  var previousCorpusRefusal: UUID?

  package func edit(_ text: String) {
    guard !isBusy, submitted == nil else { return }
    self.text = text
    exactBytes = nil
    error = nil
    diagnostic = nil
  }

  func replace(with file: StrokeAuthoring.SourceFile) {
    previousCorpusRefusal = nil
    text = file.text
    exactBytes = file.exactBytes
    error = nil
    diagnostic = nil
  }
}

@MainActor
struct StrokeAuthoringView: View {
  let draft: StrokeAuthoringDraft
  let openFile: () -> Void
  let save: () -> Void
  let cancel: () -> Void
  @State private var previewing = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Author Stroke").font(.title2)
      Text("Coordinates start at the lower left. Start with FIELD, then give each STROKE as ordered X Y pairs.")
        .foregroundStyle(.secondary)
      TextEditor(text: Binding(get: { draft.text }, set: { draft.edit($0) }))
        .font(.system(.body, design: .monospaced))
        .disableAutocorrection(true)
        .accessibilityLabel("Stroke source")
        .accessibilityIdentifier("drawing.library.stroke.source")
        .disabled(draft.isBusy || draft.submitted != nil)
      if let diagnostic = draft.diagnostic {
        Text(StrokeAuthoring.message(for: diagnostic)).foregroundStyle(.red).textSelection(.enabled)
          .accessibilityIdentifier("drawing.library.stroke.diagnostic")
      }
      if let error = draft.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
      HStack {
        Button("Open .stroke File…", action: openFile)
          .disabled(draft.isBusy || draft.submitted != nil)
          .accessibilityIdentifier("drawing.library.stroke.open")
        Button("Preview…") { previewing = true }
          .disabled(draft.isBusy || draft.submitted != nil)
          .accessibilityIdentifier("drawing.library.stroke.preview")
          .sheet(isPresented: $previewing) {
            StrokeFilePreview(text: draft.text, exactBytes: draft.exactBytes)
          }
        Spacer()
        if draft.isBusy {
          ProgressView().controlSize(.small)
          if draft.submitted != nil { Text("The Library may finish saving after you close.").foregroundStyle(.secondary) }
        }
        Button(draft.isBusy && draft.submitted != nil ? "Close" : "Cancel", action: cancel)
          .accessibilityIdentifier("drawing.library.stroke.cancel")
        Button(draft.submitted == nil ? "Check and Save" : "Retry Save", action: save)
          .disabled(draft.isBusy)
          .accessibilityIdentifier("drawing.library.stroke.save")
      }
    }
  }
}

/// Run the same compiler used by Save, without committing an edit or a capture.
private struct StrokeFilePreview: View {
  let text: String
  let exactBytes: Data?
  @Environment(\.dismiss) private var dismiss
  @State private var drawing: Drawing?
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Stroke preview").font(.title2)
      if let drawing {
        StudioSavedPlotEstimate(drawing: drawing)
        PortraitPlaneProgramPreview(preview: .reference(drawing.program, physicalHeightMM: nil, appearance: .unknown))
      } else if let error {
        Text(error).foregroundStyle(.red).textSelection(.enabled)
      } else {
        ProgressView("Checking strokes…")
      }
      Spacer(minLength: 0)
      HStack {
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }
    .padding(20).frame(width: 600, height: 540)
    .task {
      do {
        let result = try await StrokeAuthoring.compile(text: text, exactBytes: exactBytes, id: ProgramID())
        if !Task.isCancelled { drawing = result.drawing }
      } catch {
        if !Task.isCancelled { self.error = StrokeAuthoring.message(for: error) }
      }
    }
  }
}
