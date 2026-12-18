@testable import PortraitArtists
@testable import PortraitLibrary
import Foundation
import PlotterModel
import Testing

@testable import PlotterApp

@Suite("Semantic head archive compatibility")
struct PortraitSemanticHeadCompatibilityTests {
  @Test("The DS02 and DS03 goldens preserve exact raster, renderer options and vector program")
  func legacyEncodingGoldens() throws {
    struct Projection: Decodable {
      struct Recipe: Codable {
        let id, title: String
        let seed: UInt64
        let style: PortraitStyle
        let vectorOptions: PortraitVectorOptions
        let analysisOptions: PortraitAnalysisOptions
      }
      let raster: PortraitRaster
      let recipe: Recipe
      let program: DrawingProgram
    }
    for json in [Self.ds02JSON, Self.ds03JSON] {
      let value = try JSONDecoder().decode(Projection.self, from: Data(json.utf8))
      let encoder = PortraitCandidateCoding.encoder()
      let raster = try encoder.encode(value.raster)
      let recipe = try encoder.encode(value.recipe)
      #expect(value.recipe.vectorOptions.semanticHead == nil)
      #expect(PortraitCandidateCoding.digest(raster) == Self.rasterSHA256)
      #expect(PortraitCandidateCoding.digest(recipe) == Self.recipeSHA256)
      #expect(value.program.contentHash.description == Self.programSHA256)
      #expect(String(decoding: raster, as: UTF8.self) == Self.rasterJSON)
      #expect(String(decoding: recipe, as: UTF8.self) == Self.recipeJSON)
      #expect(value.program.strokes[0].path.points.map(\.x) == [20, 180])
      #expect(value.program.strokes[0].path.points.map(\.y) == [30, 60])
    }
  }

  @Test("Semantic parameters bind the corresponding manifest even when landmarks are absent")
  func semanticIdentityAndDurability() throws {
    let raster = try portraitPersistenceRaster()
    let pen = try portraitTestStyle()
    let encoder = PortraitCandidateCoding.encoder()
    func render(_ parameters: PortraitSemanticHeadParameters) throws -> (DrawingProgram, String) {
      let options = PortraitVectorOptions(hatchSpacing: 8, headScale: 1.4, semanticHead: parameters)
      let program = try PortraitVectorizer.program(from: raster, pose: .front, style: .hatch,
        strokeStyle: pen, vectorOptions: options)
      let manifest = PortraitHeadTransform(raster: raster, parameters: parameters).manifest
      return (program, "|headWarp=" + PortraitCandidateCoding.digest(try encoder.encode(manifest)))
    }
    let first = try render(.init())
    var changed = PortraitSemanticHeadParameters()
    changed.foreheadWidth = 0.37
    let second = try render(changed)
    #expect(first.0.contentHash != second.0.contentHash)
    #expect(first.1 != second.1)
    #expect(first.0.source.sourceIdentifier.contains(first.1))
    #expect(second.0.source.sourceIdentifier.contains(second.1))
    #expect(!first.0.source.sourceIdentifier.contains(second.1))
  }

  // Frozen with the actual DS03 encoders from main b868effb, copied read-only
  // into an isolated /tmp Swift script before DS04 production integration.
  // No current encoder is used to generate or normalize these expected bytes.
  // A minimal, valid exact program makes accidental rerendering detectable.
  private static let rasterSHA256 = "11f11e8169e0d381b7aeaae1ef9b797253b682a9515797f520bbaa164400c84b"
  private static let recipeSHA256 = "68a276eb896cf55942d8f6b736ad9ab0c715c337f173887090893c67431b3d1d"
  private static let programSHA256 = "975260444595e25d0568f01ef3f6e823c1bc2058c6c2dd2ebf0caff53f22ebfa"
  private static let rasterJSON = #"""
{"analysisSummary":"Exact legacy fixture","height":2,"luminance":[0,0.25,0.5,1],"provenance":"ds03-golden-analysis","schemaVersion":2,"sourceCropExtent":{"heightPixels":40,"widthPixels":80},"width":2}
"""#
  private static let recipeJSON = #"""
{"analysisOptions":{"cropToFace":true,"faceCropMargin":0.35,"removeBackground":true},"id":"ds03-golden-recipe","seed":73,"style":"Hatch","title":"Legacy Big Head","vectorOptions":{"contourLevels":6,"hatchAngleDegrees":0,"hatchSpacing":4,"headScale":1.4,"minimumContourLength":3,"simplificationTolerance":0.35,"sketchThreshold":0.012,"smoothing":0,"tonalStrength":1}}
"""#
  private static let ds02JSON = #"""
{"captureSessionID":"00000000-0000-0000-0000-000000000004","createdAt":1,"id":"e73dfa6da5079d444afbf0618319438df02d37cad17ff2600912cb10ac4271f8","lineage":{"ancestryGroupID":"00000000-0000-0000-0000-000000000004"},"photoID":"00000000-0000-0000-0000-000000000005","producerRevision":"portrait-v3","program":{"contentHash":{"bytes":[151,82,96,68,69,149,226,93,5,104,240,30,243,246,232,35,193,188,32,88,198,194,221,46,191,12,175,245,63,34,235,250]},"fieldExtent":{"height":100,"width":200},"id":{"rawValue":"00000000-0000-0000-0000-000000000002"},"schemaVersion":1,"source":{"kind":"portrait","sourceIdentifier":"portrait-v3|pose=Front|ds03-golden"},"strokes":[{"id":{"rawValue":"00000000-0000-0000-0000-000000000003"},"ordering":0,"path":{"points":[{"x":20,"y":30},{"x":180,"y":60}]},"semanticRole":0,"style":{"nominalLineWidth":0.8,"penProfileID":{"rawValue":"00000000-0000-0000-0000-000000000001"}}}]},"raster":{"analysisSummary":"Exact legacy fixture","height":2,"luminance":[0,0.25,0.5,1],"provenance":"ds03-golden-analysis","schemaVersion":2,"sourceCropExtent":{"heightPixels":40,"widthPixels":80},"width":2},"rasterSHA256":"11f11e8169e0d381b7aeaae1ef9b797253b682a9515797f520bbaa164400c84b","recipe":{"analysisOptions":{"cropToFace":true,"faceCropMargin":0.35,"removeBackground":true},"id":"ds03-golden-recipe","seed":73,"style":"Hatch","title":"Legacy Big Head","vectorOptions":{"contourLevels":6,"hatchAngleDegrees":0,"hatchSpacing":4,"headScale":1.4,"minimumContourLength":3,"simplificationTolerance":0.35,"sketchThreshold":0.012,"smoothing":0,"tonalStrength":1}},"recipeSHA256":"68a276eb896cf55942d8f6b736ad9ab0c715c337f173887090893c67431b3d1d","sourceData":"AQIDBA==","sourcePixelExtent":{"heightPixels":40,"widthPixels":80},"sourceSHA256":"9f64a747e1b97f131fabb6b447296c9b6f0201e79fb3c5356e6c77e89b6a806a"}
"""#
  private static let ds03JSON = #"""
{"captureSessionID":"00000000-0000-0000-0000-000000000004","createdAt":1,"id":"a089a054701f6dbb36a9ac52e4f8e0cd0a43b4f47e9b8102c2fa7e7c16d77215","lineage":{"ancestryGroupID":"00000000-0000-0000-0000-000000000004"},"photoID":"00000000-0000-0000-0000-000000000005","pose":"Front","producerRevision":"portrait-v3","program":{"contentHash":{"bytes":[151,82,96,68,69,149,226,93,5,104,240,30,243,246,232,35,193,188,32,88,198,194,221,46,191,12,175,245,63,34,235,250]},"fieldExtent":{"height":100,"width":200},"id":{"rawValue":"00000000-0000-0000-0000-000000000002"},"schemaVersion":1,"source":{"kind":"portrait","sourceIdentifier":"portrait-v3|pose=Front|ds03-golden"},"strokes":[{"id":{"rawValue":"00000000-0000-0000-0000-000000000003"},"ordering":0,"path":{"points":[{"x":20,"y":30},{"x":180,"y":60}]},"semanticRole":0,"style":{"nominalLineWidth":0.8,"penProfileID":{"rawValue":"00000000-0000-0000-0000-000000000001"}}}]},"proposal":{"family":"hatch","kind":"broad","policyRevision":"portrait-proposal-v1","seed":73},"raster":{"analysisSummary":"Exact legacy fixture","height":2,"luminance":[0,0.25,0.5,1],"provenance":"ds03-golden-analysis","schemaVersion":2,"sourceCropExtent":{"heightPixels":40,"widthPixels":80},"width":2},"rasterSHA256":"11f11e8169e0d381b7aeaae1ef9b797253b682a9515797f520bbaa164400c84b","recipe":{"analysisOptions":{"cropToFace":true,"faceCropMargin":0.35,"removeBackground":true},"id":"ds03-golden-recipe","seed":73,"style":"Hatch","title":"Legacy Big Head","vectorOptions":{"contourLevels":6,"hatchAngleDegrees":0,"hatchSpacing":4,"headScale":1.4,"minimumContourLength":3,"simplificationTolerance":0.35,"sketchThreshold":0.012,"smoothing":0,"tonalStrength":1}},"recipeSHA256":"68a276eb896cf55942d8f6b736ad9ab0c715c337f173887090893c67431b3d1d","sourceData":"AQIDBA==","sourcePixelExtent":{"heightPixels":40,"widthPixels":80},"sourceSHA256":"9f64a747e1b97f131fabb6b447296c9b6f0201e79fb3c5356e6c77e89b6a806a"}
"""#
}
