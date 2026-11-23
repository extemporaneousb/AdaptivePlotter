import CryptoKit
import Foundation
import ImageIO
import Vision

// Emit Vision joints in the pixel frame shared by the depth map and native drawing.
struct Observation: Codable {
    let joints: [String: [Double]]
}

struct Frame: Codable {
    let sourceHash: String
    let width: Int
    let height: Int
    let requestRevision: Int
    let numberOfPeople: Int
    let joints: [String: [Double]]
    let observations: [Observation]
}

let jointNames: [(String, VNHumanBodyPoseObservation.JointName)] = [
    ("nose", .nose), ("leftEye", .leftEye), ("rightEye", .rightEye),
    ("leftEar", .leftEar), ("rightEar", .rightEar), ("neck", .neck),
    ("leftShoulder", .leftShoulder), ("rightShoulder", .rightShoulder),
    ("leftElbow", .leftElbow), ("rightElbow", .rightElbow),
    ("leftWrist", .leftWrist), ("rightWrist", .rightWrist),
    ("root", .root), ("leftHip", .leftHip), ("rightHip", .rightHip),
    ("leftKnee", .leftKnee), ("rightKnee", .rightKnee),
    ("leftAnkle", .leftAnkle), ("rightAnkle", .rightAnkle)
]

func rank(_ observation: Observation, face: CGPoint?, width: Int, height: Int) -> Double {
    let confident = observation.joints.values.filter { $0[2] >= 0.35 }
    guard !confident.isEmpty else { return -10 }
    let confidence = confident.map { $0[2] }.reduce(0, +) / Double(jointNames.count)
    if let face, let nose = observation.joints["nose"], nose[2] >= 0.25 {
        return 2.0 - hypot((nose[0] - face.x) / Double(width), (nose[1] - face.y) / Double(height)) + confidence * 0.1
    }
    return confidence
}

func extract(_ source: URL, _ target: URL) throws {
    let data = try Data(contentsOf: source)
    guard let raw = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(raw, 0, nil) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let width = image.width, height = image.height
    let pose = VNDetectHumanBodyPoseRequest()
    let faces = VNDetectFaceRectanglesRequest()
    try VNImageRequestHandler(cgImage: image, orientation: .up).perform([pose, faces])
    let largest = (faces.results ?? []).map(\.boundingBox).max { $0.width * $0.height < $1.width * $1.height }
    let center = largest.map { CGPoint(x: $0.midX * Double(width), y: (1 - $0.midY) * Double(height)) }
    let observations = try (pose.results ?? []).map { body -> Observation in
        let points = try body.recognizedPoints(.all)
        var joints: [String: [Double]] = [:]
        for (name, key) in jointNames {
            guard let point = points[key], point.confidence > 0 else { continue }
            joints[name] = [point.location.x * Double(width), (1 - point.location.y) * Double(height),
                            Double(point.confidence)]
        }
        return Observation(joints: joints)
    }
    let best = observations.max { rank($0, face: center, width: width, height: height)
        < rank($1, face: center, width: width, height: height) }
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let frame = Frame(sourceHash: hash, width: width, height: height, requestRevision: pose.revision,
                      numberOfPeople: observations.count, joints: best?.joints ?? [:], observations: observations)
    try JSONEncoder().encode(frame).write(to: target, options: .atomic)
}

let args = CommandLine.arguments
guard args.count >= 4 else {
    FileHandle.standardError.write(Data("Usage: body_pose INPUTS OUTPUT ID [ID ...]\n".utf8))
    exit(2)
}
let inputs = URL(fileURLWithPath: args[1], isDirectory: true)
let output = URL(fileURLWithPath: args[2], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for id in args.dropFirst(3) {
    try autoreleasepool {
        try extract(inputs.appendingPathComponent(id).appendingPathComponent("crop.png"),
                    output.appendingPathComponent(id + ".json"))
    }
}
