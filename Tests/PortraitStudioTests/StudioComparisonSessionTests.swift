import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI
import SwiftUI
import Testing

@Suite("Studio agent comparison", .serialized)
@MainActor
struct StudioComparisonSessionTests {
  @Test("Save & Compare requires an approved crop and only retains the agent drawing")
  func saveAndCompare() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let authoring = PortraitAuthoringModel(directory: root, library: library)
    await authoring.open(forFraming: true)
    await authoring.addPhoto(data: FlowAuthoringFixture.image(3), title: "Comparison fixture")
    let photo = try #require(authoring.currentPhotoRef)
    authoring.gallery.options = .init(cropToFace: false, removeBackground: false)
    let sketches = PortraitSketchCollection(library: library)
    let provider = DrawingToolsTransport()
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, codexTransport: provider)
    var route = DrawingLibraryRoute()
    route.workspace = .drawingStudio
    route.focusPhoto(photo)
    let navigation = Binding(get: { route }, set: { route = $0 })

    let blank = try #require(browser.beginCodexAuthoring(route: route))
    blank.approval = true
    await browser.generateCodex(blank, correcting: false, route: navigation).value
    try #require(blank.phase == .compiled)
    #expect(!blank.canSaveAndCompare)
    await browser.saveCodexAndCompare(blank, route: navigation).value
    #expect(browser.comparisonDrawing == nil && blank.phase == .compiled)
    await browser.stopCodexWork()

    let draft = try #require(browser.beginCodexForDrawing(authoring, route: route))
    let deadline = ContinuousClock.now.advanced(by: .seconds(15))
    while draft.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    try #require(draft.usePhoto && !draft.canSaveAndCompare)
    draft.approval = true
    await browser.generateCodex(draft, correcting: false, route: navigation).value
    try #require(draft.canSaveAndCompare, Comment(rawValue: draft.message ?? "Missing comparison approval"))
    let candidate = try #require(draft.candidate)
    #expect(try await library.inputs(for: photo).entries.isEmpty)
    #expect(try await library.drawings().entries.isEmpty)
    let saving = browser.saveCodexAndCompare(draft, route: navigation)
    await browser.saveCodexAndCompare(draft, route: navigation).value
    await saving.value
    let ref = try #require(browser.comparisonDrawing, Comment(rawValue: draft.message ?? "No comparison"))
    #expect(route.drawing == ref && route.photo == photo && sketches.selected?.reference == ref)
    #expect(browser.codexDraft == nil && !draft.canSaveAndCompare)
    #expect(try await library.drawings().entries.map(\.reference) == [ref])
    #expect(try await library.inputs(for: photo).entries.count == 1)
    #expect(await provider.requests.count == 2)
    // The browser's own task also restores the newly selected route.
    await browser.restore(route)
    #expect(browser.comparisonDrawing == ref)

    let source = StudioComparisonSession.Source.drawing(ref)
    let session = StudioComparisonSession()
    let crop = try #require(candidate.value.photo)
    let local = try await StudioSavedComparisonTests().draft(20, crop: crop, size: candidate.value.requestedSize)
    await session.prepare(in: library, source: .mixed(saved: ref, draft: local))
    let mixed = try #require(session.display?.pair, Comment(rawValue: session.issue ?? "Missing mixed comparison"))
    #expect(mixed.programs == [candidate.value.drawing.program, local.drawing.program])
    #expect(mixed.referencePNG == crop.png)
    #expect(try await library.drawings().entries.map(\.reference) == [ref])
    session.dismiss()
    await session.prepare(in: library, source: source, flowFirst: false)
    let pair = try #require(session.display?.pair, Comment(rawValue: session.issue ?? "Missing pair"))
    #expect(pair.presentation.candidates[0].source == .saved(ref))
    #expect(pair.programs[0] == candidate.value.drawing.program)
    #expect(pair.referencePNG == candidate.value.photo?.png)
    await session.vote(.neither, in: library, ticket: pair.presentation.id)
    #expect(session.answer == nil)
    try await answer(.neither, session: session, library: library)
    #expect(StudioComparisonView.feedback(.neither) == "Rejected both drawings.")
    #expect(StudioComparisonView.feedback(.neither, previous: true) == "Previously rejected both drawings.")
    session.dismiss()
    route.focusPhoto(photo)
    await browser.restore(route)
    #expect(browser.comparisonDrawing == nil && sketches.selected == nil)
    browser.close()
    _ = await authoring.shutdown()
    await sketches.shutdown()
    await library.closeLibrary()

    let cold = DrawingLibrary(directoryURL: root)
    try await cold.open()
    let store = StudioDecisionStore(library: cold)
    let history = try await store.history(for: photo, verifying: true)
    let rejected = try #require(history.effective.first)
    #expect(history.events == [rejected] && rejected.vote == .neither && rejected.winner == nil)
    #expect(history.eligible.isEmpty && history.reasons[rejected.id] == .notPreference)
    var previous = rejected
    for vote in [StudioVote.skip, .preferFirst, .neither, .clear] {
      await session.prepare(in: cold, source: source, flowFirst: true)
      #expect(session.display?.pair.images == pair.images)
      #expect(session.previous == previous)
      try await answer(vote, session: session, library: cold)
      let updated = try await store.history(for: photo, verifying: true)
      let event = try #require(updated.events.last)
      #expect(event.vote == vote)
      #expect(event.predecessor == (vote == .skip ? nil : previous.id))
      if vote != .skip { previous = event }
      #expect(updated.effective == (vote == .clear ? [] : [previous]))
      #expect(updated.eligible == (vote == .preferFirst ? [previous] : []))
    }
    session.dismiss()
    #expect(try await cold.drawings().entries.map(\.reference) == [ref])
    await cold.closeLibrary()
  }

  @Test("Reversing drafts preserves the selected artist through clearing and recasting a vote")
  func reversedChoices() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = DrawingLibrary(directoryURL: root)
    let (crop, drafts) = try await StudioSavedComparisonTests().sample(library)
    let session = StudioComparisonSession()
    await session.prepare(in: library, source: .drafts(drafts))
    try await answer(.preferFirst, session: session, library: library)
    await session.prepare(in: library, source: .drafts(Array(drafts.reversed())))
    #expect(session.previousVote == .preferSecond)
    try await answer(.clear, session: session, library: library)
    await session.prepare(in: library, source: .drafts(drafts))
    #expect(session.previousVote == nil)
    try await answer(.tie, session: session, library: library)
    session.dismiss()
    let history = try await StudioDecisionStore(library: library).history(for: crop.frozen.photo.reference)
    #expect(history.ballots.map(\.vote) == [.tie])
    #expect(history.events.map(\.vote) == [.preferFirst, .clear, .tie])
    #expect(try await library.drawings().entries.isEmpty)
    let a = try await StudioArtistProof.retain(drafts[0], in: library, title: "A", intent: .init())
    await session.prepare(in: library, source: .mixed(saved: a, draft: drafts[1]))
    #expect(session.previousVote == .tie)
    try await answer(.preferFirst, session: session, library: library)
    let b = try await StudioArtistProof.retain(drafts[1], in: library, title: "B", intent: .init())
    await session.prepare(in: library, source: .drawings([b, a]))
    #expect(session.display?.pair.programs == [drafts[1].drawing.program, drafts[0].drawing.program])
    #expect(session.previousVote == .preferSecond)
    try await answer(.preferFirst, session: session, library: library)
    let revised = try await StudioDecisionStore(library: library).history(for: crop.frozen.photo.reference, verifying: true)
    #expect(revised.ballots.map(\.vote) == [.preferFirst])
    #expect(revised.eligible.map(\.winner) == [b.revision])
    session.dismiss()
    await library.closeLibrary()
  }

  /// Exercise the session's canvas callback. StudioComparisonWindowTests
  /// separately covers the native window paint that issues this callback.
  private func answer(_ vote: StudioVote, session: StudioComparisonSession, library: DrawingLibrary) async throws {
    let id = try #require(session.display?.pair.presentation.id)
    session.painted(id)
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while session.exposure == nil && session.issue == nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    let ticket = try #require(session.exposure, Comment(rawValue: session.issue ?? "Missing exposure"))
    await session.vote(vote, in: library, ticket: ticket.id)
    try #require(session.answer == vote, Comment(rawValue: session.issue ?? "Missing answer"))
  }
}
