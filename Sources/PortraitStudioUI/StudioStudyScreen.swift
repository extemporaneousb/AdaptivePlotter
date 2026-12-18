import AppKit
import DrawingLibrary
import Foundation
import PortraitCore
import PortraitLibrary
import SwiftUI

/// Accessible only from an explicit study launch with a dedicated Library,
/// external manifest pin and new output directory. No normal Studio owner.
package struct StudioStudyScreen: View {
  private let arguments: [String]
  @State private var session = Session()
  @State private var started = false

  package init(arguments: [String]) { self.arguments = arguments }

  @MainActor @Observable final class Session {
    struct Page {
      let id = UUID()
      let prompt: StudioStudy.Prompt
      let content: StudioComparisonCanvas.Content
      let orderedImages: [ExchangeDigest]
    }
    var page: Page?
    var enabled = false
    var exposure: StudioPresentation.Exposure?
    var concerns = Set<StudioStudy.Concern>()
    var message: String?
    @ObservationIgnored private var pending: CheckedContinuation<StudioStudy.Response, Error>?

    func respond(to prompt: StudioStudy.Prompt) async throws -> StudioStudy.Response {
      try Task.checkCancellation()
      guard (1...2).contains(prompt.images.count) else { throw CorpusError.invalid("Incomplete study page.") }
      let ordered = [prompt.images[0], prompt.reference] + Array(prompt.images.dropFirst())
      let page = Page(prompt: prompt, content: .init(ticket: prompt.comparison?.presentation.id ?? UUID(),
        images: try StudioComparisonSession.Display.decode(ordered)), orderedImages: ordered.map { .hash($0) })
      return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          pending = continuation
          concerns = []
          enabled = false
          exposure = nil
          self.page = page
        }
      } onCancel: { Task { @MainActor in self.stop() } }
    }

    func painted(_ ticket: UUID, id: UUID) {
      guard let page, page.id == id, page.content.ticket == ticket, pending != nil, !enabled else { return }
      if let pair = page.prompt.comparison {
        do {
          let proof = pair.presentation
          exposure = try proof.displayed(images: page.prompt.images, reference: page.prompt.reference, epoch: proof.epoch)
        } catch {
          let receiver = pending
          pending = nil
          self.page = nil
          receiver?.resume(throwing: error)
          return
        }
      }
      enabled = true
    }

    func answer(_ choice: StudioStudy.Choice, id: UUID) {
      guard enabled, let visible = page, visible.id == id, visible.prompt.options.contains(choice), let receiver = pending else { return }
      pending = nil
      page = nil
      receiver.resume(returning: .init(choice, concerns: StudioStudy.Concern.allCases.filter { concerns.contains($0) },
        exposure: exposure, orderedImages: visible.orderedImages))
    }

    func stop() {
      let receiver = pending
      pending = nil
      page = nil
      receiver?.resume(throwing: CancellationError())
    }

    func run(_ args: [String]) async {
      guard args.count == 4, [args[0], args[1], args[3]].allSatisfy({ $0.hasPrefix("/") }),
        FileManager.default.fileExists(atPath: args[0] + "/drawing-library.sqlite") else {
        message = "Specify an existing study Library, manifest, SHA-256 and fresh output directory."
        return
      }
      let library = DrawingLibrary(directoryURL: URL(fileURLWithPath: args[0], isDirectory: true))
      do {
        let pin = try ExchangeDigest(args[2])
        let data = try Data(contentsOf: URL(fileURLWithPath: args[1]))
        guard ExchangeDigest.hash(data) == pin else { throw CorpusError.invalid("Manifest pin mismatch.") }
        try await library.open()
        _ = try await StudioStudy.run(in: library, manifest: data, expected: pin,
          directory: URL(fileURLWithPath: args[3], isDirectory: true), synthetic: false,
          judge: { [self] in try await respond(to: $0) })
        message = "Study complete. Local report saved. Normal Studio scoring is unchanged."
      } catch { message = error.localizedDescription }
      await library.closeLibrary()
    }
  }

  package var body: some View {
    VStack(spacing: 20) {
      Text("Local ranking study").font(.title2)
      if let message = session.message {
        Text(message).textSelection(.enabled)
      } else if let page = session.page {
        Text("Group \(page.prompt.group) of 20 · Answers are saved locally for this study only.")
        Text(page.prompt.images.count == 1 ? "Would you keep this drawing?" :
          "Which drawing better captures the prepared photo?")
        StudioComparisonCanvas(content: page.content) { session.painted($0, id: page.id) }
          .id(page.id)
          .frame(maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
        HStack {
          ForEach(StudioStudy.Concern.allCases, id: \.rawValue) { concern in
            Toggle(concern.rawValue.capitalized, isOn: Binding(get: { session.concerns.contains(concern) }, set: { value in
              if value { session.concerns.insert(concern) } else { session.concerns.remove(concern) }
            }))
          }
        }.help("Indicate prior recognition or problems with eyes, glasses, contours or diversity.")
        HStack {
          ForEach(page.prompt.options, id: \.rawValue) { choice in
            Button(choice == .first ? "Left" : choice == .second ? "Right" : choice.rawValue.capitalized) {
              session.answer(choice, id: page.id)
            }
          }
        }.disabled(!session.enabled)
      } else if started {
        ProgressView("Verifying study evidence…")
      } else {
        Text("Starting reserves 20 declared groups. Responses stay on this Mac and cannot change your Studio policy.")
        Text("Only start with an independently pinned manifest of previously unseen subjects.")
        Button("Start reserved study") { started = true }
      }
    }
    .padding(24).frame(minWidth: 780, minHeight: 500)
    .task(id: started) { if started { await session.run(arguments) } }
    .onDisappear { session.stop() }
  }
}
