import Foundation
import PlotterModel
import PortraitCore

package enum CorpusAdmission: Sendable {
  case disabled, enabled(CorpusConsent), unavailable
}

extension DrawingLibrary {
  /// Check the publication at presentation/operation admission without joining
  /// the writer mailbox. Publication revalidates its generation under the lease.
  package nonisolated func corpusAdmissionSnapshot() -> CorpusAdmission {
    if let published = corpusAdmission.withLock({ $0 }) { return published }
    return corpusPathExists ? .unavailable : .disabled
  }

  private nonisolated var corpusPathExists: Bool {
    FileManager.default.fileExists(atPath: directoryURL.appendingPathComponent(CorpusStorage.path).path)
  }

  func refreshCorpusAdmission(using storage: LibraryExchangeStorage) {
    do { publishCorpusAdmission(try CorpusStorage(files: storage).load()) }
    catch { corpusAdmission.withLock { $0 = .unavailable } }
  }

  private func publishCorpusAdmission(_ state: CorpusState?) {
    corpusAdmission.withLock { published in
      published = state.map { state in state.consent.map { .enabled(CorpusConsent(id: $0)) } ?? .disabled }
    }
  }

  /// Disabling uses only the exact control inventory, so suspect or missing
  /// payloads cannot keep a prior consent generation alive.
  public func setCorpusRetentionEnabled(_ enabled: Bool) throws -> CorpusConsent? {
    if !enabled { corpusAdmission.withLock { $0 = .disabled } }
    guard let (store, prior) = try corpusState(create: enabled, metadataOnly: !enabled) else {
      publishCorpusAdmission(nil)
      return nil
    }
    var state = prior
    if enabled, state.consent == nil { state.consent = UUID() }
    if !enabled { state.consent = nil }
    if state.consent != prior.consent { try store.save(state) }
    publishCorpusAdmission(state)
    return state.consent.map(CorpusConsent.init)
  }

  public func corpusConsent() throws -> CorpusConsent? {
    try corpusState(metadataOnly: true)?.1.consent.map(CorpusConsent.init)
  }

  public func retainCorpusAttempt(_ capture: CorpusAttemptCapture, consent: CorpusConsent,
    correction: CorpusAssessment? = nil, flowPruneBase: DrawingRef? = nil,
    unchangedFlowBasis: [AssessmentRef] = []) throws {
    let (store, initial) = try requireCorpusConsent(consent)
    var state = initial
    let blobs = [capture.inputBytes, capture.previewPNG].compactMap { $0 } + capture.evidence.map(\.bytes)
    let rawCount = capture.rawOutput?.count ?? 0
    guard rawCount <= CorpusLimits.blobBytes, blobs.allSatisfy({ !$0.isEmpty && $0.count <= CorpusLimits.blobBytes }),
      blobs.reduce(rawCount, { $0 + $1.count }) <= CorpusLimits.recordBytes else { throw CorpusError.limit("Attempt artifacts.") }
    let drawingEvidence = try capture.drawing.flatMap { try corpusDrawingProof($0) }
    let admitted = drawingEvidence?.0
    if let admitted, let program = capture.program, admitted.program != program {
      throw CorpusError.invalid("Drawing reference resolves to a different program.")
    }
    let (custody, sourceProof) = try corpusCustody(capture, drawing: admitted)
    var missing = capture.missing
    func mark(_ fact: CorpusMissing.Fact, _ reason: String) {
      if !missing.contains(where: { $0.fact == fact }) { missing.append(.init(fact, reason: reason)) }
    }
    if capture.provenance == nil { mark(.provenance, "This action had no retained artist request.") }
    if capture.provenance?.target == nil { mark(.target, "No admitted physical target accompanied the authoring request.") }
    if case .unavailable(let reason) = custody { mark(.input, reason) }
    else { missing.removeAll { $0.fact == .input } }
    if capture.document == nil { mark(.document, "No typed Stroke candidate was captured.") }
    if capture.program == nil { mark(.program, "No compiled program was captured for this attempt.") }
    if capture.drawing == nil { mark(.drawing, "This attempt did not retain an ordinary Drawing.") }
    else if admitted == nil { mark(.lineage, "The exact linked Drawing could not be opened.") }
    if capture.rawOutput == nil { mark(.rawOutput, "No separate raw response was captured.") }
    if capture.diagnostics.isEmpty { mark(.diagnostics, "No compiler or invocation diagnostics were captured.") }

    var canonicalStroke: CorpusBlob?
    if let program = capture.program {
      do { canonicalStroke = try CorpusBlob(StrokeText.writeCanonical(program).data) }
      catch let error as StrokeDiagnostic { mark(.canonicalStroke, error.localizedDescription) }
    } else { mark(.canonicalStroke, "Canonical text requires a compiled program.") }

    let preview: Data?
    if let recipe = capture.previewRecipe {
      guard let program = capture.program else { throw CorpusError.invalid("Preview recipe requires a program.") }
      do {
        preview = try capture.previewPNG ?? recipe.artwork(program, target: capture.provenance?.target).referencePNG()
      } catch let refusal as ArtistArtwork.Refusal {
        // Keep rejected work available for diagnosis without producing a bitmap.
        preview = nil
        mark(.preview, refusal.localizedDescription)
      }
    } else {
      preview = capture.previewPNG
      if preview == nil { mark(.preview, "No exact preview was captured.") }
      else { mark(.previewReplay, "The exact captured preview has no supported replay recipe.") }
    }
    let targetBasisAttempt: UUID?
    if let witness = capture.evidence.first(where: { $0.role == .targetObservation }) {
      let observation = try JSONDecoder().decode(DrawingDestinationAuthoringTarget.self, from: witness.bytes)
      let basis = try observation.verify()
      targetBasisAttempt = try corpusAttemptIDs(for: [observation.drawing: basis.program])[observation.drawing]
      if targetBasisAttempt == nil { mark(.lineage, "The prepared artwork has no exact retained corpus occurrence.") }
    } else { targetBasisAttempt = nil }
    let attempt = CorpusAttempt(id: capture.id, outcome: capture.outcome, origin: capture.origin,
      provenance: capture.provenance, custody: custody, sourceProof: sourceProof, drawing: capture.drawing, drawingProof: drawingEvidence?.1, targetBasisAttempt: targetBasisAttempt, parents: capture.parents,
      document: capture.document.map(CorpusDocument.init), program: capture.program, canonicalStroke: canonicalStroke,
      preview: preview.map(CorpusBlob.init), previewRecipe: preview == nil ? nil : capture.previewRecipe, rawOutput: capture.rawOutput.map(CorpusBlob.init),
      diagnostics: capture.diagnostics, compilerDiagnostics: capture.compilerDiagnostics, evidence: capture.evidence.map { .init(role: $0.role, blob: .init($0.bytes)) },
      createdAt: capture.createdAt, missing: missing.sorted { $0.fact.rawValue < $1.fact.rawValue })
    guard let correction else {
      guard flowPruneBase == nil, unchangedFlowBasis.isEmpty else {
        throw CorpusError.invalid("Flow evidence needs its committed correction.")
      }
      try retainCorpusRecord(.attempt(attempt), store: store, state: &state)
      return
    }
    guard attempt.outcome == .corrected, correction.author == .human,
      case .correction(_, let successor) = correction.answer, successor == attempt.id else {
      throw CorpusError.invalid("A batched correction must identify the captured successor.")
    }
    let judgment: CorpusAssessment
    if let flowPruneBase, let ref = correction.exchangeAssessment {
      judgment = .init(id: correction.id, target: correction.target, author: correction.author, answer: correction.answer,
        exchangeAssessment: ref, supersedes: correction.supersedes, resultProof: nil,
        flowPruneProof: try corpusFlowPruneProof(assessment: ref, root: flowPruneBase, unchangedBasis: unchangedFlowBasis))
    } else {
      guard flowPruneBase == nil, unchangedFlowBasis.isEmpty else {
        throw CorpusError.invalid("Flow evidence needs its exact judgment reference.")
      }
      judgment = correction
    }
    var changed = try stageCorpusRecord(.attempt(attempt), store: store, state: &state)
    if try stageCorpusRecord(.assessment(judgment), store: store, state: &state) { changed = true }
    if changed { try commitCorpusRecords(store: store, state: state) }
  }

  /// Normalize one already retained Drawing through its exact DX authority.
  /// Original invocation evidence and existing feedback have independent owners.
  public func retainHistoricalCorpusDrawing(_ reference: DrawingRef, id: UUID, consent: CorpusConsent) throws {
    _ = try requireCorpusConsent(consent)
    let historical = try drawing(reference)
    try retainCorpusAttempt(.init(id: id, provenance: nil, document: StrokeCompiler.decompile(historical.program),
      program: historical.program, diagnostics: [], outcome: .accepted, drawing: reference,
      previewRecipe: .init(historical), origin: .retainedBaseline), consent: consent)
  }

  public func retainCorpusComparison(_ comparison: CorpusComparison, consent: CorpusConsent) throws {
    let (store, initial) = try requireCorpusConsent(consent)
    var state = initial
    try retainCorpusRecord(.comparison(comparison), store: store, state: &state)
  }

  public func retainCorpusAssessment(_ offered: CorpusAssessment, consent: CorpusConsent) throws {
    let (store, initial) = try requireCorpusConsent(consent)
    var state = initial
    let assessment: CorpusAssessment
    if let ranking = offered.exchangeRanking {
      guard let db = try commonReadDatabase() else { throw CorpusError.invalid("Exact ranking capsule is unavailable.") }
      let blob = try db.readSnapshot { db in
        try assertSourceReference(.ranking(ranking), database: db)
        guard let publication = try publicationCandidates(.ranking(ranking), database: db).first else {
          throw CorpusError.invalid("Exact ranking publication is unavailable.")
        }
        return try CorpusBlob(publicationFiles(publication, database: db).record(ranking.digest))
      }
      assessment = .init(id: offered.id, target: offered.target, author: offered.author, answer: offered.answer,
        exchangeAssessment: offered.exchangeAssessment, supersedes: offered.supersedes, exchangeRanking: ranking,
        resultProof: offered.resultProof, rankingProof: blob)
    } else { assessment = offered }
    try retainCorpusRecord(.assessment(assessment), store: store, state: &state)
  }

  public func corpusHistory() throws -> [CorpusRecord] {
    guard let (store, state) = try corpusState() else { return [] }
    return try state.records.sorted {
      if $0.value.retainedAt == $1.value.retainedAt { return $0.key < $1.key }
      return $0.value.retainedAt < $1.value.retainedAt
    }.map { try store.read($0.key, $0.value) }
  }

  public func corpusSummaries() throws -> [CorpusRecordSummary] {
    guard let (_, state) = try corpusState(metadataOnly: true) else { return [] }
    return try state.records.map { key, entry in
      guard let id = UUID(uuidString: key) else { throw CorpusError.invalid("Invalid private record identity.") }
      return CorpusRecordSummary(id: id, retainedAt: entry.retainedAt, kind: entry.kind, candidateIDs: entry.candidateIDs)
    }.sorted {
      if $0.retainedAt == $1.retainedAt { return $0.id.corpusKey < $1.id.corpusKey }
      return $0.retainedAt < $1.retainedAt
    }
  }

  public func managedCorpusExports() throws -> [CorpusManagedExport] {
    guard let (store, state) = try corpusState(metadataOnly: true), !state.invalidateExports else { return [] }
    return try store.managedExports()
  }

  public func corpusRecord(_ id: UUID) throws -> CorpusRecord? {
    guard let (store, state) = try corpusState(metadataOnly: true), let entry = state.records[id.corpusKey] else { return nil }
    return try store.read(id.corpusKey, entry)
  }

  /// Returns at most one verified occurrence ID per exact Drawing and program.
  /// Only the digest-bound payload currently being checked is loaded.
  package func corpusAttemptIDs(for drawings: [DrawingRef: ProgramID], preferring preferred: UUID? = nil) throws -> [DrawingRef: UUID] {
    guard !drawings.isEmpty, let (store, state) = try corpusState(metadataOnly: true) else { return [:] }
    let matches = state.records.filter { $0.value.drawing.flatMap { drawings[$0] } != nil }.sorted {
      if $0.key == preferred?.corpusKey { return $1.key != $0.key }
      if $1.key == preferred?.corpusKey { return false }
      if $0.value.retainedAt == $1.value.retainedAt { return $0.key < $1.key }
      return $0.value.retainedAt < $1.value.retainedAt
    }
    var ids: [DrawingRef: UUID] = [:]
    for (key, entry) in matches {
      try Task.checkCancellation()
      guard let drawing = entry.drawing, ids[drawing] == nil else { continue }
      try autoreleasepool {
        guard case .attempt(let attempt) = try store.read(key, entry) else {
          throw CorpusError.invalid("Drawing attempt projection points to a different record kind.")
        }
        if attempt.program?.id == drawings[drawing] { ids[drawing] = attempt.id }
      }
      if ids.count == drawings.count { break }
    }
    return ids
  }

  /// Revocation is durable before unlinking. A cold open of the corpus can
  /// complete those removals with no prior consent or access to erased bytes.
  public func eraseCorpus() throws {
    guard let (store, state) = try corpusState(metadataOnly: true) else { return }
    try eraseCorpusRecords(Set(state.records.keys), store: store, state: state)
  }

  public func eraseCorpusRecord(_ id: UUID) throws {
    guard let (store, state) = try corpusState(metadataOnly: true), state.records[id.corpusKey] != nil else { return }
    var dependents: [UUID: [UUID]] = [:]
    for (key, entry) in state.records {
      guard let id = UUID(uuidString: key) else { throw CorpusError.invalid("Invalid private record identity.") }
      for dependency in entry.dependencies { dependents[dependency, default: []].append(id) }
    }
    var erased = Set<String>(), queue = [id]
    while let pending = queue.popLast() {
      if erased.insert(pending.corpusKey).inserted { queue += dependents[pending, default: []] }
    }
    try eraseCorpusRecords(erased, store: store, state: state)
  }

  private func eraseCorpusRecords(_ keys: Set<String>, store: CorpusStorage, state prior: CorpusState) throws {
    corpusAdmission.withLock { $0 = .disabled }
    var state = prior
    state.consent = nil
    state.invalidateExports = true
    for key in keys {
      state.records.removeValue(forKey: key)
      state.erased[state.groups.token("record", key)] = true
    }
    try store.save(state)
    try corpusFault?(.afterRevocation)
    _ = try store.load(erasing: true)
  }

  func corpusState(create: Bool = false, metadataOnly: Bool = false) throws -> (CorpusStorage, CorpusState)? {
    guard !closed else { throw DrawingLibraryError.closed }
    if !create && !corpusPathExists { return nil }
    let store = CorpusStorage(files: try commonCatalog().storage)
    do {
      let state = try metadataOnly ? store.loadState(create: create) : store.load(create: create)
      if !metadataOnly { publishCorpusAdmission(state) }
      guard let state else { return nil }
      return (store, state)
    } catch {
      corpusAdmission.withLock { value in
        if case .disabled = value { return }
        value = .unavailable
      }
      throw error
    }
  }

  private func requireCorpusConsent(_ consent: CorpusConsent) throws -> (CorpusStorage, CorpusState) {
    guard let (store, state) = try corpusState(), let enabled = state.consent else { throw CorpusError.disabled }
    guard enabled == consent.id else { throw CorpusError.staleConsent }
    return (store, state)
  }

  private func retainCorpusRecord(_ record: CorpusRecord, store: CorpusStorage, state: inout CorpusState) throws {
    if try stageCorpusRecord(record, store: store, state: &state) { try commitCorpusRecords(store: store, state: state) }
  }

  private func stageCorpusRecord(_ record: CorpusRecord, store: CorpusStorage, state: inout CorpusState) throws -> Bool {
    let key = record.id.corpusKey, token = state.groups.token("record", key)
    guard state.erased[token] == nil else { throw CorpusError.erased(record.id) }
    try record.verify()
    try record.verifyRelationships(requireComplete: true) { id in
      guard let entry = state.records[id.corpusKey] else { return nil }
      return try store.read(id.corpusKey, entry)
    }
    let data = try DrawingArtifactCoding.encoder().encode(record), digest = ExchangeDigest.hash(data)
    if let prior = state.records[key] {
      guard prior.digest == digest else { throw CorpusError.conflict(record.id) }
      _ = try store.read(key, prior)
      return false
    }
    guard state.records.count < CorpusLimits.count, data.count <= CorpusLimits.recordBytes,
      state.records.values.reduce(data.count, { $0 + $1.count }) <= CorpusLimits.totalBytes else {
      throw CorpusError.limit("Retained private records. Erase records before retaining more.")
    }
    let links = try corpusLinks(record, groupIndex: state.groups)
    try state.groups.join(links.anchors)
    state.records[key] = .init(digest: digest, count: data.count, retainedAt: Date(), drawing: record.corpusDrawing, dependencies: record.corpusDependencies,
      kind: record.corpusSummaryKind, candidateIDs: record.corpusCandidateIDs)
    try state.verify()
    try store.write(data, key: key)
    return true
  }

  private func commitCorpusRecords(store: CorpusStorage, state: CorpusState) throws {
    try corpusFault?(.afterStagingRecord)
    try store.save(state)
    try corpusFault?(.afterRecordCommit)
  }

}

extension UUID {
  var corpusKey: String { uuidString.lowercased() }
}

package enum CorpusWriteBoundary: Sendable { case afterStagingRecord, afterRecordCommit, afterRevocation }
