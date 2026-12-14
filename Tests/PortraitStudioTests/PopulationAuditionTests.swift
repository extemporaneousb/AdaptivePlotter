import Foundation
import ImageIO
@testable import PortraitArtists
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Photo-local preference steering")
struct PopulationAuditionTests {
  /// Multiple contours leave enough independent marks for a second panel
  /// even on hosts whose Vision implementation supplies no face regions.
  static func source() throws -> Data {
    let n = 96
    let context = try #require(CGContext(data: nil, width: n, height: n, bitsPerComponent: 8,
      bytesPerRow: 4 * n, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: n, height: n))
    for i in 0..<8 {
      context.setFillColor(CGColor(gray: CGFloat((3 * i) % 7) / 8, alpha: 1))
      let inset = 4 + i * 5
      context.fillEllipse(in: CGRect(x: inset, y: inset, width: n - inset * 2, height: n - inset * 2))
    }
    let result = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(result, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(destination))
    return result as Data
  }

  private func index() throws -> PopulationIndex {
    let n = 96
    var pixels = [Double]()
    for y in 0..<n {
      for x in 0..<n {
        let radius = hypot(Double(x - 48), Double(y - 48))
        let stripe = (30...60).contains(x) && (24...28).contains(y)
        pixels.append(radius > 42 ? 1 : stripe || abs(radius - 32) < 2 ? 0.02 : 0.19 + Double(x) * 0.006)
      }
    }
    return try PortraitLinePool(raster: .init(width: n, height: n, luminance: pixels,
      provenance: "test", analysisSummary: "Synthetic", faceBounds: CGRect(x: 0.15, y: 0.1, width: 0.7, height: 0.8)),
      study: .audition).indexed()
  }

  @Test("A stroke-only fitness plot predicts the actual utility difference for old and new feature vectors")
  func slice() throws {
    func metric(_ count: Int, legacy: Bool = false) -> PopulationMetrics {
      .init(family: .flow, salience: 0.5, coverage: 0.4, featureCoverage: 0.5, faceInk: 0.4, crowding: 0,
        ink: 1, lifts: count, shares: legacy ? [:] : ["strokeLog": log1p(Double(count)) / log(100_001.0)])
    }
    for (a, b) in [(metric(80, legacy: true), metric(40, legacy: true)), (metric(5000), metric(4200))] {
      let choice = PortraitPreference.Observation(positive: a.features, negative: b.features)
      let fit = try PortraitPreference(Array(repeating: choice, count: 8))
      #expect(fit.countDirection == 1)
      let plotted = fit.strokeEffect(a.lifts, relativeTo: b.lifts)
      #expect(plotted > 0.1)
      #expect(abs(fit.utility(a) - fit.utility(b) - plotted) < 1e-10)
      let restored = try JSONDecoder().decode(PortraitPreference.self, from: JSONEncoder().encode(fit))
      #expect(restored.utility(a) == fit.utility(a))
    }
  }

  @Test("A new artist key alone cannot make the same ink distribution look novel")
  func visualDistance() {
    func drawing(_ artist: PopulationArtist, mark: Int, cell: Int) -> PopulationMember {
      .init(id: UUID(), name: artist.title, lines: [mark], parents: [],
        metrics: .init(family: artist, salience: 0.5, coverage: 0.5, featureCoverage: 0.5, faceInk: 0.5,
          crowding: 0, ink: 1, lifts: 1, shares: ["ink.\(cell)": 1]))
    }
    let original = drawing(.flow, mark: 1, cell: 4)
    let trace = drawing(.smooth, mark: 2, cell: 4)
    let alternative = drawing(.sweep, mark: 3, cell: 7)
    #expect(original.inkDistance(to: trace) == original.inkDistance(to: alternative))
    #expect(original.visualDistance(to: trace) < original.visualDistance(to: alternative))
  }

  @Test("Repeated preference can peak at a middle value and survives model reload")
  func favorite() throws {
    let votes = [0.0, 0.1, 0.2, 0.8, 0.9, 1.0].map {
      PortraitPreference.Observation(positive: ["coverage": 0.5], negative: ["coverage": $0])
    }
    let fit = try PortraitPreference(votes)
    #expect(fit.exemplarCount == 1)
    #expect(try PortraitPreference(Array(repeating: votes[0], count: 10)).exemplarCount == 0)
    let restored = try JSONDecoder().decode(PortraitPreference.self, from: JSONEncoder().encode(fit))
    let score = restored.utility(features: ["coverage": 0.5])
    #expect(votes.allSatisfy { restored.utility(features: $0.negative) < score })
    #expect(score == fit.utility(features: ["coverage": 0.5]))
  }

  @Test("Style trials include distinct geometry and reversed density choices steer actual offspring in opposite directions")
  func response() throws {
    let bank = try index()
    var engine = PortraitEvolution(index: bank, seed: 414)
    let start = try engine.initialPopulation(study: .audition, rounds: 3)
    #expect(start.steps.count == 1 && start.preference == nil)
    let roster = start.population
    try #require(roster.count >= 12)
    #expect(Set(roster.map(\.lines)).count == roster.count)
    #expect(Set(start.members.map(\.metrics.family)).count >= 4)
    #expect(roster.contains { $0.name.contains("Swept ink") })
    #expect(roster.contains { $0.name.contains("Cut planes") })
    let ordered = roster.sorted { $0.lines.count < $1.lines.count }
    func replay(denser: Bool) throws -> (mean: Double, peak: Int, families: Int) {
      let training = zip(ordered, ordered.reversed()).prefix(8).map { a, b in
        PortraitPreference.Observation(positive: (denser ? b : a).metrics.features, negative: (denser ? a : b).metrics.features)
      }
      let fit = try PortraitPreference(training)
      var search = start
      for tick in 0..<6 {
        var breeder = PortraitEvolution(index: bank, seed: UInt64(732 + tick), preference: fit)
        search = try breeder.birth(after: search, killed: [], rounds: 1, sparseChoices: 0).search
      }
      let counts = search.members.map(\.lines.count)
      return (Double(counts.reduce(0,+)) / Double(counts.count), counts.max() ?? 0,
        Set(search.members.map(\.metrics.family)).count)
    }
    let rich = try replay(denser: true), sparse = try replay(denser: false)
    #expect(rich.mean > sparse.mean && rich.peak > sparse.peak)
    #expect(rich.families >= 3 && sparse.families >= 3)
  }

  @Test("Only confirmed survivors train a photo. Opening another photo cannot inherit that fit")
  @MainActor func panels() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root, purpose: .validationFixture)
    await model.open()
    await model.addPhoto(data: try Self.source(), title: "First")
    let state = model.population
    state.study = .audition
    state.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let record = try #require(state.current, "\(model.error ?? "No population")")
    let store = try #require(model.store)
    let untouched = state.unconfirmedPanel
    try #require(!state.gallery.more.isEmpty)
    let rejected = try #require(untouched.first)
    await model.judgePopulation(.reject, targets: [rejected])
    await model.keepAudition(untouched)
    #expect(state.review?.events.count == 1)
    let pair = Array(state.unconfirmedPanel.prefix(2))
    try #require(pair.count == 2)
    await model.judgePopulation(.preferFirst, targets: pair)
    #expect(state.training?.comparisonCount == 1)
    let kept = state.unconfirmedPanel
    #expect(Set(kept).isDisjoint(with: pair))
    #expect(!kept.contains(rejected))
    await model.keepAudition(kept)
    #expect(state.selectedID == record.summary.id && state.rounds.count == 1)
    #expect(state.review?.killed == [rejected])
    #expect(state.training?.count == kept.count + 2)
    #expect(state.training?.comparisonCount == 1)
    #expect(try await store.population(record.summary).review.events.dropFirst(2).map(\.targets) == kept.map { [$0] })
    await model.addPhoto(data: FlowAuthoringFixture.image(9), title: "Second")
    let other = try #require(model.currentPhotoRef)
    #expect(other != record.summary.photo)
    #expect(try await store.populationTraining(for: other).fit.count == 0)
    #expect(try await store.populationTraining(for: record.summary.photo).fit.count == kept.count + 2)
    #expect(await model.openPopulation(record.summary.id, photo: record.summary.photo))
    await model.generatePopulation(evolving: true, seed: 823)
    let child = try #require(state.current)
    #expect(child.summary.previous == record.summary.id && child.search.preference?.count == kept.count + 2)
    #expect(child.review.killed == [rejected])
    #expect(await model.shutdown())
  }
}
