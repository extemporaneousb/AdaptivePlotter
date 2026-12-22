import AppKit
import DrawingLibrary
import Foundation
import PortraitArtists
import PortraitCore
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@MainActor
@Suite("Studio comparison display", .serialized,
  .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_NATIVE_AX_CHECK"] == "1"))
struct StudioComparisonWindowTests {
  @Test("Only a painted pair owns an exposure and only explicit Save retains a drawing")
  func paintBeforeExposure() async throws {
    let directory = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let library = DrawingLibrary(directoryURL: directory)
    let (crop, drafts) = try await StudioSavedComparisonTests().sample(library)
    let photo = crop.frozen.photo.reference
    let source = StudioComparisonSession.Source.drafts(drafts)
    let session = StudioComparisonSession()
    let before = try await library.recordRevision()
    try #require(try await library.drawings().entries.isEmpty)
    try #require(try await library.inputs(for: photo).entries.isEmpty)
    await session.prepare(in: library, source: source)
    let display = try #require(session.display, Comment(rawValue: session.issue ?? "No comparison"))
    let presentation = display.pair.presentation
    #expect(session.exposure == nil)
    session.painted(UUID())
    #expect(session.exposure == nil)
    await session.vote(.preferFirst, in: library, ticket: presentation.id)
    await session.saveFlow(in: library, ticket: presentation.id)
    #expect(try await library.recordRevision() == before)
    _ = NSApplication.shared
    let frame = NSRect(x: -10000, y: -10000, width: 900, height: 400)
    let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.orderOut(nil); window.contentView = nil; window.close() }
    let panel = StudioComparisonCanvas.Panel(frame: .init(origin: .zero, size: frame.size))
    panel.content = .init(display)
    panel.painted = session.painted
    window.contentView = panel
    window.orderFront(nil)
    panel.needsDisplay = true
    window.display()
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while session.exposure == nil && session.issue == nil && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    let ticket = try #require(session.exposure, Comment(rawValue: session.issue ?? "Missing paint acknowledgment"))
    try presentation.validate(exposure: ticket, epoch: session.epoch)
    session.painted(presentation.id)
    #expect(session.exposure?.id == ticket.id)
    #expect(try await library.recordRevision() == before)
    #expect(try await library.drawings().entries.isEmpty)
    #expect(try await library.inputs(for: photo).entries.isEmpty)
    await session.vote(.preferSecond, in: library, ticket: ticket.id)
    await session.vote(.preferFirst, in: library, ticket: ticket.id)
    let ledger = StudioDecisionStore(library: library)
    let initial = try await ledger.history(for: photo, verifying: true)
    let first = try #require(initial.effective.first, Comment(rawValue: session.issue ?? "Vote missing"))
    #expect(initial.events == [first] && first.winner == presentation.candidates[1].id)
    #expect(try await library.corpusConsent() == nil)
    #expect(try await library.drawings().entries.isEmpty)
    #expect(try await library.inputs(for: photo).entries.isEmpty)
    let saved = try await StudioArtistProof.retain(drafts[0], in: library, title: "First", intent: .init())
    #expect(try await library.drawing(saved).program == display.pair.programs[0])
    session.dismiss()
    session.painted(presentation.id)
    #expect(session.display == nil && session.exposure == nil)
    #expect(throws: (any Error).self) { try presentation.validate(exposure: ticket, epoch: session.epoch) }
    #expect(try await library.drawings().entries.map(\.reference) == [saved])
    await library.closeLibrary()

    let cold = DrawingLibrary(directoryURL: directory)
    try await cold.open()
    let store = StudioDecisionStore(library: cold)
    let prefix = try await store.history(for: photo, verifying: true)
    #expect(prefix.events == initial.events && prefix.digest == initial.digest)
    var expected = first
    for vote in [StudioVote.skip, .neither, .preferFirst, .clear] {
      await session.prepare(in: cold, source: source)
      let recalled = try #require(session.display, Comment(rawValue: session.issue ?? "Missing recall"))
      #expect(recalled.pair.images == display.pair.images)
      #expect(recalled.pair.presentation.candidates.allSatisfy { $0.priorPreview })
      #expect(session.previous?.id == expected.id)
      panel.content = .init(recalled)
      panel.needsDisplay = true
      window.display()
      let waitUntil = ContinuousClock.now.advanced(by: .seconds(10))
      while session.exposure == nil && session.issue == nil && ContinuousClock.now < waitUntil {
        try await Task.sleep(for: .milliseconds(20))
      }
      let newTicket = try #require(session.exposure)
      await session.vote(vote, in: cold, ticket: ticket.id)
      #expect(session.answer == nil)
      await session.vote(vote, in: cold, ticket: newTicket.id)
      try #require(session.answer == vote, Comment(rawValue: session.issue ?? "No receipt"))
      let history = try await store.history(for: photo, verifying: true)
      let latest = try #require(history.events.last)
      if vote == .skip {
        #expect(latest.predecessor == nil && history.effective == [expected])
      } else {
        #expect(latest.predecessor == expected.id)
        #expect(history.effective == (vote == .clear ? [] : [latest]))
        if vote == .neither {
          #expect(history.effective.contains(latest) && latest.winner == nil)
        }
        expected = latest
      }
      session.dismiss()
      await session.vote(.preferSecond, in: cold, ticket: newTicket.id)
    }
    #expect(try await store.history(for: photo).events.count == 5)
    let refs = try await cold.drawings().entries.map(\.reference)
    #expect(refs == [saved])
    await cold.closeLibrary()
  }
}
