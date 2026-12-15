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

  public init(input: ArtistInput, requestedSize: Size2<MachineSpace>? = nil,
    target: DrawingTarget? = nil, instructions: String? = nil, settings: Settings,
    identity: ArtistIdentity, seed: UInt64? = nil, attempt: ArtistAttempt = .replay,
    budget: ArtistBudget = .standard) {
    self.input = input
    self.requestedSize = requestedSize
    self.target = target
    self.instructions = instructions
    self.settings = settings
    self.identity = identity
    self.seed = seed
    self.attempt = attempt
    self.budget = budget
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

  init<S>(_ request: ArtistRequest<S>) throws {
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
