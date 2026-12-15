import Foundation
import ImageIO
import PortraitCore
import PortraitStudioUI

protocol CodexProtocolIO {
  func send(_ packet: [String: Any], deadline: ContinuousClock.Instant, cancellation: CodexCancellation) throws
  func receive(deadline: ContinuousClock.Instant, cancellation: CodexCancellation) throws -> Data
}

/// The local CLI catalog for this one model. The backend slug and supported
/// reasoning/inputs match the signed bundle. Execution and host-side tool
/// metadata are disabled, and the protocol uses ordinary Responses.
enum CodexArtistProtocol {
  static let configuredModel = "gpt-6.2-astra"
  static let configuredEffort: CodexModelIdentity.Effort = .high

  static let modelCatalog = #"""
    {"models":[{
      "slug":"gpt-6.2-astra",
      "display_name":"GPT-6.2-Astra",
      "description":"Studio bounded Stroke profile",
      "default_reasoning_level":"low",
      "supported_reasoning_levels":[{"effort":"low","description":"Low"},{"effort":"medium","description":"Medium"},
        {"effort":"high","description":"High"},{"effort":"xhigh","description":"Extra high"},
        {"effort":"max","description":"Maximum"},{"effort":"ultra","description":"Ultra"}],
      "shell_type":"disabled","visibility":"list","supported_in_api":true,"priority":2,
      "additional_speed_tiers":["fast"],"service_tiers":[{"id":"priority","name":"Fast","description":"2x speed, increased usage"}],
      "base_instructions":"Process only the Studio submission. Return the requested output.",
      "include_skills_usage_instructions":false,"include_plugin_usage_instructions":false,
      "include_apps_usage_instructions":false,"default_reasoning_summary":"none",
      "support_verbosity":true,"default_verbosity":"low",
      "truncation_policy":{"mode":"tokens","limit":10000},"supports_image_detail_original":true,
      "context_window":272000,"max_context_window":872000,"comp_hash":"3000",
      "effective_context_window_percent":95,"experimental_supported_tools":[],
      "input_modalities":["text","image"],"supports_search_tool":false,"supports_experimental_context":false,
      "use_responses_lite":false,"supports_reasoning_effort_updates":true,
      "node_repl_auto_review_required":true,"node_repl_disabled":true
    }]}
    """#

  private static let developer = "Return exactly the requested output structure for this Studio submission."
  private static let base = "Process only the Studio submission. Return the requested output."
  private static let maximumImageBytes = 2 * 1024 * 1024
  private static let maximumTotalImageBytes = 4 * 1024 * 1024
  private static let maximumOutputBytes = 1024 * 1024

  struct Input: Sendable {
    let purpose: CodexModelRequest.Purpose
    let prompt: String
    let images: [Data]

    init(_ request: CodexModelRequest) throws {
      try CodexModelRequest.validatePrompt(request.prompt)
      switch request.purpose {
      case .drawing, .correction:
        guard request.images.count <= 1 else { throw CodexModelError.inputLimit }
      case .assessment:
        guard (2...3).contains(request.images.count) else { throw CodexModelError.inputLimit }
      }
      var imageBytes = 0
      for image in request.images {
        guard image.count <= maximumImageBytes, imageBytes + image.count <= maximumTotalImageBytes else {
          throw CodexModelError.inputLimit
        }
        try validatePreparedPNG(image)
        imageBytes += image.count
      }
      purpose = request.purpose
      prompt = request.prompt
      images = request.images
    }

    var descriptionItems: [Packet] {
      [["type": "text", "text": prompt]] + images.map {
        ["type": "image", "url": "data:image/png;base64," + $0.base64EncodedString(), "detail": "original"]
      }
    }

    var schema: Packet {
      switch purpose {
      case .drawing, .correction:
        ["type": "object", "properties": ["stroke": ["type": "string"]],
          "required": ["stroke"], "additionalProperties": false]
      case .assessment:
        ["type": "object", "properties": ["choice": ["type": "string", "enum": ["A", "B", "abstain"]],
          "reason": ["type": "string"]], "required": ["choice", "reason"], "additionalProperties": false]
      }
    }

    func output(_ text: String) throws -> Data {
      let bytes = Data(text.utf8)
      switch purpose {
      case .drawing, .correction:
        guard bytes.count <= maximumOutputBytes else { throw CodexModelError.outputLimit }
        guard let object = try? ExchangeJSON.validate(bytes, maximumBytes: maximumOutputBytes),
          object.count == 1, let stroke = object["stroke"] as? String else { throw CodexModelError.malformedResponse }
        return Data(stroke.utf8)
      case .assessment:
        _ = try CodexAssessmentResponse(bytes: bytes)
        return bytes
      }
    }
  }

  typealias Packet = [String: Any]

  struct Configuration {
    let cwd: String
    let home: String
    let catalogPath: String
    let authStore: String
    let providerOverride: String?
    let disabledFeatures: [String]

    /// Compare only the profile values Studio controls. Diagnostics never
    /// include the returned configuration or any account details.
    func validate(_ packet: Packet, model: String) throws {
      guard let config = packet["config"] as? Packet,
        config["model_provider"] as? String == "openai", config["model"] as? String == model,
        config["chatgpt_base_url"] as? String == "https://chatgpt.com/backend-api/",
        config["openai_base_url"] as? String == providerOverride,
        config["model_reasoning_effort"] as? String == configuredEffort.rawValue,
        config["model_catalog_json"] as? String == catalogPath,
        config["cli_auth_credentials_store"] as? String == authStore,
        config["approval_policy"] as? String == "never", config["sandbox_mode"] as? String == "read-only",
        config["web_search"] as? String == "disabled",
        (config["mcp_servers"] as? Packet)?.isEmpty == true,
        (config["analytics"] as? Packet)?["enabled"] as? Bool == false,
        (config["feedback"] as? Packet)?["enabled"] as? Bool == false,
        ((config["skills"] as? Packet)?["bundled"] as? Packet)?["enabled"] as? Bool == false,
        ["include_apps_instructions", "include_permissions_instructions", "include_collaboration_mode_instructions",
          "include_environment_context", "include_environment_context_time"].allSatisfy({ config[$0] as? Bool == false }),
        let features = config["features"] as? Packet,
        disabledFeatures.allSatisfy({ features[$0] as? Bool == false }) else {
        throw CodexModelError.unsupportedIsolation
      }
    }
  }

  static func exchange(_ input: Input, client: any CodexProtocolIO, identity: CodexModelIdentity,
    configuration: Configuration, deadline: ContinuousClock.Instant,
    cancellation: CodexCancellation, attest: () throws -> Void) throws -> Data {
    let cwd = configuration.cwd
    func send(_ method: String, id: Int? = nil, parameters: Packet) throws {
      var packet: Packet = ["method": method, "params": parameters]
      if let id { packet["id"] = id }
      try client.send(packet, deadline: deadline, cancellation: cancellation)
    }
    func next() throws -> Packet {
      let bytes = try client.receive(deadline: deadline, cancellation: cancellation)
      guard let packet = try? ExchangeJSON.validate(bytes) else { throw CodexModelError.malformedResponse }
      return packet
    }
    func reply(_ expectedID: Int, awaitingTurnFor threadID: String? = nil) throws -> Packet {
      while true {
        let packet = try next()
        if let id = packet["id"] as? Int {
          guard packet["method"] == nil, id == expectedID else { throw CodexModelError.disallowedActivity }
          if let error = packet["error"] as? Packet { throw failure(error) }
          guard let result = packet["result"] as? Packet else { throw CodexModelError.malformedResponse }
          return result
        }
        try validateSetupNotification(packet, awaitingTurnFor: threadID, cwd: cwd, model: identity.model)
      }
    }

    try send("initialize", id: 1, parameters: ["clientInfo": ["name": "portrait_studio", "version": "1"],
      "capabilities": ["experimentalApi": true]])
    let initialization: Packet
    do { initialization = try reply(1) }
    catch CodexModelError.unavailable { throw CodexModelError.unsupportedIsolation }
    guard initialization["platformOs"] as? String == "macos",
      initialization["codexHome"] as? String == configuration.home,
      (initialization["userAgent"] as? String)?.hasPrefix("portrait_studio/0.177.1 ") == true else {
      throw CodexModelError.unsupportedIsolation
    }
    try attest()
    try send("initialized", parameters: [:])
    try send("config/read", id: 5, parameters: ["cwd": cwd, "includeLayers": false])
    try configuration.validate(reply(5), model: identity.model)
    if configuration.authStore == "keyring" {
      try send("account/read", id: 4, parameters: ["refreshToken": false])
      let account = try reply(4)
      guard let accountType = (account["account"] as? Packet)?["type"] as? String,
        accountType == "chatgpt" else { throw CodexModelError.authenticationRequired }
    }
    try send("thread/start", id: 2, parameters: ["model": identity.model, "modelProvider": "openai",
      "allowProviderModelFallback": false, "cwd": cwd, "ephemeral": true, "environments": [],
      "runtimeWorkspaceRoots": [], "approvalPolicy": "never", "sandbox": "read-only",
      "baseInstructions": base, "developerInstructions": developer, "useSearchMcp": false,
      "dynamicTools": [], "experimentalRawEvents": true])
    let started = try reply(2)
    guard started["model"] as? String == identity.model,
      started["modelProvider"] as? String == "openai",
      started["reasoningEffort"] as? String == configuredEffort.rawValue else { throw CodexModelError.unexpectedModel }
    guard started["cwd"] as? String == cwd, started["approvalPolicy"] as? String == "never",
      (started["runtimeWorkspaceRoots"] as? [String]) == [], (started["instructionSources"] as? [String]) == [],
      let sandbox = started["sandbox"] as? Packet, sandbox["type"] as? String == "readOnly",
      sandbox["networkAccess"] as? Bool == false,
      let thread = started["thread"] as? Packet, thread["ephemeral"] as? Bool == true,
      thread["path"] is NSNull, thread["gitInfo"] is NSNull, (thread["environments"] as? [Packet])?.isEmpty == true,
      let threadID = thread["id"] as? String, UUID(uuidString: threadID) != nil else {
      throw CodexModelError.unsupportedIsolation
    }
    try send("turn/start", id: 3, parameters: ["threadId": threadID, "input": input.descriptionItems,
      "model": identity.model, "effort": configuredEffort.rawValue, "environments": [], "additionalContext": [:],
      "approvalPolicy": "never", "sandboxPolicy": ["type": "readOnly", "networkAccess": false],
      "collaborationMode": ["mode": "default", "settings": ["model": identity.model,
        "reasoning_effort": configuredEffort.rawValue, "developer_instructions": developer]], "outputSchema": input.schema])
    let accepted = try reply(3, awaitingTurnFor: threadID)
    guard let turnID = (accepted["turn"] as? Packet)?["id"] as? String, UUID(uuidString: turnID) != nil else {
      throw CodexModelError.malformedResponse
    }
    var state = Turn(threadID: threadID, turnID: turnID, cwd: cwd, model: identity.model)
    while true {
      if let text = try state.accept(next()) { return try input.output(text) }
    }
  }

  private static func validateSetupNotification(_ packet: Packet, awaitingTurnFor threadID: String?,
    cwd: String, model: String) throws {
    guard packet["id"] == nil, let method = packet["method"] as? String, let parameters = packet["params"] as? Packet else {
      throw CodexModelError.disallowedActivity
    }
    switch method {
    case "remoteControl/status/changed":
      guard parameters["status"] as? String == "disabled" else { throw CodexModelError.disallowedActivity }
    case "thread/started": break
    case "thread/status/changed", "turn/started":
      guard let threadID, parameters["threadId"] as? String == threadID else { throw CodexModelError.disallowedActivity }
    case "thread/settings/updated":
      guard let threadID, parameters["threadId"] as? String == threadID else { throw CodexModelError.disallowedActivity }
      try validateThreadSettings(parameters, cwd: cwd, model: model)
    case "model/rerouted": throw CodexModelError.unexpectedModel
    case "error": throw failure(parameters)
    default: throw CodexModelError.disallowedActivity
    }
  }


  private static func validateThreadSettings(_ parameters: Packet, cwd: String, model: String) throws {
    guard let settings = parameters["threadSettings"] as? Packet else { throw CodexModelError.malformedResponse }
    guard settings["model"] as? String == model, settings["modelProvider"] as? String == "openai",
      settings["effort"] as? String == configuredEffort.rawValue else { throw CodexModelError.unexpectedModel }
    guard settings["cwd"] as? String == cwd, (settings["environments"] as? [Packet])?.isEmpty == true,
      settings["approvalPolicy"] as? String == "never", settings["activePermissionProfile"] is NSNull,
      let sandbox = settings["sandboxPolicy"] as? Packet,
      sandbox["type"] as? String == "readOnly", sandbox["networkAccess"] as? Bool == false,
      settings["multiAgentMode"] as? String == "explicitRequestOnly",
      let collaboration = settings["collaborationMode"] as? Packet, collaboration["mode"] as? String == "default",
      let plan = collaboration["settings"] as? Packet,
      plan["model"] as? String == model, plan["reasoning_effort"] as? String == configuredEffort.rawValue,
      plan["developer_instructions"] as? String == developer else { throw CodexModelError.unsupportedIsolation }
  }
  private struct Turn {
    let threadID: String
    let turnID: String
    let cwd: String
    let model: String
    private var message: String?
    private var rawAssistant: String?
    private var responseComplete = false

    init(threadID: String, turnID: String, cwd: String, model: String) {
      self.threadID = threadID
      self.turnID = turnID
      self.cwd = cwd
      self.model = model
    }

    mutating func accept(_ packet: Packet) throws -> String? {
      guard packet["id"] == nil, let method = packet["method"] as? String,
        let parameters = packet["params"] as? Packet else { throw CodexModelError.disallowedActivity }
      if method == "account/rateLimits/updated" { return nil }
      guard parameters["threadId"] as? String == threadID,
        parameters["turnId"] == nil || parameters["turnId"] as? String == turnID else {
        throw CodexModelError.disallowedActivity
      }
      switch method {
      case "turn/started", "thread/status/changed", "thread/tokenUsage/updated",
          "item/agentMessage/delta", "item/reasoning/summaryTextDelta",
          "item/reasoning/summaryPartAdded", "item/reasoning/textDelta":
        break
      case "thread/settings/updated":
        try validateThreadSettings(parameters, cwd: cwd, model: model)
      case "item/started", "item/completed":
        guard let item = parameters["item"] as? Packet,
          let type = item["type"] as? String, ["userMessage", "agentMessage", "reasoning"].contains(type) else {
          throw CodexModelError.disallowedActivity
        }
        if type == "agentMessage", method == "item/completed" {
          guard message == nil, item["phase"] as? String == "final_answer",
            item["questions"] is NSNull, item["delivery"] is NSNull, let text = item["text"] as? String else {
            throw CodexModelError.malformedResponse
          }
          message = text
        }
      case "rawResponseItem/completed":
        guard let raw = parameters["item"] as? Packet,
          let kind = raw["type"] as? String, ["message", "reasoning"].contains(kind) else {
          throw CodexModelError.disallowedActivity
        }
        if raw["role"] as? String == "assistant" {
          guard rawAssistant == nil, raw["status"] as? String == "completed", raw["phase"] as? String == "final_answer",
            let content = raw["content"] as? [Packet], content.count == 1,
            content.first?["type"] as? String == "output_text", let text = content.first?["text"] as? String else {
            throw CodexModelError.malformedResponse
          }
          rawAssistant = text
        }
      case "rawResponse/completed":
        guard !responseComplete, let responseID = parameters["responseId"] as? String, !responseID.isEmpty else {
          throw CodexModelError.disallowedActivity
        }
        responseComplete = true
      case "model/rerouted": throw CodexModelError.unexpectedModel
      case "error": throw failure(parameters)
      case "turn/completed":
        guard let turn = parameters["turn"] as? Packet, turn["id"] as? String == turnID else {
          throw CodexModelError.malformedResponse
        }
        if let error = turn["error"] as? Packet { throw failure(error) }
        guard turn["status"] as? String == "completed", responseComplete, let message, let rawAssistant,
          message.utf8.elementsEqual(rawAssistant.utf8) else { throw CodexModelError.malformedResponse }
        return message
      default: throw CodexModelError.disallowedActivity
      }
      return nil
    }
  }

  private static func failure(_ packet: Packet) -> CodexModelError {
    let parameter = (packet["error"] as? Packet) ?? packet
    if parameter["codexErrorInfo"] as? String == "unauthorized" { return .authenticationRequired }
    if let typed = parameter["codexErrorInfo"] as? Packet,
      typed.values.contains(where: { ($0 as? Packet)?["httpStatusCode"] as? Int == 401 }) {
      return .authenticationRequired
    }
    return .unavailable
  }

  /// These inputs are generated from pixels by Studio and forwarded byte-for-byte.
  /// Accept ImageIO's exact dimension-only TIFF header and reject other EXIF,
  /// source profiles, text, animation and trailing data.
  static func validatePreparedPNG(_ png: Data) throws {
    let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
    guard png.count >= 45, png.starts(with: signature) else { throw CodexModelError.invalidImage }
    let bytes = Array(png)
    func bigEndianInt(_ index: Int) -> Int {
      Int(bytes[index]) << 24 | Int(bytes[index + 1]) << 16 | Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
    }
    let width = bigEndianInt(16), height = bigEndianInt(20)
    guard (1...2048).contains(width), (1...2048).contains(height) else { throw CodexModelError.invalidImage }
    var offset = signature.count, hasData = false, ended = false
    var seen = Set<String>()
    while offset <= bytes.count - 12 {
      let length = bigEndianInt(offset)
      guard length <= bytes.count - offset - 12 else { throw CodexModelError.invalidImage }
      let kind = String(decoding: bytes[(offset + 4)..<(offset + 8)], as: UTF8.self)
      guard (offset == 8) == (kind == "IHDR"), kind == "IDAT" || seen.insert(kind).inserted else {
        throw CodexModelError.invalidImage
      }
      switch (kind, length) {
      case ("IHDR", 13), ("cHRM", 32), ("gAMA", 4), ("sRGB", 1), ("pHYs", 9),
          ("sBIT", 1...4), ("tRNS", 1...256), ("PLTE", 3...768):
        guard !hasData else { throw CodexModelError.invalidImage }
      case ("eXIf", 56):
        guard !hasData, bytes[(offset + 8)..<(offset + 64)].elementsEqual(imageIODimensions(in: bytes)) else {
          throw CodexModelError.invalidImage
        }
      case ("IDAT", _): hasData = true
      case ("IEND", 0): ended = true
      default: throw CodexModelError.invalidImage
      }
      offset += length + 12
      if ended { break }
    }
    guard hasData, ended, offset == bytes.count, let image = CGImageSourceCreateWithData(png as CFData, nil),
      CGImageSourceGetCount(image) == 1, CGImageSourceGetType(image) as String? == "public.png",
      let decoded = CGImageSourceCreateImageAtIndex(image, 0, nil), decoded.width == width, decoded.height == height else {
      throw CodexModelError.invalidImage
    }
  }

  private static func imageIODimensions(in png: [UInt8]) -> [UInt8] {
    // Big-endian TIFF with just one EXIF IFD and two LONG tags, width and height.
    var tags: [UInt8] = [77, 77, 0, 42, 0, 0, 0, 8, 0, 1, 135, 105, 0, 4, 0, 0, 0, 1,
      0, 0, 0, 26, 0, 0, 0, 0, 0, 2, 160, 2, 0, 4, 0, 0, 0, 1]
    tags.append(contentsOf: png[16..<20])
    tags.append(contentsOf: [160, 3, 0, 4, 0, 0, 0, 1])
    tags.append(contentsOf: png[20..<24])
    tags.append(contentsOf: [0, 0, 0, 0])
    return tags
  }
}
