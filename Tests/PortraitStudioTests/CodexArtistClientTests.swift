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
    #expect(throws: CodexModelError.inputLimit) {
      try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape", images: [Self.fixturePNG, Self.fixturePNG]))
    }
    #expect(throws: CodexModelError.inputLimit) {
      try CodexArtistProtocol.Input(.init(purpose: .correction, prompt: "Shape",
        images: [Self.fixturePNG, Self.fixturePNG], guidePNG: Self.fixturePNG))
    }
    #expect(throws: CodexModelError.invalidImage) {
      try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape", images: [Self.fixturePNG], guidePNG: Data()))
    }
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

  @Test func modelCatalogRequiresVisibleMultimodalModelsAndKnownEfforts() throws {
    let valid: CodexArtistProtocol.Packet = ["model": "safe-model.1", "hidden": false, "displayName": "Safe",
      "inputModalities": ["text", "image"], "defaultReasoningEffort": "high",
      "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "future"], ["reasoningEffort": "high"]]]
    let option = try #require(CodexArtistProtocol.modelOption(valid))
    #expect(option.id == "safe-model.1" && option.title == "Safe")
    #expect(option.efforts == [.low, .high] && option.defaultEffort == .high)
    for change: CodexArtistProtocol.Packet in [
      ["hidden": true], ["inputModalities": ["text"]], ["inputModalities": ["image"]],
      ["supportedReasoningEfforts": [["reasoningEffort": "future"]]], ["model": "bad\"\nkey=1"],
      ["model": ""], ["model": String(repeating: "a", count: 97)]
    ] {
      #expect(CodexArtistProtocol.modelOption(valid.merging(change) { _, new in new }) == nil)
    }
  }

  @Test func discoveryReadsOnlyLocalPagesAndNeverStartsATurn() throws {
    typealias Packet = CodexArtistProtocol.Packet
    let option: Packet = ["model": "alternate", "hidden": false, "inputModalities": ["text", "image"],
      "supportedReasoningEfforts": [["reasoningEffort": "medium"]]]
    let page: Packet = ["id": 6, "result": ["data": [], "nextCursor": "next"]]
    let last: Packet = ["id": 7, "result": ["data": [option], "nextCursor": NSNull()]]
    func discover(_ script: Script, store: String = "ephemeral") throws -> [DrawingModelOption] {
      let result = try CodexArtistProtocol.exchange(.listModels, client: script,
        identity: .init(model: "gpt-6.2-astra", revision: "fixture", effort: .high),
        configuration: .init(cwd: Script.cwd, home: Script.home, catalogPath: nil, authStore: store,
          providerOverride: nil, disabledFeatures: ["apps"]),
        deadline: ContinuousClock.now.advanced(by: .seconds(2)), cancellation: CodexCancellation(), attest: {})
      guard case .models(let options) = result else { throw CodexModelError.malformedResponse }
      return options
    }
    let script = Script(extra: [page, last], discovery: true)
    #expect(try discover(script).map(\.id) == ["alternate"])
    #expect(script.sent.compactMap { $0["method"] as? String } ==
      ["initialize", "initialized", "config/read", "model/list", "model/list"])
    let params = try #require(script.sent.last?["params"] as? Packet)
    #expect(params["cursor"] as? String == "next" && params["includeHidden"] as? Bool == false)
    let cycle: Packet = ["id": 7, "result": ["data": [option], "nextCursor": "next"]]
    #expect(throws: CodexModelError.malformedResponse) { try discover(Script(extra: [page, cycle], discovery: true)) }
    let signedIn = Script(extra: [page, last], accountType: "chatgpt", discovery: true)
    #expect(throws: CodexModelError.unsupportedIsolation) { try discover(signedIn, store: "file") }
    #expect(signedIn.sent.count == 3)
  }

  @Test func drawingWindowStartsAtAcceptanceAndRemainsBounded() throws {
    let start = ContinuousClock.now
    var window = CodexArtistProtocol.ResponseWindow(start: start)
    #expect(window.deadline == start.advanced(by: .seconds(900)))
    window.receivedOutput(at: start.advanced(by: .seconds(840)))
    #expect(window.deadline == start.advanced(by: .seconds(1740)))
    window.receivedOutput(at: start.advanced(by: .seconds(1700)))
    #expect(window.deadline == start.advanced(by: .seconds(1800)))

    let input = try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape"))
    let script = Script(extra: [Script.event("item/reasoning/textDelta", ["delta": "ignored"]),
      Script.event("thread/tokenUsage/updated", [:]), Script.event("item/agentMessage/delta", ["delta": "{"])])
    #expect(try run(input, script: script) == Self.stroke)
    #expect(input.progress.stage == .receiving)
    // Startup is limited to two seconds by the test. Acknowledgement and
    // the drawing response get their own deadlines.
    let times = script.receiveDeadlines
    try #require(times.count >= 9)
    #expect(times[3] > times[2] && times[5] > start.advanced(by: .seconds(899)))
    #expect(times[5] == times[6] && times[6] == times[7])
    #expect(times[8] > times[7])
  }

  @Test func timeoutReportsWhetherDrawingCouldHaveBeenSubmitted() throws {
    let input = try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape"))
    let request = CodexArtistProtocol.Operation.submit(input)
    #expect(CodexArtistProtocol.Operation.listModels.timeoutError == .discoveryTimedOut)
    #expect(request.timeoutError == .startupTimedOut)
    input.progress.update(.connecting)
    #expect(request.timeoutError == .startupTimedOut)
    input.progress.update(.submitting)
    #expect(request.timeoutError == .submissionTimedOut)
    input.progress.update(.waiting)
    #expect(request.timeoutError == .responseTimedOut)
  }

  @Test func scriptedRPCRefusesToolsReroutesAndDuplicateTerminalText() throws {
    let input = try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape", images: [Self.fixturePNG]))
    let success = Script(extra: [])
    #expect(try run(input, script: success) == Self.stroke)
    #expect(success.sent.compactMap { $0["method"] as? String } == ["initialize", "initialized", "config/read", "thread/start", "turn/start"])
    let thread = try #require(success.sent[3]["params"] as? CodexArtistProtocol.Packet)
    #expect((thread["baseInstructions"] as? String)?.contains("Preserve identity, apparent age") == true)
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

    let wrongEffort = Script(extra: [], configEffort: "medium")
    #expect(throws: CodexModelError.unsupportedIsolation) { try run(input, script: wrongEffort) }
    #expect(wrongEffort.sent.count == 3)
    let wrongThread = Script(extra: [], threadEffort: "medium")
    #expect(throws: CodexModelError.unexpectedModel) { try run(input, script: wrongThread) }
    #expect(!wrongThread.sent.contains { $0["method"] as? String == "turn/start" })
    let wrongUpdate = Script(extra: [], updateEffort: "medium")
    #expect(throws: CodexModelError.unexpectedModel) { try run(input, script: wrongUpdate) }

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

  @Test func passiveModelMetadataMustBelongToTheExpectedTurnAndModel() throws {
    let input = try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape"))
    let passive = Script(extra: [
      Script.event("model/verification", ["verifications": []]),
      Script.event("turn/moderationMetadata", ["metadata": [:]]),
      Script.event("model/safetyBuffering/updated", ["model": "gpt-6.2-astra", "showBufferingUi": true]),
    ])
    #expect(try run(input, script: passive) == Self.stroke)

    let wrongModel = Script(extra: [
      Script.event("model/safetyBuffering/updated", ["model": "other", "showBufferingUi": true]),
    ])
    #expect(throws: CodexModelError.unexpectedModel) { try run(input, script: wrongModel) }
    let wrongTurn = Script(extra: [
      Script.event("turn/moderationMetadata", ["turnId": "other", "metadata": [:]]),
    ])
    #expect(throws: CodexModelError.disallowedActivity) { try run(input, script: wrongTurn) }
  }

  @Test func existingLoginChecksAccountTypeBeforeAnyDrawingSubmission() throws {
    let input = try CodexArtistProtocol.Input(.init(purpose: .drawing, prompt: "Shape"))
    let signedIn = Script(extra: [], accountType: "chatgpt")
    #expect(try run(input, script: signedIn, authStore: "file") == Self.stroke)
    let methods = signedIn.sent.compactMap { $0["method"] as? String }
    #expect(methods == ["initialize", "initialized", "config/read", "account/read", "thread/start", "turn/start"])
    #expect((signedIn.sent[3]["params"] as? Script.Packet)?["refreshToken"] as? Bool == false)

    let apiKey = Script(extra: [], accountType: "apiKey")
    #expect(throws: CodexModelError.authenticationRequired) { try run(input, script: apiKey, authStore: "file") }
    #expect(apiKey.sent.compactMap { $0["method"] as? String } == Array(methods.prefix(4)))
  }

  #if DEBUG
  @Test func standaloneMustResolveInsideVersionedReleases() {
    let home = URL(fileURLWithPath: "/Users/studio", isDirectory: true)
    let releases = home.appendingPathComponent(".codex/packages/standalone/releases")
    let release = releases.appendingPathComponent("0.179.0-x86_64-apple-darwin/bin/codex")
    #expect(CodexArtistClient.isStandaloneRelease(release, home: home))
    for path in ["bin/codex", "x/extra/bin/codex", "x/bin/other", "x\"/bin/codex", "x/tools/codex"] {
      #expect(!CodexArtistClient.isStandaloneRelease(releases.appendingPathComponent(path), home: home))
    }
    #expect(!CodexArtistClient.isStandaloneRelease(release, home: URL(fileURLWithPath: "/Users/other")))
  }

  @Test func productionAndSyntheticRoutesKeepDistinctProvenance() {
    let managed = CodexArtistClient().identity
    let synthetic = CodexArtistClient(loopbackPort: 43123).identity
    #expect(managed.model == "gpt-6.2-sol" && synthetic.model == managed.model)
    #expect(managed.effort == .medium && synthetic.effort == managed.effort)
    #expect(managed.revision == "studio-stroke-existing-cli-2")
    #expect(synthetic.revision == "synthetic-loopback")
  }

  @Test("Exact signed app-server with a synthetic isolated provider", .enabled(if: fixturePort != nil))
  func signedCLIThroughLoopback() async throws {
    let port = try #require(Self.fixturePort)
    let mode = try #require(Self.fixtureMode)
    let client = CodexArtistClient(loopbackPort: port, timeout: mode == "timeout" ? .seconds(2) : .seconds(25))
    let assessment = mode == "assessment"
    let alternate = ProcessInfo.processInfo.environment["STUDIO_CODEX_LOOPBACK_ALTERNATE"] == "1"
    let selection = DrawingModelIdentity(model: "gpt-6.3-astra", revision: client.identity.revision, effort: .medium)
    if alternate {
      let models = try await client.availableModels()
      try #require(models.contains { $0.id == selection.model && $0.efforts.contains(.medium) })
      let unknown = DrawingModelIdentity(model: "missing", revision: client.identity.revision, effort: .medium)
      await #expect(throws: CodexModelError.unexpectedModel) {
        try await client.invoke(.init(purpose: .drawing, prompt: "STUDIO_SYNTHETIC_STROKE_ONLY", selection: unknown))
      }
    }
    let request = CodexModelRequest(purpose: assessment ? .assessment : .drawing, prompt: "STUDIO_SYNTHETIC_STROKE_ONLY",
      images: assessment ? Self.assessmentPNGs : [Self.fixturePNG], selection: alternate ? selection : nil)
    switch mode {
    case "drawing", "assessment":
      let reply = try await client.invoke(request)
      #expect(reply.identity == (alternate ? selection : client.identity))
      #expect(reply.identity.revision == "synthetic-loopback")
      #expect(reply.cliVersion?.isEmpty == false)
      #expect(reply.bytes == (assessment ? Self.judgment : Self.stroke))
    case "tool", "userTool", "codeTool":
      await #expect(throws: CodexModelError.disallowedActivity) { try await client.invoke(request) }
    case "rerouted":
      await #expect(throws: CodexModelError.unexpectedModel) { try await client.invoke(request) }
    case "malformed":
      await #expect(throws: CodexModelError.malformedResponse) { try await client.invoke(request) }
    case "timeout":
      await #expect(throws: CodexModelError.responseTimedOut) { try await client.invoke(request) }
      #expect(request.progress.stage == .waiting)
    case "cancel":
      let path = try #require(ProcessInfo.processInfo.environment["STUDIO_CODEX_SYNTHETIC_TURN_MARKER"])
      let marker = URL(fileURLWithPath: path)
      let folder = marker.deletingLastPathComponent()
      try #require(marker.lastPathComponent == "actual-turn")
      try #require(folder.lastPathComponent.hasPrefix("portrait-studio-codex-cancel-"))
      try #require(folder.deletingLastPathComponent().path == "/private/tmp")
      let task = Task { try await client.invoke(request) }
      defer { task.cancel() }
      let deadline = ContinuousClock.now.advanced(by: .seconds(30))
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

  @Test("The signed file-backed client refuses missing or indirect credentials without networking",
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
    #expect(try files.contentsOfDirectory(atPath: identity.path).isEmpty)
    let unsafeAlias = identity.appendingPathComponent("auth.json")
    try files.createSymbolicLink(at: unsafeAlias, withDestinationURL: identity.appendingPathComponent("not-credentials"))
    await #expect(throws: CodexModelError.unsupportedIsolation) {
      try await client.invoke(.init(purpose: .drawing, prompt: "STUDIO_SYNTHETIC_STROKE_ONLY"))
    }
  }
  #endif

  private func run(_ input: CodexArtistProtocol.Input, script: Script, authStore: String = "ephemeral") throws -> Data {
    let result = try CodexArtistProtocol.exchange(.submit(input), client: script,
      identity: .init(model: "gpt-6.2-astra", revision: "fixture", effort: .high),
      configuration: .init(cwd: Script.cwd, home: Script.home, catalogPath: Script.catalog, authStore: authStore,
        providerOverride: nil, disabledFeatures: ["apps"]),
      deadline: ContinuousClock.now.advanced(by: .seconds(2)),
      cancellation: CodexCancellation(), attest: {})
    guard case .response(let response) = result else { throw CodexModelError.malformedResponse }
    return response.bytes
  }

  private final class Script: CodexProtocolIO {
    typealias Packet = CodexArtistProtocol.Packet
    static let cwd = "/private/tmp/fixture/cwd"
    static let home = "/private/tmp/fixture/home"
    static let catalog = "/private/tmp/fixture/catalog.json"
    static let thread = "30286F2E-74F8-45AC-935C-383868DCDE56"
    static let turn = "61AAD416-29E9-452C-A19C-1F254AFAA817"
    static let response = #"{"stroke":"FIELD 100 100\nSTROKE 1 2 10 12\n"}"#
    static var agentText: Packet {
      event("item/completed", ["item": ["type": "agentMessage", "phase": "final_answer", "text": response,
        "questions": NSNull(), "delivery": NSNull()]])
    }

    private var queued: ArraySlice<Packet>
    private(set) var sent: [Packet] = []
    private(set) var receiveDeadlines: [ContinuousClock.Instant] = []

    init(extra: [Packet], changedConfiguration: Bool = false, changedThreadSettings: Bool = false,
      accountType: String? = nil, configEffort: String = "high", threadEffort: String = "high",
      updateEffort: String = "high", discovery: Bool = false) {
      var config: Packet = ["model": "gpt-6.2-astra", "model_provider": "openai", "model_reasoning_effort": configEffort,
        "model_catalog_json": Self.catalog, "chatgpt_base_url": "https://chatgpt.com/backend-api/",
        "openai_base_url": NSNull(), "cli_auth_credentials_store": accountType == nil ? "ephemeral" : "file", "web_search": "disabled",
        "approval_policy": "never", "sandbox_mode": "read-only",
        "agents": ["enabled": false], "analytics": ["enabled": false], "feedback": ["enabled": false], "skills": ["bundled": ["enabled": false]],
        "include_apps_instructions": false, "include_permissions_instructions": false,
        "include_collaboration_mode_instructions": false, "include_environment_context": false,
        "include_environment_context_time": false, "features": ["apps": changedConfiguration], "mcp_servers": [:]]
      if discovery { config.removeValue(forKey: "model_catalog_json") }
      let accountPackets: [Packet]
      if let accountType {
        accountPackets = [
          ["method": "account/updated", "params": ["authMode": "chatgpt", "reason": "workspaceRoutingReady"]],
          ["id": 4, "result": ["account": ["type": accountType], "requiresOpenaiAuth": true]],
        ]
      } else { accountPackets = [] }
      let startup: [Packet] = [
        ["id": 1, "result": ["codexHome": Self.home, "platformOs": "macos", "userAgent": "portrait_studio/0.178.0-alpha.5 fixture"]],
        ["id": 5, "result": ["config": config]],
      ]
      if discovery {
        queued = (startup + extra)[...]
        return
      }
      let threadAndTurn: [Packet] = [
        ["id": 2, "result": ["model": "gpt-6.2-astra", "modelProvider": "openai", "reasoningEffort": threadEffort,
          "cwd": Self.cwd, "approvalPolicy": "never", "instructionSources": [], "runtimeWorkspaceRoots": [],
          "sandbox": ["type": "readOnly", "networkAccess": false],
          "thread": ["id": Self.thread, "ephemeral": true, "path": NSNull(), "gitInfo": NSNull(), "environments": []]]],
        Self.event("thread/settings/updated", ["threadSettings": [
          "model": "gpt-6.2-astra", "modelProvider": "openai", "effort": updateEffort, "cwd": Self.cwd,
          "environments": [], "approvalPolicy": "never", "activePermissionProfile": NSNull(),
          "sandboxPolicy": ["type": "readOnly", "networkAccess": changedThreadSettings],
          "multiAgentMode": "explicitRequestOnly", "collaborationMode": ["mode": "default", "settings": [
            "model": "gpt-6.2-astra", "reasoning_effort": "high",
            "developer_instructions": "Return exactly the requested output structure for this Studio submission."]]]]),
        ["id": 3, "result": ["turn": ["id": Self.turn]]],
      ]
      let terminal: [Packet] = [
        Self.agentText,
        Self.event("rawResponseItem/completed", ["item": ["type": "message", "role": "assistant",
          "status": "completed", "phase": "final_answer", "content": [["type": "output_text", "text": Self.response]]]]),
        Self.event("rawResponse/completed", ["responseId": "response_fixture"]),
        Self.event("turn/completed", ["turn": ["id": Self.turn, "status": "completed"]]),
      ]
      var packets = startup
      packets.append(contentsOf: accountPackets)
      packets.append(contentsOf: threadAndTurn)
      packets.append(contentsOf: extra)
      packets.append(contentsOf: terminal)
      queued = packets[...]
    }

    static func event(_ method: String, _ data: Packet) -> Packet {
      ["method": method, "params": data.merging(["threadId": thread, "turnId": turn]) { value, _ in value }]
    }

    func send(_ packet: Packet, deadline: ContinuousClock.Instant, cancellation: CodexCancellation) throws {
      sent.append(packet)
    }

    func receive(deadline: ContinuousClock.Instant, cancellation: CodexCancellation) throws -> Data {
      receiveDeadlines.append(deadline)
      guard let next = queued.popFirst() else { throw CodexModelError.malformedResponse }
      return try JSONSerialization.data(withJSONObject: next)
    }
  }
}
