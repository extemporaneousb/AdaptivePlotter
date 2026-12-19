import Foundation
import PortraitCore

/// The chosen model and the revision of the controlled invocation profile.
public struct CodexModelIdentity: Equatable, Sendable {
  public enum Effort: String, Equatable, Sendable {
    case high
  }

  public let model: String
  public let revision: String
  public let effort: Effort?

  public init(model: String, revision: String, effort: Effort? = nil) {
    self.model = model
    self.revision = revision
    self.effort = effort
  }
}

/// Studio supplies a bounded submission. The optional image inputs contain only
/// prepared raster bytes in the same order as the prompt's labels.
public struct CodexModelRequest: Sendable {
  public enum Purpose: String, Sendable {
    case drawing
    case correction
    case assessment
  }

  public static let maximumPromptBytes = 384 * 1024

  public let purpose: Purpose
  public let prompt: String
  public let images: [Data]

  public init(purpose: Purpose, prompt: String, images: [Data] = []) {
    self.purpose = purpose
    self.prompt = prompt
    self.images = images
  }

  /// Check the final composed prompt, including any embedded JSON escaping.
  public static func validatePrompt(_ prompt: String) throws {
    guard !prompt.isEmpty, prompt.utf8.count <= maximumPromptBytes else {
      throw CodexModelError.inputLimit
    }
  }
}

/// The exact completed assistant text, ready for Studio's Stroke or rubric
/// decoder. Provider stream envelopes and diagnostics never become artwork.
public struct CodexModelResponse: Sendable {
  public let bytes: Data
  public let identity: CodexModelIdentity

  public let cliVersion: String?

  public init(bytes: Data, identity: CodexModelIdentity, cliVersion: String? = nil) {
    self.bytes = bytes
    self.identity = identity
    self.cliVersion = cliVersion
  }
}

/// One strict decoder serves the actual transport and the Studio assessment UI.
public struct CodexAssessmentResponse: Sendable {
  public enum Choice: String, Equatable, Sendable {
    case a = "A"
    case b = "B"
    case abstain
  }

  public static let maximumBytes = 8192
  public let choice: Choice
  public let reason: String

  public init(bytes: Data) throws {
    guard bytes.count <= Self.maximumBytes else { throw CodexModelError.outputLimit }
    guard let object = try? ExchangeJSON.validate(bytes, maximumBytes: Self.maximumBytes),
      object.count == 2, let value = object["choice"] as? String, let choice = Choice(rawValue: value),
      let reason = object["reason"] as? String, reason.utf8.count <= 2048,
      !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw CodexModelError.malformedResponse
    }
    self.choice = choice
    self.reason = reason
  }
}

public protocol CodexModelTransport: Sendable {
  var identity: CodexModelIdentity { get }
  func invoke(_ request: CodexModelRequest) async throws -> CodexModelResponse
}

public enum CodexModelError: LocalizedError, Equatable, Sendable {
  case missingCLI
  case unsupportedCLI
  case unsupportedIsolation
  case authenticationRequired
  case unavailable
  case inputLimit
  case invalidImage
  case outputLimit
  case malformedResponse
  case unexpectedModel
  case disallowedActivity
  case timedOut

  public var errorDescription: String? {
    switch self {
    case .missingCLI: "Install the signed Codex CLI in ~/.local/bin or install ChatGPT in Applications, then retry."
    case .unsupportedCLI: "This Codex CLI build has not been verified for read-only sign-in. Studio supports the signed standalone CLI 0.179.0 for Intel or the reviewed ChatGPT bundle."
    case .unsupportedIsolation: "Studio could not establish its restricted Codex mode."
    case .authenticationRequired: "Studio uses the standard Codex CLI’s file-backed ChatGPT sign-in. Sign in or refresh that login in Codex, then retry."
    case .unavailable: "The restricted Codex invocation is unavailable."
    case .inputLimit: "The submission exceeds the Codex input limit."
    case .invalidImage: "A submitted image is invalid or exceeds the approved raster dimensions."
    case .outputLimit: "Codex exceeded the response size limit."
    case .malformedResponse: "Codex did not return a complete response for this Studio action."
    case .unexpectedModel: "Codex did not confirm the model selected by Studio."
    case .disallowedActivity: "Studio rejected a Codex protocol event outside its restricted mode."
    case .timedOut: "The restricted Codex invocation timed out."
    }
  }
}
