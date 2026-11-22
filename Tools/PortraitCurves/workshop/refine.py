"""Extend a small subject's native guide bank before sealing its final catalog."""

import json
import subprocess
from pathlib import Path

import numpy as np
from build_catalog import build
from PIL import Image
from prepare_guides import windows


def extend(study, key):
    trial = Path((study / "source-trial.txt").read_text().strip())
    pack = study / "packs" / key
    src = trial / "inputs" / key
    source = json.loads((src / "source.json").read_bytes())
    mask = np.asarray(Image.open(pack / "subject.png")) >= 128
    for pass_id, scales in enumerate([[(24, 16), (15, 10)], [(35, 19), (12, 8)]], 1):
        done = pack / f"refined-{pass_id}.json"
        if done.exists():
            continue
        jobs = windows(mask, source, scales, f"detail{pass_id}-")
        batch = pack / f"refine-{pass_id}-jobs.json"
        batch.write_text(json.dumps(jobs))
        subprocess.run(
            [study / "tools/DenseGuides", src / "photo.png", batch, pack / "guides"],
            check=True,
        )
        build(trial, study, key, force=True)
        done.write_text(json.dumps({"pass": pass_id, "jobs": len(jobs)}))
        return True
    return False
