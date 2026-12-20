import Darwin
import Foundation
import PortraitStudioUI
import Security

// Security/CSCommon.h publishes kSecCSNoNetworkAccess for the verification
// APIs. The SDK's Swift Security module omits its C constant.
private let codexSignatureOffline = SecCSFlags(rawValue: 1 << 29)

/// The standalone app alone can launch this fixed, signed Codex app-server.
actor CodexArtistClient: DrawingModelProvider, DrawingModelCatalog {
  nonisolated var catalog: (any DrawingModelCatalog)? { self }
  nonisolated let providerName = "Codex"
  private var discovered: (hash: String, models: [DrawingModelOption])?
  nonisolated let identity: CodexModelIdentity
  private static let managedIdentity = CodexModelIdentity(model: CodexArtistProtocol.defaultModel,
    revision: "studio-stroke-existing-cli-1", effort: CodexArtistProtocol.defaultEffort)
  private let route: Route
  private let responseTimeout: Duration
  private let report: @Sendable (String) -> Void
  private var active = false

  private enum Route: Sendable {
    case managed
    case discovery
    #if DEBUG
    case loopback(UInt16)
    case offlineIdentity(URL)
    #endif
  }

  init(report: @escaping @Sendable (String) -> Void = { _ in }) {
    self.report = report
    identity = Self.managedIdentity
    route = .managed
    responseTimeout = CodexArtistProtocol.ResponseWindow.silenceLimit
  }

  #if DEBUG
  /// Exercise the exact native provider and RPC path through a private synthetic
  /// endpoint. The production initializer never accepts a provider override.
  init(loopbackPort: UInt16, timeout: Duration = .seconds(25)) {
    report = { _ in }
    identity = .init(model: CodexArtistProtocol.defaultModel, revision: "synthetic-loopback",
      effort: CodexArtistProtocol.defaultEffort)
    route = .loopback(loopbackPort)
    responseTimeout = timeout
  }

  init(offlineIdentityProbe: URL) {
    report = { _ in }
    identity = Self.managedIdentity
    route = .offlineIdentity(offlineIdentityProbe)
    responseTimeout = .seconds(25)
  }
  #endif

  /// Local, credential-free discovery. The drawing process never loads
  /// provider instructions or tools from the general Codex catalog.
  func availableModels() async throws -> [DrawingModelOption] {
    try Task.checkCancellation()
    if let discovered { return discovered.models }
    let (result, hash) = try await run(.listModels, identity: identity, route: .discovery, setupTimeout: .seconds(60))
    guard case .models(let models) = result else { throw CodexModelError.noModels }
    discovered = (hash, models)
    return models
  }

  func invoke(_ request: CodexModelRequest) async throws -> CodexModelResponse {
    try Task.checkCancellation()
    let prepared = try CodexArtistProtocol.Input(request)
    let choice = request.selection ?? identity
    if let selection = request.selection {
      guard selection.revision == identity.revision, let effort = selection.effort,
        discovered?.models.contains(where: { $0.id == selection.model && $0.efforts.contains(effort) }) == true
      else { throw CodexModelError.unexpectedModel }
    }
    let (result, _) = try await run(.submit(prepared), identity: choice, route: route, setupTimeout: .seconds(90),
      expectedHash: discovered?.hash)
    guard case .response(let response) = result else { throw CodexModelError.malformedResponse }
    return response
  }

  private func run(_ operation: CodexArtistProtocol.Operation, identity: CodexModelIdentity,
    route: Route, setupTimeout: Duration, expectedHash: String? = nil) async throws -> (CodexArtistProtocol.Result, String) {
    guard !active else { throw CodexModelError.unavailable }
    active = true
    defer { active = false }
    let report = report
    let deadline = ContinuousClock.now.advanced(by: setupTimeout)
    let responseTimeout = responseTimeout
    let cancellation = CodexCancellation()
    let work = Task.detached(priority: .userInitiated) {
      try cancellation.check(deadline: deadline)
      let cli = try Self.verifyCLI()
      if let expectedHash, expectedHash != cli.codeHash { throw CodexModelError.unsupportedCLI }
      try cancellation.check(deadline: deadline)
      let result = try Self.perform(operation, identity: identity, route: route, cli: cli, deadline: deadline,
        responseTimeout: responseTimeout, cancellation: cancellation, report: report)
      return (result, cli.codeHash)
    }
    let output = try await withTaskCancellationHandler(operation: {
      do {
        return try await work.value
      } catch is CodexDeadlineExceeded {
        try Task.checkCancellation()
        throw operation.timeoutError
      }
    }, onCancel: {
      cancellation.cancel()
    })
    try Task.checkCancellation()
    return output
  }

  private static let cliBundle = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app"
  private static let sandboxExecutable = "/usr/bin/sandbox-exec"
  // RPC does not attest the refresh override. Admit only builds checked
  // with an isolated login and a synthetic refresh endpoint.
  private static let reviewedHashes: Set<String> = [
    "0174feea2ddc03a90ed6e630d05eeb87d32488dd", // bundled 0.178.0-alpha.5
    "5a988163853727249ae99b2b92c02c531faa01bc", // bundled 0.179.0-alpha.5.1 (Intel)
    "8fad059540d81afb03e66d8117f9da8e9c4eba52", // standalone 0.179.0 (Intel)
  ]
  struct Installation: Sendable {
    let executable: String
    let codeHash: String
  }
  private static let signingRule = #"identifier "codex" and anchor apple generic and certificate leaf[subject.OU] = "2DC432GLL2""#

  /// Finder does not use the shell's PATH. Resolve the installer link
  /// once and use only its checked, versioned target for launch and Seatbelt.
  static func verifyCLI() throws -> Installation {
    let files = FileManager.default
    guard files.isExecutableFile(atPath: sandboxExecutable) else { throw CodexModelError.unsupportedIsolation }
    let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    let standalone = home.appendingPathComponent(".local/bin/codex")
    let bundle = URL(fileURLWithPath: cliBundle)
    let bundled = bundle.appendingPathComponent("Contents/MacOS/codex")
    var found = false
    if files.isExecutableFile(atPath: standalone.path) {
      found = true
      let target = standalone.resolvingSymlinksInPath()
      if isStandaloneRelease(target, home: home),
        let verified = try? verify(target, signedAt: target, root: "/Users") { return verified }
    }
    if files.isExecutableFile(atPath: bundled.path) {
      found = true
      if bundled.resolvingSymlinksInPath().path == bundled.path,
        let verified = try? verify(bundled, signedAt: bundle, root: "/Applications") { return verified }
    }
    throw found ? CodexModelError.unsupportedCLI : CodexModelError.missingCLI
  }

  static func isStandaloneRelease(_ target: URL, home: URL) -> Bool {
    let bin = target.deletingLastPathComponent()
    let releases = bin.deletingLastPathComponent().deletingLastPathComponent()
    return home.deletingLastPathComponent().path == "/Users"
      && releases.path == home.appendingPathComponent(".codex/packages/standalone/releases").path
      && bin.lastPathComponent == "bin" && target.lastPathComponent == "codex"
      && !target.path.utf8.contains(where: { [0, 10, 13, 34, 92].contains($0) })
  }

  private static func verify(_ executable: URL, signedAt bundle: URL, root: String) throws -> Installation {
    try verifyInstallPath(executable, root: root)
    var code: SecStaticCode?, requirement: SecRequirement?, information: CFDictionary?
    let signingFlags = SecCSFlags(rawValue: kSecCSStrictValidate).union(codexSignatureOffline)
    guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess,
      SecRequirementCreateWithString(signingRule as CFString, [], &requirement) == errSecSuccess,
      let code, let requirement,
      SecStaticCodeCheckValidity(code, signingFlags, requirement) == errSecSuccess,
      SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
      let hash = (information as? [String: Any])?[kSecCodeInfoUnique as String] as? Data,
      hash.count == 20 else { throw CodexModelError.unsupportedCLI }
    let codeHash = hash.map { String(format: "%02x", $0) }.joined()
    guard reviewedHashes.contains(codeHash) else { throw CodexModelError.unsupportedCLI }
    return Installation(executable: executable.path, codeHash: codeHash)
  }

  /// The launch path is trusted to the running user, root and macOS admins.
  /// The child attests its active code separately before artwork is sent.
  private static func verifyInstallPath(_ executable: URL, root: String) throws {
    var entry = executable
    while entry.path.hasPrefix(root + "/") {
      var status = stat()
      let expectedType = entry == executable ? S_IFREG : S_IFDIR
      guard lstat(entry.path, &status) == 0, status.st_mode & S_IFMT == expectedType,
        status.st_uid == 0 || status.st_uid == geteuid(),
        status.st_mode & 0o022 == 0 else { throw CodexModelError.unsupportedCLI }
      entry.deleteLastPathComponent()
    }
    var directory = stat()
    guard entry.path == root, lstat(entry.path, &directory) == 0,
      directory.st_mode & S_IFMT == S_IFDIR, directory.st_uid == 0,
      directory.st_mode & 0o002 == 0,
      directory.st_mode & 0o020 == 0 || directory.st_gid == 80 else {
      throw CodexModelError.unsupportedCLI
    }
  }

  private static func perform(_ operation: CodexArtistProtocol.Operation, identity: CodexModelIdentity,
    route: Route, cli: Installation, deadline: ContinuousClock.Instant, responseTimeout: Duration,
    cancellation: CodexCancellation, report: (String) -> Void) throws -> CodexArtistProtocol.Result {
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
    let isolatedCodexHome = scratch.appendingPathComponent("codex", isDirectory: true)
    for path in [home, cwd, cliState, isolatedCodexHome] {
      try files.createDirectory(at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    guard CodexArtistProtocol.validModelID(identity.model), let effort = identity.effort else {
      throw CodexModelError.unexpectedModel
    }
    let catalog: URL?
    switch (route, operation) {
    case (.discovery, .listModels): catalog = nil
    case (.discovery, _), (_, .listModels): throw CodexModelError.unsupportedIsolation
    case (_, .submit):
      let file = scratch.appendingPathComponent("catalog.json")
      try Data(CodexArtistProtocol.modelCatalog(identity).utf8).write(to: file, options: [.withoutOverwriting])
      catalog = file
    }
    let providerOverride: String?, network: String?, authStore: String
    let codexHome = isolatedCodexHome
    let credential: URL?
    switch route {
    case .discovery:
      credential = nil
      providerOverride = nil
      network = nil
      authStore = "ephemeral"
    case .managed:
      let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
      guard home.path.hasPrefix("/Users/") else { throw CodexModelError.unsupportedIsolation }
      try verifyCredentialDirectory(home)
      let loginDirectory = home.appendingPathComponent(".codex", isDirectory: true)
      guard let existing = try existingCredentialFile(in: loginDirectory) else {
        throw CodexModelError.authenticationRequired
      }
      credential = existing
      // Preserve the signed provider's managed-ChatGPT route selection.
      // Explicit OpenAI URL overrides are reserved for the credential-free fixture.
      providerOverride = nil
      network = "*:443"
      authStore = "file"
    #if DEBUG
    case .loopback(let port):
      guard port >= 1024 else { throw CodexModelError.unsupportedIsolation }
      credential = nil
      providerOverride = "http://127.0.0.1:\(port)/v1"
      network = "localhost:\(port)"
      authStore = "ephemeral"
    case .offlineIdentity(let directory):
      guard directory.deletingLastPathComponent().path == "/private/tmp",
        directory.lastPathComponent.hasPrefix("portrait-studio-codex-identity.") else {
        throw CodexModelError.unsupportedIsolation
      }
      credential = try existingCredentialFile(in: directory)
      providerOverride = nil
      network = nil
      authStore = "file"
    #endif
    }
    if let credential {
      // Only the signed child follows this reference. Deny modifying the link,
      // the source or the parent location it would use to stage a write.
      try files.createSymbolicLink(at: codexHome.appendingPathComponent("auth.json"),
        withDestinationURL: credential)
    }
    let credentialRead = credential.map { "(literal \"\($0.path)\")" } ?? ""
    let writableCodexMetadata = """
      (subpath "\(codexHome.path)/tmp") (literal "\(codexHome.path)/installation_id")
      """
    let cliExecutable = cli.executable
    var profile = """
      (version 1)
      (allow default)
      (deny network*)
      (deny process-fork)
      (deny process-exec (require-not (literal "\(cliExecutable)")))
      (deny iokit-open)
      (deny system-socket)
      (deny file-read-data (require-all (require-any (subpath "/Users") (subpath "/private/tmp"))
          (require-not (require-any (subpath "\(scratchPath)") (literal "\(cliExecutable)") \(credentialRead)))))
      (deny file-read-data (subpath "/Volumes") (subpath "/Network")
          (subpath "/private/var/folders") (subpath "/private/var/root")
          (subpath "/private/var/log") (subpath "/private/var/run") (subpath "/private/etc")
          (require-all (subpath "/dev") (require-not (require-any (literal "/dev/null")
              (literal "/dev/random") (literal "/dev/urandom")))))
      (deny file-write* (require-not (require-any (subpath "\(cliState.path)")
          (literal "/dev/null") \(writableCodexMetadata) (subpath "\(scratchPath)/runtime"))))
      (deny file-write* (literal "\(codexHome.path)/auth.json") \(credentialRead))
      """
    if let network { profile += "\n(allow network-outbound (remote tcp \"\(network)\"))" }
    if case .managed = route {
      // ChatGPT account routing needs the system resolver, even before a turn.
      profile += "\n" + #"(allow network-outbound (literal "/private/var/run/mDNSResponder"))"#
      profile += "\n" + #"(deny network-outbound (remote tcp "localhost:443"))"#
    }
    let providerConfig = providerOverride.map { #"openai_base_url="\#($0)""# } ?? ""
    let catalogConfig = catalog.map { #"model_catalog_json="\#($0.path)""# } ?? ""
    let featureConfig = Self.disabledFeatures.map { "\($0)=false" }.joined(separator: "\n")
    let settings = """
      model_provider="openai"
      model="\(identity.model)"
      model_reasoning_effort="\(effort.rawValue)"
      approval_policy="never"
      sandbox_mode="read-only"
      chatgpt_base_url="https://chatgpt.com/backend-api/"
      \(providerConfig)
      cli_auth_credentials_store="\(authStore)"
      \(catalogConfig)
      sqlite_home="\(cliState.path)"
      log_dir="\(cliState.path)"
      web_search="disabled"
      notify=[]
      mcp_servers={}
      allow_login_shell=false
      check_for_update_on_startup=false
      include_permissions_instructions=false
      include_apps_instructions=false
      include_collaboration_mode_instructions=false
      include_environment_context=false
      include_environment_context_time=false
      [tools]
      experimental_request_user_input.enabled=false
      update_plan.enabled=false
      [skills.bundled]
      enabled=false
      [analytics]
      enabled=false
      [feedback]
      enabled=false
      [agents]
      enabled=false
      [features]
      \(featureConfig)
      """
    try Data(settings.utf8).write(to: codexHome.appendingPathComponent("config.toml"), options: .withoutOverwriting)
    let argv = [sandboxExecutable, "-p", profile, cliExecutable, "app-server", "--listen", "stdio://"]
    let runtimeScratch = scratch.appendingPathComponent("runtime", isDirectory: true)
    try files.createDirectory(at: runtimeScratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    // The existing login is borrowed read-only. An invalid URL prevents the
    // native client from rotating its token when it cannot save the replacement.
    let noRefresh = ["CODEX_REFRESH_TOKEN_URL_OVERRIDE=:portrait-studio-refresh-disabled"]
    let environment = ["HOME=\(home.path)", "CODEX_HOME=\(codexHome.path)", "TMPDIR=\(runtimeScratch.path)",
      "PATH=/usr/bin:/bin", "LANG=C", "TZ=UTC"] + noRefresh
    try cancellation.check(deadline: deadline)
    let child = try CodexAppServer(argv: argv, environment: environment, cwd: cwd.path)
    defer { child.stop() }
    let configuration = CodexArtistProtocol.Configuration(cwd: cwd.path, home: codexHome.path,
      catalogPath: catalog?.path, authStore: authStore, providerOverride: providerOverride,
      disabledFeatures: Self.disabledFeatures)
    return try CodexArtistProtocol.exchange(operation, client: child, identity: identity, configuration: configuration,
      deadline: deadline, responseTimeout: responseTimeout, cancellation: cancellation,
      attest: { try child.verifyRunningIdentity(codeHash: cli.codeHash) }, report: report)
  }

  private static let disabledFeatures = [
    "apps", "hooks", "plugins", "multi_agent_v2", "shell_tool",
    "unified_exec", "code_mode", "code_mode_only", "code_mode_host",
    "computer_use", "browser_use", "browser_use_external", "image_generation", "view_image",
    "goals", "sleep_tool", "memories", "shell_snapshot", "skill_mcp_dependency_install",
    "daemon_auto_start", "incremental_tools", "incremental_tools_legacy", "model_catalog_lookup",
    "api_key_model_discovery", "remote_plugin", "unbounded_connection_retries", "workspace_dependencies",
    "command_sessions_world_state", "plugin_hooks", "mcp_connection_sharing",
    "retain_client_tool_outputs", "enable_request_compression", "tool_suggest",
    "auth_elicitation", "browser_use_full_cdp_access", "browser_annotation_api",
    "system_proxy_fallback", "incremental_exec_tools", "agent_message_board", "agent_message_board_mcp",
    "secret_auth_storage", "chatgpt_account_switching", "daemon_updates", "model_catalog_in_context",
    "reasoning_effort_override", "content_item_kinds",
  ]

  private static func verifyCredentialDirectory(_ directory: URL) throws {
    var status = stat()
    guard lstat(directory.path, &status) == 0 else {
      if errno == ENOENT { throw CodexModelError.authenticationRequired }
      throw CodexModelError.unsupportedIsolation
    }
    guard status.st_mode & S_IFMT == S_IFDIR, status.st_uid == geteuid(),
      status.st_mode & 0o022 == 0, let resolved = realpath(directory.path, nil) else {
      throw CodexModelError.unsupportedIsolation
    }
    defer { free(resolved) }
    guard String(cString: resolved) == directory.path else { throw CodexModelError.unsupportedIsolation }
  }

  private static func existingCredentialFile(in directory: URL) throws -> URL? {
    try verifyCredentialDirectory(directory)
    let credential = directory.appendingPathComponent("auth.json")
    var status = stat()
    guard lstat(credential.path, &status) == 0 else {
      if errno == ENOENT { return nil }
      throw CodexModelError.unsupportedIsolation
    }
    guard status.st_mode & S_IFMT == S_IFREG, status.st_uid == geteuid(),
      status.st_mode & 0o077 == 0, status.st_nlink == 1,
      !credential.path.utf8.contains(where: { [0, 10, 13, 34, 92].contains($0) }) else {
      throw CodexModelError.unsupportedIsolation
    }
    return credential
  }
}

private struct CodexDeadlineExceeded: Error {}

final class CodexCancellation: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false

  func cancel() { lock.withLock { cancelled = true } }

  func check(deadline: ContinuousClock.Instant) throws {
    if lock.withLock({ cancelled }) { throw CancellationError() }
    if ContinuousClock.now >= deadline { throw CodexDeadlineExceeded() }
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
  func verifyRunningIdentity(codeHash: String) throws {
    let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
    let rule = "cdhash H\"\(codeHash)\""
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
