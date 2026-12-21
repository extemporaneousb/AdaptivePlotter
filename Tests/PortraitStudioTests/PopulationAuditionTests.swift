import Foundation
import ImageIO
@testable import PortraitArtists
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@Suite("Photo-local audition and roster")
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

  @Test("A new artist key alone cannot make the same ink distribution look novel")
  func visualDistance() {
    func drawing(_ artist: PopulationMarkSource, mark: Int, cell: Int) -> PopulationMember {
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

  @Test("Style trials include distinct geometry and a model-independent starting panel")
  func response() throws {
    let bank = try index()
    var engine = PortraitEvolution(index: bank, seed: 414)
    let start = try engine.initialPopulation(study: .audition, rounds: 3)
    #expect(start.steps.count == 1)
    let roster = start.population
    try #require(roster.count >= 12)
    #expect(Set(roster.map(\.lines)).count == roster.count)
    #expect(Set(start.members.map(\.metrics.family)).count >= 4)
    #expect(roster.contains { $0.name.contains("Swept ink") })
    #expect(roster.contains { $0.name.contains("Cut planes") })
    #expect(try LegacyPopulationScores(start).absent)
  }

  @Test("Large drawings offer visible changes while retaining the chosen structure")
  func closeVariations() throws {
    let bank = try index()
    var engine = PortraitEvolution(index: bank, seed: 414)
    let start = try engine.initialPopulation(study: .audition, rounds: 3)
    let source = try #require(start.population.max { $0.lines.count < $1.lines.count })
    let original = Set(source.lines)
    let protected = bank.featureAnchors(source.lines)
    let batch = try engine.variations(of: source.id, count: 6, after: start, killed: [])
    #expect(batch.members.count == 6)
    #expect(Set(batch.members.map(\.lines)).count == 6)
    #expect(batch.members.contains { $0.metrics.ink > source.metrics.ink })
    #expect(batch.members.contains { $0.metrics.ink < source.metrics.ink })
    for member in batch.members {
      #expect(member.parents == [source.id])
      let change = abs(member.metrics.ink / source.metrics.ink - 1)
      #expect(member.inkDistance(to: source) > 0.08 || change > 0.08)
      #expect(original.intersection(member.lines).count * 5 >= original.count * 4)
      #expect(protected.isSubset(of: member.lines))
      #expect((0.80...1.25).contains(member.metrics.ink / source.metrics.ink))
    }
  }

  @Test("Confirming survivors records scoped votes without enabling a new fit")
  @MainActor func panels() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root)
    await model.open()
    await model.addPhoto(data: try Self.source(), title: "First")
    let state = model.population
    state.study = .audition
    state.options = .init(cropToFace: false, removeBackground: false)
    await model.generatePopulation(seed: 47)
    let record = try #require(state.current, "\(model.error ?? "No population")")
    let store = try #require(model.populationStore)
    let untouched = state.unconfirmedPanel
    try #require(!state.gallery.more.isEmpty)
    let rejected = try #require(untouched.first)
    await model.judgePopulation(.reject, targets: [rejected])
    await model.keepAudition(untouched)
    #expect(state.review?.events.count == 1)
    let pair = Array(state.unconfirmedPanel.prefix(2))
    try #require(pair.count == 2)
    await model.judgePopulation(.preferFirst, targets: pair)
    #expect(try await store.reviewedPairs(for: record.summary.photo) == [Set(pair)])
    let kept = state.unconfirmedPanel
    #expect(Set(kept).isDisjoint(with: pair))
    #expect(!kept.contains(rejected))
    await model.keepAudition(kept)
    #expect(state.selectedID == record.summary.id && state.rounds.count == 1)
    #expect(state.review?.killed == [rejected])
    #expect(state.review?.events.count == kept.count + 2)
    #expect(try await store.population(record.summary).review.events.dropFirst(2).map(\.targets) == kept.map { [$0] })
    await model.addPhoto(data: FlowAuthoringFixture.image(9), title: "Second")
    let other = try #require(model.currentPhotoRef)
    #expect(other != record.summary.photo)
    #expect(try await store.reviewedPairs(for: other).isEmpty)
    #expect(try await store.currentReview(in: record).judged == Set(kept + pair + [rejected]))
    #expect(await model.openPopulation(record.summary.id, photo: record.summary.photo))
    await model.generatePopulation(evolving: true, seed: 823)
    let child = try #require(state.current)
    #expect(child.summary.previous == record.summary.id)
    #expect(child.search.steps.count == 1)
    #expect(try LegacyPopulationScores(child.search).absent)
    #expect(child.review.killed == [rejected])
    #expect(await model.shutdown())
  }
}
