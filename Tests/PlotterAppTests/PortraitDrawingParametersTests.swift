@testable import PortraitArtists
@testable import PortraitLibrary
@testable import PortraitStudioUI
import Foundation
import PlotterModel
import Testing
@testable import PlotterApp

@Suite("Native portrait controls and historical shared recipes")
struct PortraitDrawingParametersTests {
  @Test("Shared detail changes actual paths in both kernels", arguments: [PortraitStyle.contours, .flowEdges])
  func detailGeometry(style: PortraitStyle) throws {
    let raster = try regionalFixture()
    let pen = try portraitTestStyle()
    let coarse = PortraitVectorOptions(drawingParameters: .init(detail: 0.1))
    let fine = PortraitVectorOptions(drawingParameters: .init(detail: 0.9))
    let a = try PortraitVectorizer.program(from: raster, pose: .front, style: style,
      strokeStyle: pen, vectorOptions: coarse)
    let b = try PortraitVectorizer.program(from: raster, pose: .front, style: style,
      strokeStyle: pen, vectorOptions: fine)
    #expect(a.strokes.map(\.path) != b.strokes.map(\.path))
    #expect(a.source.sourceIdentifier.contains("drawingParameters=v1"))
    #expect(!a.strokes.isEmpty && !b.strokes.isEmpty)
  }

  @Test("Spatial controls resolve at the actual raster scale and preserve regional/material options")
  func resolutionAndCoding() throws {
    var options = PortraitVectorOptions(drawingParameters: .init(detail: 0.3, tone: 1.25,
      smoothness: 0.4, minimumLine: 0.025))
    options.setTreatment(.init(scope: .eyes, angularity: 0.6))
    for height in [160, 512] {
      let resolved = options.resolved(rasterHeight: height)
      #expect(abs(resolved.minimumContourLength / Double(height) - 0.025) < 1e-12)
      #expect(abs(resolved.smoothing / Double(height) - 0.002) < 1e-12)
      #expect(resolved.tonalStrength == 1.25)
      #expect(resolved.regionalAdjustments == options.regionalAdjustments)
    }
    let bytes = try PortraitCandidateCoding.encoder().encode(options)
    #expect(try JSONDecoder().decode(PortraitVectorOptions.self, from: bytes) == options)
  }

  @Test("Cached Flow layers and direct vectorization consume the same resolved parameters", arguments: [false, true])
  func cachedFlow(shared: Bool) async throws {
    let parameters = PortraitDrawingParameters(detail: 0.8, tone: 1.4, smoothness: 0.2, minimumLine: 0.01)
    let options = shared ? PortraitVectorOptions(drawingParameters: parameters)
      : PortraitVectorOptions.flowDefaults
    let pen = try portraitTestStyle()
    let result = try await PortraitImageAnalyzer().render(.init(data: portraitTestImage(), pose: .front,
      style: .flowEdges, options: .init(cropToFace: false, removeBackground: false), cachedRaster: nil,
      strokeStyle: pen, vectorOptions: options))
    let direct = try PortraitVectorizer.program(from: result.raster, pose: .front, style: .flowEdges,
      strokeStyle: pen, vectorOptions: options)
    #expect(result.program == direct)
  }

  @Test("Historical shared geometry survives conversion to independent native controls",
    arguments: [PortraitStyle.contours, .flowEdges])
  func nativeConversion(style: PortraitStyle) throws {
    let raster = try regionalFixture()
    var original = PortraitVectorOptions(drawingParameters: .init(detail: 0.65, tone: 1.2,
      smoothness: 0.35, minimumLine: 0.02))
    original.setTreatment(.init(scope: .eyes, angularity: 0.3))
    var converted = original.resolved(rasterHeight: raster.height)
    converted.drawingParameters = nil
    #expect(converted.drawingParameters == nil)
    #expect(converted.regionalAdjustments == original.regionalAdjustments)
    let shared = try PortraitVectorizer.program(from: raster, pose: .front, style: style,
      strokeStyle: portraitTestStyle(), vectorOptions: original)
    let native = try PortraitVectorizer.program(from: raster, pose: .front, style: style,
      strokeStyle: portraitTestStyle(), vectorOptions: converted)
    #expect(native.strokes.map(\.path) == shared.strokes.map(\.path))
    #expect(original.drawingParameters != nil)
  }
}
