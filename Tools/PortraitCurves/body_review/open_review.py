#!/usr/bin/env python3
"""Start the review on loopback, or reuse the server already showing this session."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import time
from urllib.error import URLError
from urllib.request import urlopen
import webbrowser

from review import Session


def served_session(url):
    try:
        with urlopen(url + "api/manifest", timeout=1.5) as response:
            return json.load(response)["sessionID"]
    except (OSError, KeyError, ValueError, URLError):
        return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=Path)
    parser.add_argument("--port", type=int, default=8796)
    parser.add_argument("--server-only", action="store_true", help="Start without opening a browser")
    args = parser.parse_args()
    root = args.session.expanduser().resolve(strict=True)
    expected = Session(root).id
    url = f"http://127.0.0.1:{args.port}/"
    running = served_session(url)
    if running is not None and running != expected:
        parser.exit(1, f"Port {args.port} is showing another session. Choose a different --port.\n")
    if running is None:
        logfile = root / "review-server.log"
        with logfile.open("a") as log:
            server = subprocess.Popen([sys.executable, "-B", Path(__file__).with_name("review.py"),
                                       root, "--port", str(args.port)], stdout=log, stderr=log,
                                      stdin=subprocess.DEVNULL, start_new_session=True)
        for _ in range(60):
            if served_session(url) == expected:
                break
            if server.poll() is not None:
                parser.exit(1, f"Could not start the review. See {logfile}\n")
            time.sleep(.1)
        else:
            parser.exit(1, f"Server did not answer. See {logfile}\n")
    print(url)
    if not args.server_only:
        webbrowser.open(url)


if __name__ == "__main__":
    main()
