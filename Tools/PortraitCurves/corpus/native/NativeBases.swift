import Foundation
import Drawing
import DrawingLibrary
import PlotterModel
import PortraitArtists
import PortraitCore

private struct InvalidNativeBase: Error {
  let reason: String
}

@main
struct NativeBases {
  private static let issuer = UUID(uuidString: "F822B898-CC51-47E3-AB1D-1FB489ED97DA")!
  private static let penProfile = PenProfileID(UUID(uuidString: "BE74CA88-CA42-4BA1-8520-F2DE242E01FF")!)
  private static let profiles: [(String, [Double])] = [
    ("rich", [2, 2, 0.15, 1.0, 1.0, 0.008, 0, 0.4, 0.3, 0.45, 0, 0]),
    ("clean", [4, 4, 0.3, 0, 1.8, 0.012, 0, 0, 0.35, 0.4, 0, 0]),
  ]

  static func main() async throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count == 6 else {
      throw InvalidNativeBase(reason: "Usage: native-bases PHOTO OUTPUT X Y WIDTH HEIGHT")
    }
    let sourceURL = URL(fileURLWithPath: args[0])
    let output = URL(fileURLWithPath: args[1], isDirectory: true)
    let data = try Data(contentsOf: sourceURL)
    let asset = try PortraitDrawingImages.sourceAsset(data)
    let orientedWidth = Double(asset.orientation >= 5 ? asset.height : asset.width)
    let orientedHeight = Double(asset.orientation >= 5 ? asset.width : asset.height)
    let rectangle = args.dropFirst(2).compactMap(Double.init)
    guard rectangle.count == 4 else { throw InvalidNativeBase(reason: "Expected four numeric crop dimensions") }
    let x = rectangle[0], y = rectangle[1], width = rectangle[2], height = rectangle[3]
    guard rectangle.allSatisfy(\.isFinite), x >= 0, y >= 0, width > 0, height > 0,
      x + width <= orientedWidth, y + height <= orientedHeight else {
      throw InvalidNativeBase(reason: "Crop outside the oriented source")
    }
    let region = PortraitNormalizedRegion(x: x / orientedWidth, y: y / orientedHeight,
      width: width / orientedWidth, height: height / orientedHeight)
    let analysis = PortraitAnalysisOptions(cropToFace: false, removeBackground: true, manualRegion: region)
    let pen = try StrokeStyle(nominalLineWidth: 0.4, penProfileID: penProfile)
    let photo = try PortraitDrawingImages.photo(data: data, issuer: issuer,
      captureID: UUID(), capturedAt: nil, importedAt: Date())
    let cache = PortraitFlowPreparationCache()
    let fm = FileManager.default
    try fm.createDirectory(at: output, withIntermediateDirectories: true)
    let library = DrawingLibrary(directoryURL: output.appendingPathComponent(".transient-library"))
    let encoder = DrawingArtifactCoding.encoder()

    for (name, values) in profiles {
      let settings = PortraitFlowDrawingProducer.Settings(recipe: FlowArtistRecipe(nativeValues: values),
        analysisOptions: analysis, strokeStyle: pen, nominalPenWidthMM: nil)
      let result = try await PortraitFlowDrawingProducer().produce(input: .init(data: data, photo: photo),
        settings: settings, preparationCache: cache)
      let program = result.drawing.program
      guard let crop = result.artifacts.raster.analysisGeometry?.crop,
        [crop.x, crop.y, crop.width, crop.height] == rectangle,
        let input = result.artifacts.drawingInput,
        !program.strokes.isEmpty, program.fieldExtent.height == 100,
        abs(program.fieldExtent.width - 100 * width / height) < 1e-8,
        program.strokes.allSatisfy({ $0.style.nominalLineWidth == 0.4 }) else {
        throw InvalidNativeBase(reason: "Native crop, field, input or stroke style disagrees with requested geometry")
      }

      let programBytes = try encoder.encode(program)
      let decoded = try JSONDecoder().decode(DrawingProgram.self, from: programBytes)
      guard decoded == program else { throw InvalidNativeBase(reason: "Program changed on decode") }
      let frozen = try DrawingExchangeCodec.freeze(result.drawing, identity: .init(issuer: issuer),
        createdAt: Date(), originalProgramJSON: programBytes)
      let publication = try await library.preparePublication(frozen,
        closure: DrawingLibraryRetainedClosure(input: input), database: nil)
      defer { try? fm.removeItem(at: publication.temporaryRoot) }
      let carrier = output.appendingPathComponent(name + ".zip")
      try DrawingExchangeCarrier.preserveZIP(publication.package.files, to: carrier)
      let staged = try DrawingExchangeCarrier.stageZIP(carrier, stagingParent: output)
      let admitted = try ExchangeAdmission.validate(staged)
      guard case .materialized(let readback)? = admitted.drawings[frozen.reference],
        readback.drawing.program == program, readback.originalProgramJSON == programBytes else {
        throw InvalidNativeBase(reason: "Program changed on native carrier readback")
      }
      try readback.drawing.capabilities.require(.preview)
      try readback.drawing.capabilities.require(.plot)
      try readback.drawing.capabilities.require(.edit)

      let preview = try PortraitDrawingPreview.png(program)
      guard try PortraitDrawingPreview.png(decoded) == preview else {
        throw InvalidNativeBase(reason: "Native rerender differs from original preview")
      }
      try programBytes.write(to: output.appendingPathComponent(name + ".program.json"))
      try preview.write(to: output.appendingPathComponent(name + ".png"))
      try encoder.encode(settings.recipe).write(to: output.appendingPathComponent(name + ".recipe.json"))
      try encoder.encode(result.artifacts.raster.faceAnalysis)
        .write(to: output.appendingPathComponent(name + ".landmarks.json"))
      let validation: [String: Any] = [
        "drawingReference": try JSONSerialization.jsonObject(with: encoder.encode(frozen.reference)),
        "extra": ["recipe": name, "sourceSHA256": DrawingArtifactCoding.sha256(data), "rendering": "Native Flow Edge production"],
        "nativeCropXYWH": rectangle,
        "fieldWidth": program.fieldExtent.width,
        "fieldHeight": program.fieldExtent.height,
        "nominalPenWidthMM": "unknown",
        "strokeNominalWidthFieldUnits": 0.4,
        "strokeCount": program.strokes.count,
        "programHash": program.contentHash.description,
        "programObject": DrawingArtifactCoding.sha256(programBytes),
        "geometryCapabilities": ["preview", "plot", "edit"],
        "nativeProgramDecodePassed": true,
        "nativeCarrierRoundtripPassed": true,
        "nativeRerenderByteMatch": true,
      ]
      try JSONSerialization.data(withJSONObject: validation, options: [.sortedKeys, .prettyPrinted])
        .write(to: output.appendingPathComponent(name + ".validation.json"))
    }
    await library.closeLibrary()
  }
}
