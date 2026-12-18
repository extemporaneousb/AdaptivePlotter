import Foundation
import PlotterModel
@testable import PortraitArtists
import Testing

@Suite("Frozen local pair ranking")
struct StudioRankingTests {
  private typealias Ranking = StudioRanking
  private typealias Point = Point2<FieldSpace>

  private func source(landmarks: Bool = false) throws -> PortraitRaster {
    // One horizontal contour above the center. The raster's Y axis points down.
    let extent = try PortraitSourceCropExtent(widthPixels: 32, heightPixels: 32)
    let geometry = PortraitAnalysisGeometry(sourcePixelExtent: extent, decodedWidth: 32, decodedHeight: 32,
      crop: .init(x: 0, y: 0, width: 32, height: 32), rasterWidth: 32, rasterHeight: 32,
      contrastLow: 0, contrastHigh: 1, contrastApplied: true)
    let face = PortraitFaceAnalysis(requestRevision: 1, constellation: 1, platformVersion: "fixture",
      status: .detected, decodedWidth: 32, decodedHeight: 32, regions: [
        .init(kind: .leftEye, points: [.init(x: 6, y: 7), .init(x: 9, y: 8)], pointsClassification: 0),
        .init(kind: .faceContour, points: [.init(x: 24, y: 7)], pointsClassification: 0)
      ])
    return .init(width: 32, height: 32, luminance: (0..<1024).map { $0 < 256 ? 0 : 1 },
      provenance: "fixed-device-independent-source", analysisSummary: "Synthetic horizontal contour",
      sourceCropExtent: extent, analysisGeometry: geometry, faceAnalysis: landmarks ? face : nil)
  }

  private func line(_ x: Double, _ stop: Double, y: Double = 24.5) throws -> [Point] {
    try [Point(x: x, y: y), Point(x: stop, y: y)]
  }

  private func features(_ lines: [[Point]], landmarks: Bool = false) throws -> Ranking.Features {
    try Ranking.features(raster: source(landmarks: landmarks), paths: lines, field: .init(width: 32, height: 32))
  }

  @Test("Visible geometry uses the exact Y-up field, grid gradient and cached raster")
  func geometry() throws {
    let edge = try line(4, 28)
    let a = try features([edge]), b = try features([line(4, 28, y: 7.5)])
    #expect(a.values.count == 8)
    #expect(a.values[3] == 0.375 && a.values[4] == 1)
    #expect(b.values[3] == 0 && b.values[4] == 0)
    #expect(a.values.prefix(3) == b.values.prefix(3))
    #expect(a.values.suffix(3).allSatisfy { $0 == 0 })
    let twice = try features([edge, edge])
    #expect(twice.values[0] > a.values[0] && twice.values[1] > a.values[1])
    #expect(twice.values[2] > a.values[2] && twice.values[3] == a.values[3])
    let perpendicular = try features([[Point(x: 8, y: 23), Point(x: 8, y: 25)]])
    #expect(perpendicular.values[3] > 0 && perpendicular.values[4] == 0)
    let image = try Ranking.Image(raster: source())
    let cached = try Ranking.features(image: image, paths: [Array(edge.reversed())],
      field: Size2(width: 32, height: 32))
    #expect(cached == a)
    let scaled = try Ranking.features(image: image, paths: [line(8, 56, y: 49)], field: .init(width: 64, height: 64))
    #expect(a == scaled)
  }

  @Test("Mirrored presentations and replay preserve the fit. Inverted ballots lose on disjoint held-out lines.")
  func separation() throws {
    let examples = try (0..<8).map { i in
      let end = 14 + Double(i)
      return try Ranking.Example(first: features([line(1, end)]), second: features([line(1, end, y: 4)]), preferFirst: true)
    }
    let model = try Ranking.fit(examples)
    let swapped = try Ranking.fit(examples.reversed().map {
      .init(first: $0.second, second: $0.first, preferFirst: false)
    })
    let negative = try Ranking.fit(examples.map { .init(first: $0.first, second: $0.second, preferFirst: false) })
    #expect(model == swapped && model.informative == 8)
    let replay = try JSONDecoder().decode(Ranking.Model.self, from: JSONEncoder().encode(model))
    #expect(replay == model)
    for i in 0..<4 {
      let start = 22 + Double(i)
      let target = try features([line(start, 31)]), distractor = try features([line(start, 31, y: 14)])
      let actual = try replay.probability(first: target, second: distractor)
      let inverted = try negative.probability(first: target, second: distractor)
      #expect(actual > 0.5 && inverted < 0.5)
      #expect(abs(actual + inverted - 1) < 1e-12)
      #expect(-log(inverted) > -log(0.5))
    }
  }

  @Test("Aliases and conflicting or unsupported contrasts cannot produce a policy")
  func noContrast() throws {
    let a = try features([line(1, 20)]), b = try features([line(1, 20, y: 8)])
    let neutral = Ranking.Example(first: a, second: a, preferFirst: true)
    let decisive = Ranking.Example(first: a, second: b, preferFirst: true)
    let inverse = Ranking.Example(first: a, second: b, preferFirst: false)
    for group in [[], [neutral], [decisive, inverse]] {
      #expect(throws: Ranking.Failure.self) { try Ranking.fit(group) }
    }
    let clean = try Ranking.fit([decisive])
    let padded = try Ranking.fit([decisive] + Array(repeating: neutral, count: 100))
    #expect(clean == padded)
    #expect(try clean.probability(first: a, second: a) == 0.5)
  }

  @Test("Landmark ablation isolates eye, surround and contour coverage from the five production features")
  func ablation() throws {
    let eye = try features([line(3, 12)], landmarks: true)
    let contour = try features([line(19, 28)], landmarks: true)
    #expect(eye.values.prefix(5) == contour.values.prefix(5))
    #expect(eye.values[5] > 0 && eye.values[6] > 0 && eye.values[7] == 0)
    #expect(contour.values[5] == 0 && contour.values[6] == 0 && contour.values[7] > 0)
    let pairs = [Ranking.Example(first: eye, second: contour, preferFirst: true)]
    #expect(throws: Ranking.Failure.self) { try Ranking.fit(pairs) }
    let extra = try Ranking.fit(pairs, includeLandmarks: true)
    #expect(try extra.score(eye) > extra.score(contour))
  }

  @Test("Reject excessive, nonfinite and out-of-domain evidence or changed model revisions")
  func refuse() throws {
    let a = try features([line(1, 4)]), b = try features([line(1, 4, y: 3)])
    let model = try Ranking.fit([.init(first: a, second: b, preferFirst: true)])
    #expect(throws: Ranking.Failure.self) { try features([]) }
    #expect(throws: Ranking.Failure.self) { try features([line(-1, 5)]) }
    #expect(throws: Ranking.Failure.self) { try features(Array(repeating: line(2, 8), count: 1_501)) }
    for values in [[], [1.0], Array(repeating: .nan, count: 8), Array(repeating: 4.0, count: 8)] {
      #expect(throws: Ranking.Failure.self) { try model.score(.init(values: values)) }
    }
    var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(model)) as? [String: Any])
    object["revision"] = "unknown"
    let forged = try JSONDecoder().decode(Ranking.Model.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(throws: Ranking.Failure.self) { try forged.score(a) }
  }

  @Test("Cancelled extraction, optimization and scoring return no active result")
  func cancellation() async throws {
    let line = try line(1, 6)
    let a = try features([line]), b = try features([self.line(1, 6, y: 3)])
    let pair = Ranking.Example(first: a, second: b, preferFirst: true)
    let model = try Ranking.fit([pair])
    await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      #expect(throws: CancellationError.self) { try features([line]) }
      #expect(throws: CancellationError.self) { try Ranking.fit([pair]) }
      #expect(throws: CancellationError.self) { try model.score(a) }
    }.value
  }
}
