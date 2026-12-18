import Darwin
import DrawingLibrary
import Foundation
import PlotterModel
import PortraitArtists
import PortraitLibrary
@testable import PortraitStudioUI
import Testing

/// The fixture is always synthetic. Cold means a fresh Library and authoring
/// owner, not a flushed OS file cache. Window rendering is measured separately.
@MainActor struct StudioBoundaryMeasurements {
  private struct Sample: Codable {
    let operation: String
    let firstIteration: Bool
    let elapsedMS: Double
    let mainThreadCPUMS: Double
    let peakResidentBytes: Int64
    let counters: [String: UInt64]
  }

  @Test("Time synthetic Studio operations with Library and artist counters",
    .enabled(if: ProcessInfo.processInfo.environment["STUDIO_BOUNDARY_MEASUREMENTS"] == "1"))
  func operations() async throws {
    let output = try #require(ProcessInfo.processInfo.environment["STUDIO_BASELINE_ROOT"])
    try #require(output.hasPrefix("/"))
    let destination = URL(fileURLWithPath: output).appendingPathComponent("studio-boundaries.json")
    let diagnostics = DrawingLibraryDiagnostics.shared
    var samples = [Sample]()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    for batch in 0..<5 {
      let directory = DrawingEditFixture.root()
      defer { try? FileManager.default.removeItem(at: directory) }
      let bytes = FlowAuthoringFixture.image(3)
      let first = PortraitAuthoringModel(directory: directory)
      await first.open()
      await first.addPhoto(data: bytes, title: "Synthetic")
      let photo = try #require(first.currentPhotoRef)
      first.population.options = .init(cropToFace: false, removeBackground: false)
      first.population.fixedRounds = 0
      await first.generatePopulation(seed: 47)
      let initial = try #require(first.population.selectedID)
      try #require(await first.shutdown())
      let model = PortraitAuthoringModel(directory: directory)
      model.population.fixedRounds = 0
      for step in 0...6 {
        func time(_ name: String, _ work: @MainActor () async throws -> Void) async rethrows {
          let before = diagnostics.snapshot(), prior = DrawingWorkDiagnostics.snapshot()
          let startCPU = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
          let start = DispatchTime.now().uptimeNanoseconds
          try await work()
          let elapsed = DispatchTime.now().uptimeNanoseconds - start
          let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - startCPU
          var memory = rusage()
          getrusage(RUSAGE_SELF, &memory)
          var counters = diagnostics.delta(since: before)
          for (key, value) in DrawingWorkDiagnostics.snapshot() {
            counters[key] = value - prior[key, default: 0]
          }
          samples.append(.init(operation: name, firstIteration: step == 0, elapsedMS: Double(elapsed) / 1e6,
            mainThreadCPUMS: Double(cpu) / 1e6, peakResidentBytes: Int64(memory.ru_maxrss), counters: counters))
        }

        try await time("framing") {
          if step == 0 { await model.open(forFraming: true) }
          else { try #require(await model.selectPhoto(photo) == nil) }
        }
        try #require(model.sourceData == bytes && model.currentPhotoRef == photo && model.error == nil)
        try await time("history") { try #require(await model.openPopulation(initial, photo: photo)) }
        let previous = try #require(model.population.current)
        let members = previous.search.members
        try #require(members.count >= 2)
        await time("vote") {
          await model.judgePopulation(step.isMultiple(of: 2) ? .preferFirst : .preferSecond,
            targets: members.prefix(2).map(\.id))
        }
        try #require(model.population.review?.events.count == previous.review.events.count + 1)
        await time("birth") {
          await model.generatePopulation(evolving: true, seed: UInt64(100 + 10 * batch + step))
        }
        let child = try #require(model.population.current)
        try #require(child.summary.previous == initial && model.error == nil)
        let parentIDs = Set(previous.search.population.map(\.id))
        let target = try #require(child.search.population.first { !parentIDs.contains($0.id) })
        try await time("save") {
          _ = try #require(await model.savePopulationMember(target.id))
        }
        #expect(samples.last?.counters["compilations", default: 0] ?? 0 > 0)
        try await time("reopen") {
          try #require(await model.openPopulation(child.summary.id, photo: photo))
        }
        #expect(model.population.review?.savedDrawing(for: target.id) != nil)
        let generation = Task { await model.generatePopulation(evolving: true, seed: 200) }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !model.generationActive && clock.now < deadline {
          await Task.yield()
        }
        guard model.generationActive else {
          generation.cancel()
          await generation.value
          Issue.record("Birth did not reach cancellable work")
          return
        }
        await time("cancel") {
          generation.cancel()
          model.cancel()
          await generation.value
        }
        try #require(!model.isBusy && !model.needsRecovery && model.population.selectedID == child.summary.id)
        try encoder.encode(samples).write(to: destination, options: .atomic)
      }
      try #require(await model.shutdown())
    }
    #expect(samples.count == 245)
    #expect(samples.allSatisfy { sample in
      !sample.counters.contains { key, count in
        count > 0 && (key.hasPrefix("archive") || key.contains(".adaptiveplotter.flow-"))
      } && ["previewFrames", "codexTransportRequests", "localWorkerRequests"].allSatisfy {
        sample.counters[$0, default: 0] == 0
      }
    })
  }
}
