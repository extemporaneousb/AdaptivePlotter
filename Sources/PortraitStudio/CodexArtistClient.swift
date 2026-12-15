import CryptoKit
import Darwin
import Foundation
import PortraitStudioUI
import Security

// Security/CSCommon.h publishes kSecCSNoNetworkAccess for the verification
// APIs. The SDK's Swift Security module omits its C constant.
private let codexSignatureOffline = SecCSFlags(rawValue: 1 << 29)

/// The standalone app alone can launch this fixed, signed Codex app-server.
actor CodexArtistClient: CodexModelTransport {
  nonisolated let identity: CodexModelIdentity
  private static let managedIdentity = CodexModelIdentity(model: CodexArtistProtocol.configuredModel,
    revision: "codex-cli-0.177.1-studio-stroke-1", effort: CodexArtistProtocol.configuredEffort)
  private let route: Route
  private let timeout: Duration
  private var active = false

  private enum Route: Sendable {
    case managed
    #if DEBUG
    case loopback(UInt16)
    case offlineIdentity(URL)
    #endif
  }

  init() {
    identity = Self.managedIdentity
    route = .managed
    timeout = .seconds(90)
  }

  #if DEBUG
  /// Exercise the exact native provider and RPC path through a private synthetic
  /// endpoint. The production initializer never accepts a provider override.
  init(loopbackPort: UInt16, timeout: Duration = .seconds(12)) {
    identity = .init(model: CodexArtistProtocol.configuredModel, revision: "synthetic-loopback",
      effort: CodexArtistProtocol.configuredEffort)
    route = .loopback(loopbackPort)
    self.timeout = timeout
  }

  init(offlineIdentityProbe: URL) {
    identity = Self.managedIdentity
    route = .offlineIdentity(offlineIdentityProbe)
    timeout = .seconds(6)
  }
  #endif

  static var managedIdentityDirectory: URL {
    URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
      .appendingPathComponent("Library/Application Support/PortraitStudio/CodexIdentity", isDirectory: true)
  }

  func invoke(_ request: CodexModelRequest) async throws -> CodexModelResponse {
    try Task.checkCancellation()
    guard !active else { throw CodexModelError.unavailable }
    active = true
    defer { active = false }

    let identity = identity, route = route
    let deadline = ContinuousClock.now.advanced(by: timeout)
    let cancellation = CodexCancellation()
    let work = Task.detached(priority: .userInitiated) {
      try cancellation.check(deadline: deadline)
      let prepared = try CodexArtistProtocol.Input(request)
      try Self.verifyCLI(deadline: deadline, cancellation: cancellation)
      try cancellation.check(deadline: deadline)
      return try Self.perform(prepared, identity: identity, route: route, deadline: deadline, cancellation: cancellation)
    }
    let output = try await withTaskCancellationHandler(operation: {
      try await work.value
    }, onCancel: {
      cancellation.cancel()
    })
    try Task.checkCancellation()
    return output
  }

  private static let cliBundle = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app"
  private static let cliExecutable = cliBundle + "/Contents/MacOS/codex"
  private static let sandboxExecutable = "/usr/bin/sandbox-exec"
  private static let cliSHA256 = "17a894db296fd109c52885ac5f695c66c442e1d62e64514748172bc4da879a34"

  private static func verifyCLI(deadline: ContinuousClock.Instant, cancellation: CodexCancellation) throws {
    let files = FileManager.default
    guard files.isExecutableFile(atPath: cliExecutable) else { throw CodexModelError.missingCLI }
    guard files.isExecutableFile(atPath: sandboxExecutable) else { throw CodexModelError.unsupportedIsolation }
    let bundle = URL(fileURLWithPath: cliBundle)
    let executable = URL(fileURLWithPath: cliExecutable)
    guard bundle.resolvingSymlinksInPath().path == cliBundle,
      executable.resolvingSymlinksInPath().path == cliExecutable else { throw CodexModelError.unsupportedCLI }

    var code: SecStaticCode?, requirement: SecRequirement?
    let signingRule = #"identifier "codex" and anchor apple generic and certificate leaf[subject.OU] = "2DC432GLL2""#
    let signingFlags = SecCSFlags(rawValue: kSecCSStrictValidate).union(codexSignatureOffline)
    guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess,
      SecRequirementCreateWithString(signingRule as CFString, [], &requirement) == errSecSuccess,
      let code, let requirement,
      SecStaticCodeCheckValidity(code, signingFlags, requirement) == errSecSuccess,
      let handle = try? FileHandle(forReadingFrom: executable) else { throw CodexModelError.unsupportedCLI }
    defer { try? handle.close() }
    var hash = SHA256()
    while let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty {
      try cancellation.check(deadline: deadline)
      hash.update(data: bytes)
    }
    let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
    guard digest == cliSHA256 else { throw CodexModelError.unsupportedCLI }
  }

  private static func perform(_ input: CodexArtistProtocol.Input, identity: CodexModelIdentity,
    route: Route, deadline: ContinuousClock.Instant, cancellation: CodexCancellation) throws -> CodexModelResponse {
    let files = FileManager.default
    var name = Array("/private/tmp/portrait-studio-codex.XXXXXX".utf8CString)
    guard let scratchPath = name.withUnsafeMutableBufferPointer({ buffer in
      buffer.baseAddress.flatMap { mkdtemp($0) }.map { String(cString: $0) }
    }) else { throw CodexModelError.unsupportedIsolation }
    let scratch = URL(fileURLWithPath: scratchPath, isDirectory: true)
    defer { try? files.removeItem(at: scratch) }
    let home = scratch.appendingPathComponent("home", isDirectory: true)
    let cwd = scratch.appendingPathComponent("cwd", isDirectory: true)
    let cliState = scratch.appendingPathComponent("state", isDirectory: true)
    for path in [home, cwd, cliState] {
      try files.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    let catalog = scratch.appendingPathComponent("catalog.json")
    try Data(CodexArtistProtocol.modelCatalog.utf8).write(to: catalog, options: [.withoutOverwriting])
    let providerOverride: String?, network: String?, authStore: String, codexHome: URL
    switch route {
    case .managed:
      codexHome = try dedicatedManagedIdentityHome()
      // Preserve the signed provider's managed-ChatGPT route selection.
      // Explicit OpenAI URL overrides are reserved for the credential-free fixture.
      providerOverride = nil
      network = "*:443"
      authStore = "keyring"
    #if DEBUG
    case .loopback(let port):
      guard port >= 1024 else { throw CodexModelError.unsupportedIsolation }
      codexHome = cliState
      providerOverride = "http://127.0.0.1:\(port)/v1"
      network = "localhost:\(port)"
      authStore = "ephemeral"
    case .offlineIdentity(let directory):
      guard directory.deletingLastPathComponent().path == "/private/tmp",
        directory.lastPathComponent.hasPrefix("portrait-studio-codex-identity.") else {
        throw CodexModelError.unsupportedIsolation
      }
      try verifyIdentityDirectory(directory)
      codexHome = directory
      providerOverride = nil
      network = nil
      authStore = "keyring"
    #endif
    }
    let managed = authStore == "keyring"
    let identityMetadata = managed
      ? "(subpath \"\(codexHome.path)/tmp\") (literal \"\(codexHome.path)/installation_id\")"
      : ""
    let identityReadRoot = managed ? "(literal \"\(codexHome.path)\")" : ""
    var profile = """
      (version 1)
      (allow default)
      (deny network*)
      (deny process-fork)
      (deny process-exec (require-not (literal "\(cliExecutable)")))
      (deny iokit-open)
      (deny system-socket)
      (deny file-read-data (require-all (require-any (subpath "/Users") (subpath "/private/tmp"))
          (require-not (require-any (subpath "\(scratchPath)") \(identityReadRoot) \(identityMetadata)))))
      (deny file-read-data (subpath "/Volumes") (subpath "/Network")
          (subpath "/private/var/folders") (subpath "/private/var/root")
          (subpath "/private/var/log") (subpath "/private/var/run") (subpath "/private/etc")
          (require-all (subpath "/dev") (require-not (require-any (literal "/dev/null")
              (literal "/dev/random") (literal "/dev/urandom")))))
      (deny file-write* (require-not (require-any (subpath "\(scratchPath)")
          (literal "/dev/null") \(identityMetadata))))
      """
    if let network { profile += "\n(allow network-outbound (remote tcp \"\(network)\"))" }
    let fixtureFlags = providerOverride.map { ["openai_base_url=\"\($0)\""] } ?? []
    let flags = [
      #"model_provider="openai""#,
      "model_reasoning_effort=\"\(CodexArtistProtocol.configuredEffort.rawValue)\"", "model=\"\(identity.model)\"",
      #"approval_policy="never""#, #"sandbox_mode="read-only""#,
      #"chatgpt_base_url="https://chatgpt.com/backend-api/""#,
      "cli_auth_credentials_store=\"\(authStore)\"", "model_catalog_json=\"\(catalog.path)\"",
      "sqlite_home=\"\(cliState.path)\"", "log_dir=\"\(cliState.path)\"",
      #"web_search="disabled""#, "notify=[]", "mcp_servers={}",
      "allow_login_shell=false", "check_for_update_on_startup=false",
      "include_permissions_instructions=false", "include_apps_instructions=false",
      "include_collaboration_mode_instructions=false", "include_environment_context=false",
      "include_environment_context_time=false", "skills.bundled.enabled=false",
      "tools.experimental_request_user_input.enabled=false", "tools.update_plan.enabled=false",
      "analytics.enabled=false", "feedback.enabled=false",
    ] + Self.disabledFeatures.map { "features.\($0)=false" } + fixtureFlags
    let argv = [sandboxExecutable, "-p", profile, cliExecutable]
      + flags.flatMap { ["-c", $0] } + ["app-server", "--listen", "stdio://"]
    let environment = ["HOME=\(home.path)", "CODEX_HOME=\(codexHome.path)", "TMPDIR=\(scratchPath)",
      "PATH=/usr/bin:/bin", "LANG=C", "TZ=UTC"]
    try cancellation.check(deadline: deadline)
    let child = try CodexAppServer(argv: argv, environment: environment, cwd: cwd.path)
    defer { child.stop() }
    let configuration = CodexArtistProtocol.Configuration(cwd: cwd.path, home: codexHome.path,
      catalogPath: catalog.path, authStore: authStore, providerOverride: providerOverride,
      disabledFeatures: Self.disabledFeatures)
    let bytes = try CodexArtistProtocol.exchange(input, client: child, identity: identity, configuration: configuration,
      deadline: deadline, cancellation: cancellation, attest: child.verifyRunningIdentity)
    return CodexModelResponse(bytes: bytes, identity: identity)
  }

  private static let disabledFeatures = [
    "apps", "hooks", "plugins", "multi_agent", "multi_agent_v2", "shell_tool",
    "unified_exec", "code_mode", "code_mode_only", "code_mode_host",
    "computer_use", "browser_use", "browser_use_external", "image_generation", "view_image",
    "goals", "sleep_tool", "memories", "shell_snapshot", "skill_mcp_dependency_install",
    "daemon_auto_start", "incremental_tools", "incremental_tools_legacy", "model_catalog_lookup",
    "api_key_model_discovery", "remote_plugin", "unbounded_connection_retries", "workspace_dependencies",
    "command_sessions_world_state", "plugin_hooks", "mcp_connection_sharing",
    "retain_client_tool_outputs", "enable_request_compression", "tool_suggest",
  ]

  private static func dedicatedManagedIdentityHome() throws -> URL {
    let path = managedIdentityDirectory
    let files = FileManager.default
    // The CLI's Keychain account is scoped by its home. Studio permits only the
    // isolated home used for first-party sign-in and supplies all CLI settings.
    do {
      try files.createDirectory(at: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try verifyIdentityDirectory(path)
      return path
    } catch {
      throw CodexModelError.unsupportedIsolation
    }
  }

  private static func verifyIdentityDirectory(_ path: URL) throws {
    var status = stat()
    guard lstat(path.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR,
      status.st_uid == geteuid(), status.st_mode & 0o077 == 0,
      !path.path.utf8.contains(where: { [0, 10, 13, 34, 92].contains($0) }),
      let resolved = realpath(path.path, nil) else { throw CodexModelError.unsupportedIsolation }
    defer { free(resolved) }
    guard String(cString: resolved) == path.path else { throw CodexModelError.unsupportedIsolation }
    // The signed CLI generates these two metadata paths even when account/read
    // says signed out. Keep private config and token files outside its allowlist.
    for (name, expectedType) in [("tmp", S_IFDIR), ("installation_id", S_IFREG)] {
      let entry = path.appendingPathComponent(name).path
      if lstat(entry, &status) < 0 {
        guard errno == ENOENT else { throw CodexModelError.unsupportedIsolation }
        continue
      }
      guard status.st_mode & S_IFMT == expectedType, status.st_uid == geteuid(),
        status.st_mode & 0o022 == 0, name != "installation_id" || status.st_size <= 64 else {
        throw CodexModelError.unsupportedIsolation
      }
    }
  }
}

final class CodexCancellation: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false

  func cancel() { lock.withLock { cancelled = true } }

  func check(deadline: ContinuousClock.Instant) throws {
    if lock.withLock({ cancelled }) { throw CancellationError() }
    if ContinuousClock.now >= deadline { throw CodexModelError.timedOut }
  }
}

/// A non-interactive, privately reaped child. The process group is assigned
/// before execution, while Seatbelt independently denies all child creation.
private final class CodexAppServer: CodexProtocolIO {
  private let pid: pid_t
  private let input: Int32
  private let output: Int32
  private let errors: Int32
  private var buffered = Data()
  private var receivedBytes = 0
  private var errorBytes = 0
  private var stderrClosed = false
  private static let stdoutLimit = 24 * 1024 * 1024
  private static let stderrLimit = 64 * 1024

  init(argv: [String], environment: [String], cwd: String) throws {
    var pipeFDs = [Int32](repeating: -1, count: 6)
    var spawned: pid_t = 0
    defer {
      for index in pipeFDs.indices where spawned == 0 || [0, 3, 5].contains(index) {
        if pipeFDs[index] >= 0 { _ = Darwin.close(pipeFDs[index]) }
      }
    }
    try pipeFDs.withUnsafeMutableBufferPointer { fds in
      guard let first = fds.baseAddress else { throw CodexModelError.unsupportedIsolation }
      for start in [0, 2, 4] {
        guard pipe(first + start) == 0, fcntl(fds[start], F_SETFD, FD_CLOEXEC) == 0,
          fcntl(fds[start + 1], F_SETFD, FD_CLOEXEC) == 0 else { throw CodexModelError.unsupportedIsolation }
      }
    }

    var actions: posix_spawn_file_actions_t?
    guard posix_spawn_file_actions_init(&actions) == 0 else { throw CodexModelError.unsupportedIsolation }
    defer { posix_spawn_file_actions_destroy(&actions) }
    var attributes: posix_spawnattr_t?
    guard posix_spawnattr_init(&attributes) == 0 else { throw CodexModelError.unsupportedIsolation }
    defer { posix_spawnattr_destroy(&attributes) }

    for (descriptor, target) in [(pipeFDs[0], STDIN_FILENO), (pipeFDs[3], STDOUT_FILENO), (pipeFDs[5], STDERR_FILENO)] {
      guard posix_spawn_file_actions_adddup2(&actions, descriptor, target) == 0 else {
        throw CodexModelError.unsupportedIsolation
      }
    }
    let flags = Int16(bitPattern: UInt16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP))
    guard posix_spawn_file_actions_addchdir_np(&actions, cwd) == 0,
      posix_spawnattr_setflags(&attributes, flags) == 0,
      posix_spawnattr_setpgroup(&attributes, 0) == 0,
      fcntl(pipeFDs[1], F_SETNOSIGPIPE, 1) == 0 else { throw CodexModelError.unsupportedIsolation }

    for index in [1, 2, 4] {
      guard fcntl(pipeFDs[index], F_SETFL, O_NONBLOCK) == 0 else { throw CodexModelError.unsupportedIsolation }
    }

    let status = Self.withCStrings(argv) { arguments in
      Self.withCStrings(environment) { environment in
        posix_spawn(&spawned, argv[0], &actions, &attributes, arguments, environment)
      }
    }
    guard status == 0, spawned > 0 else { throw CodexModelError.unsupportedIsolation }
    pid = spawned
    input = pipeFDs[1]
    output = pipeFDs[2]
    errors = pipeFDs[4]
  }

  private static func withCStrings<R>(_ strings: [String],
    operation: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> R) -> R {
    var encoded = strings.map { strdup($0) } + [nil]
    defer { for pointer in encoded { free(pointer) } }
    return encoded.withUnsafeMutableBufferPointer { operation($0.baseAddress!) }
  }

  func send(_ packet: [String: Any], deadline: ContinuousClock.Instant, cancellation: CodexCancellation) throws {
    var data = try JSONSerialization.data(withJSONObject: packet, options: [.withoutEscapingSlashes])
    data.append(10)
    try data.withUnsafeBytes { bytes in
      guard let start = bytes.baseAddress else { throw CodexModelError.malformedResponse }
      var offset = 0
      while offset < bytes.count {
        try cancellation.check(deadline: deadline)
        let count = Darwin.write(input, start + offset, bytes.count - offset)
        if count > 0 { offset += count; continue }
        if count < 0 && errno == EINTR { continue }
        if count < 0 && errno == EAGAIN {
          try pollReady(inputEvents: Int16(POLLOUT), deadline: deadline, cancellation: cancellation)
          continue
        }
        throw CodexModelError.unavailable
      }
    }
  }

  func receive(deadline: ContinuousClock.Instant, cancellation: CodexCancellation) throws -> Data {
    while true {
      try cancellation.check(deadline: deadline)
      if let newline = buffered.firstIndex(of: 10) {
        let line = Data(buffered[..<newline])
        buffered.removeSubrange(...newline)
        return line
      }
      try pollReady(inputEvents: 0, deadline: deadline, cancellation: cancellation)
    }
  }

  private func pollReady(inputEvents: Int16, deadline: ContinuousClock.Instant, cancellation: CodexCancellation) throws {
    try cancellation.check(deadline: deadline)
    var descriptors = [
      pollfd(fd: input, events: inputEvents, revents: 0),
      pollfd(fd: output, events: Int16(POLLIN), revents: 0),
      pollfd(fd: stderrClosed ? -1 : errors, events: Int16(POLLIN), revents: 0),
    ]
    let ready = descriptors.withUnsafeMutableBufferPointer { poll($0.baseAddress, nfds_t($0.count), 25) }
    if ready < 0 && errno != EINTR { throw CodexModelError.unavailable }
    guard ready > 0 else { return }
    let closed = Int16(POLLHUP | POLLERR | POLLNVAL)
    if descriptors[2].revents & Int16(POLLIN | POLLHUP) != 0 {
      if let data = try readAvailable(errors) {
        errorBytes += data.count
        if errorBytes > Self.stderrLimit { throw CodexModelError.outputLimit }
      } else {
        stderrClosed = true
      }
    } else if descriptors[2].revents & closed != 0 {
      stderrClosed = true
    }
    if descriptors[1].revents & Int16(POLLIN | POLLHUP) != 0 {
      // Darwin can report both readiness and HUP for the zero-byte EOF read.
      guard let data = try readAvailable(output) else { throw outputClosedError }
      receivedBytes += data.count
      guard receivedBytes <= Self.stdoutLimit else { throw CodexModelError.outputLimit }
      buffered.append(data)
    } else if descriptors[1].revents & closed != 0 {
      throw outputClosedError
    }
  }

  private var outputClosedError: CodexModelError {
    buffered.isEmpty ? .unavailable : .malformedResponse
  }

  private func readAvailable(_ descriptor: Int32) throws -> Data? {
    var bytes = Data(count: 32 * 1024)
    let count = bytes.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
    if count < 0 {
      if errno == EAGAIN || errno == EINTR { return Data() }
      throw CodexModelError.unavailable
    }
    guard count > 0 else { return nil }
    bytes.removeSubrange(count...)
    return bytes
  }

  /// Verify the executable actually held by the still-owned child PID after
  /// sandbox-exec has replaced itself and before sending any account or prompt.
  func verifyRunningIdentity() throws {
    let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
    let rule = #"cdhash H"ed754e417da91d504ff0b7436ba103b1739afce2""#
    var guest: SecCode?, requirement: SecRequirement?
    guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest,
      SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
      SecCodeCheckValidity(guest, codexSignatureOffline, requirement) == errSecSuccess else {
      throw CodexModelError.unsupportedCLI
    }
  }

  func stop() {
    _ = Darwin.close(input)
    // Reaping is owned here, so the group cannot be recycled before this signal.
    _ = kill(-pid, SIGKILL)
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
    _ = Darwin.close(output)
    _ = Darwin.close(errors)
  }
}
