import Foundation
import PlotterEpisodeModel
import PlotterModel
import PlotterRuntime
import Testing
@testable import PlotterApp

@Suite("Drawing Check Detail material binding", .serialized)
@MainActor
struct DrawingMaterialDetailTests {
  @Test("A paper change expires applicable width at the same plan and profile")
  func expiresWhenPaperChanges() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("check-detail-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingMaterialLibrary(store: .init(directoryURL: directory))
    let fixture = try await DrawingWorkbenchApplicationFixture.make(drawingMaterials: library)
    defer { fixture.stores.remove() }
    let app = fixture.application
    do {
      app.materialPaperStock = "Synthetic stock A"
      try #require(library.createNominal(name: "Check Detail fixture", widthMM: 0.4) == nil)
      app.drawingMaterialSelectionDidChange()
      try await fixture.submit(.selectCatalogItem(.metricSquare40))
      if !app.drawingTargetIsVisible { try await fixture.submit(.showTarget) }
      let material = try await makeStudioCampaignMeasuredMaterial(fixture)
      let plan = try #require(app.drawingDraftSnapshot.plan?.contentHash)
      let feeds = await fixture.machine.requestedFeeds
      let penCommands = await fixture.machine.requestedPenCommands

      #expect(await app.assessCurrentMaterial() == nil)
      let applicable = try #require(app.materialFeasibilityStatus)
      #expect(applicable.contains("Conservative width \(material.profile.conservativeWidthMM) mm"))
      #expect(!applicable.contains("nominal fallback"))

      app.materialPaperStock = "Synthetic stock B"
      #expect(app.drawingDraftSnapshot.plan?.contentHash == plan)
      #expect(library.activeRecord == material)
      #expect(app.materialFeasibilityStatus?.contains("measurement conditions changed") == true)

      #expect(await app.assessCurrentMaterial() == nil)
      let fallback = try #require(app.materialFeasibilityStatus)
      #expect(fallback.contains("nominal fallback"))
      #expect(fallback.contains("Conservative width \(material.profile.nominalWidthMM) mm"))
      #expect(await fixture.machine.requestedFeeds == feeds)
      #expect(await fixture.machine.requestedPenCommands == penCommands)
      #expect(await fixture.planGate.request == nil)
      await app.shutdown()
    } catch {
      await app.shutdown()
      throw error
    }
  }
}
