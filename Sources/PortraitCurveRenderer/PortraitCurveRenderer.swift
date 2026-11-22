import Foundation
import Drawing
import DrawingLibrary
import PlotterModel
import PortraitArtists
import PortraitCore

private struct Geometry: Decodable {
  struct Stroke: Decodable { let points: [[Double]] }
  struct Crop: Codable { let x, y, width, height: Double }
  struct Head: Codable {
    let arm: String
    let featureNames: [String]
    let weights: [Double]
    let strokeCount: Int
    let inputProgramHashes: [String]
    let checkpointSHA256: String
    let sourceCropSHA256, selectionSHA256: String?
    let objective, relativeGap: Double?
  }
  let width, height: Double
  let sourceCrop: Crop
  let strokes: [Stroke]
  let curveHead: Head
}

private struct RenderError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

@main private enum PortraitCurveRenderer {
  static let issuer = UUID(uuidString: "C3B995C1-820A-4F9E-B15A-FD679FB757AC")!
  static let producerID = "adaptiveplotter.portrait-curve-head"

  static func render(_ file: URL, to destination: URL) throws {
    let program = try JSONDecoder().decode(DrawingProgram.self, from: Data(contentsOf: file))
    try PortraitDrawingPreview.png(program).write(to: destination, options: .atomic)
  }

  static func publish(_ drawing: Drawing, input: FrozenImageInputRecord, prefix: URL) async throws {
    let program = drawing.program
    let bytes = try DrawingArtifactCoding.encoder().encode(program)
    guard try JSONDecoder().decode(DrawingProgram.self, from: bytes) == program else {
      throw RenderError("Native program readback failed")
    }
    func file(_ suffix: String) -> URL { prefix.appendingPathExtension(suffix) }
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: temp) }
    let frozen = try DrawingExchangeCodec.freeze(drawing, identity: .init(issuer: issuer),
      createdAt: Date(), originalProgramJSON: bytes)
    let library = DrawingLibrary(directoryURL: temp.appendingPathComponent("library"))
    let publication = try await library.preparePublication(frozen, closure: .init(input: input), database: nil)
    defer { try? fm.removeItem(at: publication.temporaryRoot) }
    let zip = file("zip")
    try DrawingExchangeCarrier.preserveZIP(publication.package.files, to: zip)
    let staged = try DrawingExchangeCarrier.stageZIP(zip, stagingParent: temp)
    let admitted = try ExchangeAdmission.validate(staged)
    guard case .materialized(let restored)? = admitted.drawings[frozen.reference],
      restored.drawing.program == program, restored.originalProgramJSON == bytes else {
      throw RenderError("Native carrier readback failed")
    }
    try restored.drawing.capabilities.require(.preview)
    try restored.drawing.capabilities.require(.plot)
    try restored.drawing.capabilities.require(.edit)
    try bytes.write(to: file("program.json"), options: .atomic)
    try PortraitDrawingPreview.png(program).write(to: file("png"), options: .atomic)
    try drawing.producer.originalJSON.write(to: file("producer.json"), options: .atomic)
    let validation: [String: Any] = ["nativeProgramDecodePassed": true, "nativeCarrierRoundtripPassed": true,
      "strokeCount": program.strokes.count, "totalLengthFieldUnits": program.strokes.reduce(0) { $0 + $1.path.length },
      "programHash": program.contentHash.description, "producerID": producerID,
      "geometryCapabilities": restored.drawing.capabilities.supported.map(\.rawValue).sorted(),
      "drawingReference": try JSONSerialization.jsonObject(with: DrawingArtifactCoding.encoder().encode(frozen.reference))]
    try JSONSerialization.data(withJSONObject: validation, options: [.sortedKeys]).write(to: file("validation.json"), options: .atomic)
    await library.closeLibrary()
  }

  static func compile(geometryFile: URL, photoFile: URL, prefix: URL) async throws {
    let bytes = try Data(contentsOf: geometryFile)
    let g = try JSONDecoder().decode(Geometry.self, from: bytes)
    let head = g.curveHead
    guard ["control", "expanded"].contains(head.arm), head.featureNames.count == head.weights.count,
      !head.weights.isEmpty, head.weights.allSatisfy(\.isFinite),
      head.strokeCount == g.strokes.count, (1...100_000).contains(head.strokeCount) else {
      throw RenderError("Curve-head metadata disagrees with native geometry")
    }
    let data = try Data(contentsOf: photoFile)
    let asset = try PortraitDrawingImages.sourceAsset(data)
    let width = Double(asset.orientation >= 5 ? asset.height : asset.width)
    let height = Double(asset.orientation >= 5 ? asset.width : asset.height)
    let crop = g.sourceCrop
    guard [crop.x, crop.y, crop.width, crop.height].allSatisfy(\.isFinite),
      g.width == crop.width, g.height == crop.height, g.width > 0, g.height > 0,
      crop.x >= 0, crop.y >= 0, crop.x + crop.width <= width, crop.y + crop.height <= height else {
      throw RenderError("Registered crop is outside the oriented source")
    }
    let options = PortraitAnalysisOptions(cropToFace: false, removeBackground: false,
      manualRegion: .init(x: crop.x / width, y: crop.y / height, width: crop.width / width, height: crop.height / height))
    let raster = try await PortraitFlowPreparationCache().analyzedRaster(data: data, options: options)
    let heightMM = 100.0
    let extent = try Size2<FieldSpace>(width: heightMM * g.width / g.height, height: heightMM)
    let pen = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: PenProfileID(UUID(uuidString: "BE74CA88-CA42-4BA1-8520-F2DE242E01FF")!))
    let strokes = try g.strokes.enumerated().map { i, stroke in
      let points = try stroke.points.map { p -> Point2<FieldSpace> in
        guard p.count == 2, (0...g.width).contains(p[0]), (0...g.height).contains(p[1]) else {
          throw RenderError("Invalid or out-of-bounds point in stroke \(i)")
        }
        return try Point2(x: (p[0] / g.width) * extent.width, y: (1 - p[1] / g.height) * extent.height)
      }
      return LogicalStroke(id: StrokeID(UUID()), path: try Polyline(points: points), style: pen, ordering: UInt32(i))
    }
    let hash = DrawingArtifactCoding.sha256(bytes)
    let program = try DrawingProgram(id: ProgramID(UUID()), fieldExtent: extent, strokes: strokes,
      source: .init(kind: producerID, sourceIdentifier: "geometry-sha256=" + hash))
    let photo = try PortraitDrawingImages.photo(data: data, issuer: issuer, captureID: UUID(), capturedAt: nil, importedAt: Date())
    guard let input = try PortraitDrawingImages.input(result: .init(raster: raster, program: program),
      data: data, photo: photo, identity: .init(issuer: issuer)) else {
      throw RenderError("Could not preserve the source image and its preparation")
    }
    let encoder = DrawingArtifactCoding.encoder()
    let receipt: [String: Any] = ["profile": producerID + "/1", "geometrySHA256": hash,
      "photoSHA256": DrawingArtifactCoding.sha256(data), "sourceCrop": try JSONSerialization.jsonObject(with: encoder.encode(crop)),
      "curveHead": try JSONSerialization.jsonObject(with: encoder.encode(head))]
    let drawing = try Drawing(program: program, input: .present(input.reference), parent: .none,
      producer: .init(id: producerID, version: "1", recordJSON: JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])))
    try FileManager.default.createDirectory(at: prefix.deletingLastPathComponent(), withIntermediateDirectories: true)
    try await publish(drawing, input: input, prefix: prefix)
  }

  static func main() async throws {
    let a = CommandLine.arguments
    func url(_ i: Int) -> URL { URL(fileURLWithPath: a[i]) }
    if a.count == 4 && a[1] == "render" {
      try render(url(2), to: url(3))
    } else if (5...6).contains(a.count) && a[1] == "import" {
      try await compile(geometryFile: url(2), photoFile: url(3), prefix: url(4))
    } else {
      throw RenderError("Usage: PortraitCurveRenderer import GEOMETRY PHOTO PREFIX | render PROGRAM PNG")
    }
  }
}
