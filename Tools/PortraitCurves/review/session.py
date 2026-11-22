#!/usr/bin/env python3
"""Build, serve, and export a local blinded pairwise review."""
import argparse
from collections import Counter, defaultdict
from datetime import datetime, timezone
import fcntl
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from math import isfinite
import os
from pathlib import Path
import random
import re
import secrets
import shutil
import struct
import tempfile
from urllib.error import URLError
from urllib.request import urlopen
import webbrowser


UI_FILES = ("index.html", "review.css", "review.js")
PUBLIC = "review-public"
KEY = "review-key.json"
RATINGS = "review-ratings.json"
LAUNCHER = "Open Portrait Judging.command"
OUTCOMES = ("A", "B", "tie", "neither", "skip")
DIMENSIONS = ("likeness", "expression", "lineTreatment")
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


def load_json(path):
    return json.loads(path.read_bytes())


def atomic_write(path, data, mode=0o600):
    fd, temp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}-")
    try:
        with os.fdopen(fd, "wb") as stream:
            os.fchmod(stream.fileno(), mode)
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temp, path)
        directory = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
    finally:
        Path(temp).unlink(missing_ok=True)


def dump_json(data):
    return (json.dumps(data, ensure_ascii=False, allow_nan=False, indent=2) + "\n").encode("utf-8")


def atomic_json(path, data):
    atomic_write(path, dump_json(data))


def require(flag, message):
    if not flag:
        raise ValueError(message)


def hex_hash(value):
    return isinstance(value, str) and re.fullmatch("[a-f0-9]{64}", value) is not None


def finite(value):
    return type(value) in (int, float) and isfinite(value)


def contained_file(root, relative_path):
    path = (root / relative_path).resolve()
    require(path.is_relative_to(root) and path.is_file(), f"Missing or outside session: {relative_path}")
    return path


def blind_png(data):
    """Preserve pixels and color interpretation, removing the textual metadata."""
    require(data.startswith(PNG_SIGNATURE), "Expected a native PNG drawing")
    pixels = bytearray(PNG_SIGNATURE)
    offset = len(PNG_SIGNATURE)
    dimensions = None
    while offset + 12 <= len(data):
        size, kind = struct.unpack_from(">I4s", data, offset)
        stop = offset + 12 + size
        require(stop <= len(data), "Truncated PNG chunk")
        if kind == b"IHDR":
            dimensions = struct.unpack_from(">II", data, offset + 8)
        if kind not in (b"tEXt", b"zTXt", b"iTXt", b"eXIf", b"tIME"):
            pixels.extend(data[offset:stop])
        offset = stop
        if kind == b"IEND":
            require(dimensions, "Missing PNG dimensions")
            return bytes(pixels), dimensions
    raise ValueError("PNG is missing IEND")


def check_candidates(root, source):
    rows = source["cases"]
    features = source["featureNames"]
    require(source["version"] == 1 and isinstance(rows, list) and len(rows) == 50,
            "Expected 50 cases in candidates.json version 1")
    require(isinstance(features, list) and features and all(isinstance(f, str) and f for f in features)
            and len(set(features)) == len(features), "Feature names must be unique and nonempty")
    require(len({case["caseId"] for case in rows}) == 50, "Candidate case IDs must be unique")
    require(len({case["sourceSHA256"] for case in rows}) == 50, "Each case must use a distinct source photo")
    require(len({case["cropSHA256"] for case in rows}) == 50, "Each case must use a distinct photo crop")
    for case in rows:
        case_id = case["caseId"]
        require(hex_hash(case["sourceSHA256"]) and hex_hash(case["cropSHA256"]), f"{case_id}: missing photo hashes")
        require(type(case["strokeCount"]) is int and case["strokeCount"] > 0, f"{case_id}: invalid stroke count")
        require(finite(case["penWidthMM"]) and case["penWidthMM"] > 0, f"{case_id}: invalid pen width")
        for arm in ("control", "expanded"):
            candidate = case[arm]
            require(hex_hash(candidate["programHash"]), f"{case_id}: invalid {arm} program hash")
            totals = candidate["featureTotals"]
            require(len(totals) == len(features) and all(finite(v) for v in totals), f"{case_id}: invalid {arm} feature totals")
            contained_file(root, candidate["programPath"])
    return rows, features


def assign_sides(rows, rng):
    """Balance control-left overall and within each stroke budget."""
    strata = defaultdict(list)
    for row in rows:
        strata[row["strokeCount"]].append(row["caseId"])
    control_left = set()
    extra = rng.choice((0, 1))
    for group in strata.values():
        rng.shuffle(group)
        limit = len(group) // 2
        if len(group) % 2:
            limit += extra
            extra = 1 - extra
        control_left.update(group[:limit])
    return control_left


def install(root):
    candidate_bytes = (root / "candidates.json").read_bytes()
    source_digest = sha256(candidate_bytes).hexdigest()
    rows, feature_names = check_candidates(root, json.loads(candidate_bytes))
    if (root / KEY).exists() or (root / PUBLIC).exists():
        key = load_json(root / KEY)
        public = load_json(root / PUBLIC / "manifest.json")
        require(key["candidateManifestSHA256"] == source_digest, "Candidates changed. Use a separate session to preserve the blind assignments and ratings.")
        require(key["sessionId"] == public["sessionId"], "Review key does not match the published assets")
    else:
        require(not (root / RATINGS).exists(), "Existing ratings require the original blind key and assets")
        rng = random.SystemRandom()
        control_left = assign_sides(rows, rng)
        rng.shuffle(rows)
        session_id = secrets.token_hex(16)
        public = {"version": 1, "sessionId": session_id, "cases": []}
        key = {
            "version": 1,
            "sessionId": session_id,
            "candidateManifestSHA256": source_digest,
            "featureNames": feature_names,
            "cases": {},
        }
        with tempfile.TemporaryDirectory(prefix=".review-stage-", dir=root) as temp:
            staging = Path(temp) / PUBLIC
            staging.mkdir(mode=0o700)
            for case in rows:
                blind_id = secrets.token_hex(10)
                assets = staging / blind_id
                assets.mkdir()
                photo = contained_file(root, case["photoPath"]).read_bytes()
                require(sha256(photo).hexdigest() == case["cropSHA256"], f'{case["caseId"]}: photo crop hash mismatch')
                if photo.startswith(PNG_SIGNATURE):
                    photo, _ = blind_png(photo)
                    extension = "png"
                else:
                    require(photo.startswith(b"\xff\xd8\xff"), 'Expected a PNG or JPEG crop')
                    extension = "jpg"
                (assets / f"photo.{extension}").write_bytes(photo)
                arm_a, arm_b = ("control", "expanded") if case["caseId"] in control_left else ("expanded", "control")
                a, a_size = blind_png(contained_file(root, case[arm_a]["imagePath"]).read_bytes())
                b, b_size = blind_png(contained_file(root, case[arm_b]["imagePath"]).read_bytes())
                require(a_size == b_size, f'{case["caseId"]}: native PNG dimensions differ')
                (assets / "a.png").write_bytes(a)
                (assets / "b.png").write_bytes(b)
                public["cases"].append({
                    "id": blind_id,
                    "photo": f"/asset/{blind_id}/photo.{extension}",
                    "A": f"/asset/{blind_id}/a.png",
                    "B": f"/asset/{blind_id}/b.png",
                    "strokeCount": case["strokeCount"],
                    "penWidthMM": case["penWidthMM"],
                })
                key["cases"][blind_id] = {
                    "A": arm_a, "B": arm_b, "sameNativePNG": a == b, "candidate": case,
                }
            atomic_json(staging / "manifest.json", public)
            os.rename(staging, root / PUBLIC)
            try:
                atomic_json(root / KEY, key)
            except OSError:
                shutil.rmtree(root / PUBLIC)
                raise
    app_source = Path(__file__).resolve().parent
    app = root / "review"
    app.mkdir(exist_ok=True)
    for name in (*UI_FILES, "session.py"):
        atomic_write(app / name, (app_source / name).read_bytes())
    launcher_source = app_source / LAUNCHER
    if launcher_source.is_file():
        atomic_write(root / LAUNCHER, launcher_source.read_bytes(), mode=0o700)
    assigned = Counter(item["A"] for item in key["cases"].values())
    print(f"{len(public['cases'])} blind rounds. A contains {assigned['control']} control and {assigned['expanded']} expanded drawings.")
    print(root / LAUNCHER)


def read_ratings(root, session_id):
    path = root / RATINGS
    if not path.exists():
        return {"version": 1, "sessionId": session_id, "ratings": {}, "lastActionCaseId": None}
    data = load_json(path)
    require(data["version"] == 1 and data["sessionId"] == session_id, "Ratings file belongs to a different session")
    return data


def export(root, destination):
    require((root / RATINGS).is_file(), "No judgments have been recorded")
    key = load_json(root / KEY)
    data = read_ratings(root, key["sessionId"])
    names = key["featureNames"]
    pairs = []
    observations = []
    context_fields = ("caseId", "sourceSHA256", "cropSHA256", "sourceCrop", "strokeCount", "penWidthMM", "split", "group")
    for blind_id, saved in data["ratings"].items():
        assignment = key["cases"][blind_id]
        case = assignment["candidate"]
        context = {field: case[field] for field in context_fields if field in case}
        control, expanded = case["control"], case["expanded"]
        control_features, expanded_features = control["featureTotals"], expanded["featureTotals"]
        same_native_png = assignment["sameNativePNG"]
        same_selection = hex_hash(control.get("selectionSHA256")) and control["selectionSHA256"] == expanded.get("selectionSHA256")
        chosen = saved["outcome"]
        outcome = assignment.get(chosen, chosen)
        row = {
            **context,
            "blindId": blind_id,
            "savedRevision": saved["revision"],
            "savedAt": saved["savedAt"],
            "controlProgramHash": control["programHash"],
            "expandedProgramHash": expanded["programHash"],
            "blindOutcome": chosen,
            "sameNativePNG": same_native_png,
            "sameSelection": same_selection,
            "outcome": outcome,
            "expandedMinusControl": [a - b for a, b in zip(expanded_features, control_features)],
            **{field: assignment.get(saved[field], saved[field]) for field in DIMENSIONS},
            "notes": saved["notes"],
        }
        observations.append(row)
        if (chosen in ("A", "B") and not same_native_png and not same_selection
                and control["programHash"] != expanded["programHash"]):
            winner = case[outcome]
            loser_arm = assignment["B" if chosen == "A" else "A"]
            loser = case[loser_arm]
            pairs.append({
                **context,
                "blindId": blind_id,
                "winnerArm": outcome,
                "loserArm": loser_arm,
                "winnerProgramHash": winner["programHash"],
                "loserProgramHash": loser["programHash"],
                "winnerFeatures": winner["featureTotals"],
                "loserFeatures": loser["featureTotals"],
                "winnerMinusLoser": [a - b for a, b in zip(winner["featureTotals"], loser["featureTotals"])],
            })
    result = {
        "version": 1,
        "sessionId": key["sessionId"],
        "candidateManifestSHA256": key["candidateManifestSHA256"],
        "featureNames": names,
        "observations": observations,
        "pairs": pairs,
    }
    require(destination.resolve() not in {root / KEY, root / RATINGS, root / "candidates.json"}, "Export must use a separate output file")
    atomic_json(destination, result)
    print(f"{len(observations)} observations, {len(pairs)} strict preference pairs in {destination}")


class ReviewHandler(BaseHTTPRequestHandler):
    def reply(self, code, payload, content_type):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
        self.end_headers()
        self.wfile.write(payload)

    def json_reply(self, code, obj):
        self.reply(code, dump_json(obj), "application/json; charset=utf-8")

    def local_host(self):
        return self.headers.get("Host") == self.server.local_host

    def do_GET(self):
        if not self.local_host():
            self.json_reply(403, {"error": "Use the local review address"})
            return
        if self.path == "/api/state":
            try:
                data = read_ratings(self.server.root, self.server.manifest["sessionId"])
                self.json_reply(200, {"manifest": self.server.manifest, **data})
            except (OSError, ValueError, KeyError) as error:
                self.json_reply(500, {"error": f"Cannot read saved review: {error}"})
            return
        if self.path == "/favicon.ico":
            self.reply(204, b"", "image/x-icon")
            return
        resource = self.server.resources.get(self.path)
        if resource is None:
            self.json_reply(404, {"error": "Unknown review resource"})
            return
        path, content_type = resource
        try:
            self.reply(200, path.read_bytes(), content_type)
        except FileNotFoundError:
            self.json_reply(404, {"error": "The review resource is missing"})

    def do_POST(self):
        if not self.local_host() or self.headers.get("Origin") != f"http://{self.server.local_host}":
            self.json_reply(403, {"error": "Judgments must come from the local review"})
            return
        if self.path != "/api/ratings":
            self.json_reply(404, {"error": "Unknown review action"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            require(0 < length <= 8192 and self.headers.get_content_type() == "application/json",
                    "Expected a small JSON judgment")
            submitted = json.loads(self.rfile.read(length))
            require(isinstance(submitted, dict), "Expected a judgment object")
            case_id = submitted.get("caseId")
            require(isinstance(case_id, str) and case_id in self.server.case_ids, "Unknown round")
            outcome = submitted.get("outcome")
            require(outcome in OUTCOMES, "Choose A, B, Tie, Neither, or Skip")
            revision = submitted.get("revision")
            require(type(revision) is int and revision >= 0, "Invalid saved revision")
            notes = submitted.get("notes", "")
            require(isinstance(notes, str) and len(notes) <= 1000, "Notes are limited to 1,000 characters")
            options = {field: submitted.get(field) for field in DIMENSIONS}
            require(all(value is None or value in OUTCOMES[:4] for value in options.values()), "Invalid optional comparison")
            if outcome == "skip":
                require(not notes and not any(options.values()), "A skipped round cannot include judgments")
        except ValueError as error:
            self.json_reply(400, {"error": str(error)})
            return
        try:
            with (self.server.root / ".review-ratings.lock").open("ab") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                data = read_ratings(self.server.root, self.server.manifest["sessionId"])
                existing = data["ratings"].get(case_id)
                if revision != (existing["revision"] if existing else 0):
                    self.json_reply(409, {"error": "This round changed in another tab. Reload to see its saved choice."})
                    return
                saved = {
                    "outcome": outcome,
                    **options,
                    "notes": notes.strip(),
                    "revision": revision + 1,
                    "savedAt": datetime.now(timezone.utc).isoformat(),
                }
                data["ratings"][case_id] = saved
                data["lastActionCaseId"] = case_id
                atomic_json(self.server.root / RATINGS, data)
        except (OSError, ValueError, KeyError) as error:
            self.json_reply(500, {"error": f"Judgment could not be saved: {error}"})
            return
        self.json_reply(200, {"rating": saved})


def serve(root, port, open_browser):
    manifest = load_json(root / PUBLIC / "manifest.json")
    public = root / PUBLIC
    resources = {
        "/": (root / "review/index.html", "text/html; charset=utf-8"),
        "/review.css": (root / "review/review.css", "text/css; charset=utf-8"),
        "/review.js": (root / "review/review.js", "text/javascript; charset=utf-8"),
    }
    for case in manifest["cases"]:
        for field in ("photo", "A", "B"):
            url = case[field]
            path = contained_file(public, url.removeprefix("/asset/"))
            resources[url] = (path, "image/png" if path.suffix == ".png" else "image/jpeg")
    try:
        server = ThreadingHTTPServer(("127.0.0.1", port), ReviewHandler)
    except OSError:
        if not open_browser:
            raise
        address = f"http://127.0.0.1:{port}/"
        try:
            with urlopen(address + "api/state", timeout=2) as response:
                running = json.load(response)
            require(running["sessionId"] == manifest["sessionId"], f"Port {port} is used by another review")
        except (URLError, ValueError, KeyError):
            raise ValueError(f"Port {port} is in use. Start this review on another port.") from None
        webbrowser.open(address)
        return
    with server:
        server.local_host = f"127.0.0.1:{server.server_port}"
        server.root = root
        server.manifest = manifest
        server.resources = resources
        server.case_ids = {case["id"] for case in manifest["cases"]}
        address = f"http://{server.local_host}/"
        print(f"Portrait judging at {address}", flush=True)
        print("Close this Terminal window or press Control-C to stop. Saved judgments stay on disk.", flush=True)
        if open_browser:
            webbrowser.open(address)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    for action in ("install", "serve", "export"):
        sub = actions.add_parser(action)
        sub.add_argument("root", type=Path, help="Trial directory")
        if action == "serve":
            sub.add_argument("--port", type=int, default=8791)
            sub.add_argument("--open-browser", action="store_true")
        if action == "export":
            sub.add_argument("--output", type=Path, help="Defaults to review-preferences.json in the trial directory")
    args = parser.parse_args()
    root = args.root.resolve()
    try:
        if args.action == "install":
            install(root)
        elif args.action == "serve":
            serve(root, args.port, args.open_browser)
        else:
            export(root, args.output or root / "review-preferences.json")
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
