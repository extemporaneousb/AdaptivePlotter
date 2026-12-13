import Foundation
import PortraitLibrary
import PlotterModel
import PortraitStudioUI
import PortraitCore
import DrawingLibrary

/// Replays the current candidate's save path only on the harness's disposable Library clone.
enum FlowPruningProfile {
  @MainActor static func run(store: FlowPortfolioStore, initial: FlowPortfolioSnapshot, directory: URL,
    output: URL, openMS: Double, fullDecoder: Bool, roundTrip: Bool,
    model: PortraitAuthoringModel? = nil) async throws {
    guard let candidateID = initial.currentCandidateID,
      let candidate = initial.candidates.first(where: { $0.id == candidateID }) else {
      throw FlowProductionProfile.ProfileError.missingConfiguration
    }
    let original = initial.latestPrune(candidateID: candidateID)?.removedIndices ?? []
    let removed = Set(original)
    let env = ProcessInfo.processInfo.environment
    let count = Int(env["FLOW_PROFILE_PRUNE_COUNT"] ?? "1") ?? 0
    let repetitions = Int(env["FLOW_PROFILE_PRUNE_REPETITIONS"] ?? "1") ?? 0
    guard count > 0, (1...20).contains(repetitions),
      count < candidate.strokeCount - removed.count else {
      throw FlowProductionProfile.ProfileError.missingConfiguration
    }
    let indices = Array((0..<candidate.strokeCount).filter { !removed.contains($0) }.prefix(count))
    let initialFeedback = try await store.feedbackProjectionDigest()
    var rows: [[String: Any]] = []
    let cycle: [(FlowPruneAction, [Int])] = [(.remove, indices), (.undo, []), (.redo, []), (.restore, indices)]
    let actions: [(FlowPruneAction, [Int])] = roundTrip
      ? (0..<repetitions).flatMap { _ in cycle } + [(.completeTarget, [])]
      : [(.remove, indices)]
    for (action, indices) in actions {
      FileHandle.standardError.write(Data("Beginning prune \(action.rawValue)\n".utf8))
      let diagnostics = DrawingLibraryDiagnostics.shared.snapshot()
      let began = DispatchTime.now().uptimeNanoseconds
      let revision: FlowPortfolioPruneRevision
      if let model {
        guard let program = model.program else { throw FlowProductionProfile.ProfileError.reopenMismatch }
        let ids = Set(indices.map { program.strokes[$0].id })
        let before = await store.snapshot().pruneRevisions.count
        await model.edit(action, ids: ids)
        guard model.error == nil, !model.isBusy, !model.needsRecovery,
          let current = model.document, current.pruneRevisions.count == before + 1,
          let value = current.latestPrune(candidateID: candidateID),
          model.removedIndices == Set(value.removedIndices) else {
          throw FlowProductionProfile.ProfileError.reopenMismatch
        }
        revision = value
      } else {
        revision = try await store.applyPrune(candidateID: candidateID, action: action, indices: indices)
      }
      let milliseconds = elapsedMS(since: began)
      let retained = await store.snapshot().latestPrune(candidateID: candidateID)?.drawing != nil
      rows.append(["action": action.rawValue, "milliseconds": milliseconds,
        "phaseMS": phaseMS(since: diagnostics),
        "removedIndices": revision.removedIndices, "revisionID": revision.id.uuidString,
        "retainedDrawing": retained])
      print("Prune \(action.rawValue): \(milliseconds) ms")
      try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        .write(to: output.appendingPathComponent("pruning-progress.json"), options: .atomic)
    }
    let expected = roundTrip ? original : (original + indices).sorted()
    guard await store.snapshot().latestPrune(candidateID: candidateID)?.removedIndices == expected,
      try await store.feedbackProjectionDigest(matching: initial) == initialFeedback else {
      throw FlowProductionProfile.ProfileError.feedbackChanged
    }
    let feedback = try await store.feedbackProjectionDigest()
    await store.closeLibrary()
    let reopened = FlowPortfolioStore(directory: directory)
    try await reopened.loadRecords(reusingEncodedStrokeBasis: !fullDecoder)
    let reopenedState = await reopened.snapshot()
    guard let revision = reopenedState.latestPrune(candidateID: candidateID),
      revision.removedIndices == expected,
      reopenedState.pruneRevisions.count == initial.pruneRevisions.count + actions.count,
      try await reopened.feedbackProjectionDigest() == feedback else {
      throw FlowProductionProfile.ProfileError.reopenMismatch
    }
    let drawing = try await reopened.retainedDrawing(candidateID: candidateID, revisionID: revision.id)
    let base = try await reopened.candidateProgram(candidateID)
    let expectedRemoved = Set(expected)
    let expectedStrokes = base.strokes.enumerated().filter { !expectedRemoved.contains($0.offset) }.map(\.element)
    guard drawing.program.strokes == expectedStrokes else {
      throw FlowProductionProfile.ProfileError.reopenMismatch
    }
    await reopened.closeLibrary()
    let receipt: [String: Any] = ["scope": "Current candidate pruning on disposable copied Library; cold reopen and exact kept geometry verified",
      "execution": model == nil ? "store.applyPrune" : "model.edit including refresh (offscreen)",
      "deletionCount": count, "repetitions": repetitions,
      "candidateID": candidateID.uuidString, "candidateTitle": candidate.title as Any,
      "strokeCount": candidate.strokeCount, "initialCandidateRetained": candidate.drawing != nil,
      "initialCandidateRoundID": candidate.roundID.uuidString, "initialRemovedIndices": original,
      "finalRemovedIndices": expected, "openMS": openMS, "rows": rows,
      "preservedInitialFeedback": true, "reopenedExactFeedback": true,
      "reopenedExactKeptStrokes": true]
    try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
      .write(to: output.appendingPathComponent("pruning-profile.json"), options: .atomic)
    print(output.appendingPathComponent("pruning-profile.json").path)
  }

  @MainActor static func runModel(directory: URL, output: URL, fullDecoder: Bool, roundTrip: Bool) async throws {
    let began = Date(), model = PortraitAuthoringModel(directory: directory)
    await model.open()
    guard model.error == nil, let store = model.store, let initial = model.document else {
      throw FlowProductionProfile.ProfileError.reopenMismatch
    }
    try await run(store: store, initial: initial, directory: directory, output: output,
      openMS: Date().timeIntervalSince(began) * 1000, fullDecoder: fullDecoder,
      roundTrip: roundTrip, model: model)
  }

  @MainActor static func runRetainedEditor(directory: URL, output: URL, reference: DrawingRef) async throws {
    let repeats = Int(ProcessInfo.processInfo.environment["FLOW_PROFILE_PRUNE_REPETITIONS"] ?? "1") ?? 0
    let count = Int(ProcessInfo.processInfo.environment["FLOW_PROFILE_PRUNE_COUNT"] ?? "1") ?? 0
    guard (1...20).contains(repeats), count > 0 else { throw FlowProductionProfile.ProfileError.missingConfiguration }
    let library = DrawingLibrary(directoryURL: directory), sketches = PortraitSketchCollection(library: library)
    let openBegan = DispatchTime.now().uptimeNanoseconds
    try await library.open()
    try await sketches.select(reference)
    let openMS = elapsedMS(since: openBegan)
    guard let original = sketches.selected, (original.program.strokes.count - 1) / repeats >= count else {
      throw FlowProductionProfile.ProfileError.missingConfiguration
    }
    var base = original, rows: [[String: Any]] = []
    for _ in 0..<repeats {
      let draft = PortraitLineEditModel(base: base, sketches: sketches)
      await draft.load()
      let ids = Set(base.program.strokes.prefix(count).map(\.id))
      let diagnostics = DrawingLibraryDiagnostics.shared.snapshot()
      let clicked = DispatchTime.now().uptimeNanoseconds
      draft.remove(ids)
      let clickMS = elapsedMS(since: clicked)
      guard draft.error == nil, draft.removed == ids else { throw FlowProductionProfile.ProfileError.reopenMismatch }
      let saving = DispatchTime.now().uptimeNanoseconds
      guard await draft.save() else { throw FlowProductionProfile.ProfileError.reopenMismatch }
      let saveMS = elapsedMS(since: saving)
      guard let child = draft.savedDrawing, child.parent == .present(try FlowProductionProfile.require(base.reference)),
        child.program.strokes.elementsEqual(base.program.strokes.dropFirst(count)) else {
        throw FlowProductionProfile.ProfileError.reopenMismatch
      }
      rows.append(["clickMS": clickMS, "saveMS": saveMS, "phaseMS": phaseMS(since: diagnostics),
        "baseStrokeCount": base.program.strokes.count, "remainingStrokeCount": child.program.strokes.count])
      base = child
      print("Retained Drawing draft: \(clickMS) ms, Done: \(saveMS) ms")
    }
    await library.closeLibrary()
    let reopened = DrawingLibrary(directoryURL: directory)
    let final = try await reopened.drawing(FlowProductionProfile.require(base.reference))
    guard final.program == base.program, final.parent == base.parent else { throw FlowProductionProfile.ProfileError.reopenMismatch }
    await reopened.closeLibrary()
    let encoder = DrawingArtifactCoding.encoder()
    let receipt: [String: Any] = [
      "scope": "Exact retained Drawing Library editor on a disposable clone",
      "execution": "PortraitLineEditModel.remove and save (offscreen)",
      "initialReference": try JSONSerialization.jsonObject(with: encoder.encode(reference)),
      "finalReference": try JSONSerialization.jsonObject(with: encoder.encode(final.reference)),
      "deletionCount": count, "openMS": openMS, "rows": rows, "reopenedExactKeptStrokes": true,
    ]
    let destination = output.appendingPathComponent("retained-edit-profile.json")
    try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]).write(to: destination, options: .atomic)
    print(destination.path)
  }

  private static func elapsedMS(since start: UInt64) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
  }

  private static func phaseMS(since before: [String: UInt64]) -> [String: Double] {
    DrawingLibraryDiagnostics.shared.snapshot().reduce(into: [:]) { result, entry in
      guard entry.key.hasSuffix(".nanoseconds") else { return }
      result[String(entry.key.dropLast(".nanoseconds".count))] = Double(entry.value - (before[entry.key] ?? 0)) / 1_000_000
    }
  }

}
