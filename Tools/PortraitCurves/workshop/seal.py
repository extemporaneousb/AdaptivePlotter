"""Register final paths against the original-resolution subject mask before publishing a catalog."""

import argparse
import gzip
import hashlib
import json
import os
import time
from pathlib import Path

import cv2
import numpy as np
from PIL import Image

# Coarse hand annotations of visible facial features for registered crops without boxes.
# Missing/occluded mouths are deliberately left out. These describe image regions only.
REGIONS = {
    "e623bbfcf81f7e928503c9feb2fde04baddeb06e7923c0571c7da3ab1322d89f": [
        [0.20, 0.57, 0.54, 0.22]
    ],
    "26e54d97ea035163d5ce4f0dca75e4bd01c7e37718092ab55c4fdff2e7b1d4a7": [
        [0.57, 0.49, 0.39, 0.31],
        [0.55, 0.86, 0.29, 0.14],
    ],
    "f155ce1e13fcbc343b6d779534e8f489836ef497ca0f2b6bfbf1988a28066f27": [
        [0.59, 0.74, 0.40, 0.23]
    ],
    "2761e475506df9b2d2b407a94eef383c7c60c9219fbce62a7775f4f9fc66e7fa": [
        [0.393, 0.32, 0.125, 0.085],
        [0.42, 0.445, 0.08, 0.055],
    ],
}


def read(p):
    return json.loads(p.read_bytes())


def path_samples(xy, step=0.07):
    pts = np.asarray(xy).reshape(-1, 2) / 1000
    delta = np.diff(pts, axis=0)
    lengths = np.linalg.norm(delta, axis=1)
    n = np.maximum(1, np.ceil(lengths / step).astype(int))
    mid = (np.arange(n.sum()) - np.repeat(np.cumsum(n) - n, n) + 0.5) / np.repeat(n, n)
    return np.repeat(pts[:-1], n, axis=0) + mid[:, None] * np.repeat(delta, n, axis=0)


def seal(root, key):
    pack = root / "packs" / key
    ready = pack / "workshop-info.json"
    if ready.exists():
        sizes = read(ready)["capacities"]
        if min(sizes["off"], sizes["on"]) >= 2000:
            return
        ready.unlink()
        (pack / "workshop-audit.json").unlink(missing_ok=True)
    source = read(pack / "catalog-info.json")
    with gzip.open(pack / "catalog.json.gz", "rb") as f:
        catalog = json.load(f)
    matte = np.asarray(Image.open(pack / "subject.png")) >= 128
    scale = 100 / matte.shape[0]
    distances = [
        cv2.distanceTransform(
            np.pad(region.astype(np.uint8), 1), cv2.DIST_L2, cv2.DIST_MASK_PRECISE
        )[1:-1, 1:-1]
        * scale
        for region in (matte, ~matte)
    ]
    background = set(catalog["order"]["background"])
    boxes = REGIONS.get(catalog["cropSHA256"])
    before = len(catalog["curves"])
    keep = {}
    curves = []
    for i, c in enumerate(catalog["curves"]):
        pts = path_samples(c["xy"])
        ix = np.clip((pts / scale).astype(int), 0, np.array(matte.shape[::-1]) - 1)
        # Conservative clearance covers nib radius, sample spacing and pixel-center uncertainty.
        distance = distances[int(i in background)][ix[:, 1], ix[:, 0]]
        if distance.min() < 0.2 + 0.04 + scale * 0.71:
            continue
        if boxes:
            uv = pts / catalog["extent"]
            inside = np.zeros(len(uv), dtype=bool)
            for x, y, w, h in boxes:
                inside |= (
                    (uv[:, 0] >= x)
                    & (uv[:, 0] <= x + w)
                    & (uv[:, 1] >= y)
                    & (uv[:, 1] <= y + h)
                )
            c["facial"] = round(float(inside.mean()), 4)
        keep[i] = len(curves)
        curves.append(c)
    catalog["curves"] = curves
    catalog["order"] = {
        k: [keep[i] for i in seq if i in keep] for k, seq in catalog["order"].items()
    }
    available_without_edits = sum(
        curves[i]["op"] in ("base", "join") for i in catalog["order"]["on"]
    )
    if min(len(catalog["order"]["off"]), available_without_edits) < 2000:
        from refine import extend

        if extend(root, key):
            return seal(root, key)
    catalog["maskRegistration"] = "native-pixel-clearance-v1"
    if boxes:
        catalog["manualEyeMouthRegions"] = boxes
    raw = json.dumps(catalog, separators=(",", ":"), allow_nan=False).encode()
    out = pack / "workshop-catalog.json.gz"
    temp = out.with_suffix(".tmp")
    temp.write_bytes(gzip.compress(raw, compresslevel=3, mtime=0))
    os.replace(temp, out)
    source.update(
        operationCapacities={
            name: sum(curves[i]["op"] == op for i in catalog["order"]["on"])
            for name, op in (("move", "move"), ("trim", "trim"), ("trace", "new"))
        },
        catalogSHA256=hashlib.sha256(raw).hexdigest(),
        capacities={
            **{k: len(seq) for k, seq in catalog["order"].items()},
            "noOperations": available_without_edits,
        },
        manualEyeMouthRegions=boxes,
        discardedBoundaryPaths=before - len(curves),
    )
    meta = pack / "workshop-info.json"
    temp = meta.with_suffix(".tmp")
    temp.write_text(json.dumps(source))
    os.replace(temp, meta)
    print(key, source["capacities"], flush=True)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("study", type=Path)
    p.add_argument("--wait", action="store_true")
    a = p.parse_args()
    cv2.setNumThreads(1)
    keys = set(read(a.study / "order.json"))
    while keys:
        for key in list(keys):
            pack = a.study / "packs" / key
            if (pack / "catalog-info.json").exists():
                seal(a.study, key)
                keys.remove(key)
            elif not a.wait:
                raise ValueError("Missing candidate catalog " + key)
        if keys:
            time.sleep(1)
