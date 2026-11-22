import Drawing
import Foundation
import PlotterModel
import PortraitArtists
import PortraitCore

struct Job: Codable {
  var name: String
  var rect: [Double]
}
struct Guide: Codable {
  var crop: [Double]
  var programHash: String
  var recipe: [Double]
  var paths: [[[Double]]]
}
enum Failure: Error { case unregistered }

@main struct DenseGuides {
  static func main() async throws {
    let args = CommandLine.arguments
    let photoURL = URL(fileURLWithPath: args[1])
    let output = URL(fileURLWithPath: args[3], isDirectory: true)
    let jobs = try JSONDecoder().decode(
      [Job].self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
    let data = try Data(contentsOf: photoURL)
    let source = try PortraitDrawingImages.sourceAsset(data)
    let width = Double(source.width)
    let height = Double(source.height)
    let pen = try StrokeStyle(
      nominalLineWidth: 0.4,
      penProfileID: PenProfileID(UUID(uuidString: "BE74CA88-CA42-4BA1-8520-F2DE242E01FF")!))
    let photo = try PortraitDrawingImages.photo(
      data: data, issuer: UUID(), captureID: UUID(), capturedAt: nil, importedAt: Date())
    let cache = PortraitFlowPreparationCache()
    let recipe = [2.0, 1.0, 0.14, 1.65, 0.8, 0.006, 0, 0.20, 0.18, 0.36, 0.8, 0]
    for job in jobs {
      let dest = output.appendingPathComponent(job.name + ".json")
      if FileManager.default.fileExists(atPath: dest.path) { continue }
      let r = job.rect
      let region = PortraitNormalizedRegion(
        x: r[0] / width, y: r[1] / height, width: r[2] / width, height: r[3] / height)
      let settings = PortraitFlowDrawingProducer.Settings(
        recipe: .init(nativeValues: recipe),
        analysisOptions: .init(
          cropToFace: false, removeBackground: !job.name.hasPrefix("context-"), manualRegion: region
        ), strokeStyle: pen)
      let result = try await PortraitFlowDrawingProducer().produce(
        input: .init(data: data, photo: photo), settings: settings, preparationCache: cache)
      guard let crop = result.artifacts.raster.analysisGeometry?.crop else {
        throw Failure.unregistered
      }
      let program = result.drawing.program
      let paths = program.strokes.map {
        $0.path.points.map { [$0.x, program.fieldExtent.height - $0.y] }
      }
      let guide = Guide(
        crop: [crop.x, crop.y, crop.width, crop.height],
        programHash: program.contentHash.description, recipe: recipe, paths: paths)
      try JSONEncoder().encode(guide).write(to: dest, options: .atomic)
    }
  }
}
