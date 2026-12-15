import CoreGraphics
import Foundation
import ImageIO
import PortraitStudioUI
import Testing
@testable import PortraitStudio

@Suite("Bounded Studio Codex client", .serialized)
struct CodexArtistClientTests {
  private static let fixturePort = ProcessInfo.processInfo.environment["STUDIO_CODEX_LOOPBACK_PORT"].flatMap(UInt16.init)
  private static let fixtureMode = ProcessInfo.processInfo.environment["STUDIO_CODEX_LOOPBACK_CASE"]
  private static let fixturePNG = Data(base64Encoded:
    "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEklEQVR4nGP4z8DAAMIM/4EAAB/uBfsL2WiLAAAAAElFTkSuQmCC")!
  private static let assessmentPNGs = [fixturePNG,
    Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGPgD7gERAwQCgAeXgTFYlQdkwAAAABJRU5ErkJggg==")!,
    Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGO45CgIRAwQCgAjAgSRwBAt9gAAAABJRU5ErkJggg==")!,
  ]
  private static let stroke = Data("FIELD 100 100\nSTROKE 1 2 10 12\n".utf8)
  private static let judgment = Data(#"{ "choice":"B", "reason":"Longer continuous silhouette." }"#.utf8)

  @Test func preservesPreparedRasterAndRejectsUnboundedOrUndeclaredInput() throws {
    let checked = try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape", images: [Self.fixturePNG]))
    #expect(checked.images == [Self.fixturePNG])
    let appended = Self.fixturePNG + Data([1])
    #expect(throws: CodexModelError.invalidImage) {
      try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape", images: [appended]))
    }
    var impossibleDimensions = Self.fixturePNG
    impossibleDimensions[16] = 127
    #expect(throws: CodexModelError.invalidImage) {
      try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape", images: [impossibleDimensions]))
    }
    #expect(throws: CodexModelError.inputLimit) {
      try CodexArtistProtocol.Input(.init(purpose: .assessment, prompt: "Rank", images: [Self.fixturePNG]))
    }
  }

  @Test func applicationPreflightAndCLIUseTheSameExactUTF8PromptLimit() throws {
    let maxBytes = CodexModelRequest.maximumPromptBytes
    let prompt = String(repeating: "é", count: maxBytes / 2)
    #expect(maxBytes == 393_216 && prompt.utf8.count == maxBytes)
    try CodexModelRequest.validatePrompt(prompt)
    let prepared = try CodexArtistProtocol.Input(.init(purpose: .correction, prompt: prompt))
    #expect(prepared.prompt == prompt)
    for denied in ["", prompt + "x"] {
      #expect(throws: CodexModelError.inputLimit) { try CodexModelRequest.validatePrompt(denied) }
      #expect(throws: CodexModelError.inputLimit) {
        try CodexArtistProtocol.Input(.init(purpose: .correction, prompt: denied))
      }
    }
  }

  @Test func nativePreparedGrayAndNeutralColorRastersAreAdmittedWithoutModification() throws {
    for space in [CGColorSpaceCreateDeviceGray(), CGColorSpaceCreateDeviceRGB()] {
      let alpha = space.numberOfComponents == 1 ? CGImageAlphaInfo.none : .premultipliedLast
      let context = try #require(CGContext(data: nil, width: 91, height: 47, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: alpha.rawValue))
      context.setFillColor(gray: 1, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: 91, height: 47))
      let data = NSMutableData()
      let destination = try #require(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
      let image = try #require(context.makeImage())
      CGImageDestinationAddImage(destination, image, nil)
      #expect(CGImageDestinationFinalize(destination))
      let prepared = Data(referencing: data)
      let input = try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape", images: [prepared]))
      #expect(input.images == [prepared])
      if let exif = prepared.range(of: Data("eXIf".utf8)) {
        var foreign = prepared
        foreign[exif.upperBound + 10] ^= 1
        #expect(throws: CodexModelError.invalidImage) {
          try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape", images: [foreign]))
        }
      }
    }
  }

  @Test func strictResponseDecodingKeepsExactStrokeAndAssessmentBytes() throws {
    let drawing = try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape"))
    #expect(try drawing.output(#"{ "stroke":"FIELD 100 100\nSTROKE 1 2 10 12\n" }"#) == Self.stroke)
    #expect(try drawing.output(#"{ "stroke":"" }"#) == Data())
    for malformed in [#"{"stroke":"x","stroke":"y"}"#, #"{"stroke":"x","other":1}"#, #"{"stroke":1}"#, "FIELD 2 2"] {
      #expect(throws: CodexModelError.malformedResponse) { try drawing.output(malformed) }
    }
    let judge = try CodexArtistProtocol.Input(.init(purpose: .assessment, prompt: "Rank",
      images: [Self.fixturePNG, Self.fixturePNG]))
    #expect(try judge.output(String(decoding: Self.judgment, as: UTF8.self)) == Self.judgment)
    #expect(throws: CodexModelError.malformedResponse) { try judge.output(#"{"choice":"agent","reason":"x"}"#) }
    #expect(throws: CodexModelError.malformedResponse) { try judge.output(#"{"choice":"abstain","reason":"  "}"#) }
    #expect(throws: CodexModelError.malformedResponse) { try judge.output(#"{"choice":"B","choice":"A","reason":"x"}"#) }
    let excess = " " + String(repeating: " ", count: CodexAssessmentResponse.maximumBytes) +
      String(decoding: Self.judgment, as: UTF8.self)
    #expect(throws: CodexModelError.outputLimit) { try judge.output(excess) }
  }

  @Test func scriptedRPCRefusesToolsReroutesAndDuplicateTerminalText() throws {
    let input = try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape", images: [Self.fixturePNG]))
    let success = Script(extra: [])
    #expect(try run(input, script: success) == Self.stroke)
    #expect(success.sent.compactMap { $0["method"] as? String } == ["initialize", "initialized", "config/read", "thread/start", "turn/start"])
    let thread = try #require(success.sent[3]["params"] as? CodexArtistProtocol.Packet)
    #expect(thread["allowProviderModelFallback"] as? Bool == false)
    #expect((thread["environments"] as? [String]) == [])
    #expect((thread["dynamicTools"] as? [String]) == [])
    let turn = try #require(success.sent[4]["params"] as? CodexArtistProtocol.Packet)
    #expect((turn["environments"] as? [String]) == [])
    #expect(turn["model"] as? String == "gpt-6.2-astra" && turn["effort"] as? String == "high")
    let inputs = try #require(turn["input"] as? [CodexArtistProtocol.Packet])
    #expect(inputs[1]["url"] as? String == "data:image/png;base64," + Self.fixturePNG.base64EncodedString())

    let drift = Script(extra: [], changedConfiguration: true)
    #expect(throws: CodexModelError.unsupportedIsolation) { try run(input, script: drift) }
    #expect(drift.sent.compactMap { $0["method"] as? String } == ["initialize", "initialized", "config/read"])

    let settingsDrift = Script(extra: [], changedThreadSettings: true)
    #expect(throws: CodexModelError.unsupportedIsolation) { try run(input, script: settingsDrift) }

    let tool = Script(extra: [Script.event("rawResponseItem/completed",
      ["item": ["type": "function_call", "name": "exec_command"]])])
    #expect(throws: CodexModelError.disallowedActivity) { try run(input, script: tool) }
    let callback = Script(extra: [["id": 81, "method": "item/tool/requestUserInput", "params": [:]]])
    #expect(throws: CodexModelError.disallowedActivity) { try run(input, script: callback) }
    let replacement = Script(extra: [Script.event("model/rerouted", ["toModel": "different"])])
    #expect(throws: CodexModelError.unexpectedModel) { try run(input, script: replacement) }
    let duplicate = Script(extra: [Script.agentText])
    #expect(throws: CodexModelError.malformedResponse) { try run(input, script: duplicate) }
    let http401 = Script(extra: [Script.event("error", ["error": [
      "codexErrorInfo": ["httpConnectionFailed": ["httpStatusCode": 401]]]])])
    #expect(throws: CodexModelError.authenticationRequired) { try run(input, script: http401) }
  }

  #if DEBUG
  @Test func productionAndSyntheticRoutesKeepDistinctProvenance() {
    let managed = CodexArtistClient().identity
    let synthetic = CodexArtistClient(loopbackPort: 43123).identity
    #expect(managed.model == "gpt-6.2-astra" && synthetic.model == managed.model)
    #expect(managed.effort == .high && synthetic.effort == managed.effort)
    #expect(managed.revision == "codex-cli-0.177.1-studio-stroke-1")
    #expect(synthetic.revision == "synthetic-loopback")
  }

  @Test("Exact signed app-server with a synthetic isolated provider", .enabled(if: fixturePort != nil))
  func signedCLIThroughLoopback() async throws {
    let port = try #require(Self.fixturePort)
    let mode = try #require(Self.fixtureMode)
    let client = CodexArtistClient(loopbackPort: port, timeout: mode == "timeout" ? .seconds(4) : .seconds(12))
    let assessment = mode == "assessment"
    let request = CodexModelRequest(purpose: assessment ? .assessment : .drawing, prompt: "STUDIO_SYNTHETIC_STROKE_ONLY",
      images: assessment ? Self.assessmentPNGs : [Self.fixturePNG])
    switch mode {
    case "drawing", "assessment":
      let reply = try await client.invoke(request)
      #expect(reply.identity == client.identity)
      #expect(reply.identity.model == "gpt-6.2-astra" && reply.identity.effort == .high)
      #expect(reply.identity.revision == "synthetic-loopback")
      #expect(reply.bytes == (assessment ? Self.judgment : Self.stroke))
    case "tool", "userTool", "codeTool":
      await #expect(throws: CodexModelError.disallowedActivity) { try await client.invoke(request) }
    case "rerouted":
      await #expect(throws: CodexModelError.unexpectedModel) { try await client.invoke(request) }
    case "malformed":
      await #expect(throws: CodexModelError.malformedResponse) { try await client.invoke(request) }
    case "timeout":
      await #expect(throws: CodexModelError.timedOut) { try await client.invoke(request) }
    case "cancel":
      let path = try #require(ProcessInfo.processInfo.environment["STUDIO_CODEX_SYNTHETIC_TURN_MARKER"])
      let marker = URL(fileURLWithPath: path)
      let folder = marker.deletingLastPathComponent()
      try #require(marker.lastPathComponent == "actual-turn")
      try #require(folder.lastPathComponent.hasPrefix("portrait-studio-codex-cancel-"))
      try #require(folder.deletingLastPathComponent().path == "/private/tmp")
      let task = Task { try await client.invoke(request) }
      defer { task.cancel() }
      let deadline = ContinuousClock.now.advanced(by: .seconds(10))
      while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(15))
      }
      try #require(FileManager.default.fileExists(atPath: marker.path))
      task.cancel()
      await #expect(throws: CancellationError.self) { try await task.value }
    default:
      Issue.record("Unsupported synthetic fixture control")
    }
  }

  @Test("New dedicated identity refuses without network or account material",
    .enabled(if: ProcessInfo.processInfo.environment["STUDIO_CODEX_OFFLINE_IDENTITY"] == "1"))
  func signedCLIMissingManagedIdentity() async throws {
    let identity = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("portrait-studio-codex-identity.\(UUID().uuidString)", isDirectory: true)
    let files = FileManager.default
    try files.createDirectory(at: identity, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: identity) }
    let client = CodexArtistClient(offlineIdentityProbe: identity)
    await #expect(throws: CodexModelError.authenticationRequired) {
      try await client.invoke(.init(purpose: .drawing, prompt: "STUDIO_SYNTHETIC_STROKE_ONLY"))
    }
    #expect(Set(try files.contentsOfDirectory(atPath: identity.path)) == ["installation_id", "tmp"])
    let unsafeAlias = identity.appendingPathComponent("installation_id")
    try files.removeItem(at: unsafeAlias)
    try files.createSymbolicLink(at: unsafeAlias, withDestinationURL: identity.appendingPathComponent("tmp"))
    await #expect(throws: CodexModelError.unsupportedIsolation) {
      try await client.invoke(.init(purpose: .drawing, prompt: "STUDIO_SYNTHETIC_STROKE_ONLY"))
    }
  }
  #endif

  private func run(_ input: CodexArtistProtocol.Input, script: Script) throws -> Data {
    try CodexArtistProtocol.exchange(input, client: script,
      identity: .init(model: "gpt-6.2-astra", revision: "fixture"),
      configuration: .init(cwd: Script.cwd, home: Script.home, catalogPath: Script.catalog, authStore: "ephemeral",
        providerOverride: nil, disabledFeatures: ["apps"]),
      deadline: ContinuousClock.now.advanced(by: .seconds(2)),
      cancellation: CodexCancellation(), attest: {})
  }

  private final class Script: CodexProtocolIO {
    typealias Packet = CodexArtistProtocol.Packet
    static let cwd = "/private/tmp/fixture/cwd"
    static let home = "/private/tmp/fixture/home"
    static let catalog = "/private/tmp/fixture/catalog.json"
    static let thread = "30286F2E-74F8-45AC-935C-383868DCDE56"
    static let turn = "61AAD416-29E9-452C-A19C-1F254AFAA817"
    static let response = #"{"stroke":"FIELD 100 100\nSTROKE 1 2 10 12\n"}"#
    static let agentText = event("item/completed",
      ["item": ["type": "agentMessage", "phase": "final_answer", "text": response,
        "questions": NSNull(), "delivery": NSNull()]])

    private var queued: ArraySlice<Packet>
    private(set) var sent: [Packet] = []

    init(extra: [Packet], changedConfiguration: Bool = false, changedThreadSettings: Bool = false) {
      let config: Packet = ["model": "gpt-6.2-astra", "model_provider": "openai", "model_reasoning_effort": "high",
        "model_catalog_json": Self.catalog, "chatgpt_base_url": "https://chatgpt.com/backend-api/",
        "openai_base_url": NSNull(), "cli_auth_credentials_store": "ephemeral", "web_search": "disabled",
        "approval_policy": "never", "sandbox_mode": "read-only",
        "analytics": ["enabled": false], "feedback": ["enabled": false], "skills": ["bundled": ["enabled": false]],
        "include_apps_instructions": false, "include_permissions_instructions": false,
        "include_collaboration_mode_instructions": false, "include_environment_context": false,
        "include_environment_context_time": false, "features": ["apps": changedConfiguration], "mcp_servers": [:]]
      queued = ([
        ["id": 1, "result": ["codexHome": Self.home, "platformOs": "macos", "userAgent": "portrait_studio/0.177.1 fixture"]],
        ["id": 5, "result": ["config": config]],
        ["id": 2, "result": ["model": "gpt-6.2-astra", "modelProvider": "openai", "reasoningEffort": "high",
          "cwd": Self.cwd, "approvalPolicy": "never", "instructionSources": [], "runtimeWorkspaceRoots": [],
          "sandbox": ["type": "readOnly", "networkAccess": false],
          "thread": ["id": Self.thread, "ephemeral": true, "path": NSNull(), "gitInfo": NSNull(), "environments": []]]],
        Self.event("thread/settings/updated", ["threadSettings": [
          "model": "gpt-6.2-astra", "modelProvider": "openai", "effort": "high", "cwd": Self.cwd,
          "environments": [], "approvalPolicy": "never", "activePermissionProfile": NSNull(),
          "sandboxPolicy": ["type": "readOnly", "networkAccess": changedThreadSettings],
          "multiAgentMode": "explicitRequestOnly", "collaborationMode": ["mode": "default", "settings": [
            "model": "gpt-6.2-astra", "reasoning_effort": "high",
            "developer_instructions": "Return exactly the requested output structure for this Studio submission."]]]]),
        ["id": 3, "result": ["turn": ["id": Self.turn]]],
      ] + extra + [
        Self.agentText,
        Self.event("rawResponseItem/completed", ["item": ["type": "message", "role": "assistant",
          "status": "completed", "phase": "final_answer", "content": [["type": "output_text", "text": Self.response]]]]),
        Self.event("rawResponse/completed", ["responseId": "response_fixture"]),
        Self.event("turn/completed", ["turn": ["id": Self.turn, "status": "completed"]]),
      ])[...]
    }

    static func event(_ method: String, _ data: Packet) -> Packet {
      ["method": method, "params": data.merging(["threadId": thread, "turnId": turn]) { value, _ in value }]
    }

    func send(_ packet: Packet, deadline: ContinuousClock.Instant, cancellation: CodexCancellation) throws {
      sent.append(packet)
    }

    func receive(deadline: ContinuousClock.Instant, cancellation: CodexCancellation) throws -> Data {
      guard let next = queued.popFirst() else { throw CodexModelError.malformedResponse }
      return try JSONSerialization.data(withJSONObject: next)
    }
  }
}
