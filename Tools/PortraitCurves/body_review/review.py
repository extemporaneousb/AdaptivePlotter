"""Serve one local portrait comparison session or export its saved comments."""

import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import re
import sqlite3
import sys
from pathlib import Path
from urllib.parse import urlsplit
from uuid import uuid4


PHOTO_ID = re.compile(r"p[0-9]+")
SHA256 = re.compile(r"[a-f0-9]{64}")
KEY_FIELDS = ("id", "sourceHash", "programHash")
WEB = Path(__file__).resolve().parent / "web"
STATIC = {
    "/": ("index.html", "text/html; charset=utf-8"),
    "/review.css": ("review.css", "text/css; charset=utf-8"),
    "/review.js": ("review.js", "text/javascript; charset=utf-8"),
}


def pair_key(pair):
    key = tuple(pair[field] for field in KEY_FIELDS)
    if not all(isinstance(value, str) for value in key):
        raise ValueError("Expected a photo ID and two SHA-256 hashes")
    if not PHOTO_ID.fullmatch(key[0]) or not all(SHA256.fullmatch(h) for h in key[1:]):
        raise ValueError("Expected a photo ID and two SHA-256 hashes")
    return key


def json_bytes(value):
    return json.dumps(value, ensure_ascii=False, indent=2, allow_nan=False).encode("utf-8") + b"\n"


class Session:
    def __init__(self, root):
        self.root = root.resolve(strict=True)
        self.database = self.root / "review-comments.sqlite3"
        with self.connect() as db:
            db.execute("PRAGMA journal_mode = WAL")
            db.executescript("""
                CREATE TABLE IF NOT EXISTS session (
                    slot INTEGER PRIMARY KEY CHECK (slot = 1),
                    id TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS pairs (
                    photo_id TEXT NOT NULL,
                    source_hash TEXT NOT NULL,
                    program_hash TEXT NOT NULL,
                    title TEXT NOT NULL,
                    photo_path TEXT NOT NULL,
                    preview_path TEXT NOT NULL,
                    comment TEXT NOT NULL DEFAULT '',
                    version INTEGER NOT NULL DEFAULT 0,
                    updated_at TEXT,
                    PRIMARY KEY (photo_id, source_hash, program_hash)
                );
            """)
            db.execute("INSERT OR IGNORE INTO session VALUES (1, ?)", (uuid4().hex,))
            self.id = db.execute("SELECT id FROM session WHERE slot = 1").fetchone()[0]

    @contextmanager
    def connect(self):
        db = sqlite3.connect(self.database)
        try:
            with db:
                yield db
        finally:
            db.close()

    def asset(self, relative_path):
        relative = Path(relative_path)
        if relative.is_absolute():
            raise ValueError("Expected a session-relative image path")
        path = (self.root / relative).resolve()
        if not path.is_relative_to(self.root) or path.suffix.lower() != ".png":
            raise ValueError("Expected a PNG in the session directory")
        return path

    def catalog(self):
        try:
            data = json.loads((self.root / "manifest.json").read_text(encoding="utf-8"))
        except FileNotFoundError:
            return {}
        if not isinstance(data["photos"], list):
            raise ValueError("Expected a list of photos in manifest.json")
        pairs = {}
        for item in data["photos"]:
            key = pair_key(item)
            photo = self.asset(item["photo"])
            preview = self.asset(item["preview"])
            if photo.is_file() and preview.is_file():
                if item["id"] in pairs:
                    raise ValueError("Duplicate photo ID in manifest.json")
                title = item.get("title", "")
                if not isinstance(title, str):
                    raise ValueError("Expected a text title")
                pairs[item["id"]] = (key, title, item["photo"], item["preview"])
        return pairs

    def manifest(self):
        catalog = self.catalog()
        with self.connect() as db:
            db.executemany("""
                INSERT OR IGNORE INTO pairs
                    (photo_id, source_hash, program_hash, title, photo_path, preview_path)
                VALUES (?, ?, ?, ?, ?, ?)
            """, [(*key, title, photo, preview) for key, title, photo, preview in catalog.values()])
            rows = db.execute("""
                SELECT photo_id, source_hash, program_hash, comment, version FROM pairs
            """)
            notes = {(photo, source, program): (comment, version)
                     for photo, source, program, comment, version in rows}
        photos = []
        for key, title, _, _ in catalog.values():
            comment, version = notes[key]
            photos.append({**dict(zip(KEY_FIELDS, key)), "title": title,
                           "comment": comment, "version": version})
        return {"sessionID": self.id, "photos": photos}

    def image(self, key, kind):
        with self.connect() as db:
            paths = db.execute("""
                SELECT photo_path, preview_path FROM pairs
                WHERE photo_id = ? AND source_hash = ? AND program_hash = ?
            """, key).fetchone()
        if paths is None:
            raise FileNotFoundError("Unknown photo and drawing revision")
        return self.asset(paths[0 if kind == "photo" else 1]).read_bytes()

    def save(self, request):
        if request["sessionID"] != self.id:
            raise ValueError("This tab belongs to a different review session")
        key = pair_key(request)
        comment, version = request["comment"], request["version"]
        if not isinstance(comment, str) or type(version) is not int or version < 0:
            raise ValueError("Expected a comment and a valid saved version")
        comment.encode("utf-8")
        with self.connect() as db:
            db.execute("BEGIN IMMEDIATE")
            saved = db.execute("""
                SELECT comment, version FROM pairs
                WHERE photo_id = ? AND source_hash = ? AND program_hash = ?
            """, key).fetchone()
            if saved is None:
                raise FileNotFoundError("Unknown photo and drawing revision")
            if comment == saved[0]:
                return HTTPStatus.OK, {"comment": saved[0], "version": saved[1]}
            if version != saved[1]:
                return HTTPStatus.CONFLICT, {"comment": saved[0], "version": saved[1]}
            next_version = version + 1
            db.execute("""
                UPDATE pairs SET comment = ?, version = ?, updated_at = ?
                WHERE photo_id = ? AND source_hash = ? AND program_hash = ?
            """, (comment, next_version, datetime.now(timezone.utc).isoformat(), *key))
        return HTTPStatus.OK, {"comment": comment, "version": next_version}

    def export(self):
        with self.connect() as db:
            db.row_factory = sqlite3.Row
            rows = db.execute("""
                SELECT photo_id AS photoID, source_hash AS sourceHash,
                       program_hash AS programHash, title, photo_path AS photoPath,
                       preview_path AS previewPath, comment, version, updated_at AS updatedAt
                FROM pairs WHERE comment != ''
                ORDER BY CAST(SUBSTR(photo_id, 2) AS INTEGER), updated_at, source_hash, program_hash
            """).fetchall()
        return {"schemaVersion": 1, "sessionID": self.id, "comments": [dict(row) for row in rows]}


class Handler(BaseHTTPRequestHandler):
    @property
    def origin(self):
        return f"127.0.0.1:{self.server.server_port}"

    def reply(self, status, value, content_type="application/json; charset=utf-8", download=False):
        payload = value if isinstance(value, bytes) else json_bytes(value)
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy", "default-src 'self'; frame-ancestors 'none'; base-uri 'none'")
        if download:
            self.send_header("Content-Disposition", 'attachment; filename="portrait-comments.json"')
        self.end_headers()
        try:
            self.wfile.write(payload)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        if self.headers.get("Host") != self.origin:
            return self.reply(HTTPStatus.FORBIDDEN, {"error": "Use the loopback review address."})
        app = self.server.app
        path = urlsplit(self.path).path
        try:
            if path in STATIC:
                file, content_type = STATIC[path]
                return self.reply(HTTPStatus.OK, (WEB / file).read_bytes(), content_type)
            if path == "/api/manifest":
                return self.reply(HTTPStatus.OK, app.manifest())
            if path == "/api/export":
                return self.reply(HTTPStatus.OK, app.export(), download=True)
            parts = path.split("/")
            if len(parts) == 6 and parts[1] == "art" and parts[5] in {"photo", "drawing"}:
                key = pair_key(dict(zip(KEY_FIELDS, parts[2:5])))
                return self.reply(HTTPStatus.OK, app.image(key, parts[5]), "image/png")
            return self.reply(HTTPStatus.NOT_FOUND, {"error": "Unknown page."})
        except FileNotFoundError:
            return self.reply(HTTPStatus.NOT_FOUND, {"error": "This image revision is unavailable."})
        except (OSError, sqlite3.Error, ValueError, KeyError, TypeError) as error:
            self.log_error("%s", error)
            return self.reply(HTTPStatus.SERVICE_UNAVAILABLE, {"error": "The review session is loading."})

    def do_POST(self):
        if self.headers.get("Host") != self.origin or self.headers.get("Origin") not in {
            None, "http://" + self.origin,
        }:
            return self.reply(HTTPStatus.FORBIDDEN, {"error": "Use the loopback review address."})
        if self.path != "/api/comment":
            return self.reply(HTTPStatus.NOT_FOUND, {"error": "Unknown action."})
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= 262144 or self.headers.get_content_type() != "application/json":
                raise ValueError("Expected a JSON comment under 256 KiB")
            request = json.loads(self.rfile.read(length))
            status, data = self.server.app.save(request)
            return self.reply(status, data)
        except FileNotFoundError:
            return self.reply(HTTPStatus.NOT_FOUND, {"error": "Unknown photo or drawing revision."})
        except (ValueError, KeyError, TypeError):
            return self.reply(HTTPStatus.BAD_REQUEST, {"error": "The comment could not be read."})
        except (OSError, sqlite3.Error) as error:
            self.log_error("%s", error)
            return self.reply(HTTPStatus.SERVICE_UNAVAILABLE, {"error": "The local save could not finish."})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=Path)
    parser.add_argument("--port", type=int, default=8796)
    parser.add_argument("--export", action="store_true", help="Print saved comments as JSON and exit.")
    args = parser.parse_args()
    app = Session(args.session)
    if args.export:
        sys.stdout.buffer.write(json_bytes(app.export()))
        return
    with ThreadingHTTPServer(("127.0.0.1", args.port), Handler) as server:
        server.app = app
        print(f"Portrait review at http://127.0.0.1:{server.server_port}/", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
