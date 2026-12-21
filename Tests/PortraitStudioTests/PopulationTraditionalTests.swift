import Drawing
import CoreGraphics
import DrawingLibrary
import Foundation
import PlotterModel
@testable import PortraitArtists
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Testing

@MainActor
struct PopulationTraditionalTests {
  @Test("An implied-contour vote persists against the exact pair without starting another generation")
  func impliedContours() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root)
    await model.open()
    let context = try #require(CGContext(data: nil, width: 101, height: 101, bitsPerComponent: 8,
      bytesPerRow: 101, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 101, height: 101))
    for x in 0...100 {
      context.setFillColor(gray: 0.1 + 0.8 * max(0, min(1, Double(x - 80) / 18)), alpha: 1)
      for y in stride(from: 8, to: 101, by: 16) { context.fill(CGRect(x: x, y: y, width: 1, height: 8)) }
    }
    let image = try #require(context.makeImage())
    await model.addPhoto(data: try PortraitImageAnalyzer.encodedImage(image), title: "Fading edges")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    let store = try #require(model.populationStore)
    try #require(model.setUpStudy(.omission, using: .lostEdges))
    await model.generatePopulation(seed: 42)
    let sheet = try #require(model.population.sheet, Comment(rawValue: model.error ?? "Missing pair"))
    let round = sheet.record.summary.id
    let session = PopulationPairSession()
    await session.sample(model, round: round)
    let pair = try #require(session.shown)
    #expect(pair.controlled && pair.hidesTreatment)
    #expect(Set([pair.a.metrics.family, pair.b.metrics.family]) == [.flow, .lostEdges])
    await session.expose(model, sheet: sheet, ticket: pair.id)
    try #require(await session.answer(.preferFirst, ticket: pair.id, model: model))
    await session.sample(model, round: round)
    #expect(session.shown == nil && model.population.rounds.count == 1)
    let restored = try await store.population(sheet.record.summary)
    #expect(restored.review.preferences.first?.winner == pair.a.id)
    #expect(restored.search.study == .omission && restored.search.members.count == 2)
    await session.restorePrevious(model)
    #expect(session.shown?.hidesTreatment == true)
    #expect(try await store.library.drawings().entries.isEmpty)
    #expect(await model.shutdown())
  }

  @Test("Hatch gallery, ranking, retention and reopen preserve the same compiled ink")
  func hatchRetention() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root)
    await model.open()
    await model.addPhoto(data: try PopulationAuditionTests.source(), title: "Hatch")
    model.population.options = .init(cropToFace: false, removeBackground: false)
    let panel = try await model.previewArtist(.parallelHatch)
    let member = try #require(panel.record.search.members.last)
    let shown = try #require(panel.artwork(for: member))
    let scored = try panel.record.index.artwork(for: member)
    let image = try PortraitDrawingPreview.referencePNG(shown.program)
    #expect(try PortraitDrawingPreview.referencePNG(scored.program) == image)
    try #require(await model.useArtist(panel, selection: member.id))
    let ref = try #require(await model.savePopulationMember(member.id))
    let store = try #require(model.populationStore)
    let saved = try await store.library.drawing(ref)
    #expect(saved.program == shown.program)
    #expect(try PortraitDrawingPreview.png(saved) == image)
    let reopened = try await store.population(panel.record.summary)
    #expect(try PopulationSheet(reopened).artwork(for: member)?.program == shown.program)
    #expect(await model.shutdown())
  }

  @Test("Explore Artists uses the fixed portrait kernels without activating archived Engraving")
  func traditionalRanges() async throws {
    let root = DrawingEditFixture.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let model = PortraitAuthoringModel(directory: root)
    await model.open()
    await model.addPhoto(data: try PopulationAuditionTests.source(), title: "Traditional techniques")
    let photo = try #require(model.currentPhotoRef)
    let store = try #require(model.populationStore)
    model.population.options = .init(cropToFace: false, removeBackground: false)
    let treatments: [PopulationMarkSource] = [.contour, .sketch, .parallelHatch, .crosshatch, .sketchHatch]
    for artist in treatments {
      let panel = try await model.previewArtist(artist)
      let record = panel.record
      #expect(record.search.selectedArtist == artist && record.search.members.count >= 2)
      #expect(model.population.current == nil && record.pool.bank.layers[.hatch] == nil)
      let marks = try #require(record.pool.bank.layers[artist])
      for member in record.search.members {
        #expect(member.lines.allSatisfy { record.index.lines[$0].artist == artist })
        let artwork = try #require(panel.artwork(for: member))
        let program = artwork.program
        let paths = try record.index.checkedPaths(for: member)
        let expected = try paths.map { try PopulationNativeProducer.fieldPath($0, field: program.fieldExtent) }
        #expect(program.strokes.map(\.path.points) == expected)
        #expect(try StrokeCompiler.compile(StrokeCompiler.decompile(program)) == program)
        let scored = try record.index.artwork(for: member)
        #expect(try CorpusPresentedGeometry(reference: program).render()
          == CorpusPresentedGeometry(reference: scored.program).render())
      }
      if artist == .parallelHatch {
        #expect(marks.allSatisfy { $0.points.first?.y == $0.points.last?.y })
      }
      if artist == .crosshatch {
        #expect(marks.contains { $0.points.first?.x == $0.points.last?.x })
        #expect(marks.contains { $0.points.first?.y == $0.points.last?.y })
      }
    }
    let panel = try await model.previewArtist(.rightAngleFlow)
    let pick = try #require(panel.record.search.members.first { $0.name == "Balanced" })
    try #require(await model.useArtist(panel, selection: pick.id))
    await model.drawVariations(of: pick.id, seed: 37)
    let next = try #require(model.population.current)
    try #require(next.summary.previous == panel.record.summary.id)
    let reopened = try await store.population(next.summary)
    #expect(reopened.search.selectedArtist == .rightAngleFlow)
    for member in reopened.search.members {
      for path in try reopened.index.checkedPaths(for: member) {
        #expect(zip(path, path.dropFirst()).allSatisfy { $0.x == $1.x || $0.y == $1.y })
      }
    }
    #expect(try await store.library.drawings(in: .photo(photo)).entries.isEmpty)
    #expect(await model.shutdown())
  }
}
