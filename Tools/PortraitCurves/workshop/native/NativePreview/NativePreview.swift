import CryptoKit
import Drawing
import Foundation
import PlotterModel
import PortraitArtists

private struct Input: Decodable {
  let geometryID: String
  let extent: [Double]
  let paths: [[Int]]
}
private enum Failure: Error { case invalid, readback }

private func stableUUID(_ value: String) -> UUID {
  let b = Array(SHA256.hash(data: Data(value.utf8)).prefix(16))
  return UUID(
    uuid: (
      b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14],
      b[15]
    ))
}
@main private struct Preview {
  static func main() throws {
    let args = CommandLine.arguments
    guard args.count == 3 else { throw Failure.invalid }
    let spec = try JSONDecoder().decode(
      Input.self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
    let out = URL(fileURLWithPath: args[2], isDirectory: true)
    guard spec.extent.count == 2, spec.extent[1] == 100, spec.extent[0] > 0,
      !spec.paths.isEmpty, spec.paths.count <= 2000
    else { throw Failure.invalid }
    let extent = try Size2<FieldSpace>(width: spec.extent[0], height: 100)
    let pen = try StrokeStyle(
      nominalLineWidth: 0.4,
      penProfileID: PenProfileID(UUID(uuidString: "BE74CA88-CA42-4BA1-8520-F2DE242E01FF")!))
    let strokes = try spec.paths.enumerated().map { index, xy in
      guard xy.count >= 4, xy.count.isMultiple(of: 2) else { throw Failure.invalid }
      let pts = try stride(from: 0, to: xy.count, by: 2).map { i -> Point2<FieldSpace> in
        let x = Double(xy[i]) / 1000
        let y = Double(xy[i + 1]) / 1000
        guard (0...extent.width).contains(x), (0...100).contains(y) else { throw Failure.invalid }
        return try Point2(x: x, y: 100 - y)
      }
      return LogicalStroke(
        id: StrokeID(stableUUID("\(spec.geometryID)/\(index)")), path: try Polyline(points: pts),
        style: pen, ordering: UInt32(index))
    }
    let program = try DrawingProgram(
      id: ProgramID(stableUUID(spec.geometryID)), fieldExtent: extent, strokes: strokes,
      source: .init(kind: "adaptiveplotter.portrait-workshop", sourceIdentifier: spec.geometryID))
    let bytes = try DrawingArtifactCoding.encoder().encode(program)
    let decoded = try JSONDecoder().decode(DrawingProgram.self, from: bytes)
    guard decoded == program else { throw Failure.readback }
    try bytes.write(to: out.appendingPathComponent("program.json"))
    try PortraitDrawingPreview.png(decoded).write(to: out.appendingPathComponent("preview.png"))
    print(decoded.contentHash.description)
  }
}
