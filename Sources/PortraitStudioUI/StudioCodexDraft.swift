import DrawingLibrary
import Foundation
import Observation
import PlotterModel
import PortraitCore
import PortraitLibrary
import PortraitArtists

struct StudioCodexCandidate: Sendable {
  let attempt: UUID
  let draft: StudioArtistDraft<StudioPreparedPhoto?>
  let style: StrokeStyle
  var drawing: Drawing { draft.drawing }
  var photo: StudioPreparedPhoto? { draft.artifacts }
  var requestedSize: Size2<MachineSpace>? { draft.provenance.requestedSize }
  var target: DrawingTarget? { draft.provenance.target }
  var budget: ArtistBudget { draft.provenance.budget }
  var preview: CorpusPreviewRecipe {
    if target == nil { return CorpusPreviewRecipe(drawing) }
    return .init(physicalHeightMM: requestedSize?.height ?? CorpusPreviewRecipe(drawing).physicalHeightMM,
      physicalWidthMM: requestedSize?.width, appearance: appearance)
  }
  var appearance: DrawingStrokeAppearance {
    guard let target else { return .unknown }
    return .placed(style, targetMaterial: target.material, unknownAuthoredWidth: true)
  }
}

@Observable @MainActor
final class StudioCodexDraft {
  enum Phase: Equatable { case ready, preparing, generating, refused, failed, compiled, saving }
  struct Candidate {
    let value: StudioCodexCandidate
    let capture: PortraitCorpusCapture?
    let proof: StudioCodexProof?
    let parents: [UUID]
    let intent: DrawingLibraryRetentionIntent
    let lineageUnavailable: String?
    let corrected: Bool
    let estimate: PortraitPlotEstimate
    let artwork: ArtistArtwork?
  }

  private(set) var photoReference: ImageInputRef?
  private(set) var crop: StudioPreparedPhoto?
  let photoOwner: PhotoRef?
  let observation: DrawingDestinationAuthoringTarget?
  private(set) var model: DrawingModelIdentity
  let catalog: (any DrawingModelCatalog)?
  private(set) var models: [DrawingModelOption] = []
  private(set) var modelError: String?
  private(set) var modelNotice: String?
  private(set) var loadingModels = false
  var selectedOption: DrawingModelOption? { models.first { $0.id == model.model } }
  var modelReady: Bool { catalog == nil || selectedOption != nil }
  var providerName: String { catalog?.providerName ?? "Codex" }
  private(set) var prompt: StudioDrawingPrompt? = .portrait
  private var customInstruction = ""
  var instruction: String {
    get { prompt?.instructions(usePhoto: usePhoto) ?? customInstruction }
    set {
      guard phase == .ready, newValue != instruction else { return }
      customInstruction = newValue
      prompt = nil
      approval = false
    }
  }

  func selectPrompt(_ choice: StudioDrawingPrompt?) {
    guard phase == .ready, prompt != choice else { return }
    prompt = choice
    approval = false
  }

  var usePhoto = false {
    didSet {
      if oldValue != usePhoto {
        guideKind = nil
        approval = false
      }
    }
  }
  var useTarget = false { didSet { if oldValue != useTarget { approval = false } } }
  var requestedHeight = "" { didSet { if oldValue != requestedHeight { approval = false } } }
  var guideKind: StudioArtistGuide.Kind? {
    didSet { if oldValue != guideKind { approval = false } }
  }
  private(set) var submittedGuide: StudioArtistGuide?
  // Reuse exactly the same revision instructions on a compiler correction.
  private var revisionNotes: String?
  struct Reference: Sendable {
    let drawing: Drawing
    let target: DrawingTarget?
  }
  private(set) var previous: Reference?
  var canUsePrevious: Bool {
    guard let previous else { return false }
    if usePhoto, let photoReference { return previous.drawing.input == .present(photoReference) }
    return !usePhoto && previous.drawing.input == .none
  }
  var proportionalTarget: Bool {
    guard let target = observation?.target else { return false }
    return target.field.preservesAspect(at: target.intendedSize)
  }
  var plotPolicy: PortraitPlotEstimate.Policy? {
    .init(target: useTarget ? observation?.target : nil, requestedHeightMM: useTarget ? nil : Double(requestedHeight))
  }
  var approval = false
  private(set) var phase: Phase = .ready
  private(set) var message: String?
  private(set) var progress: DrawingModelProgress?
  private(set) var diagnostics: [CorpusDiagnostic] = []
  private(set) var candidate: Candidate?
  private var refusal: StudioCodexRepair?
  private var retainedRefusal: UUID?
  private var admitted: Admission?
  private var usedCorrection = false
  private static let blankField = try! Size2<FieldSpace>(width: 100, height: 100)

  private struct Admission: Sendable {
    let model: DrawingModelIdentity
    let instructions: String
    let height: Double?
    let usePhoto: Bool
    let guideKind: StudioArtistGuide.Kind?
    let observation: DrawingDestinationAuthoringTarget?
    let consent: CorpusAdmission
  }

  init(photoReference: ImageInputRef?, photoOwner: PhotoRef?, observation: DrawingDestinationAuthoringTarget?,
    model: DrawingModelIdentity, catalog: (any DrawingModelCatalog)? = nil, savedDrawing: Drawing? = nil) {
    self.catalog = catalog
    self.photoReference = photoReference
    self.usePhoto = photoReference != nil
    self.photoOwner = photoOwner
    self.observation = observation
    self.model = model
    if let drawing = savedDrawing, drawing.capabilities.supportsArtworkReview,
      let photoReference, drawing.input == .present(photoReference) {
      previous = Reference(drawing: drawing, target: nil)
    }
  }

  struct Preference: Codable {
    let provider: String
    let model: String
    let effort: String?
  }

  var preference: Preference {
    .init(provider: providerName, model: model.model, effort: model.effort?.rawValue)
  }

  func loadModels(preferred: Preference? = nil) async {
    guard let catalog, models.isEmpty, !loadingModels, admitted == nil else { return }
    loadingModels = true
    modelError = nil
    approval = false
    defer { loadingModels = false }
    do {
      let options = try await catalog.availableModels()
      try Task.checkCancellation()
      guard !options.isEmpty, Set(options.map(\.id)).count == options.count else { throw CodexModelError.noModels }
      let saved = preferred.flatMap { $0.provider == providerName ? $0 : nil }
      let requested = saved?.model ?? model.model
      let option = options.first { $0.id == requested } ?? options.first { $0.id == model.model } ?? options[0]
      let effort = saved.map(\.effort) ?? model.effort?.rawValue
      let valid = effort.flatMap { value in option.efforts.first { $0.rawValue == value } }
      if option.id != requested || (effort != nil && valid == nil) {
        modelNotice = "Previous settings unavailable. Review the current selection before sending."
      }
      models = options
      model = .init(model: option.id, revision: model.revision, effort: valid ?? option.defaultEffort)
    } catch is CancellationError {
      return
    } catch {
      modelError = error.localizedDescription
    }
  }

  func selectModel(_ id: String) {
    guard phase == .ready, model.model != id, let option = models.first(where: { $0.id == id }) else { return }
    let effort = model.effort.flatMap { option.efforts.contains($0) ? $0 : nil } ?? option.defaultEffort
    model = .init(model: id, revision: model.revision, effort: effort)
    modelNotice = nil
    approval = false
  }

  func selectEffort(_ effort: DrawingModelIdentity.Effort) {
    guard phase == .ready, effort != model.effort, selectedOption?.efforts.contains(effort) == true else { return }
    model = .init(model: model.model, revision: model.revision, effort: effort)
    modelNotice = nil
    approval = false
  }

  func prepareCrop(_ load: @escaping @MainActor () async throws -> StudioPreparedPhoto) -> Task<Void, Never> {
    phase = .preparing
    return Task {
      do {
        let photo = try await load()
        try Task.checkCancellation()
        guard photo.frozen.photo.reference == photoOwner else { throw StudioCropError.cropUnavailable }
        crop = photo
        photoReference = photo.frozen.reference
        usePhoto = true
        phase = .ready
      } catch {
        guard !Task.isCancelled else { return }
        crop = nil
        photoReference = nil
        usePhoto = false
        approval = false
        message = error.localizedDescription + " Only the blank field is available."
        phase = .ready
      }
    }
  }

  var busy: Bool { phase == .preparing || phase == .generating || phase == .saving }
  var canEditFailedRequest: Bool { phase == .failed && !usedCorrection && catalog != nil }

  func editFailedRequest() {
    guard canEditFailedRequest else { return }
    admitted = nil
    submittedGuide = nil
    approval = false
    message = nil
    phase = .ready
  }

  var canCorrect: Bool { phase == .refused && refusal != nil && !usedCorrection }
  var canGenerate: Bool {
    let bytes = instruction.utf8.count
    let validHeight = requestedHeight.isEmpty || Double(requestedHeight).map { $0.isFinite && $0 > 0 && $0 <= 100_000 } == true
    return phase == .ready && modelReady && approval && bytes > 0 && bytes <= 4_096 && (useTarget || validHeight)
      && !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && (!usePhoto || photoReference != nil) && (!useTarget || proportionalTarget)
      && (guideKind?.requiresPhoto != true || usePhoto) && (guideKind != .revision || canUsePrevious) && plotPolicy != nil
  }

  func run(correcting: Bool, transport: any DrawingModelProvider, library: DrawingLibrary,
    status: PortraitCorpusCaptureStatus, current: @escaping @MainActor () -> Bool) -> Task<Void, Never>? {
    let repair: StudioCodexRepair?
    let change: Admission
    if correcting {
      guard canCorrect, approval, let admitted, let refusal else { return nil }
      repair = refusal
      change = admitted
      usedCorrection = true
    } else {
      guard canGenerate else { return nil }
      repair = nil
      change = .init(model: model, instructions: instruction, height: useTarget ? nil : Double(requestedHeight), usePhoto: usePhoto,
        guideKind: guideKind, observation: useTarget ? observation : nil, consent: library.corpusAdmissionSnapshot())
      admitted = change
    }
    approval = false
    phase = .preparing
    message = nil
    diagnostics = []
    let model = change.model
    let attempt = UUID()
    let parents = correcting ? retainedRefusal.map { [$0] } ?? [] : []
    let lineageUnavailable = correcting && parents.isEmpty ? "The preceding refusal is not retained under the admitted consent." : nil
    return Task {
      defer { progress = nil }
      var capture: PortraitCorpusCapture?
      let raw = StudioCodexRaw()
      var admittedRequest: ArtistRequest<CodexStrokeProfile.Settings>?
      do {
        let photo: StudioPreparedPhoto?
        if change.usePhoto, let crop { photo = crop }
        else if change.usePhoto, let photoReference {
          photo = try await StudioPreparedPhoto.load(photoReference, photo: photoOwner, from: library)
        } else if change.usePhoto { throw StudioCropError.cropUnavailable }
        else { photo = nil }
        guard current() else { throw CancellationError() }
        let field = photo?.field ?? change.observation?.target.field ?? Self.blankField
        let target = change.observation?.target
        guard target?.field == field || target == nil else { throw StudioCropError.fieldMismatch }
        let requestedSize = try change.height.map { try Size2<MachineSpace>(width: $0 * field.width / field.height, height: $0) }
          ?? target?.intendedSize
        capture = await PortraitCorpusCapture.begin(library, id: attempt, source: photo?.frozen.photo.reference,
          status: status, admission: change.consent, draftInput: crop == nil ? nil : photo?.frozen)
        guard current() else { throw CancellationError() }
        let style = PortraitAuthoringModel.defaultStrokeStyle
        // Establish the remote and comparison constraints before invocation.
        // A blank or device-specific request cannot answer a no-target crop question.
        let context: StudioComparisonContext?
        if let photo, target == nil, PortraitImageAnalyzer.cachedRasterIsCompatible(photo.raster, with: .flowEdges) {
          context = try StudioComparisonContext(input: photo.frozen, field: field, style: style, requestedSize: requestedSize)
          guard context?.reference == .hash(photo.png) else { throw StudioCropError.cropPixels }
        } else { context = nil }
        let guide: StudioArtistGuide?
        if correcting {
          guide = submittedGuide
        } else {
          revisionNotes = nil
          switch change.guideKind {
          case .grid:
            guard let photo else { throw StudioCropError.cropUnavailable }
            guide = try await Self.gridGuide(photo)
          case .flow:
            guard let photo else { throw StudioCropError.cropUnavailable }
            let reference = try await StudioFlowGuide.make(photo: photo, style: style,
              requestedSize: requestedSize, target: target, budget: context?.budget ?? StudioComparisonContext.limits)
            guide = .init(kind: .flow, reference: reference, feedback: nil)
          case .revision:
            guard let previous, previous.drawing.program.fieldExtent == field,
              previous.drawing.input == (photo.map { .present($0.frozen.reference) } ?? .none) else {
              throw StudioCropError.fieldMismatch
            }
            (guide, revisionNotes) = try await Self.revisionGuide(previous)
          case nil:
            guide = nil
          }
          guard current() else { throw CancellationError() }
          submittedGuide = guide
        }
        let request = ArtistRequest(input: photo.map { .image($0.input) } ?? .blank,
          requestedSize: requestedSize, target: target,
          instructions: [change.instructions, revisionNotes].compactMap { $0 }.joined(separator: "\n"),
          settings: CodexStrokeProfile.Settings(programID: ProgramID(), field: field, style: style,
            correctionOf: repair?.attempt,
            refusedRaw: repair.map { .hash($0.raw) },
            refusedDiagnostics: try repair.map { .hash(try DrawingArtifactCoding.encoder().encode($0.diagnostics)) },
            preparedPNG: photo.map { .hash($0.png) }, targetObservation: try change.observation?.evidenceDigest(),
            reasoningEffort: model.effort?.rawValue, guideKind: guide?.kind,
            guidePNG: guide.map { .hash($0.reference.png) },
            guideGeometry: guide.map { .hash(Data($0.reference.geometry.utf8)) }),
          identity: .init(artist: StudioArtists.codex.descriptor.id, revision: StudioArtists.codex.descriptor.revision,
            modelRevision: model.model + "/" + model.revision),
          attempt: .sample(attempt), budget: context?.budget ?? StudioComparisonContext.limits, capture: capture?.sink)
        admittedRequest = request
        if let photo, let capture {
          await capture.sink.record(.artifact(.analysis, photo.luminance))
          await capture.sink.record(.artifact(.preparedInput, photo.png))
        }
        if let observation = change.observation, let capture {
          let bytes = try DrawingArtifactCoding.encoder().encode(observation)
          await capture.sink.record(.artifact(.targetObservation, bytes))
        }
        guard current() else { throw CancellationError() }
        let remote = try StudioCodexArtist.submission(for: request, repair: repair, preparedPNG: photo?.png,
          selection: model, guide: guide)
        progress = remote.progress
        phase = .generating
        let result = try await StudioArtists.codex.make().draw(StudioCodexArtist(transport: transport, remote: remote,
          raw: raw), request: request)
        let cliVersion = await raw.cliVersion
        guard current() else { throw CancellationError() }
        guard let program = result.program else {
          await refuse(attempt, request: request, raw: raw.bytes, diagnostics: result.diagnostics.map(CorpusDiagnostic.init),
            capture: capture, library: library, parents: parents, lineageUnavailable: lineageUnavailable, current: current)
          return
        }
        let proof: StudioCodexProof?
        if let context, let photo { proof = try StudioCodexProof(context: context, photo: photo, result: result) }
        else { proof = nil }
        let receipt = try StudioCodexProof.producer(model: model.model, revision: model.revision,
          cliVersion: cliVersion, reasoningEffort: model.effort?.rawValue, proof: proof)
        let dimensions = try requestedSize.map { try Size2<FieldSpace>(width: $0.width, height: $0.height) }
        let drawing = try Drawing(program: program, input: photo.map { .present($0.frozen.reference) } ?? .none,
          parent: .none, producer: receipt, units: DrawingUnits(intendedPhysicalFieldMM: dimensions))
        let draft = try StudioArtistDraft(drawing: drawing, artifacts: photo, provenance: result.provenance,
          pendingInput: crop == nil ? nil : photo?.frozen, use: result.use)
        let evaluation = try await Self.evaluate(drawing, target: target)
        guard current() else { throw CancellationError() }
        candidate = .init(value: .init(attempt: attempt, draft: draft, style: style),
          capture: capture, proof: proof, parents: parents, intent: .init(), lineageUnavailable: lineageUnavailable, corrected: correcting,
          estimate: evaluation.estimate, artwork: evaluation.artwork)
        refusal = nil
        phase = .compiled
      } catch let failure as ArtistInvocationFailure {
        if let diagnostic = failure.diagnostic, let admittedRequest {
          await refuse(attempt, request: admittedRequest, raw: raw.bytes, diagnostics: [.init(diagnostic)], rejecting: failure.underlyingError,
            capture: capture, library: library, parents: parents, lineageUnavailable: lineageUnavailable, current: current)
        } else {
          await finish(failure, capture: capture, parents: parents, lineageUnavailable: lineageUnavailable, current: current)
        }
      } catch {
        await finish(error, capture: capture, parents: parents, lineageUnavailable: lineageUnavailable, current: current)
      }
    }
  }

  private func refuse(_ attempt: UUID, request: ArtistRequest<CodexStrokeProfile.Settings>, raw: Data?,
    diagnostics: [CorpusDiagnostic], rejecting error: (any Error)? = nil,
    capture: PortraitCorpusCapture?, library: DrawingLibrary, parents: [UUID], lineageUnavailable: String?,
    current: @escaping @MainActor () -> Bool) async {
    await capture?.finish(rejecting: current() ? error : CancellationError(), parents: parents,
      lineageUnavailable: lineageUnavailable)
    guard current() else { return }
    if case .attempt(let record)? = try? await library.corpusRecord(attempt), record.outcome == .rejected {
      retainedRefusal = attempt
    }
    guard current() else { return }
    if !usedCorrection, let raw, String(data: raw, encoding: .utf8) != nil {
      let repair = StudioCodexRepair(attempt: attempt, raw: raw, diagnostics: diagnostics)
      do {
        try CodexModelRequest.validatePrompt(StudioCodexArtist.prompt(for: request, repair: repair, guide: submittedGuide))
        refusal = repair
      } catch {
        message = "The exact refused Stroke and diagnostics exceed the correction submission limit."
      }
    }
    self.diagnostics = diagnostics
    phase = .refused
  }

  private func finish(_ error: any Error, capture: PortraitCorpusCapture?, parents: [UUID], lineageUnavailable: String?,
    current: @escaping @MainActor () -> Bool) async {
    await capture?.finish(rejecting: error, parents: parents, lineageUnavailable: lineageUnavailable)
    guard current() else { return }
    phase = .failed
    message = error.localizedDescription
  }

  private nonisolated static func gridGuide(_ photo: StudioPreparedPhoto) async throws -> StudioArtistGuide {
    try .init(kind: .grid, reference: .grid(photo: photo), feedback: nil)
  }

  private nonisolated static func revisionGuide(_ candidate: Reference) async throws -> (StudioArtistGuide?, String?) {
    let drawing = candidate.drawing
    let estimate = PortraitPlotEstimate(drawing: drawing, target: candidate.target)
    let feedback = estimate.map { value in
      // A short failing path may be absent from the longest-path sample.
      let location = value.firstViolation.map { index in
        let path = drawing.program.strokes[index - 1].path
        let points = path.points
        let start = points[0], middle = points[points.count / 2], end = points[points.count - 1]
        return " First failing stroke \(index). Start (\(start.x), \(start.y)), middle (\(middle.x), \(middle.y)), end (\(end.x), \(end.y))."
      } ?? ""
      return "\(value.summary). \(value.details)\(location)"
    }
    do {
      let guide = try StudioFlowGuide.make(drawing: drawing, target: candidate.target)
      return (.init(kind: .revision, reference: guide, feedback: feedback), nil)
    } catch let refusal as ArtistArtwork.Refusal {
      // A refused draft can be corrected from its coordinates, but must
      // never be rasterized for the artist or the operator.
      let text = try StudioFlowGuide.reference(drawing.program, pointCount: drawing.cachedSummary.pointCount)
      let notes = ["Revise the refused Stroke geometry below. No drawing image is attached.",
        refusal.localizedDescription, feedback, text].compactMap { $0 }.joined(separator: "\n")
      return (nil, notes)
    }
  }

  // A visual revision is a new approved submission. The browser settles the
  // abandoned attempt before discarding any staged retention preparation.
  func beginRevision() -> Candidate? {
    guard phase == .compiled, let candidate, message == nil else { return nil }
    previous = Reference(drawing: candidate.value.drawing, target: candidate.value.target)
    self.candidate = nil
    submittedGuide = nil
    retainedRefusal = nil
    admitted = nil
    usedCorrection = false
    guideKind = .revision
    approval = false
    phase = .ready
    return candidate
  }

  /// Keep failure statistics for correction. Only the checked value can
  /// supply a visible result, Save or Save & Compare.
  private nonisolated static func evaluate(_ drawing: Drawing, target: DrawingTarget?) async throws
    -> (estimate: PortraitPlotEstimate, artwork: ArtistArtwork?) {
    do {
      let artwork = try ArtistArtwork(drawing: drawing, target: target)
      return (artwork.estimate, artwork)
    } catch let refusal as ArtistArtwork.Refusal {
      guard let estimate = PortraitPlotEstimate(drawing: drawing, target: target), !estimate.meetsMinimums
      else { throw refusal }
      return (estimate, nil)
    }
  }

  var canSave: Bool { phase == .compiled && candidate?.artwork != nil }

  func beginSave() -> Candidate? {
    guard canSave, let candidate else { return nil }
    phase = .saving
    message = nil
    return candidate
  }

  func saved() { candidate = nil }

  func saveFailed(_ error: any Error) {
    phase = .compiled
    message = "Save failed. " + error.localizedDescription
  }
}
