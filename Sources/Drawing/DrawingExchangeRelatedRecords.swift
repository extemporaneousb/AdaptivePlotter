import Foundation

extension ExchangeClosureValidator {
  func receipt(_ ref: JobReceiptRef, depth: Int) throws {
    let p = "data/jobs/\(ref.engine.uuidString.lowercased())/\(ref.job.uuidString.lowercased())/receipt.json"
    guard try enter(p, depth: depth) else {
      if let old = receipts.keys.first(where: { $0.handle == ref.handle }), old != ref { throw DrawingExchangeError.malformed("Conflicting receipt pin") }; return
    }; defer { finish(p) }
    let data = try load(p, digest: ref.receiptDigest)
    guard try profile(data, path: p, expected: "adaptiveplotter.plot-job-receipt/1") != nil else { return }
    let r = try ExchangeJobReceipt(originalJSON: data)
    guard r.handle == ref.handle else { throw DrawingExchangeError.malformed("Receipt handle/path") }
    let requestKey = r.client.namespace.uuidString + "/" + r.client.request.uuidString
    if let old = clientRequests[requestKey], old.0 != r.client.requestDigest || old.1 != r.handle { throw DrawingExchangeError.malformed("Client request conflict") }
    clientRequests[requestKey] = (r.client.requestDigest, r.handle)
    receipts[ref] = r
    try drawing(r.drawing, depth: depth + 1); try asset(r.preparedPlan); try asset(r.requestedMediumOptions)
    if !["accepted", "refused"].contains(r.disposition) { reasons.insert("Unsupported job disposition: " + r.disposition) }
    let plan = try payload(r.preparedPlan.object, current: nil, prior: nil, receipt: r)
    let options = try payload(r.requestedMediumOptions.object, current: nil, prior: nil, receipt: r)
    if plan != nil, options != nil, r.requiredFeatures.allSatisfy(features.contains),
      r.disposition == "accepted" { interpretableReceipts.insert(ref) }
  }
  private func attemptPath(_ ref: SnapshotRef) -> String {
    "data/attempts/\(ref.archive.uuidString.lowercased())/\(ref.run.uuidString.lowercased())/\(ref.sequence)/attempt.json"
  }
  func attempt(_ ref: SnapshotRef, depth: Int) throws {
    let p = attemptPath(ref)
    guard try enter(p, depth: depth) else { _ = try load(p, digest: ref.digest); return }; defer { finish(p) }
    let data = try load(p, digest: ref.digest)
    guard try profile(data, path: p, expected: "adaptiveplotter.plot-attempt/1") != nil else { return }
    let a = try ExchangeAttemptSnapshot(originalJSON: data)
    guard a.issuerArchive == ref.archive, a.run == ref.run, a.sequence == ref.sequence else { throw DrawingExchangeError.malformed("Snapshot path/reference") }
    attempts[ref] = a
    let runKey = a.issuerArchive.uuidString + "/" + a.run.uuidString
    if let old = runForJob[a.job.handle], old != runKey { throw DrawingExchangeError.malformed("Multiple runs for job") }
    runForJob[a.job.handle] = runKey
    // Retain known testimony across unsupported string states and traversal order.
    // An unknown dispatch assertion never establishes clearance from possible ink.
    if a.dispatch == "possibleInk" { earliestPossibleInk[runKey] = min(earliestPossibleInk[runKey] ?? a.sequence, a.sequence) }
    if a.dispatch == "not-dispatched" { latestNotDispatched[runKey] = max(latestNotDispatched[runKey] ?? a.sequence, a.sequence) }
    if let ink = earliestPossibleInk[runKey], let clear = latestNotDispatched[runKey], clear > ink {
      throw DrawingExchangeError.malformed("Possible ink reversion")
    }
    for (value, allowed) in [(a.environment, ["live", "simulation"]), (a.state, ["staged", "running", "cancelling", "interrupted", "completed", "failed", "cancelled"]), (a.dispatch, ["not-dispatched", "possibleInk"]), (a.observation, ["accepted", "rejected", "unavailable"])] where !allowed.contains(value) { reasons.insert("Unsupported snapshot enum: " + value) }
    // Validate every independently recognizable claim in this known envelope before
    // unsupported dependencies can gate cross-record or native owner interpretation.
    try drawing(a.drawing, depth: depth + 1)
    if let plan = a.plan { try asset(plan) }
    try object(a.intent); try object(a.coverage)
    if let terminal = a.terminalRecord { try object(terminal) }
    try coverage(a.coverage, depth: depth + 1)
    for assessment in a.assessments { try self.assessment(assessment, depth: depth + 1) }
    try receipt(a.job, depth: depth + 1)
    var prior: ExchangeAttemptSnapshot?
    if let previous = a.previous {
      let previousRef = try SnapshotRef(archive: ref.archive, run: ref.run, sequence: ref.sequence - 1, digest: previous)
      try attempt(previousRef, depth: depth + 1)
      if let value = attempts[previousRef] {
        guard !value.sealed, value.drawing == a.drawing, value.job == a.job,
          value.environment == a.environment, value.intent == a.intent else { throw DrawingExchangeError.malformed("Snapshot chain changed binding or follows seal") }
        prior = value
      } else { reasons.insert("Unsupported predecessor semantics") }
    }
    guard let r = receipts[a.job] else { reasons.insert("Unsupported attempt receipt"); return }
    guard a.drawing == r.drawing, r.disposition != "refused" else { throw DrawingExchangeError.malformed("Snapshot job/drawing/refusal") }
    if let plan = a.plan, plan != r.preparedPlan { throw DrawingExchangeError.malformed("Snapshot prepared plan differs from receipt") }
    if let issuance = r.issuance {
      if let old = runForIssuance[issuance], old != runKey { throw DrawingExchangeError.malformed("Multiple runs for issuance") }
      runForIssuance[issuance] = runKey
    }
    guard a.previous == nil || prior != nil else { return }
    var allPayloadsVerified = true
    var localFacts: ExchangePayloadFacts?
    for digest in [a.intent, a.coverage] + (a.terminalRecord.map { [$0] } ?? []) + (a.plan.map { [$0.object] } ?? []) {
      if let facts = try payload(digest, current: a, prior: prior, receipt: r) {
        try checkFacts(facts, snapshot: a, receipt: r)
        let merged = try merge(factsByRun[runKey], facts)
        try checkFacts(merged, snapshot: a, receipt: r)
        factsByRun[runKey] = merged
        localFacts = try merge(localFacts, facts)
      } else { allPayloadsVerified = false }
    }
    let facts = factsByRun[runKey]
    if facts?.run == nil || facts?.job == nil || facts?.drawing == nil || facts?.clientRequestDigest == nil || facts?.issuance == nil || facts?.plan == nil || facts?.preMotion == nil || facts?.programSemanticHash == nil {
      reasons.insert("Unsupported owner binding semantics: incomplete run/request/program/plan/pre-motion proof")
    }
    let knownEnums = ["live", "simulation"].contains(a.environment)
      && ["staged", "running", "cancelling", "interrupted", "completed", "failed", "cancelled"].contains(a.state)
      && ["not-dispatched", "possibleInk"].contains(a.dispatch) && ["accepted", "rejected", "unavailable"].contains(a.observation)
    if allPayloadsVerified, knownEnums, let proof = localFacts, proof.run == a.run, proof.job == r.handle,
      proof.drawing == a.drawing, proof.clientRequestDigest == r.client.requestDigest,
      proof.clientNamespace == r.client.namespace, proof.clientRequest == r.client.request,
      proof.issuance == r.issuance, proof.plan == r.preparedPlan.object,
      proof.preMotion != nil, proof.programSemanticHash != nil,
      index?.requiredFeatures.allSatisfy(features.contains) == true,
      a.requiredFeatures.allSatisfy(features.contains), interpretableReceipts.contains(a.job),
      understoodCoverage.contains(a.coverage),
      a.previous == nil || prior.map({ value in interpretableAttempts.contains(where: { $0.archive == ref.archive && $0.run == ref.run && $0.sequence == value.sequence }) }) == true,
      case .materialized(_)? = drawings[a.drawing] {
      interpretableAttempts.insert(ref)
    }
  }
  private func payload(_ digest: ExchangeDigest, current: ExchangeAttemptSnapshot?, prior: ExchangeAttemptSnapshot?, receipt: ExchangeJobReceipt?) throws -> ExchangePayloadFacts? {
    try object(digest)
    guard let descriptor = descriptors[digest] else { throw DrawingExchangeError.missingAsset(digest.description) }
    let encoding = descriptor.asset.encoding
    let version = encoding.split(separator: "/").last.map(String.init) ?? ""
    guard let validator = payloads.validators[.init(encoding: encoding, version: version)] else {
      reasons.insert("Unsupported owner payload semantics: " + encoding); return nil
    }
    let context = ExchangePayloadContext(current: current, prior: prior, receipt: receipt, drawing: current?.drawing ?? receipt?.drawing,
      descriptor: descriptor, resolver: resolver)
    switch try validator(context) {
    case .unsupported(let reason): reasons.insert(reason); return nil
    case .verified(let facts):
      if let receipt { try checkFacts(facts, snapshot: current, receipt: receipt) }
      return facts
    }
  }
  private func checkFacts(_ f: ExchangePayloadFacts, snapshot: ExchangeAttemptSnapshot?, receipt: ExchangeJobReceipt) throws {
    if let drawing = f.drawing, drawing != receipt.drawing { throw DrawingExchangeError.malformed("Owner payload drawing") }
    if let job = f.job, job != receipt.handle { throw DrawingExchangeError.malformed("Owner payload job") }
    if let request = f.clientRequestDigest, request != receipt.client.requestDigest { throw DrawingExchangeError.malformed("Owner payload client request digest") }
    if let namespace = f.clientNamespace, namespace != receipt.client.namespace { throw DrawingExchangeError.malformed("Owner payload client namespace") }
    if let request = f.clientRequest, request != receipt.client.request { throw DrawingExchangeError.malformed("Owner payload client request identity") }
    if let issuance = f.issuance, issuance != receipt.issuance { throw DrawingExchangeError.malformed("Owner payload issuance") }
    if let run = f.run, let snapshot, run != snapshot.run { throw DrawingExchangeError.malformed("Owner payload run") }
    if let plan = f.plan, plan != receipt.preparedPlan.object { throw DrawingExchangeError.malformed("Owner payload prepared plan") }
    if f.programSemanticHash != nil || f.programObjectDigest != nil {
      let data = try load(path(receipt.drawing, kind: "drawings"), digest: receipt.drawing.digest)
      let json = try ExchangeJSON.validate(data)
      if json["profile"] as? String == DrawingExchangeCodec.drawingProfile,
        let representation = json["representation"] as? [String: Any],
        representation["kind"] as? String == DrawingExchangeCodec.strokeProfile {
        let semantic: ExchangeDigest = try envelopeValue(representation, "programHash")
        let object: ExchangeDigest = try envelopeValue(representation, "object")
        if let value = f.programSemanticHash, value != semantic { throw DrawingExchangeError.malformed("Owner semantic program hash") }
        if let value = f.programObjectDigest, value != object { throw DrawingExchangeError.malformed("Owner exact program object digest") }
      } else { reasons.insert("Unsupported owner binding semantics: unfamiliar drawing representation") }
    }
    let order = ["planned", "commanded", "controllerCompleted", "inkVerified"]
    guard Set(f.frontiers.keys).isSubset(of: Set(order)) else { throw DrawingExchangeError.malformed("Unknown verified frontier") }
    for i in 0..<order.count { for k in (i + 1)..<order.count {
      if let upper = f.frontiers[order[i]], let lower = f.frontiers[order[k]], lower > upper { throw DrawingExchangeError.malformed("Owner frontier ordering") }
    } }
  }
  private func merge(_ old: ExchangePayloadFacts?, _ new: ExchangePayloadFacts) throws -> ExchangePayloadFacts {
    guard let old else { return new }
    func stable<T: Equatable>(_ a: T?, _ b: T?) throws -> T? {
      if let a, let b, a != b { throw DrawingExchangeError.malformed("Owner facts changed immutable binding") }; return b ?? a
    }
    var result = ExchangePayloadFacts(run: try stable(old.run, new.run), job: try stable(old.job, new.job),
      drawing: try stable(old.drawing, new.drawing), clientRequestDigest: try stable(old.clientRequestDigest, new.clientRequestDigest),
      clientNamespace: try stable(old.clientNamespace, new.clientNamespace), clientRequest: try stable(old.clientRequest, new.clientRequest),
      issuance: try stable(old.issuance, new.issuance), programSemanticHash: try stable(old.programSemanticHash, new.programSemanticHash),
      programObjectDigest: try stable(old.programObjectDigest, new.programObjectDigest),
      plan: try stable(old.plan, new.plan), preMotion: try stable(old.preMotion, new.preMotion), frontiers: old.frontiers)
    for (key, value) in new.frontiers {
      if let previous = old.frontiers[key], value < previous { throw DrawingExchangeError.malformed("Owner frontier reversion") }; result.frontiers[key] = value
    }
    return result
  }
  private func coverage(_ digest: ExchangeDigest, depth: Int) throws {
    let p = "data/objects/sha256/" + digest.description
    let bytes = try load(p, digest: digest)
    guard let j = try profile(bytes, path: p, expected: "adaptiveplotter.coverage/1") else { return }
    if try envelopeFeatures(j).allSatisfy(features.contains) { understoodCoverage.insert(digest) }
    let _: ExchangeTimestamp = try envelopeValue(j, "includedAsOf")
    guard let entries = j["entries"] as? [[String: Any]], let frontiers = j["frontiers"] as? [String: Any] else { throw DrawingExchangeError.malformed("Coverage inventory") }
    for key in ["planned", "commanded", "controllerCompleted", "inkVerified"] where frontiers[key] == nil { throw DrawingExchangeError.malformed("Missing frontier status") }
    let knownFrontiers = try ["planned", "commanded", "controllerCompleted", "inkVerified"].map { key -> [String: Any] in
      guard let entry = frontiers[key] as? [String: Any] else { throw DrawingExchangeError.malformed("Frontier entry") }; return entry
    }
    for entry in entries + knownFrontiers {
      let kind: String = try envelopeValue(entry, "kind"), status: String = try envelopeValue(entry, "status")
      guard exchangeNamespacedID(kind) else { throw DrawingExchangeError.malformed("Evidence kind") }
      for key in ["source", "reason"] {
        if let value: String = try envelopeOptional(entry, key), value.isEmpty { throw DrawingExchangeError.malformed("Empty evidence " + key) }
      }
      // Unsupported status does not erase a recognizable asset claim beside it.
      if let claimed: ExchangeAsset = try envelopeOptional(entry, "asset") { try asset(claimed) }
      if status == "present" { let a: ExchangeAsset = try envelopeValue(entry, "asset"); try asset(a) }
      else if ["never-captured", "unavailable", "intentionally-withheld"].contains(status) {
        let reason: String = try envelopeValue(entry, "reason")
        guard !reason.isEmpty, entry["asset"] == nil else { throw DrawingExchangeError.malformed("Unavailable evidence") }
      } else { reasons.insert("Unsupported evidence status: " + status) }
      if let time: ExchangeTimestamp = try envelopeOptional(entry, "captureTime") { _ = time }
      if let a: AssessmentRef = try envelopeOptional(entry, "assessment") { try assessment(a, depth: depth + 1) }
      if let registration: ExchangeAsset = try envelopeOptional(entry, "registration") { try asset(registration) }
    }
  }
  func assessment(_ ref: AssessmentRef, depth: Int) throws {
    let p = path(ref, kind: "assessments"); try register(ref.identity, kind: "assessment", digest: ref.digest)
    guard try enter(p, depth: depth) else { _ = try load(p, digest: ref.digest); return }; defer { finish(p) }
    let data = try load(p, digest: ref.digest)
    guard let j = try profile(data, path: p, expected: "adaptiveplotter.assessment/1") else { return }
    let a = try ExchangeAssessment(originalJSON: data)
    guard a.identity == ref.identity else { throw DrawingExchangeError.malformed("Assessment identity") }
    assessments[ref] = a; reasons.formUnion(a.unsupportedReasons)
    for value in a.supportingAssets { try asset(value) }
    if let value: ExchangeAsset = try envelopeOptional(j, "regionOrStrokes") { try asset(value) }
    if let answer = j["answer"] as? [String: Any], let schema: ExchangeAsset = try envelopeOptional(answer, "schema") { try asset(schema) }
    for target in a.targets {
      switch target {
      case .drawing(let value): try drawing(value, depth: depth + 1)
      case .attempt(let value): try attempt(value, depth: depth + 1)
      case .rankingCapsule(let value): try ranking(value, depth: depth + 1)
      case .asset(let value): try asset(value)
      case .opaque: break
      }
    }
    for value in a.supersedes { try assessment(value, depth: depth + 1) }
    reasons.insert("Unsupported assessment answer semantics: " + a.answerType)
  }
  func ranking(_ ref: RankingCapsuleRef, depth: Int) throws {
    let p = path(ref, kind: "rankings"); try register(ref.identity, kind: "ranking", digest: ref.digest)
    guard try enter(p, depth: depth) else { _ = try load(p, digest: ref.digest); return }; defer { finish(p) }
    let data = try load(p, digest: ref.digest)
    guard let j = try profile(data, path: p, expected: "adaptiveplotter.feature-ranking/1", localFeatures: ExchangeRankingCapsule.localFeatures) else { return }
    let r = try ExchangeRankingCapsule(originalJSON: data)
    guard r.identity == ref.identity else { throw DrawingExchangeError.malformed("Ranking identity") }
    rankings[ref] = r; reasons.formUnion(r.unsupportedReasons)
    guard let presentations = j["presentations"] as? [[String: Any]] else { throw DrawingExchangeError.malformed("Ranking presentations") }
    for presentation in presentations {
      let features: ExchangeAsset = try envelopeValue(presentation, "features"); try asset(features)
      for key in ["producer", "extractor"] {
        guard let producer = presentation[key] as? [String: Any] else { throw DrawingExchangeError.malformed("Ranking producer") }
        try producerRecord(producer)
      }
    }
  }
}
