"""Serve the local portrait workshop. Only explicit judgments and model fits persist as feedback."""

import argparse
import gzip
import json
import mimetypes
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

from session import Workshop, valid_id


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, data, mime="application/json", download=None):
        if mime == "application/json" and not isinstance(data, bytes):
            data = json.dumps(data, allow_nan=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(data)))
        self.send_header(
            "Cache-Control", "no-store" if mime == "application/json" else "no-cache"
        )
        if download:
            self.send_header(
                "Content-Disposition", 'attachment; filename="' + download + '"'
            )
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        app = self.server.app
        path = urlsplit(self.path).path.strip("/").split("/")
        try:
            if path == ["api", "manifest"]:
                return self.reply(200, app.manifest())
            if path == ["api", "state"]:
                return self.reply(200, app.state())
            if path == ["api", "export"]:
                return self.reply(
                    200, app.export(), download="portrait-workshop-training.json"
                )
            if len(path) == 3 and path[0] == "drawing":
                rid = valid_id(path[1])
                file = path[2]
                if file == "record":
                    return self.reply(200, app.record(rid))
                if file == "preview.png":
                    return self.reply(
                        200, (app.drawings / rid / file).read_bytes(), "image/png"
                    )
                if file == "program.json":
                    raw = gzip.decompress(
                        (app.drawings / rid / "program.json.gz").read_bytes()
                    )
                    return self.reply(
                        200, raw, download="portrait-" + rid[:12] + ".program.json"
                    )
            if len(path) == 3 and path[0] == "photo":
                key = app.check_case(path[1])
                if path[2] == "source":
                    return self.reply(
                        200,
                        (app.trial / "inputs" / key / "crop.png").read_bytes(),
                        "image/png",
                    )
                if path[2] == "mask":
                    return self.reply(
                        200,
                        (app.root / "packs" / key / "overlay.jpg").read_bytes(),
                        "image/jpeg",
                    )
            static = {
                "": "index.html",
                "style.css": "style.css",
                "review.js": "review.js",
            }
            if len(path) == 1 and path[0] in static:
                file = Path(__file__).parent / "web" / static[path[0]]
                return self.reply(
                    200,
                    file.read_bytes(),
                    mimetypes.guess_type(file)[0] or "text/plain",
                )
            self.reply(404, {"error": "Unknown path"})
        except (ValueError, KeyError, FileNotFoundError):
            self.reply(404, {"error": "Unknown artifact"})
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_POST(self):
        app = self.server.app
        expected = f"127.0.0.1:{self.server.server_port}"
        if self.headers.get("Host") != expected or self.headers.get("Origin") not in (
            None,
            "http://" + expected,
        ):
            return self.reply(403, {"error": "Use the local workshop address"})
        try:
            size = int(self.headers.get("Content-Length", 0))
            if (
                not 0 < size <= 8192
                or self.headers.get_content_type() != "application/json"
            ):
                raise ValueError("Expected a small JSON request")
            p = json.loads(self.rfile.read(size))
            if self.path == "/api/render":
                out = app.render(p["case"], p["settings"], p["model"])
            elif self.path == "/api/judge":
                out = app.judge(p)
            elif self.path == "/api/fit":
                out = app.train()
            elif self.path == "/api/suggest":
                key = app.check_case(p["case"])
                model = app.model(p["model"])
                if model["id"] == "initial":
                    raise ValueError("Fit a checkpoint first")
                out = app.catalog(key).recommend(model)
            else:
                return self.reply(404, {"error": "Unknown action"})
            self.reply(200, out)
        except (ValueError, TypeError, KeyError) as error:
            self.reply(400, {"error": str(error)})
        except (BrokenPipeError, ConnectionResetError):
            pass
        except (OSError, subprocess.SubprocessError) as error:
            self.log_error("%s", error)
            self.reply(
                500,
                {
                    "error": "Local rendering or storage failed. Your judgment was not recorded."
                },
            )


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("study", type=Path)
    args.add_argument("--port", type=int, default=8794)
    args.add_argument(
        "--database", type=Path, help="Optional independent judgment database"
    )
    opts = args.parse_args()
    app = Workshop(opts.study, opts.database)
    server = ThreadingHTTPServer(("127.0.0.1", opts.port), Handler)
    server.app = app
    print(f"Portrait workshop at http://127.0.0.1:{server.server_port}/", flush=True)
    server.serve_forever()
