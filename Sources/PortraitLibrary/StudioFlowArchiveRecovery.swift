import Foundation
import DrawingLibrary
import PlotterModel
import PortraitCore

extension StudioFlowArchive {
  package struct BeforeAdmission: LocalizedError, Sendable {
    package let cause: any Error
    package var errorDescription: String? { cause.localizedDescription }
  }

  private static func beforeAdmission(_ cause: any Error) -> any Error {
    switch cause {
    case is CancellationError, is DrawingLibraryDatabaseError, DrawingLibraryError.ownership,
      DrawingLibraryError.writerBusy, DrawingLibraryError.quarantinedConflict, DrawingLibraryError.closed:
      return cause
    default: return BeforeAdmission(cause: cause)
    }
  }

  private struct Receipt: Codable, Equatable {
    static let kind = "adaptiveplotter.studio-archive-recovery/1"
    let archive: UUID
    let candidate: UUID
    let head: UUID?
    let fingerprint: ExchangeDigest
    let parent: DrawingRef
    let result: DrawingRef

    init(_ selection: Selection, parent: DrawingRef, result: DrawingRef) {
      archive = selection.archive
      candidate = selection.candidate.id
      head = selection.head?.id
      fingerprint = selection.fingerprint
      self.parent = parent
      self.result = result
    }

    static func token(_ selection: Selection, _ role: String) throws -> UUID {
      try StudioPhotoStore.identifier([kind, selection.archive.uuidString, selection.candidate.id.uuidString,
        selection.head?.id.uuidString ?? "original", role])
    }

    func record(_ selection: Selection) throws -> DrawingLibraryRecord {
      try .init(kind: Self.kind, id: Self.token(selection, "receipt"),
        payload: DrawingArtifactCoding.encoder().encode(self),
        drawings: parent == result ? [result] : [parent, result], photos: [selection.photo])
    }
  }

  private static func edited(_ selection: Selection, parent: Drawing, programID: ProgramID) throws -> Drawing {
    guard let ref = parent.reference else { throw DrawingExchangeError.mismatchedParent }
    let removed = Set(selection.removedIndices)
    let kept = parent.program.strokes.enumerated().compactMap { removed.contains($0.offset) ? nil : $0.element.id }
    return try parent.applying(.membership(kept), to: ref, programID: programID)
  }

  /// A complete-target action can reuse an earlier saved mask. Verify its
  /// actual membership receipt and geometry, including the original parent.
  func verifiedSaved(_ selection: Selection) async throws -> DrawingRef? {
    if let saved = selection.head?.drawing {
      if selection.removedIndices.isEmpty {
        // The old writer could first retain the original on the completion
        // revision. A separate candidate retention need not have the same ref.
        let drawing = try await library.drawing(saved)
        try Self.sameDrawing(drawing, selection.drawing)
      } else {
        let child = try await library.drawing(saved)
        try Self.sameDrawing(child, Self.edited(selection, parent: selection.drawing, programID: child.program.id))
      }
      return saved
    }
    if selection.removedIndices.isEmpty, let ref = selection.candidate.drawing { return ref }
    return try await Self.committed(selection, in: library)
  }

  private static func committed(_ selection: Selection, in library: isolated DrawingLibrary,
    reconciling: Bool = false) throws -> DrawingRef? {
    guard try library.recordRevision().identity == selection.basis.identity else { throw DrawingLibraryError.staleSelection }
    let key = try DrawingLibraryRecordKey(kind: Receipt.kind, id: Receipt.token(selection, "receipt"))
    guard let row = try library.record(key, maximumPayloadBytes: 65_536) else { return nil }
    let receipt = try JSONDecoder().decode(Receipt.self, from: row.payload)
    let expected = Receipt(selection, parent: receipt.parent, result: receipt.result)
    guard row == (try expected.record(selection)) else { throw DrawingLibraryError.staleSelection }
    if let ref = selection.candidate.drawing {
      guard receipt.parent == ref else { throw DrawingExchangeError.mismatchedParent }
    } else {
      guard try library.retainedDrawing(for: .init(id: Receipt.token(selection, "parent"))) == receipt.parent else {
        throw DrawingExchangeError.mismatchedParent
      }
    }
    let parent = try library.drawing(receipt.parent)
    try sameDrawing(parent, selection.drawing)
    if selection.removedIndices.isEmpty {
      guard receipt.result == receipt.parent else { throw DrawingExchangeError.mismatchedParent }
    } else {
      guard let head = selection.head,
        try library.retainedDrawing(for: .init(id: Receipt.token(selection, "child"))) == receipt.result else {
        throw DrawingExchangeError.mismatchedParent
      }
      try sameDrawing(library.drawing(receipt.result), edited(selection, parent: parent, programID: ProgramID(head.id)))
    }
    if reconciling {
      library.discardPending(try Receipt.token(selection, "parent"))
      library.discardPending(try Receipt.token(selection, "child"))
    }
    return receipt.result
  }

  package func recover(_ selection: Selection) async throws -> DrawingRef {
    try Task.checkCancellation()
    // A previous publication may have crossed journal admission. Settle it
    // before trying the old confirmation against a new catalog generation.
    try await library.open()
    let verified: Selection
    do {
      if selection.saved == nil, let done = try await Self.committed(selection, in: library, reconciling: true) {
        return done
      }
      verified = try await inspect(archive: selection.archive, candidate: selection.candidate.id)
      guard verified.basis == selection.basis, verified.fingerprint == selection.fingerprint,
        verified.saved == selection.saved else { throw DrawingLibraryError.staleSelection }
    } catch { throw Self.beforeAdmission(error) }
    return try await Self.publish(verified, in: library)
  }

  private static func publish(_ selection: Selection, in library: isolated DrawingLibrary) throws -> DrawingRef {
    var prepared: [DrawingLibraryPreparedRetention] = []
    let receipt: DrawingLibraryRecord
    let result: DrawingRef
    do {
      try Task.checkCancellation()
      guard selection.canRecover else { throw DrawingExchangeError.allStrokesRemoved }
      guard try library.recordRevision() == selection.basis else { throw DrawingLibraryError.staleSelection }
      if let saved = selection.saved { return saved }
      let closure: DrawingLibraryRetainedClosure = selection.candidate.drawing == nil
        ? (selection.input.map { DrawingLibraryRetainedClosure(input: $0) } ?? .empty) : .empty
      let parent: Drawing
      if selection.candidate.drawing != nil { parent = selection.drawing }
      else {
        let root = try library.prepareRetention(selection.drawing, title: selection.candidate.title,
          reason: selection.removedIndices.isEmpty ? "archive-recovery" : "required-edit-parent",
          closure: closure, intent: .init(id: Receipt.token(selection, "parent")))
        prepared.append(root)
        parent = root.drawing
      }
      guard let ref = parent.reference else { throw DrawingExchangeError.mismatchedParent }
      if let head = selection.head, !selection.removedIndices.isEmpty {
        try Task.checkCancellation()
        let drawing = try edited(selection, parent: parent, programID: ProgramID(head.id))
        let child = try library.prepareRetention(drawing, title: selection.candidate.title,
          reason: "committed-stroke-edit", closure: closure, intent: .init(id: Receipt.token(selection, "child")))
        prepared.append(child)
        result = child.reference
      } else { result = ref }
      receipt = try Receipt(selection, parent: ref, result: result).record(selection)
      try Task.checkCancellation()
    } catch {
      for value in prepared { library.discardPending(value.token) }
      throw beforeAdmission(error)
    }
    // No cancellation point or graph mutation after writer admission.
    _ = try library.commitRetentions(prepared, records: [receipt], intent: .init(id: receipt.id))
    return result
  }
}
