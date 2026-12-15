import DrawingLibrary
import Foundation
import PlotterModel
import PortraitCore
@testable import PortraitArtists
import PortraitLibrary
import SwiftUI
@testable import PortraitStudioUI
import Testing

/// Offline two-crop experiment. The inputs are COPIES of two frozen, checked
/// line-pool assets. There is deliberately no Library writer or human-review
/// API here. A judge only receives the randomized ink, without scores or names.
struct PopulationPreferenceExperiment {
  private struct Pair: Codable {
    let aspect, width: Double
    let a, b: PopulationMember
    let left, right: [[CGPoint]]
    init(index: PopulationIndex, a: PopulationMember, b: PopulationMember) throws {
      aspect = index.aspect
      width = index.penWidth
      self.a = a
      self.b = b
      left = try index.checkedPaths(for: a)
      right = try index.checkedPaths(for: b)
    }
  }

  private func pool(_ directory: URL, _ name: String) throws -> PortraitLinePool {
    try JSONDecoder().decode(PortraitLinePool.self, from: Data(contentsOf: directory.appendingPathComponent(name + ".json")))
  }

  private func questions(_ pool: PortraitLinePool, count: Int) throws -> [Pair] {
    let expanded = try PortraitLinePool(raster: pool.raster, width: try #require(pool.fieldWidth),
      study: .flowVariants, extending: pool)
    let index = try expanded.indexed()
    var engine = PortraitEvolution(index: index, seed: 414)
    var current = try engine.start(study: .styles)
    let variants = try engine.initialPopulation(study: .flowVariants, rounds: 0)
    #expect(!variants.reserve.isEmpty)
    #expect(variants.population.contains { $0.name == "Contour" })
    #expect(Set(variants.population.map(\.lines)).count == variants.population.count)
    #expect(variants.members.contains { $0.name == "Fine Flow" })
    #expect(variants.members.contains { $0.name == "Broad Flow" })
    for i in 0..<12 {
      var breeder = PortraitEvolution(index: index, seed: UInt64(i + 812))
      current = try breeder.birth(after: current, killed: [], rounds: 0, sparseChoices: 0).search
    }
    let candidates = current.population + variants.members
    var seen = Set<Set<UUID>>(), output = [Pair]()
    for i in 0..<count {
      let pair = PopulationComparison.pair(from: candidates, excluding: seen, preference: nil, seed: UInt64(i + 2047))
      try #require(pair.count == 2)
      seen.insert(Set(pair.map(\.id)))
      output.append(try Pair(index: index, a: pair[0], b: pair[1]))
    }
    return output
  }

  private func report(_ label: String, _ model: PortraitPreference, _ rows: [(PopulationMember, PopulationMember)]) {
    var good = 0, proxy = 0, loss = 0.0, square = 0.0
    for (win, lose) in rows {
      let difference = model.utility(win.metrics) - model.utility(lose.metrics)
      let probability = 1 / (1 + exp(-difference))
      good += difference > 0 ? 1 : 0
      proxy += win.metrics.score > lose.metrics.score ? 1 : 0
      loss -= log(max(probability, 1e-12))
      square += (1 - probability) * (1 - probability)
    }
    let n = Double(rows.count)
    print("FITNESS \(label) n=\(rows.count) correct=\(good) proxy=\(proxy) logLoss=\(loss/n) Brier=\(square/n)")
  }

  @Test("Measure a separate judge on a held-out portrait and run a paired evolution replay",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_FITNESS_REPLAY"] != nil))
  func experiment() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["PORTRAIT_FITNESS_REPLAY"])
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    let training = try pool(directory, "training")
    let holdout = try pool(directory, "holdout")
    try #require(training.raster.provenance.split(separator: "|").first != holdout.raster.provenance.split(separator: "|").first)
    let blind = directory.appendingPathComponent("pairs.json")
    let labels = directory.appendingPathComponent("choices.txt")
    if !FileManager.default.fileExists(atPath: labels.path) {
      let pairs = try questions(training, count: 24) + questions(holdout, count: 12)
      try JSONEncoder().encode(pairs).write(to: blind, options: .withoutOverwriting)
      print("FITNESS exported \(pairs.count) questions, 24 train + 12 held out on a second photo")
      return
    }
    let answers = try String(contentsOf: labels, encoding: .utf8).filter { !$0.isWhitespace }
    let pairs = try JSONDecoder().decode([Pair].self, from: Data(contentsOf: blind))
    try #require(pairs.count == 36 && answers.count == pairs.count && answers.allSatisfy { "AB-".contains($0) })
    var train = [(PopulationMember, PopulationMember)](), test = train
    for (i, answer) in answers.enumerated() where answer != "-" {
      let pair = pairs[i]
      let row = answer == "A" ? (pair.a, pair.b) : (pair.b, pair.a)
      if i < 24 { train.append(row) } else { test.append(row) }
    }
    try #require(!train.isEmpty && !test.isEmpty)
    let learned = try PortraitPreference(train.map { .init(positive: $0.0.metrics.features, negative: $0.1.metrics.features) })
    report("train", learned, train)
    report("holdout", learned, test)
    let challenge = directory.appendingPathComponent("challenge.json")
    let challengeLabels = directory.appendingPathComponent("challenge.txt")
    if FileManager.default.fileExists(atPath: challengeLabels.path) {
      let similar = try JSONDecoder().decode([Pair].self, from: Data(contentsOf: challenge))
      let votes = try String(contentsOf: challengeLabels, encoding: .utf8).filter { !$0.isWhitespace }
      try #require(similar.count == votes.count && votes.allSatisfy { "AB-".contains($0) })
      var matched = [(PopulationMember, PopulationMember)]()
      for (item, answer) in zip(similar, votes) {
        let a = item.a, b = item.b
        try #require(a.metrics.family == .flow && b.metrics.family == .flow)
        let longer = max(a.lines.count, b.lines.count)
        let shorter = min(a.lines.count, b.lines.count)
        let similarLength = longer * 10 <= shorter * 11
        try #require(similarLength)
        if answer != "-" { matched.append(answer == "A" ? (a, b) : (b, a)) }
      }
      if !matched.isEmpty { report("matchedFlow", learned, matched) }
    }
    let index = try holdout.indexed()
    var seed = PortraitEvolution(index: index, seed: 167)
    var fixed = try seed.start(study: .styles), adapted = fixed, unscored = fixed
    let start = fixed.members, lower = try #require(start.map(\.lines.count).min())
    var cross = 0, comparisons = [Pair](), baseline = [Pair]()
    for i in 0..<36 {
      var a = PortraitEvolution(index: index, seed: UInt64(732 + i))
      var b = PortraitEvolution(index: index, seed: UInt64(732 + i), preference: learned)
      var c = PortraitEvolution(index: index, seed: UInt64(732 + i))
      fixed = try a.birth(after: fixed, killed: [], rounds: 2, sparseChoices: 0).search
      adapted = try b.birth(after: adapted, killed: [], rounds: 2, sparseChoices: 0).search
      unscored = try c.birth(after: unscored, killed: [], rounds: 0, sparseChoices: 0).search
      let slot = i % start.count
      let p = fixed.members[slot], q = adapted.members[slot]
      #expect(adapted.population.count == start.count + i + 1)
      #expect(q.lines.count >= Int(Double(lower) * 0.8))
      if q.parents.count > 1 { cross += 1 }
      if (i + 1).isMultiple(of: 3) {
        let swapped = [2,5,11,14,23,32].contains(i)
        comparisons.append(try Pair(index: index, a: swapped ? q : p, b: swapped ? p : q))
        let r = unscored.members[slot]
        let left = [2,8,14,17,26,35].contains(i)
        baseline.append(try Pair(index: index, a: left ? q : r, b: left ? r : q))
      }
    }
    print("FITNESS evolved \(adapted.population.count) living, \(cross)/36 mixed final donors, stroke range \(adapted.population.map(\.lines.count).min()!)...\(adapted.population.map(\.lines.count).max()!)")
    try JSONEncoder().encode(comparisons).write(to: directory.appendingPathComponent("evolved.json"), options: .atomic)
    try JSONEncoder().encode(baseline).write(to: directory.appendingPathComponent("baseline.json"), options: .atomic)
  }

  @Test("Pinned local model admission on a disposable crop",
    .enabled(if: ProcessInfo.processInfo.environment["PORTRAIT_LOCAL_MODEL_REPLAY"] != nil))
  @MainActor func localModel() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["PORTRAIT_LOCAL_MODEL_REPLAY"])
    if path == "synthetic" { try await syntheticModelStudy(); return }
    let url = URL(fileURLWithPath: path)
    let input: PortraitLinePool
    if url.hasDirectoryPath {
      input = try pool(url, "training")
    } else {
      let raster = try PortraitImageAnalyzer.analyze(data: Data(contentsOf: url),
        options: .init(cropToFace: false, removeBackground: false), maximumDimension: 320)
      input = try PortraitLinePool(raster: raster)
    }
    let combined = try await PortraitLinePool.prepare(raster: input.raster, width: 0.4, study: .models, extending: input)
    let paths = try #require(combined.bank.layers[.swiftSketch])
    #expect(!paths.isEmpty)
    #expect(combined.bank.layers[.flow] == input.bank.layers[.flow])
    let repeated = try await PortraitLinePool.prepare(raster: input.raster, width: 0.4, study: .models, extending: combined)
    #expect(repeated.bank.layers == combined.bank.layers)
    let index = try combined.indexed()
    var engine = PortraitEvolution(index: index, seed: 132)
    let study = try engine.initialPopulation(study: .models, rounds: 0)
    #expect(study.reserve.contains { $0.name == "Fine Flow" })
    #expect(study.reserve.contains { $0.name == "Broad Flow" })
    for member in study.population { _ = try index.checkedPaths(for: member) }
    #expect(study.members.contains { $0.name == "SwiftSketch" && !$0.lines.isEmpty })
    print("MODEL admitted \(paths.count) curves, \(study.members.map(\.name))")
  }

  @MainActor private func syntheticModelStudy() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("phase4-model-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let receipts = ProcessInfo.processInfo.environment["PORTRAIT_LOCAL_MODEL_RECEIPT_DIRECTORY"]
      .map { URL(fileURLWithPath: $0, isDirectory: true) }
    let directory = root.appendingPathComponent("studio")
    let source = FlowAuthoringFixture.image(3)
    let library = DrawingLibrary(directoryURL: directory, payloadValidators: DrawingDestinationResult.payloadValidators,
      corpusResultProvenance: .softwareFixture)
    let model = PortraitAuthoringModel(directory: directory, library: library, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: source, title: "Synthetic rectangle")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 19)
    let native = try #require(model.population.current)
    #expect(try await library.corpusHistory().isEmpty)
    let corpusConsent = try #require(try await library.setCorpusRetentionEnabled(true))
    let host = ArtistHost.shared, inference = SwiftSketchInference.shared
    let before = await inference.statistics, hostBefore = await host.statistics()
    let clock = ContinuousClock()
    model.newPopulation()
    model.population.study = .models
    let started = clock.now
    await model.generatePopulation(seed: 132)
    let cold = started.duration(to: clock.now)
    let record = try #require(model.population.current, "\(model.error ?? "No active model study")")
    let first = try #require(record.pool.swiftSketchReceipt)
    if let receipts {
      try DrawingArtifactCoding.encoder().encode(first).write(to: receipts.appendingPathComponent("model-study-cold.json"),
        options: .withoutOverwriting)
    }
    let member = try #require(record.search.population.first { $0.name == "SwiftSketch" })
    let nativeMember = try #require(record.search.population.first { !record.index.usesSwiftSketch($0) })
    #expect(record.pool.bank.layers[.flow] == native.pool.bank.layers[.flow])
    #expect(await inference.statistics.starts == before.starts + 1)
    #expect(await host.statistics().compilations == hostBefore.compilations)
    #expect(record.index.usesSwiftSketch(member))
    #expect(!(try String(decoding: record.provenance(nativeMember), as: UTF8.self).contains("\"swiftSketch\"")))

    let warmStarted = clock.now
    model.newPopulation()
    await model.generatePopulation(seed: 132)
    let warm = warmStarted.duration(to: clock.now)
    let repeated = try #require(model.population.current)
    #expect(repeated.poolDigest == record.poolDigest)
    #expect(repeated.search.members.map(\.lines) == record.search.members.map(\.lines))
    #expect(await inference.statistics.starts == before.starts + 1)
    #expect(repeated.pool.swiftSketchReceipt == first)

    func offspring(_ seed: UInt64) throws -> [Int] {
      var engine = PortraitEvolution(index: repeated.index, seed: seed)
      let birth = try engine.birth(after: repeated.search, killed: [], rounds: 0, sparseChoices: 0).search
      let slot = try #require(birth.lineage?.slot)
      #expect(birth.seed == seed)
      return birth.members[slot].lines
    }
    let childA = try offspring(301), childAReplay = try offspring(301), childB = try offspring(809)
    #expect(childA == childAReplay)
    #expect(childA != childB)

    await model.generatePopulation(evolving: true, seed: 301)
    let evolved = try #require(model.population.current)
    #expect(evolved.summary.id != repeated.summary.id && evolved.summary.previous == repeated.summary.id)
    #expect(evolved.summary.root == repeated.summary.id && evolved.poolDigest == repeated.poolDigest)
    let savedMember = try #require(evolved.search.population.first { $0.name == "SwiftSketch" })
    #expect(evolved.index.usesSwiftSketch(savedMember))
    let saveStart = clock.now
    let saved = try #require(await model.savePopulationMember(savedMember.id))
    let save = saveStart.duration(to: clock.now)
    #expect(await model.savePopulationMember(savedMember.id) == saved)
    #expect(await host.statistics().compilations == hostBefore.compilations + 1)
    let retained = try await library.drawing(saved)
    #expect(retained.producer.originalJSON == (try evolved.provenance(savedMember)))
    #expect(retained.program.strokes.count == savedMember.lines.count)
    #expect(retained.units.nominalPenWidthMM == nil)
    let nativeSelection = try #require(evolved.search.population.first { !evolved.index.usesSwiftSketch($0) })
    let nativeSaved = try #require(await model.savePopulationMember(nativeSelection.id))
    let nativeDrawing = try await library.drawing(nativeSaved)
    #expect(nativeDrawing.producer.originalJSON == (try evolved.provenance(nativeSelection)))
    #expect(nativeDrawing.program.strokes.count == nativeSelection.lines.count)
    #expect(await model.savePopulationMember(nativeSelection.id) == nativeSaved)
    #expect(await host.statistics().compilations == hostBefore.compilations + 2)
    let history = try await library.corpusHistory()
    let attempts: [CorpusAttempt] = history.compactMap { if case .attempt(let entry) = $0 { return entry }; return nil }
    let modelAttempt = try #require(attempts.first { $0.id == record.summary.id })
    let reused = try #require(attempts.first { $0.id == repeated.summary.id })
    let nativeAttempt = try #require(attempts.first { $0.drawing == nativeSaved })
    let modelSelectionAttempt = try #require(attempts.first { $0.drawing == saved })
    #expect(attempts.count == 4 && model.corpusCaptureStatus.issue == nil)
    #expect(modelAttempt.origin == .preparedComposite && modelAttempt.document != nil && modelAttempt.program == nil)
    #expect(modelAttempt.provenance?.identity.modelRevision == first.modelRevision && modelAttempt.provenance?.seed == 42)
    #expect(modelAttempt.rawOutput?.digest == first.rawCurvesSHA256)
    #expect(modelAttempt.preview == nil && modelAttempt.missing.contains { $0.fact == .preview })
    let modelArtifacts = Dictionary(uniqueKeysWithValues: modelAttempt.evidence.map { ($0.role, $0.blob.digest) })
    #expect(modelArtifacts[.preparedInput] == first.requestedInputSHA256)
    #expect(modelArtifacts[.workerInput] == first.artistInputSHA256)
    #expect(modelArtifacts[.workerPreview] == first.previewSHA256)
    #expect(modelArtifacts[.workerProvenance] == first.workerProvenanceSHA256)
    #expect(modelArtifacts[.workerResponse] == first.workerResponseSHA256)
    #expect(reused.origin == .retainedMarkBankReuse && reused.rawOutput == nil && reused.document == nil)
    #expect(reused.missing.contains { $0.fact == .workerPreview } && reused.evidence.map(\.role) == [.modelReceipt])
    #expect(nativeAttempt.program == nativeDrawing.program)
    #expect(nativeAttempt.preview?.bytes == (try PortraitDrawingPreview.png(nativeDrawing)))
    #expect(modelSelectionAttempt.program == retained.program)
    #expect(modelSelectionAttempt.preview?.bytes == (try PortraitDrawingPreview.png(retained)))
    #expect(modelSelectionAttempt.parents == [reused.id] && nativeAttempt.parents.isEmpty)
    try await library.reserveCorpusSplit(for: modelAttempt.id, split: .heldOut)
    let sheet = try #require(model.population.sheet)
    let pair = PopulationPairSession()
    await pair.sample(model, round: evolved.summary.id)
    let question = try #require(pair.shown)
    await pair.expose(model, sheet: sheet, ticket: question.id)
    await pair.answer(.skip, ticket: question.id, model: model)
    let rejection = try #require(model.populationExposure(for: [nativeSelection], sheet: sheet,
      prompt: "Keep or reject this drawing?", conditions: ["surface": "population gallery"]))
    let rejected = try #require(await model.judgePopulation(.reject, targets: [nativeSelection.id], exposure: rejection))
    #expect(rejected.targets == [nativeSelection.id])
    let compared = try await library.corpusHistory().compactMap { record -> CorpusComparison? in
      if case .comparison(let comparison) = record, comparison.id == question.id { return comparison }
      return nil
    }
    let comparison = try #require(compared.first)
    #expect(comparison.candidates.map(\.id) == question.targets)
    let agentID = UUID()
    try await library.retainCorpusAssessment(.init(id: agentID, target: .comparison(comparison.id),
      author: .agent(model: "deterministic fixture", revision: "1", rubric: "Preference mechanics fixture. Abstain without a live judgment."),
      answer: .abstained(reason: "No live agent call in Phase 5.")), consent: corpusConsent)

    let sketches = PortraitSketchCollection(library: library)
    let browser = DrawingLibraryBrowserModel.portraitStudio(sketches: sketches, corpusCaptureStatus: model.corpusCaptureStatus)
    await browser.select(saved).value
    let draft = try #require(browser.beginEdit())
    await draft.load()
    draft.remove(Set([try #require(retained.program.strokes.first?.id)]))
    #expect(await draft.save())
    #expect(browser.finishEdit(draft))
    let corrected = try #require(sketches.selected?.reference)
    #expect(corrected != saved && sketches.selected?.parent == .present(saved))

    var route = DrawingLibraryRoute()
    route.showDrawing(corrected)
    let binding = Binding(get: { route }, set: { route = $0 })
    let beforeScratch = await host.statistics()
    let scratch = try #require(browser.beginStrokeAuthoring())
    let refusedSource = "FIELD 100 100\nSTROKE 10 10 150 50\n"
    scratch.edit(refusedSource)
    await browser.saveStroke(scratch, route: binding).value
    #expect(scratch.diagnostic?.code == .outsideField && scratch.diagnostic?.location?.line == 2)
    let refusals = try await library.corpusHistory().compactMap { record -> CorpusAttempt? in
      if case .attempt(let value) = record, value.rawOutput?.bytes == Data(refusedSource.utf8) { return value }
      return nil
    }
    let mechanical = try #require(refusals.first)
    #expect(mechanical.outcome == .rejected && mechanical.program == nil && mechanical.diagnostics.first?.code == "outsideField")
    try await library.reserveCorpusSplit(for: mechanical.id, split: .training)
    scratch.edit("FIELD 100 100\nSTROKE 10 10 90 50\n")
    await browser.saveStroke(scratch, route: binding).value
    let scratchCorrection = try #require(sketches.selected?.reference)
    #expect(scratchCorrection != corrected && scratch.diagnostic == nil)
    let afterScratch = await host.statistics()
    #expect(afterScratch.compilations == beforeScratch.compilations + 2)

    // The opt-in Gate 5 run mounts actual native result carriers produced by
    // instrumented software ports. They exercise both raw result classifiers.
    if let path = ProcessInfo.processInfo.environment["STROKE_CORPUS_NATIVE_RESULT_FIXTURES"] {
      for leaf in ["native-observed.zip", "native-rejected.zip"] {
        await browser.importResult(from: URL(fileURLWithPath: path).appendingPathComponent(leaf), route: binding)
        #expect(browser.error == nil)
      }
    }
    let mixed = try await library.corpusHistory()
    #expect(model.corpusCaptureStatus.issue == nil)
    #expect(mixed.contains { record in
      guard case .assessment(let value) = record else { return false }
      return value.id == rejected.id && value.author == .human && value.answer == .rejected([nativeSelection.id])
    })
    #expect(mixed.contains { record in
      guard case .attempt(let value) = record else { return false }
      return value.drawing == corrected && value.outcome == .corrected && value.parents.contains(modelSelectionAttempt.id)
    })
    #expect(mixed.contains { record in
      if case .assessment(let value) = record, case .correction(let old, _) = value.answer { return old == modelSelectionAttempt.id && value.author == .human }
      return false
    })
    #expect(mixed.contains { if case .assessment(let value) = $0, case .agent = value.author { return value.id == agentID }; return false })
    #expect(mixed.contains { record in
      guard case .attempt(let value) = record else { return false }
      return value.drawing == scratchCorrection && value.outcome == .corrected && value.parents == [mechanical.id]
    })
    let cutoff = Date()
    let corpus = try await library.freezeCorpus(includedAsOf: cutoff)
    #expect(try await library.freezeCorpus(includedAsOf: cutoff).digest == corpus.digest)
    let verified = try CorpusSnapshot.verify(directory: corpus.directory, expected: corpus.digest)
    #expect(Set(verified.records.map(\.id)) == Set(mixed.map(\.id)))
    #expect(verified.manifest.entries.first { $0.id == modelSelectionAttempt.id }?.disposition == .included(.heldOut))
    #expect(verified.manifest.entries.first { $0.id == mechanical.id }?.disposition == .included(.training))
    try verifyResealedModelData(corpus, attempt: modelAttempt, selection: modelSelectionAttempt,
      root: root, wrongBasis: modelAttempt.id)
    if ProcessInfo.processInfo.environment["STROKE_CORPUS_NATIVE_RESULT_FIXTURES"] != nil {
      #expect(verified.records.filter { if case .assessment(let value) = $0, case .controller = value.author { return true }; return false }.count == 2)
      #expect(verified.records.filter { if case .assessment(let value) = $0, case .inkObserver = value.author { return true }; return false }.count == 1)
    }
    if let path = ProcessInfo.processInfo.environment["STROKE_CORPUS_GATE_DIRECTORY"] {
      let destination = URL(fileURLWithPath: path, isDirectory: true)
      try FileManager.default.copyItem(at: corpus.directory, to: destination.appendingPathComponent("snapshot"))
      try Data((corpus.digest.description + "\n").utf8).write(to: destination.appendingPathComponent("manifest-pin.txt"), options: .withoutOverwriting)
    }
    browser.close()
    await sketches.shutdown()
    let portable = root.appendingPathComponent("model-selection.drawingexchange")
    try await library.exportDrawing(saved, to: portable)
    #expect(await model.shutdown())
    await library.closeLibrary()
    let reopened = PortraitAuthoringModel(directory: directory, purpose: .validationFixture)
    await reopened.open()
    try #require(await reopened.openPopulation(evolved.summary.id, photo: evolved.summary.photo))
    #expect(reopened.population.current?.pool.swiftSketchReceipt == first)
    let reopenedLibrary = try #require(reopened.drawingLibrary)
    #expect(try await reopenedLibrary.corpusHistory() == mixed)
    #expect(await reopened.savePopulationMember(savedMember.id) == saved)
    #expect(await reopened.shutdown())
    let receiver = DrawingLibrary(directoryURL: root.appendingPathComponent("receiver"))
    #expect(try await receiver.importDrawings(from: portable) == [saved])
    let imported = try await receiver.drawing(saved)
    #expect(imported.program == retained.program && imported.producer == retained.producer)
    #expect(try await receiver.corpusHistory().isEmpty)
    await receiver.closeLibrary()

    let raster = record.pool.raster
    let adapter = PopulationSwiftSketch(raster: raster, temporaryParent: root)
    let request = try PopulationSwiftSketch.request(raster: raster, width: 0.4, source: source)
    let unsupported = try PopulationSwiftSketch.request(raster: raster, width: 0.4, source: source, seed: 43)
    do {
      _ = try await host.prepare(adapter, request: unsupported)
      Issue.record("Unsupported model seed was admitted")
    } catch {
      #expect(error.localizedDescription.contains("seed 42 (requested 43)"))
    }
    #expect(await inference.statistics.starts == before.starts + 1)
    let beforeModelCompiler = await host.statistics()
    let coldCompiled = try await host.draw(adapter, request: request).requireProgram()
    let replayStarted = clock.now
    let replayed = try await host.draw(adapter, request: request).requireProgram()
    let replayTime = replayStarted.duration(to: clock.now)
    #expect(replayed == coldCompiled)
    let warmHost = await host.statistics()
    #expect(warmHost.compilations == beforeModelCompiler.compilations + 1)
    #expect(warmHost.cacheHits == beforeModelCompiler.cacheHits + 1)
    #expect(await inference.statistics.starts == before.starts + 1)

    let freshArtist = PopulationSwiftSketch(raster: raster, temporaryParent: root)
    let fresh = try PopulationSwiftSketch.request(raster: raster, width: 0.4, source: source, attempt: .sample(UUID()))
    let freshStarted = clock.now
    let freshlyCompiled = try await host.draw(freshArtist, request: fresh).requireProgram()
    let freshTime = freshStarted.duration(to: clock.now)
    let second = try #require(await freshArtist.receipt)
    #expect(second.requestID != first.requestID)
    #expect(second.rawCurvesSHA256 == first.rawCurvesSHA256 && freshlyCompiled == coldCompiled)
    #expect(second.effectiveSeed == 42 && first.requestedSeed == 42)
    #expect(second.modelAssets == first.modelAssets && second.modelAssets.count == 5)
    #expect(await inference.statistics.starts == before.starts + 2)

    let current = await host.statistics(), inferenceStats = await inference.statistics
    #expect(inferenceStats.mainThreadRuntimeChecks == before.mainThreadRuntimeChecks)
    let lines = try #require(record.pool.bank.layers[.swiftSketch]?.count)
    let summary = "MODEL cold=\(cold) warmStudy=\(warm) save=\(save) warmHost=\(replayTime) fresh=\(freshTime) "
      + "inferenceStarts=\(inferenceStats.starts - before.starts) replayHits=\(inferenceStats.cacheHits - before.cacheHits) "
      + "runtimeChecks=\(inferenceStats.runtimeChecks - before.runtimeChecks) "
      + "runtimeCheckTime=\(inferenceStats.runtimeCheckTime - before.runtimeCheckTime) "
      + "mainThreadRuntimeChecks=\(inferenceStats.mainThreadRuntimeChecks - before.mainThreadRuntimeChecks) "
      + "compilations=\(current.compilations - hostBefore.compilations) compilerHits=\(current.cacheHits - hostBefore.cacheHits) "
      + "admittedMarks=\(lines) savedModelStrokes=\(savedMember.lines.count) savedNativeStrokes=\(nativeSelection.lines.count) "
      + "birthStrokes=\(childA.count),\(childB.count) "
      + "source=\(ExchangeDigest.hash(source)) raw=\(first.rawCurvesSHA256) drawing=\(saved.digest)"
    print(summary)
    if let receipts {
      let encoder = DrawingArtifactCoding.encoder()
      try encoder.encode([first, second]).write(to: receipts.appendingPathComponent("model-inference.json"), options: .withoutOverwriting)
      try Data(summary.utf8).write(to: receipts.appendingPathComponent("model-measurements.txt"), options: .withoutOverwriting)
      try FileManager.default.copyItem(at: portable, to: receipts.appendingPathComponent(portable.lastPathComponent))
    }
  }

  private func verifyResealedModelData(_ corpus: CorpusExport, attempt: CorpusAttempt, selection: CorpusAttempt,
    root: URL, wrongBasis: UUID) throws {
    let copy = root.appendingPathComponent("resealed-synthetic-corpus", isDirectory: true)
    try FileManager.default.copyItem(at: corpus.directory, to: copy)
    let manifestURL = copy.appendingPathComponent("manifest.json")
    let manifestBytes = try Data(contentsOf: manifestURL)

    func reject(_ id: UUID, changedDependencies: [UUID]? = nil, reason: String,
      mutate: (inout [String: Any]) throws -> Void) throws {
      let recordURL = copy.appendingPathComponent("record-" + id.uuidString.lowercased() + ".json")
      let bytes = try Data(contentsOf: recordURL)
      defer {
        try? bytes.write(to: recordURL)
        try? manifestBytes.write(to: manifestURL)
      }
      var envelope = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
      var wrapper = try #require(envelope["attempt"] as? [String: Any])
      var record = try #require(wrapper["_0"] as? [String: Any])
      try mutate(&record)
      wrapper["_0"] = record
      envelope["attempt"] = wrapper
      let changedRecord = try JSONDecoder().decode(CorpusRecord.self, from: JSONSerialization.data(withJSONObject: envelope))
      let changed = try DrawingArtifactCoding.encoder().encode(changedRecord)
      try changed.write(to: recordURL)
      var manifest = try #require(JSONSerialization.jsonObject(with: manifestBytes) as? [String: Any])
      var entries = try #require(manifest["entries"] as? [[String: Any]])
      let index = try #require(entries.firstIndex {
        ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == id
      })
      entries[index]["digest"] = ExchangeDigest.hash(changed).description
      entries[index]["byteCount"] = changed.count
      if let changedDependencies { entries[index]["declaredDependencies"] = changedDependencies.map(\.uuidString) }
      manifest["entries"] = entries
      let resealed = try JSONDecoder().decode(CorpusSnapshotManifest.self, from: JSONSerialization.data(withJSONObject: manifest))
      let sealedBytes = try DrawingArtifactCoding.encoder().encode(resealed)
      try sealedBytes.write(to: manifestURL)
      do {
        _ = try CorpusSnapshot.verify(directory: copy, expected: .hash(sealedBytes))
        Issue.record("The independently resealed model alteration was accepted.")
      } catch CorpusError.invalid(let detail) {
        #expect(detail == reason)
      }
    }

    try reject(attempt.id, reason: "SwiftSketch raw curves and crop do not reproduce the exact typed document.") { record in
      var document = try #require(record["document"] as? [String: Any])
      var strokes = try #require(document["strokes"] as? [[String: Any]])
      let index = try #require(strokes.firstIndex { stroke in
        guard let path = stroke["path"] as? [String: Any], let points = path["points"] as? [[String: Any]] else { return false }
        return points.count >= 3
      })
      var path = try #require(strokes[index]["path"] as? [String: Any])
      var points = try #require(path["points"] as? [[String: Any]])
      let old = try #require(points[1]["x"] as? Double)
      points[1]["x"] = old * 0.99 + 0.001
      path["points"] = points
      strokes[index]["path"] = path
      document["strokes"] = strokes
      record["document"] = document
    }
    func changeGeometry(_ field: String, to value: Any, reason: String) throws {
      try reject(attempt.id, reason: reason) { record in
        var provenance = try #require(record["provenance"] as? [String: Any])
        var input = try #require(provenance["input"] as? [String: Any])
        var image = try #require(input["image"] as? [String: Any])
        var geometry = try #require(image["geometry"] as? [String: Any])
        geometry[field] = value
        image["geometry"] = geometry
        input["image"] = image
        provenance["input"] = input
        record["provenance"] = provenance
      }
    }
    try changeGeometry("cropWidth", to: 20.0,
      reason: "SwiftSketch request does not match its exact analyzed crop and transforms.")
    try changeGeometry("encodedEXIFOrientation", to: 2,
      reason: "The crop orientation or extent differs from the exact Photo original.")
    try changeGeometry("encodedSourceToInput", to: [8, 0, 1, 0, 8, 0, 0, 0, 1],
      reason: "SwiftSketch request does not match its exact analyzed crop and transforms.")
    for field in ["modelAssets", "workerVersions", "modelRevision", "adapterRevision"] {
      let pinned = field == "modelRevision" || field == "adapterRevision"
      try reject(attempt.id, reason: pinned
        ? "SwiftSketch receipt contradicts the request or stage facts."
        : "SwiftSketch receipt differs from the exact worker provenance.") { record in
        var evidence = try #require(record["evidence"] as? [[String: Any]])
        let index = try #require(evidence.firstIndex { $0["role"] as? String == "modelReceipt" })
        var blob = try #require(evidence[index]["blob"] as? [String: Any])
        let encoded = try #require(blob["bytes"] as? String)
        let bytes = try #require(Data(base64Encoded: encoded))
        var receipt = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        if pinned { receipt[field] = "different retained revision" }
        else {
          var values = try #require(receipt[field] as? [String: String])
          if field == "modelAssets" { values["clip"] = ExchangeDigest.hash(Data("different model".utf8)).description }
          else { values["torch"] = "different worker version" }
          receipt[field] = values
        }
        let changed = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
        blob["digest"] = ExchangeDigest.hash(changed).description
        blob["bytes"] = changed.base64EncodedString()
        evidence[index]["blob"] = blob
        record["evidence"] = evidence
      }
    }
    try reject(selection.id, changedDependencies: [wrongBasis], reason: "The model selection does not reference its founding round.") {
      $0["parents"] = [wrongBasis.uuidString]
    }
  }
}
