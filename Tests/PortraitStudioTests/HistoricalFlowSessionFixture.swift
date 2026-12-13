// Reproduce historical Flow-only sessions for migration, feedback and
// cancellation tests. This harness is deliberately outside the app target.
import AppKit
import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore
import PortraitLibrary
@testable import PortraitStudioUI

extension PortraitAuthoringModel {
  /// A tile click is the existing weak, exact offered-set choice, once. History
  /// and automatic recommendations use neutral browsing instead.
  func exploreCandidate(_ id: UUID) async {
    guard acceptsChanges, !needsRecovery, let selected = document?.candidates.first(where: { $0.id == id }),
      selected.sourceID == selectedSource?.id,
      document?.rounds.first(where: { $0.id == selected.roundID })?.analysisOptions == committedAnalysisOptions,
      let store else { return }
    if let reason = candidateRefinementUnavailableReason(selected) { error = reason; return }
    guard let offeredRound = document?.rounds.first(where: { $0.id == selected.roundID }), let document else { return }
    let offered = offeredRound.displayedCandidateIDs.isEmpty ? offeredRound.candidateIDs : offeredRound.displayedCandidateIDs
    let items = offered.compactMap { candidateID -> FlowPortfolioPresentationItem? in
      guard let value = document.candidates.first(where: { $0.id == candidateID }),
        candidateRefinementUnavailableReason(value) == nil else { return nil }
      let edit = document.latestPrune(candidateID: candidateID)
      return .init(id: edit?.id ?? candidateID, candidateID: candidateID, revisionID: edit?.id,
        sourceID: value.sourceID, removedIndices: edit?.removedIndices ?? [])
    }
    guard items.contains(where: { $0.candidateID == id }) else {
      error = "This drawing is unavailable for exploration."; return
    }
    let admission = id.uuidString + ":" + items.map { $0.id.uuidString }.joined(separator: ":")
    guard explorationAdmission != admission else { return }
    explorationAdmission = admission
    defer { if explorationAdmission == admission { explorationAdmission = nil } }
    invalidateGeneration(); let request = generationRevision
    pendingExplorationParentID = id; returnToEditing(); stage = .explore
    await perform("Retaining exploration choice…") {
      try await store.chooseCandidate(id, offeredItems: items)
      if request == self.generationRevision { try await self.refresh() }
    }
    guard request == generationRevision, !needsRecovery, !closing, error == nil else {
      if request == generationRevision { pendingExplorationParentID = nil }
      return
    }
    await generate(refining: true)
  }

  func generate(refining: Bool, recommendation: Bool = false, broadAnchor: UUID? = nil) async {
    guard let store, let source = selectedSource else { return }
    guard acceptsChanges, !needsRecovery else { return }
    let parent = refining ? candidate : nil
    if let parent, let reason = candidateRefinementUnavailableReason(parent) { error = reason; return }
    guard !refining || parent != nil else { return }
    let options = committedAnalysisOptions, checkpoint = activeCheckpoint
    guard broadAnchor == nil || (!refining && broadAnchor == candidate?.id && program != nil
      && candidate?.sourceID == source.id
      && document?.rounds.first(where: { $0.id == candidate?.roundID })?.analysisOptions == options) else { return }
    let broadPreview = broadAnchor.flatMap { previews[$0] }
    invalidateGeneration()
    let request = generationRevision, navigation = photoSelectionRevision
    let terminalRevision = terminalPublicationRevision
    generationActive = true
    pendingBroadAnchorID = broadAnchor; pendingBroadAnchorPreview = broadPreview
    defer {
      if generationRevision == request {
        generationActive = false; pendingExplorationParentID = nil
        pendingBroadAnchorID = nil; pendingBroadAnchorPreview = nil
      }
    }
    let parentDepth = parent.flatMap { value in document?.rounds.first { $0.id == value.roundID }?.explorationDepth } ?? 0
    let depth = refining ? min(10_000, parentDepth + 1) : 0
    let radius: Double? = refining ? max(0.015, 0.06 * pow(0.85, Double(depth - 1))) : nil
    let inheritedRevision = parent.flatMap { self.document?.latestPrune(candidateID: $0.id) }
    pendingExplorationParentID = parent?.id
    returnToEditing()
    let pen = strokeStyle, nominalWidth = nominalPenWidthMM, panelCount = recommendation ? (checkpoint?.ranker == nil ? 1 : 3) : min(9, max(3, count))
    let terminalCurrent: @MainActor () -> Bool = {
      self.acceptsChanges && self.photoSelectionRevision == navigation
        && self.terminalPublicationRevision == terminalRevision && self.selectedSource?.id == source.id
        && self.committedAnalysisOptions == options
    }
    await perform(refining ? "Preparing refinement…" : "Preparing broad exploration…", isStillCurrent: terminalCurrent) {
      guard request == self.generationRevision, self.selectedSource?.id == source.id,
        self.committedAnalysisOptions == options, !self.closing else { throw CancellationError() }
      self.cancelRequested = false
      let data = try await store.sourceData(source.id)
      guard request == self.generationRevision, !self.closing else { throw CancellationError() }
      let seed = UInt64.random(in: 1...UInt64.max)
      do { try checkpoint?.validateForInference() }
      catch { throw FlowPortfolioError.invalid(error.localizedDescription) }
      let recipes: [FlowArtistRecipe]
      if self.renderOverride != nil {
        recipes = parent?.recipe.refined(count: panelCount, seed: seed, radius: radius ?? 0.06)
          ?? FlowArtistRecipe.broad(count: panelCount, seed: seed)
      } else {
        let renderer = self.renderer
        let worker = Task.detached(priority: .userInitiated) {
          try await renderer.proposals(data: data, count: panelCount, seed: seed,
            parent: parent?.recipe, checkpoint: checkpoint, analysisOptions: options,
            refinementRadius: radius ?? 0.06, photoReference: source.photo)
        }
        self.proposing = worker
        defer { self.proposing = nil }
        recipes = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
      }
      guard request == self.generationRevision, !self.closing else { throw CancellationError() }
      let round = try await store.beginRound(sourceID: source.id, recipes: recipes,
        parentCandidateID: parent?.id, modelID: checkpoint?.id, seed: seed, analysisOptions: options,
        explorationDepth: depth, refinementRadius: radius, explorationPolicy: "contracting-neighborhood-v1")
      guard terminalCurrent() else {
        try await store.finishRound(round.id, cancelled: true); return
      }
      await self.publicationBarrier?(.roundBegan(round.id))
      if terminalCurrent() { self.stage = .explore }
      do { try await self.refresh(photoRevision: navigation, isStillCurrent: terminalCurrent) }
      catch is CancellationError { /* Finish the admitted round below. */ }
      var scores: [(UUID, Double, [Int])] = []
      var cancelled = false
      var historyRefusal: String?
      var frozenInput: PortraitFlowDrawingProducer.Input?
      for (slot, recipe) in recipes.enumerated() {
        if Task.isCancelled || self.cancelRequested || request != self.generationRevision { cancelled = true; break }
        self.progress = "Drawing \(slot + 1) of \(recipes.count)…"
        let generated: PortraitAuthoringRenderer.GeneratedCandidate
        let isExactAnchor = slot == 0 && parent?.recipe == recipe
        do {
          let renderer = self.renderer, override = self.renderOverride
          let input: PortraitFlowDrawingProducer.Input
          if let frozenInput { input = frozenInput }
          else {
            let parentLink: SourceLink<DrawingRef>
            if let parent {
              let retained = try await store.retainedDrawing(candidateID: parent.id, revisionID: inheritedRevision?.id)
              guard let reference = retained.reference else { throw DrawingExchangeError.mismatchedParent }
              parentLink = .present(reference)
            } else { parentLink = .none }
            input = .init(data: data, parent: parentLink, photo: try await store.sourcePhoto(source.id))
            frozenInput = input
          }
          let settings = PortraitFlowDrawingProducer.Settings(recipe: recipe,
            analysisOptions: options, strokeStyle: pen, nominalPenWidthMM: nominalWidth)
          var anchor: PortraitAuthoringRenderer.Anchor?
          if isExactAnchor, let parent {
            anchor = .init(result: PortraitRenderResult(raster: try await store.candidateRaster(parent.id),
              program: try await store.candidateProgram(parent.id)), preview: try await store.candidatePreview(parent.id),
              removed: Set(inheritedRevision?.removedIndices ?? []))
          }
          guard request == self.generationRevision, !self.cancelRequested else { throw CancellationError() }
          let frozenAnchor = anchor
          let worker = Task.detached(priority: .userInitiated) {
            try await renderer.generate(input: input, settings: settings, anchor: frozenAnchor, checkpoint: checkpoint, override: override)
          }
          self.rendering = worker
          generated = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
          self.rendering = nil
        } catch is CancellationError {
          self.rendering = nil; cancelled = true
          try await store.failCandidate(roundID: round.id, slot: slot, message: "Cancelled")
          break
        } catch {
          self.rendering = nil
          try await store.failCandidate(roundID: round.id, slot: slot, message: error.localizedDescription)
          continue
        }
        let production = generated.production, preview = generated.preview, removed = generated.removed
        let probabilities = generated.probabilities, score = generated.score
        // An obsolete renderer may finish after cancellation (e.g. Vision).
        // It has no authority to commit a candidate into the visible new input.
        if request != self.generationRevision || self.cancelRequested { cancelled = true; break }
        // Storage failures are not renderer failures. Stop without overwriting a
        // completed slot; recovery marks any unfinished round interrupted.
        let saved: FlowPortfolioCandidate
        do {
          saved = try await store.completeCandidate(roundID: round.id, slot: slot,
            production: production, previewPNG: preview)
        } catch let refusal as FlowAuthoringHistoryAdmissionError {
          // A finite-history refusal is local admission, not failed autosave.
          // Settle the exact slot and round through the normal terminal path.
          try await store.failCandidate(roundID: round.id, slot: slot, message: refusal.reason)
          historyRefusal = refusal.reason; cancelled = true; break
        }
        await self.publicationBarrier?(.candidateAdmitted(saved.id))
        if isExactAnchor, let inheritedRevision {
          _ = try await store.applyPrune(candidateID: saved.id, action: .inheritedSelection,
            indices: removed.sorted(), inheritedFromRevisionID: inheritedRevision.id)
        } else if let checkpoint, let probabilities {
          _ = try await store.applyPrune(candidateID: saved.id, action: .modelProposal,
            indices: removed.sorted(), modelID: checkpoint.id, probabilities: probabilities,
            threshold: 0.65, policy: "threshold-keep-one-v1")
        }
        scores.append((saved.id, score, removed.sorted()))
        if request == self.generationRevision {
          do { try await self.refresh(photoRevision: navigation, isStillCurrent: terminalCurrent) }
          catch is CancellationError { /* Navigation still requires durable settlement. */ }
        }
      }
      cancelled = cancelled || self.cancelRequested || request != self.generationRevision
      let ordered = checkpoint?.ranker == nil ? scores.map(\.0) : scores.sorted { $0.1 > $1.1 }.map(\.0)
      let winner = checkpoint?.ranker == nil ? nil : ordered.first
      let scoredMask = winner.flatMap { id in scores.first(where: { $0.0 == id })?.2 }
      try await store.finishRound(round.id, cancelled: cancelled, displayOrder: ordered,
        recommendedCandidateID: winner, recommendedRemovedIndices: scoredMask)
      if terminalCurrent(), self.round?.id == round.id {
        await self.publicationBarrier?(.terminalRefresh(round.id))
        try await self.refresh(photoRevision: navigation, isStillCurrent: { terminalCurrent() && self.round?.id == round.id })
      }
      guard terminalCurrent(), self.round?.id == round.id else { return }
      if let historyRefusal { self.error = historyRefusal; self.progress = historyRefusal; return }
      self.progress = cancelled ? "Generation cancelled; completed previews remain in this session." : "Choose a drawing to retain and refine or prune."
    }
  }

  func ensureRecommendation() async {
    guard acceptsChanges, !isBusy, !needsRecovery, !regionPreviewPending, let source = selectedSource, let store else { return }
    let options = committedAnalysisOptions, checkpoint = activeCheckpoint?.id
    var intent = generationIntentRevision
    func isCurrent() -> Bool {
      !Task.isCancelled && acceptsChanges && !regionPreviewPending && !needsRecovery
        && generationIntentRevision == intent && selectedSource?.id == source.id
        && committedAnalysisOptions == options && activeCheckpoint?.id == checkpoint
    }
    clearRecommendationFailure()
    // At most one new budget is rendered. Evicted metadata cannot create an
    // unbounded retry loop, and corrupt retained work stays a truthful failure.
    for attempt in 0...1 {
      guard isCurrent() else { return }
      if let candidate = recommendationProposal {
        do {
          _ = try await store.candidateProgram(candidate.id)
          _ = try await store.candidatePreview(candidate.id)
          guard isCurrent() else { return }
          verifiedRecommendationIDs = [candidate.id]; clearRecommendationFailure()
          await browseCandidate(candidate.id)
          return
        } catch {
          guard isCurrent() else { return }
          reportRecommendationFailure(candidate.id, reason: "Suggestion unavailable: " + error.localizedDescription, excludeTemporary: candidate.drawing == nil)
          if candidate.drawing != nil { return }
        }
      }
      guard attempt == 0, isCurrent() else { return }
      await generate(refining: false, recommendation: true)
      // generate owns exactly one new admission; any other invalidation wins.
      guard generationIntentRevision == intent &+ 1 else { return }
      intent = generationIntentRevision
    }
  }
  func exploreRecommendation() async {
    guard let candidate = recommendationCandidate, !isBusy else { return }
    let source = selectedSource?.id, options = committedAnalysisOptions
    await browseCandidate(candidate.id)
    guard !Task.isCancelled, selectedSource?.id == source, committedAnalysisOptions == options,
      self.candidate?.id == candidate.id else { return }
    await generate(refining: false, broadAnchor: candidate.id)
  }

}

extension PortraitAuthoringRenderer {
  /// Recipe selection performs one cached source preparation, never a hidden
  /// drawing batch. The returned count is the complete rendering budget.
  func proposals(data: Data, count: Int, seed: UInt64, parent: FlowArtistRecipe?,
    checkpoint: FlowArtistCheckpoint?, analysisOptions: PortraitAnalysisOptions = PortraitAuthoringRenderer.analysisOptions,
    refinementRadius: Double = 0.06, photoReference: PhotoRef? = nil) async throws -> [FlowArtistRecipe] {
    try Task.checkCancellation()
    if let checkpoint { try checkpoint.validateForInference() }
    let raster = try await preparationCache.analyzedRaster(data: data, options: analysisOptions, photoReference: photoReference)
    return try FlowArtistProposals.propose(count: count, seed: seed, parent: parent,
      raster: raster, checkpoint: checkpoint, refinementRadius: refinementRadius)
  }

  func generate(input: PortraitFlowDrawingProducer.Input, settings: PortraitFlowDrawingProducer.Settings,
    anchor: Anchor?, checkpoint: FlowArtistCheckpoint?,
    override: (@Sendable (Data, FlowArtistRecipe, StrokeStyle) async throws -> PortraitRenderResult)?) async throws -> GeneratedCandidate {
    try Task.checkCancellation()
    let production: DrawingProduction<PortraitRenderResult>
    if let anchor {
      production = try PortraitFlowDrawingProducer.admit(result: anchor.result, input: input,
        settings: settings, origin: .reusedArtifacts)
    } else if let override {
      let result = try await override(input.data, settings.recipe, settings.strokeStyle)
      production = try PortraitFlowDrawingProducer.admit(result: result, input: input, settings: settings, origin: .providedArtifacts)
    } else {
      production = try await PortraitFlowDrawingProducer().produce(input: input, settings: settings, preparationCache: preparationCache)
    }
    try Task.checkCancellation()
    let program = production.drawing.program
    let raster = production.artifacts.raster
    let preview = try anchor?.preview ?? Self.preview(program)
    try Task.checkCancellation()
    let removed: Set<Int>, probabilities: [Double]?
    if let anchor { removed = anchor.removed; probabilities = nil }
    else if let checkpoint {
      let features = FlowArtistFeatures.strokes(recipe: settings.recipe, program: program, raster: raster)
      try Task.checkCancellation()
      let values = try checkpoint.deletionProbabilities(strokeFeatures: features)
      probabilities = values; removed = try checkpoint.removedIndices(probabilities: values)
    } else { removed = []; probabilities = nil }
    try Task.checkCancellation()
    let score = try checkpoint?.score(features: FlowArtistFeatures.drawing(recipe: settings.recipe,
      program: program, raster: raster, removedIndices: removed)) ?? 0
    try Task.checkCancellation()
    return .init(production: production, preview: preview, removed: removed, probabilities: probabilities, score: score)
  }

}
