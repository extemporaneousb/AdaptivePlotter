import Foundation
import DrawingLibrary
import PlotterModel
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Ordinary authoring and explicit historical controls", .serialized)
@MainActor
struct StudioArchiveIsolationTests {
  @Test("An ambiguous historical header cannot block Studio intake or publish a third session")
  func ambiguousColdSession() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let kind = "adaptiveplotter.flow-session/2"
    let photo = try await StudioPhotoStore(library: library).addPhoto(data: FlowAuthoringFixture.image(3), title: "Existing")
    let headers = try (0..<2).map { ordinal -> DrawingLibraryRecord in
      let id = UUID()
      let body: [String: Any] = ["profile": kind, "purpose": "validationFixture", "id": id.uuidString, "createdAt": 0, "revision": 1]
      return .init(kind: kind, id: id, payload: try DrawingExchangeFeedbackFixture.json([
        "profile": kind, "ordinal": ordinal, "value": body]))
    }
    try await library.commitRecords(headers)
    let prior = try await library.records(kind: kind)
    try #require(prior.count == 2)
    await library.closeLibrary()
    let model = PortraitAuthoringModel(directory: directory)
    let probe = StudioArchiveProbe()
    await model.open()
    #expect(model.photoStore != nil && model.error == nil && model.currentPhotoRef == nil)
    let image = FlowAuthoringFixture.image(4)
    let result = await model.addPhoto(data: image, title: "New photo", intent: model.beginPhotoAcquisition())
    let selected = try #require(result.adopted)
    #expect(result.photos == [selected] && result.failures.isEmpty)
    #expect(model.currentPhotoRef == selected && model.sourceData == image)
    #expect(await model.shutdown())
    probe.expectIdle()

    let reader = DrawingLibrary(directoryURL: directory)
    try await reader.open()
    let explicit = StudioFlowArchive(library: reader)
    await #expect(throws: (any Error).self) { try await explicit.archiveID() }
    #expect(try await reader.records(kind: kind) == prior)
    #expect(try await reader.photos().entries.count == 2)
    #expect(try await reader.photo(photo).reference == photo)
    await reader.closeLibrary()
  }
}

/// Traces are opt-in. Run the baseline gate with --no-parallel to isolate them.
struct StudioArchiveProbe {
  let start = DrawingLibraryDiagnostics.shared.snapshot()
  let work = DrawingWorkDiagnostics.snapshot()

  func expectIdle() {
    guard ProcessInfo.processInfo.environment["STUDIO_BASELINE_ROOT"] != nil else { return }
    let flow = DrawingLibraryDiagnostics.shared.delta(since: start).filter { $0.key.contains("adaptiveplotter.flow-") }
    #expect(flow.isEmpty)
    let after = DrawingWorkDiagnostics.snapshot()
    for key in ["archiveCandidateReads", "archiveFitReads"] {
      #expect(after[key, default: 0] == work[key, default: 0])
    }
  }
}
