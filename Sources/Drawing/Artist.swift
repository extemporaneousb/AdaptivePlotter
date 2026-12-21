import Foundation
import PlotterModel

/// The original encoded asset is interpreted in its oriented, top-left pixel
/// coordinates. The crop is expressed in that same coordinate system.
public struct ArtistImageGeometry: Codable, Hashable, Sendable {
  public let sourceWidth: Double
  public let sourceHeight: Double
  public let cropX: Double
  public let cropY: Double
  public let cropWidth: Double
  public let cropHeight: Double
  public let orientedSourceToInput: ExchangeTransform?
  public let encodedSourceToInput: ExchangeTransform?
  public let encodedEXIFOrientation: Int?
  public let inputToField: ExchangeTransform?

  public init(sourceWidth: Double, sourceHeight: Double, cropX: Double, cropY: Double,
    cropWidth: Double, cropHeight: Double, orientedSourceToInput: ExchangeTransform? = nil,
    encodedSourceToInput: ExchangeTransform? = nil, encodedEXIFOrientation: Int? = nil,
    inputToField: ExchangeTransform? = nil) throws {
    guard [sourceWidth, sourceHeight, cropX, cropY, cropWidth, cropHeight].allSatisfy(\.isFinite),
      cropX >= 0, cropY >= 0, cropWidth > 0, cropHeight > 0,
      cropX + cropWidth <= sourceWidth, cropY + cropHeight <= sourceHeight,
      encodedEXIFOrientation.map({ (1...8).contains($0) }) ?? true
    else { throw ArtistHostError.invalidImageGeometry }
    self.sourceWidth = sourceWidth
    self.sourceHeight = sourceHeight
    self.cropX = cropX
    self.cropY = cropY
    self.cropWidth = cropWidth
    self.cropHeight = cropHeight
    self.orientedSourceToInput = orientedSourceToInput
    self.encodedSourceToInput = encodedSourceToInput
    self.encodedEXIFOrientation = encodedEXIFOrientation
    self.inputToField = inputToField
  }

  private enum CodingKeys: String, CodingKey {
    case sourceWidth, sourceHeight, cropX, cropY, cropWidth, cropHeight, orientedSourceToInput,
      encodedSourceToInput, encodedEXIFOrientation, inputToField
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(sourceWidth: values.decode(Double.self, forKey: .sourceWidth),
      sourceHeight: values.decode(Double.self, forKey: .sourceHeight),
      cropX: values.decode(Double.self, forKey: .cropX), cropY: values.decode(Double.self, forKey: .cropY),
      cropWidth: values.decode(Double.self, forKey: .cropWidth), cropHeight: values.decode(Double.self, forKey: .cropHeight),
      orientedSourceToInput: values.decodeIfPresent(ExchangeTransform.self, forKey: .orientedSourceToInput),
      encodedSourceToInput: values.decodeIfPresent(ExchangeTransform.self, forKey: .encodedSourceToInput),
      encodedEXIFOrientation: values.decodeIfPresent(Int.self, forKey: .encodedEXIFOrientation),
      inputToField: values.decodeIfPresent(ExchangeTransform.self, forKey: .inputToField))
  }

  package static func sampledCrop(width: Int, height: Int, orientation exif: Int,
    decoded: (width: Int, height: Int), raster: (width: Int, height: Int),
    crop: (x: Double, y: Double, width: Double, height: Double), field: Size2<FieldSpace>) throws -> Self {
    guard (1...8).contains(exif), width > 0, height > 0, decoded.width > 0, decoded.height > 0,
      raster.width > 0, raster.height > 0, crop.x.isFinite, crop.y.isFinite, crop.width.isFinite,
      crop.height.isFinite, crop.x >= 0, crop.y >= 0, crop.width > 0, crop.height > 0,
      crop.x + crop.width <= Double(decoded.width), crop.y + crop.height <= Double(decoded.height) else {
      throw ArtistHostError.invalidImageGeometry
    }
    let w = Double(width), h = Double(height)
    let orientation: [Double]
    switch exif {
    case 1: orientation = [1,0,0,0,1,0,0,0,1]
    case 2: orientation = [-1,0,w,0,1,0,0,0,1]
    case 3: orientation = [-1,0,w,0,-1,h,0,0,1]
    case 4: orientation = [1,0,0,0,-1,h,0,0,1]
    case 5: orientation = [0,1,0,1,0,0,0,0,1]
    case 6: orientation = [0,-1,h,1,0,0,0,0,1]
    case 7: orientation = [0,-1,h,-1,0,w,0,0,1]
    default: orientation = [0,1,0,-1,0,w,0,0,1]
    }
    let orientedWidth = exif >= 5 ? h : w, orientedHeight = exif >= 5 ? w : h
    let sx = Double(decoded.width) / orientedWidth * Double(raster.width) / crop.width
    let sy = Double(decoded.height) / orientedHeight * Double(raster.height) / crop.height
    let tx = -crop.x * Double(raster.width) / crop.width
    let ty = -crop.y * Double(raster.height) / crop.height
    let sourceToInput = try ExchangeTransform([sx*orientation[0],sx*orientation[1],sx*orientation[2]+tx,sy*orientation[3],sy*orientation[4],sy*orientation[5]+ty,0,0,1])
    let inputToField = try ExchangeTransform([field.width / Double(raster.width),0,0,0,-field.height / Double(raster.height),field.height,0,0,1])

    let left = crop.x / Double(decoded.width) * orientedWidth
    let top = crop.y / Double(decoded.height) * orientedHeight
    let right = (crop.x + crop.width) / Double(decoded.width) * orientedWidth
    let bottom = (crop.y + crop.height) / Double(decoded.height) * orientedHeight
    return try ArtistImageGeometry(sourceWidth: orientedWidth, sourceHeight: orientedHeight,
      cropX: left, cropY: top, cropWidth: min(orientedWidth - left, right - left),
      cropHeight: min(orientedHeight - top, bottom - top),
      orientedSourceToInput: ExchangeTransform([sx,0,tx,0,sy,ty,0,0,1]),
      encodedSourceToInput: sourceToInput, encodedEXIFOrientation: exif, inputToField: inputToField)
  }
}

public struct ArtistImageInput: Sendable {
  public let bytes: Data
  public let digest: ExchangeDigest
  public let geometry: ArtistImageGeometry
  public let reference: SourceLink<ImageInputRef>

  public init(bytes: Data, geometry: ArtistImageGeometry, reference: SourceLink<ImageInputRef> = .none) {
    self.bytes = bytes
    digest = .hash(bytes)
    self.geometry = geometry
    self.reference = reference
  }
}

public enum ArtistInput: Sendable {
  case blank
  case image(ArtistImageInput)
  case unavailable(reason: String)
}

public struct ArtistIdentity: Codable, Hashable, Sendable {
  public let artist: String
  public let revision: String
  public let modelRevision: String?

  public init(artist: String, revision: String, modelRevision: String? = nil) {
    self.artist = artist
    self.revision = revision
    self.modelRevision = modelRevision
  }
}

public enum ArtistAttempt: Codable, Hashable, Sendable {
  case replay
  case sample(UUID)
}

public struct ArtistBudget: Codable, Hashable, Sendable {
  /// All artists in the matched Studio question receive the same envelope.
  package static let comparison = Self(maximumStrokes: 1_500, maximumPoints: 20_000, maximumFeedbackCalls: 0)
  public static let standard = Self(maximumStrokes: DrawingExchangeLimits.maximumStrokes,
    maximumPoints: DrawingExchangeLimits.maximumPoints, maximumFeedbackCalls: 4)

  public let maximumStrokes: Int
  public let maximumPoints: Int
  public let maximumFeedbackCalls: Int

  public init(maximumStrokes: Int, maximumPoints: Int, maximumFeedbackCalls: Int) {
    self.maximumStrokes = maximumStrokes
    self.maximumPoints = maximumPoints
    self.maximumFeedbackCalls = maximumFeedbackCalls
  }
}

public struct ArtistRequest<Settings: Codable & Sendable>: Sendable {
  public let input: ArtistInput
  /// An authoring constraint that carries no device evidence by itself.
  public let requestedSize: Size2<MachineSpace>?
  /// Available only when admitted physical target and device evidence exist.
  public let target: DrawingTarget?
  public let instructions: String?
  public let settings: Settings
  public let identity: ArtistIdentity
  public let seed: UInt64?
  public let attempt: ArtistAttempt
  public let budget: ArtistBudget
  public let capture: ArtistCapture?

  public init(input: ArtistInput, requestedSize: Size2<MachineSpace>? = nil,
    target: DrawingTarget? = nil, instructions: String? = nil, settings: Settings,
    identity: ArtistIdentity, seed: UInt64? = nil, attempt: ArtistAttempt = .replay,
    budget: ArtistBudget = .standard, capture: ArtistCapture? = nil) {
    self.input = input
    self.requestedSize = requestedSize
    self.target = target
    self.instructions = instructions
    self.settings = settings
    self.identity = identity
    self.seed = seed
    self.attempt = attempt
    self.budget = budget
    self.capture = capture
  }
}

public protocol Artist: Sendable {
  associatedtype Settings: Codable & Sendable
  func draw(_ request: ArtistRequest<Settings>, using context: ArtistContext) async throws -> StrokeDocument
}

public struct ArtistProvenance: Codable, Equatable, Sendable {
  public enum Input: Codable, Hashable, Sendable {
    case blank
    case image(digest: ExchangeDigest, geometry: ArtistImageGeometry, reference: SourceLink<ImageInputRef>)
    case unavailable(reason: String)
  }

  public let identity: ArtistIdentity
  public let input: Input
  public let requestedSize: Size2<MachineSpace>?
  public let target: DrawingTarget?
  public let instructions: String?
  public let settingsJSON: Data
  public let seed: UInt64?
  public let attempt: ArtistAttempt
  public let budget: ArtistBudget

  package init<S>(_ request: ArtistRequest<S>) throws {
    identity = request.identity
    switch request.input {
    case .blank: input = .blank
    case .image(let image):
      input = .image(digest: image.digest, geometry: image.geometry, reference: image.reference)
    case .unavailable(let reason): input = .unavailable(reason: reason)
    }
    requestedSize = request.requestedSize
    target = request.target
    instructions = request.instructions
    settingsJSON = try DrawingArtifactCoding.encoder().encode(request.settings)
    seed = request.seed
    attempt = request.attempt
    budget = request.budget
  }

  package func bindingImageInput(_ reference: ImageInputRef) -> Self {
    guard case let .image(digest, geometry, _) = input else { return self }
    return .init(identity: identity, input: .image(digest: digest, geometry: geometry, reference: .present(reference)),
      requestedSize: requestedSize, target: target, instructions: instructions,
      settingsJSON: settingsJSON, seed: seed, attempt: attempt, budget: budget)
  }

  private init(identity: ArtistIdentity, input: Input, requestedSize: Size2<MachineSpace>?,
    target: DrawingTarget?, instructions: String?, settingsJSON: Data, seed: UInt64?,
    attempt: ArtistAttempt, budget: ArtistBudget) {
    self.identity = identity
    self.input = input
    self.requestedSize = requestedSize
    self.target = target
    self.instructions = instructions
    self.settingsJSON = settingsJSON
    self.seed = seed
    self.attempt = attempt
    self.budget = budget
  }
}

public enum ArtistDiagnostic: Error, LocalizedError, Equatable, Sendable {
  case stroke(StrokeDiagnostic)
  case strokeBudget(maximum: Int)
  case pointBudget(maximum: Int)

  public var errorDescription: String? {
    switch self {
    case .stroke(let error): error.errorDescription
    case .strokeBudget(let maximum): "The candidate exceeds its budget of \(maximum) strokes."
    case .pointBudget(let maximum): "The candidate exceeds its budget of \(maximum) points."
    }
  }
}

public enum ArtistHostError: Error, LocalizedError, Sendable {
  case invalidImageGeometry
  case feedbackBudget
  case compilerBusy

  public var errorDescription: String? {
    switch self {
    case .invalidImageGeometry: "The crop must fit within the oriented source pixels."
    case .feedbackBudget: "The artist used all of its compiler feedback calls."
    case .compilerBusy: "The artist compiler has reached its concurrent work limit."
    }
  }
}

/// An artist invocation that ended before it could return a document. Its
/// provenance can be retained without substituting a candidate or source.
public struct ArtistInvocationFailure: Error, LocalizedError, Sendable {
  public let provenance: ArtistProvenance
  public let underlyingError: any Error

  public var diagnostic: ArtistDiagnostic? {
    if let stroke = underlyingError as? StrokeDiagnostic { return .stroke(stroke) }
    return underlyingError as? ArtistDiagnostic
  }

  public var errorDescription: String? { underlyingError.localizedDescription }
}

public struct ArtistResult: Sendable {
  /// Describes this compilation. Worker reuse is recorded separately by the component.
  public let use: ArtistCapture.Use
  public let document: StrokeDocument
  public let program: DrawingProgram?
  public let diagnostics: [ArtistDiagnostic]
  public let provenance: ArtistProvenance

  public func requireProgram() throws -> DrawingProgram {
    if let program { return program }
    precondition(!diagnostics.isEmpty)
    throw diagnostics[0]
  }
}
