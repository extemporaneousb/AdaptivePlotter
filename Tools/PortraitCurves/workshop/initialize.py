"""Initialize or reopen a workshop on a registered fifty-photo curve trial."""

import argparse
import hashlib
import json
import shutil
import subprocess
import sys
from pathlib import Path


def initialize(trial, study):
    trial = trial.resolve()
    study = study.resolve()
    script = Path(__file__).resolve().parent
    repo = script.parents[2]
    source = json.loads((trial / "review-public/manifest.json").read_bytes())
    key = json.loads((trial / "review-key.json").read_bytes())
    order = [
        key["cases"][entry["id"]]["candidate"]["caseId"] for entry in source["cases"]
    ]
    if len(order) != 50 or len(set(order)) != 50:
        raise ValueError("Expected the original fifty photos")
    study.mkdir(parents=True, exist_ok=True)
    provenance = {
        "trial": str(trial),
        "sessionId": source["sessionId"],
        "cohortSHA256": hashlib.sha256(
            (trial / "cohort.json").read_bytes()
        ).hexdigest(),
    }
    marker = study / "registration.json"
    if marker.exists() and json.loads(marker.read_bytes()) != provenance:
        raise ValueError("That folder already belongs to another trial")
    previous = study / "order.json"
    if previous.exists() and json.loads(previous.read_bytes()) != order:
        raise ValueError("Presentation order differs")
    (study / "source-trial.txt").write_text(str(trial))
    previous.write_text(json.dumps(order))
    marker.write_text(json.dumps(provenance, indent=2))
    (study / "packs").mkdir(exist_ok=True)
    tools = study / "tools"
    tools.mkdir(exist_ok=True)
    for short in ("NativePreview", "DenseGuides", "PersonMask"):
        target = "Workshop" + short
        if not (tools / short).exists():
            subprocess.run(
                ["swift", "build", "-c", "release", "--product", target],
                cwd=repo,
                check=True,
            )
            binary = subprocess.check_output(
                ["swift", "build", "-c", "release", "--show-bin-path"],
                cwd=repo,
                text=True,
            ).strip()
            shutil.copy2(Path(binary) / target, tools / short)
    # Pin serving code per session. Routine restarts reuse the same image/selection schema.
    app = study / "app"
    if not app.exists():
        app.mkdir()
        for name in ("artist.py", "session.py", "serve.py"):
            shutil.copy2(script / name, app / name)
        shutil.copytree(script / "web", app / "web")
    import shlex

    launcher = study / "Open portrait workshop.command"
    launcher.write_text(
        '#!/bin/zsh\ncd -- "${0:A:h}" || exit 1\n'
        "if /usr/bin/curl -fsS --max-time 2 http://127.0.0.1:8794/api/manifest >/dev/null; then\n"
        '  echo "Workshop is running at http://127.0.0.1:8794/"\n  exit 0\nfi\n'
        "export OPENBLAS_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=1 OMP_NUM_THREADS=1\n"
        + "exec "
        + shlex.quote(sys.executable)
        + ' app/serve.py "$PWD" --port 8794\n'
    )
    launcher.chmod(0o755)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("trial", type=Path)
    p.add_argument("study", type=Path)
    args = p.parse_args()
    initialize(args.trial, args.study)
