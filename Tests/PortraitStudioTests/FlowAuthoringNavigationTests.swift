import Foundation
import DrawingLibrary
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Flow authoring photo branches and explicit feedback", .serialized)
@MainActor
struct FlowAuthoringNavigationTests {
  @Test("An ambiguous cold session cannot publish a third header through photo acquisition")
  func ambiguousColdSession() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let kind = "adaptiveplotter.flow-session/2"
    let populated = PortraitAuthoringModel(directory: directory, library: library, purpose: .validationFixture)
    await populated.open()
    await populated.addPhoto(data: FlowAuthoringFixture.image(3), title: "Existing photo")
    let original = try #require(try await library.records(kind: kind).first)
    let otherID = UUID()
    var entity = try #require(JSONSerialization.jsonObject(with: original.payload) as? [String: Any])
    var session = try #require(entity["value"] as? [String: Any])
    session["id"] = otherID.uuidString
    entity["value"] = session
    entity["ordinal"] = 1
    try await library.commitRecords([.init(kind: kind, id: otherID, payload: JSONSerialization.data(withJSONObject: entity))])
    let model = PortraitAuthoringModel(directory: directory, library: library, purpose: .validationFixture)
    await model.open()
    #expect(model.store == nil && model.error?.contains("Multiple Flow sessions") == true)
    let result = await model.addPhoto(data: FlowAuthoringFixture.image(4), title: "New photo", intent: model.beginPhotoAcquisition())
    #expect(result.photos.isEmpty && result.failures.count == 1)
    #expect(try await library.records(kind: kind).count == 2)
    #expect(try await library.photos().entries.count == 1)
    #expect(await model.shutdown())
    #expect(await populated.shutdown())
    await library.closeLibrary()
  }

  @Test("Browsing a branch never votes; a representative retains the exact judged mask")
  func browsingAndRepresentative() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    do {
      await model.open(); await model.addPhoto(data: FlowAuthoringFixture.image(1), title: "Frame 0.8s")
      model.count = 3; await model.generate(refining: false)
      let source = try #require(model.selectedSource), values = model.roundCandidates
      #expect(model.photoName(source).hasPrefix("Photo 1"))
      await model.browseCandidate(values[0].id, prune: true)
      #expect(model.document?.choices.isEmpty == true)
      #expect(model.trainingProgress?.supervisedCandidateCount == 0)
      let strokes = try #require(model.program?.strokes)
      await model.edit(.remove, ids: [strokes[0].id])
      await model.selectCandidate(values[0].id)
      let frozen = try #require(model.representative(for: source.id))
      #expect(frozen.removedIndices == [0])
      let key = model.representativeKey(source)
      await model.edit(.remove, ids: [strokes[1].id])
      #expect(model.representative(for: source.id) == frozen)
      #expect(model.representativeKey(source) == key)
      await model.browseCandidate(values[1].id)
      #expect(model.document?.choices.count == 1)
      let before = model.document?.revision
      let thumbnail = await model.representativeThumbnail(source)
      #expect(thumbnail?.isEmpty == false)
      #expect(model.document?.revision == before)
      await model.renameCandidate(values[0].id, title: "Angular portrait")
      #expect(model.drawingName(try #require(model.document?.candidates.first)) == "Angular portrait")
      #expect(await model.shutdown())
    } catch { await model.shutdown(); throw error }
  }

  @Test("Flow archive opens the last exact mask and cancels a superseded save without casting a vote")
  func archiveSelection() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open()
    await model.addPhoto(data: FlowAuthoringFixture.image(1), title: "Archived masks")
    model.count = 3
    await model.generate(refining: false)
    let library = try #require(model.drawingLibrary)
    let candidate = try #require(model.roundCandidates.first)
    await model.browseCandidate(candidate.id, prune: true)
    let strokes = try #require(model.program?.strokes)
    await model.edit(.remove, ids: [strokes[0].id])
    let saved = try #require(model.prune?.drawing)
    await model.selectRound(candidate.roundID)
    let masked = try #require(model.roundCandidates.first(where: { $0.id == candidate.id }))
    let untouched = try #require(model.roundCandidates.first(where: { $0.id != candidate.id }))
    let before = try await library.drawings().entries.map(\.reference)
    let opened = try #require(try await model.openArchivedDrawing(masked))
    #expect(opened.0 == nil && opened.1 == saved)
    #expect(try await library.drawing(saved).program.strokes == Array(strokes.dropFirst()))
    model.publicationBarrier = { [weak model] boundary in
      if case .candidateRead(let id) = boundary, id == untouched.id { model?.invalidatePhotoAcquisition() }
    }
    let stale = try await model.openArchivedDrawing(untouched)
    #expect(stale == nil)
    #expect(model.candidate?.id == untouched.id && model.document?.choices.isEmpty == true)
    #expect(try await library.drawings().entries.map(\.reference) == before)
    #expect(await model.shutdown())
  }

  @Test("Title/navigation reuse supervision, while neutral grouping/exclusion and feedback invalidate it")
  func semanticRefreshCache() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open(); await model.addPhoto(data: FlowAuthoringFixture.image(1), title: "Before")
    model.count = 3; await model.generate(refining: false)
    let candidate = try #require(model.roundCandidates.first), source = try #require(model.selectedSource)
    let library = try #require(model.drawingLibrary), photo = try #require(source.photo)
    let baseline = model.trainingSummaryBuildCount
    await model.renameSource(source.id, title: "After")
    await model.renameCandidate(candidate.id, title: "Drawing title")
    await model.browseCandidate(candidate.id)
    #expect(model.trainingSummaryBuildCount == baseline && model.checkpointDecodeCount == 0)
    #expect(model.trainingProgress?.revision == model.document?.revision)
    try await library.updatePhotoMetadata(photo, patch: .init(title: .set("Neutral title")))
    await model.selectSource(source.id)
    #expect(model.selectedSource?.title == "Neutral title" && model.trainingSummaryBuildCount == baseline)
    try await library.updatePhotoMetadata(photo, patch: .init(subjectID: .set("subject"), sessionID: .set("session")))
    await model.selectSource(source.id)
    #expect(model.trainingSummaryBuildCount == baseline + 1)
    try await library.updatePhotoMetadata(photo, patch: .init(excluded: true))
    await model.selectSource(source.id)
    #expect(model.trainingSummaryBuildCount == baseline + 2 && model.trainingProgress?.includedPhotoCount == 0)
    try await library.updatePhotoMetadata(photo, patch: .init(subjectID: .set(nil), sessionID: .set(nil), excluded: false))
    await model.selectSource(source.id)
    await model.selectCandidate(candidate.id, prune: true)
    let beforeEdit = model.trainingSummaryBuildCount
    await model.edit(.remove, ids: [try #require(model.program?.strokes.first?.id)])
    #expect(model.trainingSummaryBuildCount == beforeEdit + 1)
    #expect(model.trainingProgress == FlowAuthoringTrainingProgress(document: try #require(model.document)))
    #expect(await model.shutdown())
  }

  @Test("Pair preference, tie and skipped outcome autosave; full panel ranking remains available")
  func explicitComparisons() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    do {
      await model.open(); await model.addPhoto(data: FlowAuthoringFixture.image(2), title: "Pair fixture")
      model.count = 3; await model.generate(refining: false)
      let round = try #require(model.round)
      await model.presentRanking(scope: .round(round.id), count: 2)
      let earlier = try #require(model.presentation?.id)
      let first = try #require(model.presentation?.items.first?.id)
      await model.compare(preferred: first)
      #expect(model.trainingProgress?.rankingComparisonCount == 1)
      #expect(model.trainingProgress?.tieComparisonCount == 0)
      await model.compare(preferred: nil)
      #expect(model.trainingProgress?.tieComparisonCount == 1)
      await model.declineRanking(neither: false)
      #expect(model.trainingProgress?.rankingComparisonCount == 2)
      await model.rankCurrentSet()
      #expect(model.presentation?.items.count == 3)
      for (index, item) in (model.presentation?.items ?? []).enumerated() { await model.rank(item: item.id, position: index + 1) }
      #expect(model.trainingProgress?.rankingComparisonCount == 5)
      #expect(model.document?.choices.isEmpty == true)
      #expect(model.trainingProgress?.latestFitRevision == nil)
      await model.presentRanking(scope: .round(round.id), count: 2)
      #expect(model.error != nil && !model.needsRecovery)
      #expect(model.autosaveStatus.hasPrefix("Action unavailable:"))
      await model.selectPresentation(earlier)
      #expect(Set(model.rankingPreviews.keys) == Set(try #require(model.presentation).items.map(\.id)))
      #expect(await model.shutdown())
    } catch { await model.shutdown(); throw error }
  }

  @Test("Archived feedback preserves the partial photo correction and totals across all six photos")
  func localAndPortfolioFeedback() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    do {
      await model.open(); model.count = 3
      var partialSourceID: UUID?
      for index in 0..<6 {
        await model.addPhoto(data: FlowAuthoringFixture.image(index), title: "Feedback source \(index + 1)")
        await model.generate(refining: false)
        let candidate = try #require(model.roundCandidates.first)
        if index == 0 {
          partialSourceID = model.selectedSource?.id
          await model.browseCandidate(candidate.id, prune: true)
        } else { await model.selectCandidate(candidate.id, prune: true) }
        await model.edit(.remove, ids: [try #require(model.program?.strokes.first?.id)])
        if index > 0 { await model.edit(.completeTarget) }
      }
      await model.presentRanking(scope: .round(try #require(model.round?.id)), count: 2)
      await model.compare(preferred: try #require(model.presentation?.items.first?.id))
      let sourceID = try #require(partialSourceID)
      await model.selectSource(sourceID)
      let progress = try #require(model.trainingProgress)
      #expect(model.error == nil && progress.feedbackPhotoCount == 6)
      #expect(progress.photo(sourceID).partialCorrectionCount == 1)
      #expect(progress.photo(sourceID).choiceCount == 0 && progress.photo(sourceID).rankingCount == 0)
      #expect(progress.photo(sourceID).completedTargetCount == 0)
      #expect(progress.photo(sourceID).removeLabelCount == 1 && progress.photo(sourceID).keepLabelCount == 0)
      #expect(progress.choiceCount == 5 && progress.rankingCount == 1)
      #expect(progress.removeLabelCount == 6 && progress.keepLabelCount == 75)
      #expect(await model.shutdown())
    } catch { await model.shutdown(); throw error }
  }

  @Test("Valid name drafts coalesce and shutdown flushes the final edit without Save")
  func nameDraftShutdown() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    await model.open(); await model.addPhoto(data: FlowAuthoringFixture.image(3), title: "Before")
    model.count = 3; await model.generate(refining: false)
    let id = try #require(model.roundCandidates.first?.id)
    await model.browseCandidate(id)
    try #require(model.candidate?.id == id)
    let baseline = try #require(model.document?.revision)
    model.queueDrawingName(id, title: "A")
    model.queueDrawingName(id, title: "An")
    model.queueDrawingName(id, title: "Angular face")
    model.queueDrawingName(id, title: "") // Empty while selecting/retyping is not a destructive edit.
    #expect(model.pendingMetadataCount == 1)
    #expect(model.autosaveStatus == "Saving names…")
    #expect(model.document?.revision == baseline)
    #expect(await model.shutdown())
    #expect(model.pendingMetadataCount == 0)
    #expect(model.autosaveStatus.hasPrefix("All changes saved"))
    let reopened = PortraitAuthoringModel(directory: directory)
    await reopened.open()
    #expect(reopened.candidate?.title == "Angular face")
    #expect(reopened.document?.revision == baseline + 1)
    #expect(reopened.document?.choices.isEmpty == true)
    #expect(reopened.trainingProgress?.supervisedCandidateCount == 0)
    #expect(await reopened.shutdown())
  }

  @Test("Shutdown drains metadata admitted after a completed flush while another caller is still joining it")
  func completedMetadataJoinRace() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = MetadataJoinGate()
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture, render: FlowAuthoringFixture.render,
      metadataJoinHook: { await gate.pause() })
    await model.open(); await model.addPhoto(data: FlowAuthoringFixture.image(5), title: "Before")
    model.count = 3; await model.generate(refining: false)
    let id = try #require(model.roundCandidates.first?.id)
    await model.browseCandidate(id)
    try #require(model.candidate?.id == id)
    model.queueDrawingName(id, title: "First draft")
    let firstJoin = Task { await model.flushMetadataEdits() }
    do { try await gate.waitUntilPaused() }
    catch { await gate.release(); await firstJoin.value; await model.shutdown(); throw error }
    // Worker one is complete, but its original joining caller is paused. This
    // interleaving previously left a stale completed handle and lost this edit.
    model.queueDrawingName(id, title: "Newest admitted draft")
    #expect(model.pendingMetadataCount == 1)
    #expect(await model.shutdown())
    #expect(model.pendingMetadataCount == 0)
    await gate.release(); await firstJoin.value
    let reopened = PortraitAuthoringModel(directory: directory)
    await reopened.open()
    #expect(reopened.candidate?.title == "Newest admitted draft")
    #expect(reopened.error == nil)
    #expect(await reopened.shutdown())
  }

  @Test("Branch order groups descendants with their parent even when another broad set was created between them")
  func branchOrder() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = PortraitAuthoringModel(directory: directory, purpose: .validationFixture, render: FlowAuthoringFixture.render)
    do {
      await model.open(); await model.addPhoto(data: FlowAuthoringFixture.image(4), title: "Branch fixture")
      let source = try #require(model.selectedSource)
      model.count = 3; await model.generate(refining: false)
      let first = try #require(model.round), parent = try #require(model.roundCandidates.first)
      await model.generate(refining: false)
      let second = try #require(model.round)
      await model.browseCandidate(parent.id)
      await model.generate(refining: true)
      let child = try #require(model.round)
      #expect(model.branches(for: source.id).map(\.id) == [first.id, child.id, second.id])
      #expect(model.branchAncestors.map(\.id) == [parent.id])
      #expect(model.document?.choices.isEmpty == true)
      #expect(await model.shutdown())
    } catch { await model.shutdown(); throw error }
  }
}

private actor MetadataJoinGate {
  private var paused = false
  private var released = false
  private var continuation: CheckedContinuation<Void, Never>?
  func pause() async {
    paused = true
    guard !released else { return }
    await withCheckedContinuation { continuation = $0 }
  }
  func waitUntilPaused() async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !paused {
      guard ContinuousClock.now < deadline else { throw CocoaError(.fileReadUnknown) }
      try await Task.sleep(for: .milliseconds(5))
    }
  }
  func release() { released = true; continuation?.resume(); continuation = nil }
}
