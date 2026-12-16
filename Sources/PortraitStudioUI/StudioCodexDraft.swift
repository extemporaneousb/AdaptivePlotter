import DrawingLibrary
import Foundation
import Observation
import PlotterModel
import PortraitCore
import PortraitLibrary

struct StudioCodexCandidate: Sendable {
  let attempt: UUID
  let drawing: Drawing
  let photo: StudioCodexPhoto?
  let requestedSize: Size2<MachineSpace>?
  let target: DrawingTarget?
  let style: StrokeStyle
  let budget: ArtistBudget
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
    let parents: [UUID]
    let intent: DrawingLibraryRetentionIntent
    let lineageUnavailable: String?
    let corrected: Bool
  }

  private(set) var photoReference: ImageInputRef?
  private(set) var crop: StudioCodexPhoto?
  let photoOwner: PhotoRef?
  let observation: DrawingDestinationAuthoringTarget?
  let model: CodexModelIdentity
  var instruction = ""
  var usePhoto = false
  var useTarget = false
  var requestedHeight = ""
  var approval = false
  private(set) var phase: Phase = .ready
  private(set) var message: String?
  private(set) var diagnostics: [CorpusDiagnostic] = []
  private(set) var candidate: Candidate?
  private var refusal: StudioCodexRepair?
  private var retainedRefusal: UUID?
  private var admitted: Admission?
  private var usedCorrection = false
  private static let blankField = try! Size2<FieldSpace>(width: 100, height: 100)
  private static let limits = ArtistBudget(maximumStrokes: 1_500, maximumPoints: 20_000, maximumFeedbackCalls: 0)

  private struct Admission: Sendable {
    let instructions: String
    let height: Double?
    let usePhoto: Bool
    let observation: DrawingDestinationAuthoringTarget?
    let consent: CorpusAdmission
  }

  init(photoReference: ImageInputRef?, photoOwner: PhotoRef?, observation: DrawingDestinationAuthoringTarget?,
    model: CodexModelIdentity) {
    self.photoReference = photoReference
    self.photoOwner = photoOwner
    self.observation = observation
    self.model = model
  }

  func prepareCrop(_ load: @escaping @MainActor () async throws -> StudioCodexPhoto) -> Task<Void, Never> {
    phase = .preparing
    return Task {
      do {
        let photo = try await load()
        try Task.checkCancellation()
        guard photo.frozen.photo.reference == photoOwner else { throw StudioCodexError.cropUnavailable }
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
  var canCorrect: Bool { phase == .refused && refusal != nil && !usedCorrection }
  var canGenerate: Bool {
    let bytes = instruction.utf8.count
    let validHeight = requestedHeight.isEmpty || Double(requestedHeight).map { $0.isFinite && $0 > 0 && $0 <= 100_000 } == true
    return phase == .ready && approval && bytes > 0 && bytes <= 4_096 && (useTarget || validHeight)
      && !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && (!usePhoto || photoReference != nil) && (!useTarget || observation != nil)
  }

  func run(correcting: Bool, transport: any CodexModelTransport, library: DrawingLibrary,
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
      change = .init(instructions: instruction, height: useTarget ? nil : Double(requestedHeight), usePhoto: usePhoto,
        observation: useTarget ? observation : nil, consent: library.corpusAdmissionSnapshot())
      admitted = change
    }
    approval = false
    phase = .preparing
    message = nil
    diagnostics = []
    let attempt = UUID()
    let parents = correcting ? retainedRefusal.map { [$0] } ?? [] : []
    let lineageUnavailable = correcting && parents.isEmpty ? "The preceding refusal is not retained under the admitted consent." : nil
    return Task {
      var capture: PortraitCorpusCapture?
      let raw = StudioCodexRaw()
      var admittedRequest: ArtistRequest<CodexStrokeProfile.Settings>?
      do {
        let photo: StudioCodexPhoto?
        if change.usePhoto, let crop { photo = crop }
        else if change.usePhoto, let photoReference {
          photo = try await StudioCodexPhoto.load(photoReference, photo: photoOwner, from: library)
        } else { photo = nil }
        guard current() else { throw CancellationError() }
        let field = photo?.field ?? change.observation?.target.field ?? Self.blankField
        let target = change.observation?.target
        guard target?.field == field || target == nil else { throw StudioCodexError.fieldMismatch }
        let requestedSize = try change.height.map { try Size2<MachineSpace>(width: $0 * field.width / field.height, height: $0) }
          ?? target?.intendedSize
        capture = await PortraitCorpusCapture.begin(library, id: attempt, source: photo?.frozen.photo.reference,
          status: status, admission: change.consent, draftInput: crop == nil ? nil : photo?.frozen)
        guard current() else { throw CancellationError() }
        let style = PortraitAuthoringModel.defaultStrokeStyle
        let request = ArtistRequest(input: photo.map { .image($0.input) } ?? .blank,
          requestedSize: requestedSize, target: target, instructions: change.instructions,
          settings: CodexStrokeProfile.Settings(programID: ProgramID(), field: field, style: style,
            correctionOf: repair?.attempt,
            refusedRaw: repair.map { .hash($0.raw) },
            refusedDiagnostics: try repair.map { .hash(try DrawingArtifactCoding.encoder().encode($0.diagnostics)) },
            preparedPNG: photo.map { .hash($0.png) }, targetObservation: try change.observation?.evidenceDigest()),
          identity: .init(artist: CodexStrokeProfile.producer, revision: CodexStrokeProfile.revision,
            modelRevision: model.model + "/" + model.revision),
          attempt: .sample(attempt), budget: Self.limits, capture: capture?.sink)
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
        let remote = try StudioCodexArtist.submission(for: request, repair: repair, preparedPNG: photo?.png)
        phase = .generating
        let result = try await ArtistHost.shared.draw(StudioCodexArtist(transport: transport, remote: remote,
          approvedIdentity: model, raw: raw), request: request)
        let cliVersion = await raw.cliVersion
        guard current() else { throw CancellationError() }
        guard let program = result.program else {
          await refuse(attempt, request: request, raw: raw.bytes, diagnostics: result.diagnostics.map(CorpusDiagnostic.init),
            capture: capture, library: library, parents: parents, lineageUnavailable: lineageUnavailable, current: current)
          return
        }
        let record = try DrawingArtifactCoding.encoder().encode(
          StudioCodexArtist.Receipt(model: model.model, modelRevision: model.revision, cliVersion: cliVersion))
        let receipt = try DrawingProducerReceipt(id: CodexStrokeProfile.producer,
          version: CodexStrokeProfile.revision, recordJSON: record)
        let dimensions = try requestedSize.map { try Size2<FieldSpace>(width: $0.width, height: $0.height) }
        let drawing = try Drawing(program: program, input: photo.map { .present($0.frozen.reference) } ?? .none,
          parent: .none, producer: receipt, units: DrawingUnits(intendedPhysicalFieldMM: dimensions))
        candidate = .init(value: .init(attempt: attempt, drawing: drawing, photo: photo,
          requestedSize: requestedSize, target: target, style: style, budget: Self.limits),
          capture: capture, parents: parents, intent: .init(), lineageUnavailable: lineageUnavailable, corrected: correcting)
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
        try CodexModelRequest.validatePrompt(StudioCodexArtist.prompt(for: request, repair: repair))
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

  func beginSave() -> Candidate? {
    guard phase == .compiled, let candidate else { return nil }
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
