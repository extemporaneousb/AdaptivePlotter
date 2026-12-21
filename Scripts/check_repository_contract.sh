#!/bin/sh
set -eu

# Guard durable capabilities and architecture. Completed migration names and
# ordinary technical vocabulary do not belong here.
forbidden_network_capability='URLSession|URLRequest|NWConnection|NWListener'
forbidden_child_capability='(\bProcess(\.init)?|\b(posix_spawnp?|fork|vfork|execve|execvp|execvP|execv|execle|execlp|execl|fexecve|popen)|\bDarwin\.system|(^|[^.[:alnum:]_])system)[[:space:]]*\('
approved_artist_client='Sources/PortraitArtists/SwiftSketchClient.swift'
approved_codex_client='Sources/PortraitStudio/CodexArtistClient.swift'
approved_codex_protocol='Sources/PortraitStudio/CodexArtistProtocol.swift'
approved_codex_transport='Sources/PortraitStudioUI/CodexArtistTransport.swift'

if rg -n --glob '*.swift' "$forbidden_network_capability" Sources; then
    echo "network capability is outside the local application contract" >&2
    exit 1
fi

if rg -n --glob '*.swift' --glob "!$approved_artist_client" --glob "!$approved_codex_client" \
    "$forbidden_child_capability" Sources; then
    echo "unapproved child-process capability is outside the local application contract" >&2
    exit 1
fi

# One reviewed artist client may invoke its configured local CPU worker and the
# fixed local RSS observer. Bind the entire implementation so new subprocess
# roles, target/argument changes or indirect invocation edits require re-review.
# This is not a directory, target, basename or generic Process exemption.
# Update this fingerprint only after deliberate client/guard review and all
# required checks. Never automatically refresh it from the current source hash.
if [ -f "$approved_artist_client" ]; then
    # Reviewed neutral SHA-256 owner rename only; subprocess seams are unchanged.
    reviewed_client_sha256='1230e2d597d3f22a0813be89de6bcb18fbb685b9bc06941c19f500c3dd7a0ab0'
    actual_client_sha256=$(shasum -a 256 "$approved_artist_client" | awk '{print $1}')
    constructor_count=$(rg -c "$forbidden_child_capability" "$approved_artist_client" || true)
    if [ "$actual_client_sha256" != "$reviewed_client_sha256" ] || [ "$constructor_count" != 2 ] ||
        ! rg -Fq 'process.executableURL = config.pythonExecutable' "$approved_artist_client" ||
        ! rg -Fq 'process.arguments = [config.workerScript.path, "--request", requestFile.path,' "$approved_artist_client" ||
        ! rg -Fq '"--manifest", config.modelManifest.path, "--output", output.path]' "$approved_artist_client" ||
        ! rg -Fq 'process.executableURL = URL(fileURLWithPath: "/bin/ps")' "$approved_artist_client" ||
        ! rg -Fq 'process.arguments = ["-o", "rss=", "-p", String(pid)]' "$approved_artist_client"; then
        echo "reviewed SwiftSketch local worker/RSS subprocess seams changed; explicit guard re-review required" >&2
        exit 1
    fi
fi

# One signed app-server launch path serves offline discovery and approved submissions.
# Bind the driver, protocol, and shared input limit to independently reviewed source.
# Do not refresh fingerprints automatically when the checks fail.
if [ -f "$approved_codex_client" ]; then
    # Standalone installer or bundled CLI. Both require verified paths,
    # OpenAI signatures, reviewed refresh behavior and live PID attestation.
    # Drawing profile 2 adds a declared guide PNG, subject to the same
    # pixel validation, per-image cap and aggregate input budget as the crop.
    reviewed_codex_sha256='44a12eb2420da904b174c11ce05675be33055f707c1f98df5294898ec7f5a228'
    reviewed_codex_protocol_sha256='798fc457eb4fa617c3ba672ac9fd3817dfdaae8a9c105154442faa5d0b0e2148'
    reviewed_codex_transport_sha256='3fe6c2512bfe89b9126718bd3991d1b46862b686e576a49a49e0aa8a920e4257'
    actual_codex_sha256=$(shasum -a 256 "$approved_codex_client" | awk '{print $1}')
    actual_codex_protocol_sha256=''
    if [ -f "$approved_codex_protocol" ]; then
        actual_codex_protocol_sha256=$(shasum -a 256 "$approved_codex_protocol" | awk '{print $1}')
    fi
    actual_codex_transport_sha256=''
    if [ -f "$approved_codex_transport" ]; then
        actual_codex_transport_sha256=$(shasum -a 256 "$approved_codex_transport" | awk '{print $1}')
    fi
    codex_constructor_count=$(rg -c "$forbidden_child_capability" "$approved_codex_client" || true)
    if [ "$actual_codex_sha256" != "$reviewed_codex_sha256" ] ||
        [ "$actual_codex_protocol_sha256" != "$reviewed_codex_protocol_sha256" ] ||
        [ "$actual_codex_transport_sha256" != "$reviewed_codex_transport_sha256" ] ||
        [ "$codex_constructor_count" != 1 ] ||
        ! rg -Fq 'case (.discovery, .listModels): catalog = nil' "$approved_codex_client" ||
        ! rg -Fq 'expectedHash != cli.codeHash' "$approved_codex_client" ||
        ! rg -Fq 'guard CodexArtistProtocol.validModelID(identity.model)' "$approved_codex_client" ||
        ! rg -Fq 'inputs.contains("text"), inputs.contains("image")' "$approved_codex_protocol" ||
        ! rg -Fq '"allowProviderModelFallback": false' "$approved_codex_protocol" ||
        ! rg -Fq 'started["reasoningEffort"] as? String == effort.rawValue' "$approved_codex_protocol" ||
        ! rg -Fq 'deadline = min(now.advanced(by: silence), hardStop)' "$approved_codex_protocol" ||
        ! rg -Fq 'try CodexModelRequest.validatePrompt(request.prompt)' "$approved_codex_protocol" ||
        ! rg -Fq 'request.includesGuide ? (1...2).contains(request.images.count) : request.images.count <= 1' "$approved_codex_protocol" ||
        ! rg -Fq 'try validatePreparedPNG(image)' "$approved_codex_protocol" ||
        ! rg -Fq 'imageBytes + image.count <= maximumTotalImageBytes' "$approved_codex_protocol" ||
        ! rg -Fq 'self.includesGuide = guidePNG != nil' "$approved_codex_transport" ||
        ! rg -Fq 'public static let maximumPromptBytes = 384 * 1024' "$approved_codex_transport" ||
        ! rg -Fq 'let argv = [sandboxExecutable, "-p", profile, cliExecutable, "app-server", "--listen", "stdio://"]' "$approved_codex_client" ||
        ! rg -Fq 'posix_spawn(&spawned, argv[0], &actions, &attributes, arguments, environment)' "$approved_codex_client" ||
        ! rg -Fq 'guard reviewedHashes.contains(codeHash)' "$approved_codex_client" ||
        ! rg -Fq 'SecStaticCodeCheckValidity(code, signingFlags, requirement)' "$approved_codex_client" ||
        ! rg -Fq 'CODEX_REFRESH_TOKEN_URL_OVERRIDE=:portrait-studio-refresh-disabled' "$approved_codex_client" ||
        ! rg -Fq 'SecCodeCheckValidity(guest, codexSignatureOffline, requirement)' "$approved_codex_client" ||
        ! rg -Fq '(deny process-fork)' "$approved_codex_client"; then
        echo "reviewed Studio Codex driver, protocol or input contract changed; explicit guard re-review required" >&2
        exit 1
    fi
fi

if find Sources -type f \( -name '*.py' -o -name '*.js' -o -name '*.ts' \) -print | grep -q .; then
    echo "non-Swift live product source found" >&2
    exit 1
fi
