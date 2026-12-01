import Drawing
import Foundation
import PlotterModel
import PortraitArtists

@main private enum PortraitSceneFlow {
  private static let rich = FlowArtistRecipe(nativeValues: [2, 2, 0.15, 1, 1, 0.008, 0, 0.4, 0.3, 0.45, 0, 0])
  private static let clean = FlowArtistRecipe(nativeValues: [4, 4, 0.3, 0, 1.8, 0.012, 0, 0, 0.35, 0.4, 0, 0])
  private static let encoder = DrawingArtifactCoding.encoder()

  static func main() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    let pen = try StrokeStyle(
      nominalLineWidth: 0.4,
      penProfileID: PenProfileID(UUID(uuidString: "BE74CA88-CA42-4BA1-8520-F2DE242E01FF")!))
    switch args.first {
    case "bank" where args.count == 4 && ["matte-off", "matte-on"].contains(args[1]):
      let raster = try PortraitImageAnalyzer.analyze(
        data: Data(contentsOf: file(args[2])),
        options: .init(cropToFace: false, removeBackground: args[1] == "matte-on"),
        maximumDimension: 320)
      let folder = file(args[3])
      let options = rich.vectorOptions.resolved(rasterHeight: raster.height)
      let layers = try PortraitFlowRenderer.layers(from: raster, options: options)
      let richProgram = try PortraitVectorizer.program(
        from: raster, pose: .front, style: .flowEdges, strokeStyle: pen,
        vectorOptions: rich.vectorOptions, flowLayers: layers)
      try write(richProgram, to: folder.appendingPathComponent("rich"))
      try write(trace(raster, pen: pen), to: folder.appendingPathComponent("native"))
      try encoder.encode(raster).write(to: folder.appendingPathComponent("raw.json"), options: .atomic)
      let counts = ["structure": layers.structure.count, "tone": layers.tone.count]
      try encoder.encode(counts).write(to: folder.appendingPathComponent("layers.json"), options: .atomic)

    case "treatments" where args.count == 3:
      let folder = file(args[1])
      let raster = try JSONDecoder().decode(
        PortraitRaster.self, from: Data(contentsOf: folder.appendingPathComponent("raw.json")))
      let plates = try JSONDecoder().decode([String: [Double]].self, from: Data(contentsOf: file(args[2])))
      for (name, values) in plates.sorted(by: { $0.key < $1.key }) {
        guard ["red", "green", "blue", "poster", "stencil"].contains(name),
          values.count == raster.luminance.count,
          values.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
          throw CocoaError(.fileReadCorruptFile)
        }
        let changed = PortraitRaster(
          width: raster.width, height: raster.height, luminance: values,
          provenance: raster.provenance + "|fusion-input=" + name,
          analysisSummary: raster.analysisSummary, faceBounds: raster.faceBounds,
          sourceCropExtent: raster.sourceCropExtent, analysisGeometry: raster.analysisGeometry,
          personMask: raster.personMask, faceAnalysis: raster.faceAnalysis)
        do {
          try write(trace(changed, pen: pen), to: folder.appendingPathComponent(name))
        } catch PortraitDrawingError.noLines {
          print("\(name) had no curves")
        }
      }

    case "prefix" where args.count >= 4:
      let program = try JSONDecoder().decode(DrawingProgram.self, from: Data(contentsOf: file(args[1])))
      let counts = try args.dropFirst(3).map { value in
        guard let count = Int(value), count > 0, count <= program.strokes.count else {
          throw CocoaError(.fileReadUnknown)
        }
        return count
      }
      for count in counts {
        let folder = file(args[2]).appendingPathComponent(String(count))
        if count == program.strokes.count {
          try write(program, to: folder, preview: true)
        } else {
          let provenance = program.source.sourceIdentifier + "|native-prefix=\(count)"
          let prefix = try DrawingProgram(
            id: ProgramID(PortraitVectorizer.stableID(provenance)), fieldExtent: program.fieldExtent,
            strokes: Array(program.strokes.prefix(count)),
            source: DrawingSourceProvenance(kind: "portrait", sourceIdentifier: provenance))
          try write(prefix, to: folder, preview: true)
        }
      }

    default:
      FileHandle.standardError.write(Data("""
        PortraitSceneFlow bank {matte-off|matte-on} CROP OUTPUT
        PortraitSceneFlow treatments BANK PLATES_JSON
        PortraitSceneFlow prefix PROGRAM OUTPUT COUNT [COUNT ...]\n
        """.utf8))
      throw CocoaError(.fileReadUnknown)
    }
  }

  private static func file(_ path: String) -> URL { URL(fileURLWithPath: path) }

  private static func trace(_ raster: PortraitRaster, pen: StrokeStyle) throws -> DrawingProgram {
    try PortraitVectorizer.program(
      from: raster, pose: .front, style: .flowEdges, strokeStyle: pen, vectorOptions: clean.vectorOptions)
  }

  private static func write(_ program: DrawingProgram, to folder: URL, preview: Bool = false) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let data = try encoder.encode(program)
    guard try JSONDecoder().decode(DrawingProgram.self, from: data) == program else {
      throw CocoaError(.fileReadCorruptFile)
    }
    try data.write(to: folder.appendingPathComponent("program.json"), options: .atomic)
    if preview {
      try PortraitDrawingPreview.png(program).write(
        to: folder.appendingPathComponent("preview.png"), options: .atomic)
    }
  }
}
