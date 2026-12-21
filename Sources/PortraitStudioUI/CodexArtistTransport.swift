import Foundation
import os
import PortraitCore

/// The chosen model and the revision of the controlled invocation profile.
public struct DrawingModelIdentity: Equatable, Sendable {
  public enum Effort: String, Codable, Sendable {
    case minimal, low, medium, high, xhigh, max, ultra, persistent

    public var title: String {
      switch self {
      case .xhigh: "Extra high"
      case .max: "Maximum"
      default: rawValue.capitalized
      }
    }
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

/// Local, per-attempt status shared by the provider and the sheet. No
/// response bytes or reasoning content enter this progress indicator.
public final class DrawingModelProgress: Sendable {
  public enum Stage: Sendable {
    case starting, connecting, submitting, waiting, receiving, checking
  }

  let started = ContinuousClock.now
  private let state = OSAllocatedUnfairLock(initialState: Stage.starting)
  public var stage: Stage { state.withLock { $0 } }
  public func update(_ stage: Stage) { state.withLock { $0 = stage } }
}

/// Studio supplies a bounded submission. The optional image inputs contain only
/// prepared raster bytes in the same order as the prompt's labels.
public struct DrawingModelRequest: Sendable {
  public enum Purpose: String, Sendable {
    case drawing
    case correction
    case assessment
  }

  public static let maximumPromptBytes = 384 * 1024

  public let purpose: Purpose
  public let prompt: String
  public let images: [Data]
  public let includesGuide: Bool

  public let selection: DrawingModelIdentity?
  public let progress = DrawingModelProgress()

  public init(purpose: Purpose, prompt: String, images: [Data] = [], guidePNG: Data? = nil,
    selection: DrawingModelIdentity? = nil) {
    self.selection = selection
    self.purpose = purpose
    self.prompt = prompt
    self.includesGuide = guidePNG != nil
    self.images = images + (guidePNG.map { [$0] } ?? [])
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
public struct DrawingModelResponse: Sendable {
  public let bytes: Data
  public let identity: DrawingModelIdentity

  public let cliVersion: String?

  public init(bytes: Data, identity: DrawingModelIdentity, cliVersion: String? = nil) {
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

/// Providers return the final Stroke text. Studio owns the input raster,
/// approval, compiler and save. A fixed provider needs no discovery step.
public protocol DrawingModelProvider: Sendable {
  var identity: DrawingModelIdentity { get }
  var catalog: (any DrawingModelCatalog)? { get }
  func invoke(_ request: DrawingModelRequest) async throws -> DrawingModelResponse
}

extension DrawingModelProvider {
  public var catalog: (any DrawingModelCatalog)? { nil }
}

public protocol DrawingModelCatalog: Sendable {
  var providerName: String { get }
  func availableModels() async throws -> [DrawingModelOption]
}

/// The shared picker offers only models that accept instructions and photos.
public struct DrawingModelOption: Sendable, Equatable, Identifiable {
  public typealias Effort = DrawingModelIdentity.Effort
  public let id: String
  public let title: String
  public let efforts: [Effort]
  public let defaultEffort: Effort?

  public init(id: String, title: String, efforts: [Effort], defaultEffort: Effort?) {
    self.id = id
    self.title = title
    self.efforts = efforts
    self.defaultEffort = defaultEffort.flatMap { efforts.contains($0) ? $0 : nil } ?? efforts.first
  }
}

// Preserve the fixed-model API for existing Studio clients and fixtures.
public typealias CodexModelTransport = DrawingModelProvider
public typealias CodexModelRequest = DrawingModelRequest
public typealias CodexModelResponse = DrawingModelResponse
public typealias CodexModelIdentity = DrawingModelIdentity

public enum CodexModelError: LocalizedError, Equatable, Sendable {
  case missingCLI
  case unsupportedCLI
  case unsupportedIsolation
  case authenticationRequired
  case unavailable
  case noModels
  case inputLimit
  case invalidImage
  case outputLimit
  case malformedResponse
  case unexpectedModel
  case disallowedActivity
  case discoveryTimedOut
  case startupTimedOut
  case submissionTimedOut
  case responseTimedOut

  public var errorDescription: String? {
    switch self {
    case .missingCLI: "Install the signed Codex CLI in ~/.local/bin or install ChatGPT in Applications, then retry."
    case .unsupportedCLI: "This Codex CLI build has not been verified for read-only sign-in. Studio supports the signed standalone CLI 0.179.0 for Intel or the reviewed ChatGPT bundle."
    case .unsupportedIsolation: "Studio could not establish its restricted Codex mode."
    case .authenticationRequired: "Studio uses the standard Codex CLI’s file-backed ChatGPT sign-in. Sign in or refresh that login in Codex, then retry."
    case .noModels: "Codex reported no drawing models that accept both text and photos."
    case .unavailable: "The restricted Codex invocation is unavailable."
    case .inputLimit: "The submission exceeds the Codex input limit."
    case .invalidImage: "A submitted image is invalid or exceeds the approved raster dimensions."
    case .outputLimit: "Codex exceeded the response size limit."
    case .malformedResponse: "Codex did not return a complete response for this Studio action."
    case .unexpectedModel: "Codex did not confirm the selected model and reasoning level. Choose another combination and try again."
    case .disallowedActivity: "Studio rejected a Codex protocol event outside its restricted mode."
    case .discoveryTimedOut: "The local Codex model list timed out. Retry to reload it."
    case .startupTimedOut: "Codex timed out during setup. No drawing request was sent. Check your Codex sign-in and connection."
    case .submissionTimedOut: "Codex did not confirm the request in time. It may still have reached the service. Studio did not resend it."
    case .responseTimedOut: "Codex accepted the request but did not finish in time. Studio stopped waiting. For a faster attempt, try a lower reasoning level."
    }
  }
}
