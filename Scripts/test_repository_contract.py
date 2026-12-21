#!/usr/bin/env python3
"""Disposable repository-contract cases; no Swift compilation or worker execution."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent.parent
GUARD = ROOT / "Scripts/check_repository_contract.sh"
CLIENT = Path("Sources/PortraitArtists/SwiftSketchClient.swift")
REVIEWED_CLIENT = (ROOT / CLIENT).read_bytes()
CODEX = Path("Sources/PortraitStudio/CodexArtistClient.swift")
CODEX_PROTOCOL = Path("Sources/PortraitStudio/CodexArtistProtocol.swift")
CODEX_TRANSPORT = Path("Sources/PortraitStudioUI/CodexArtistTransport.swift")
REVIEWED_CODEX_FILES = {path: (ROOT / path).read_bytes() for path in (CODEX, CODEX_PROTOCOL, CODEX_TRANSPORT)}
CODEX_REVIEW_ERROR = "Studio Codex driver, protocol or input contract changed"


class RepositoryContractTests(unittest.TestCase):
    def run_guard(self, files):
        with tempfile.TemporaryDirectory(prefix="portrait-contract-") as folder:
            root = Path(folder)
            (root / "Sources").mkdir()
            for name, data in files.items():
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(data if isinstance(data, bytes) else data.encode())
            return subprocess.run(["sh", str(GUARD)], cwd=root, capture_output=True, text=True, timeout=5)

    def test_accepts_reviewed_two_local_invocations(self):
        result = self.run_guard({CLIENT: REVIEWED_CLIENT})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_network_remains_forbidden_inside_reviewed_client_path(self):
        for capability in ("URLSession", "URLRequest", "NWConnection", "NWListener"):
            with self.subTest(capability=capability):
                result = self.run_guard({CLIENT: REVIEWED_CLIENT + ("\nlet denied = " + capability + "()\n").encode()})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("network capability", result.stderr)

    def test_third_process_in_allowed_client_is_rejected(self):
        result = self.run_guard({CLIENT: REVIEWED_CLIENT + b"\nlet third = Process()\n"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("subprocess seams changed", result.stderr)

    def test_changed_python_or_rss_target_is_rejected(self):
        changes = [
            (b"process.executableURL = config.pythonExecutable", b'process.executableURL = URL(fileURLWithPath: "/bin/sh")'),
            (b'fileURLWithPath: "/bin/ps"', b'fileURLWithPath: "/usr/bin/ssh"'),
            (b'"--request", requestFile.path', b'"--unapproved", requestFile.path'),
        ]
        for old, new in changes:
            with self.subTest(change=old):
                self.assertIn(old, REVIEWED_CLIENT)
                result = self.run_guard({CLIENT: REVIEWED_CLIENT.replace(old, new)})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("subprocess seams changed", result.stderr)

    def test_unapproved_paths_and_same_basename_remain_forbidden(self):
        for path in ("Sources/PlotterApp/Unexpected.swift", "Sources/Other/SwiftSketchClient.swift"):
            with self.subTest(path=path):
                result = self.run_guard({CLIENT: REVIEWED_CLIENT, path: "let denied = Process()\n"})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("unapproved child-process", result.stderr)

    def test_accepts_only_the_reviewed_studio_driver_protocol_and_input_contract(self):
        result = self.run_guard({CLIENT: REVIEWED_CLIENT, **REVIEWED_CODEX_FILES})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_studio_subprocess_changes_or_protocol_drift_force_review(self):
        changes = (
            (CODEX, b"let argv =", b"let duplicate = Process()\n    let argv ="),
            (CODEX, b'"stdio://"', b'"ws://localhost:3333"'),
            (CODEX, b'"/usr/bin/sandbox-exec"', b'"/bin/sh"'),
            (CODEX, b'".local/bin/codex"', b'".local/bin/other"'),
            (CODEX, b"reviewedHashes.contains(codeHash)", b"true"),
            (CODEX, b"CODEX_REFRESH_TOKEN_URL_OVERRIDE", b"REMOVED"),
            (CODEX, b"case (.discovery, .listModels)", b"case (.managed, .listModels)"),
            (CODEX, b"expectedHash != cli.codeHash", b"false"),
            (CODEX, b"CodexArtistProtocol.validModelID(identity.model)", b"true"),
            (CODEX_PROTOCOL, b"min(now.advanced(by: silence), hardStop)", b"now.advanced(by: silence)"),
            (CODEX_PROTOCOL, b'inputs.contains("image")', b'true'),
            (CODEX_PROTOCOL, b'"allowProviderModelFallback": false', b'"allowProviderModelFallback": true'),
            (CODEX_PROTOCOL, b'"effort": effort.rawValue', b'"effort": "high"'),
            (CODEX_PROTOCOL, b'"shell_type":"disabled"', b'"shell_type":"unified_exec"'),
            (CODEX_PROTOCOL, b"request.includesGuide ? (1...2)", b"request.includesGuide ? (1...3)"),
            (CODEX_PROTOCOL, b"try validatePreparedPNG(image)", b"// missing image validation"),
            (CODEX_PROTOCOL, b"imageBytes + image.count <= maximumTotalImageBytes", b"true"),
            (CODEX_TRANSPORT, b"self.includesGuide = guidePNG != nil", b"self.includesGuide = true"),
            (CODEX_TRANSPORT, b"maximumPromptBytes = 384 * 1024", b"maximumPromptBytes = 385 * 1024"),
            (CODEX_TRANSPORT, b"prompt.utf8.count <= maximumPromptBytes", b"prompt.count <= maximumPromptBytes"),
        )
        for path, old, new in changes:
            with self.subTest(path=path, change=old):
                self.assertIn(old, REVIEWED_CODEX_FILES[path])
                result = self.run_guard({**REVIEWED_CODEX_FILES, path: REVIEWED_CODEX_FILES[path].replace(old, new)})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(CODEX_REVIEW_ERROR, result.stderr)
        for path in (CODEX_PROTOCOL, CODEX_TRANSPORT):
            with self.subTest(missing=path):
                result = self.run_guard({name: data for name, data in REVIEWED_CODEX_FILES.items() if name != path})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(CODEX_REVIEW_ERROR, result.stderr)

    def test_network_remains_forbidden_inside_the_reviewed_studio_driver(self):
        for capability in ("URLSession", "URLRequest", "NWConnection", "NWListener"):
            with self.subTest(capability=capability):
                result = self.run_guard({**REVIEWED_CODEX_FILES,
                                         CODEX: REVIEWED_CODEX_FILES[CODEX] + f"\nlet denied = {capability}()\n".encode()})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("network capability", result.stderr)

    def test_direct_process_primitives_and_other_same_basename_sources_remain_forbidden(self):
        for path, operation in (
            (Path("Sources/Other/CodexArtistClient.swift"), "Darwin.posix_spawn"),
            (Path("Sources/PortraitStudio/Other.swift"), "posix_spawnp"),
            (Path("Sources/PlotterApp/Unexpected.swift"), "fork"),
            (Path("Sources/Other/Unexpected.swift"), "vfork"),
            (Path("Sources/Other/Unexpected.swift"), "execve"),
            (Path("Sources/Other/Unexpected.swift"), "popen"),
            (Path("Sources/Other/Unexpected.swift"), "Darwin.system"),
            (Path("Sources/Other/Unexpected.swift"), "system"),
            (Path("Sources/Other/Unexpected.swift"), "Process.init"),
            (CODEX_PROTOCOL, "posix_spawn"),
            (CODEX_TRANSPORT, "Process"),
        ):
            with self.subTest(path=path, operation=operation):
                result = self.run_guard({**REVIEWED_CODEX_FILES,
                                         path: REVIEWED_CODEX_FILES.get(path, b"") + f"\nlet denied = {operation}()\n".encode()})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("unapproved child-process capability", result.stderr)

    def test_non_swift_product_source_remains_forbidden(self):
        for suffix in ("py", "js", "ts"):
            with self.subTest(suffix=suffix):
                result = self.run_guard({CLIENT: REVIEWED_CLIENT, "Sources/Unexpected." + suffix: "fixture\n"})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("non-Swift live product source", result.stderr)


if __name__ == "__main__":
    unittest.main()
