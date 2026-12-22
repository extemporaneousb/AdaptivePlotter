import Foundation
import PlotterEpisodeModel
import PlotterEpisodeRuntime
import PlotterModel
import PlotterRuntime
import Testing
@testable import PlotterApp

@Suite("Drawing Check Detail material binding", .serialized)
@MainActor
struct DrawingMaterialDetailTests {
  @Test("Width guidance reflects the sample floor without guessing a missing camera scale")
  func nominalResolution() throws {
    let width = DrawingMaterialGeometryPolicy.referencePenWidthMM
    #expect(width == 0.4)
    let warning = try #require(DrawingMaterialControls.resolutionWarning(nominalWidthMM: width, referencePixelsPerUnit: 1.5))
    #expect(warning.contains("0.60 px") && warning.contains("at least 3 px"))
    #expect(DrawingMaterialControls.resolutionWarning(nominalWidthMM: width, referencePixelsPerUnit: 7.5) == nil)
    #expect(DrawingMaterialControls.resolutionWarning(nominalWidthMM: width, referencePixelsPerUnit: nil) == nil)
  }

  @Test("Same-plan device refusals stay live with or without a cached material assessment")
  func deviceDetailsFollowReadback() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("check-wire-detail-\(UUID())")
    defer { try? FileManager.default.removeItem(at: directory) }
    let materials = DrawingMaterialLibrary(store: .init(directoryURL: directory))
    let fixture = try await DrawingWorkbenchApplicationFixture.make(drawingMaterials: materials)
    defer { fixture.stores.remove() }
    let app = fixture.application
    do {
      try await fixture.submit(.selectCatalogItem(.metricSquare40))
      if !app.drawingTargetIsVisible { try await fixture.submit(.showTarget) }
      try await waitUntil { app.drawingDeviceDetailStatus?.contains("The schedule has") == true }
      #expect(materials.activeRecord == nil)
      let reference = try #require(app.drawingRunSnapshot?.preparation.preparedPlot?.preparation.capture.target.material)
      #expect(reference.nominalWidthMM == nil && reference.widthSource == nil)
      let widest = try #require(app.drawingDraftSnapshot.program?.strokes.map(\.style.nominalLineWidth).max())
      #expect(reference.minimumCenterlineSpacingMM == DrawingMaterialGeometryPolicy.minimumCenterlineSpacing(width: widest))
      #expect(app.materialAssessmentUnavailableReason != nil)
      #expect(app.drawingDeviceDetailStatus?.contains("coalesced") == true)

      try #require(materials.createNominal(name: "Wire detail fixture", widthMM: 0.4) == nil)
      app.drawingMaterialSelectionDidChange()
      await app.drawingDraftSynchronizationTask?.value
      let plan = try #require(app.drawingDraftSnapshot.plan)
      let feeds = await fixture.machine.requestedFeeds, pens = await fixture.machine.requestedPenCommands

      await fixture.machine.setDrawingStepsPerMM(nil)
      await submitControllerSession(app, .requestPassiveProbe)
      try await waitUntil { app.drawingRunSnapshot?.preparation == .refused(.configurationUnavailable) }
      #expect(app.drawingDeviceDetailStatus == DrawingDevicePreparation.Refusal.configurationUnavailable.localizedDescription)
      #expect(await app.assessCurrentMaterial() == nil)
      let assessed = try #require(app.materialFeasibilityStatus)

      await fixture.machine.setDrawingStepsPerMM(0.001)
      await submitControllerSession(app, .requestPassiveProbe)
      try await waitUntil {
        if case .refused(.unrepresentableStroke) = app.drawingRunSnapshot?.preparation { return true }
        return false
      }
      #expect(app.drawingDraftSnapshot.plan?.revisionID == plan.revisionID)
      #expect(app.materialFeasibilityStatus == assessed)
      #expect(app.drawingDeviceDetailStatus?.contains("less than one configured controller step") == true)
      #expect(await fixture.machine.requestedFeeds == feeds)
      #expect(await fixture.machine.requestedPenCommands == pens)
      #expect(await fixture.planGate.request == nil)
      await app.shutdown()
    } catch {
      await app.shutdown()
      throw error
    }
  }

  @Test("A border too close to the artwork blocks ordinary Draw even without a selected material")
  func referencePenBlocksBorder() async throws {
    let fixture = try await DrawingWorkbenchApplicationFixture.make()
    defer { fixture.stores.remove() }
    let app = fixture.application
    do {
      try await fixture.submit(.showTarget)
      try await fixture.submit(.setUniformScale(0.25))
      try await fixture.submit(.setDrawBorder(true))
      try await fixture.submit(.assertPaperCoverage)
      try await waitUntil { app.drawingRunSnapshot?.preparation == .refused(.insufficientMaterialDetail) }
      #expect(app.drawingRunSnapshot?.readiness != .ready)
      #expect(await fixture.planGate.request == nil)
      #expect(await fixture.machine.requestedDrawingStrokes.isEmpty)
      await app.shutdown()
    } catch {
      await app.shutdown()
      throw error
    }
  }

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
      let selected = DrawingMaterialControls.selectedWidth(for: material, current: app.currentMaterialApplicability)
      #expect(selected.width == material.profile.conservativeWidthMM)
      #expect(selected.source != .nominalFallback)

      app.materialPaperStock = "Synthetic stock B"
      #expect(app.drawingDraftSnapshot.plan?.contentHash == plan)
      #expect(library.activeRecord == material)
      let expired = DrawingMaterialControls.selectedWidth(for: material, current: app.currentMaterialApplicability)
      #expect(expired.width == material.profile.nominalWidthMM)
      #expect(expired.source == .nominalFallback)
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
