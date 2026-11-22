"""Pack editable stroke sequences, image measurements, and original review provenance."""

import argparse
import gzip
import hashlib
import json
import os
import time
import traceback
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import cv2
import numpy as np
from banks import (
    NAMES,
    WEIGHTS,
    Foreground,
    choose,
    make_bank,
    path_samples,
    read,
)
from curve_head import load_photo, load_source
from PIL import Image


def compact(candidate, extent, source):
    pts = candidate.proposed.points
    sample, _ = path_samples(pts, 0.20)
    uv = sample / extent
    inside = np.zeros(len(uv), dtype=bool)
    for field in ("eyeBox", "mouthBox"):
        box = source.get(field)
        if box is not None:
            x, y, w, h = box
            inside |= (
                (uv[:, 0] >= x)
                & (uv[:, 0] <= x + w)
                & (uv[:, 1] >= y)
                & (uv[:, 1] <= y + h)
            )
    # Thousandths of a millimeter are finer than the 0.4 mm nib; share the exact
    # quantized geometry between the measurements, renderer and future checkpoints.
    xy = np.rint(pts * 1000).astype(int)
    xy = np.clip(xy, 0, np.floor(extent * 1000).astype(int))
    xy = xy[np.r_[True, np.any(np.diff(xy, axis=0) != 0, axis=1)]]
    length = float(np.linalg.norm(np.diff(xy, axis=0), axis=1).sum() / 1000)
    return {
        "id": candidate.proposed.identifier,
        "op": candidate.proposed.operator,
        "xy": xy.ravel().tolist(),
        "length": round(length, 6),
        "facial": round(float(inside.mean()), 4),
        "f": [round(float(x), 5) for x in candidate.features],
    }


def build(trial, study, key, force=False):
    cv2.setNumThreads(1)
    directory = study / "packs" / key
    packed = directory / "catalog.json.gz"
    if not force and packed.exists() and (directory / "catalog-info.json").exists():
        return
    source, crop, extent, base, hashes = load_source(trial / "inputs" / key)
    alpha = np.asarray(Image.open(directory / "subject.png"))

    def fields():
        return load_photo(
            trial / "inputs" / key, trial / "features" / key, crop, extent
        )

    photo, enc, feature_digest = fields()
    domain = Foreground(alpha, extent, photo)
    paths = sorted(
        p
        for p in (directory / "guides").glob("*.json")
        if not p.name.startswith("context-")
    )
    bank, off, guides = make_bank(paths, crop, extent, base, photo, domain)
    order = {}
    for arm, n in (("off", off), ("on", len(bank))):
        ids, _ = choose(bank, n, domain, photo.cell_affinity, 2400)
        order[arm] = [int(i) for i in ids]
    all_ids = sorted(set(order["off"] + order["on"]))
    remap = {old: new for new, old in enumerate(all_ids)}
    curves = [compact(bank[i], extent, source) for i in all_ids]
    for arm in order:
        order[arm] = [remap[i] for i in order[arm]]
    del bank, domain
    photo, _, _ = fields()
    outside = Foreground(255 - alpha, extent, photo)
    paths = sorted((directory / "guides").glob("context-*.json"))
    context, total, background_guides = make_bank(
        paths, crop, extent, [], photo, outside, edits=False
    )
    seq, _ = choose(context, total, outside, photo.cell_affinity, 1200)
    order["background"] = list(range(len(curves), len(curves) + len(seq)))
    curves.extend(compact(context[i], extent, source) for i in seq)
    outline = {
        "case": key,
        "extent": extent.tolist(),
        "crop": crop.tolist(),
        "cropSHA256": source["cropSHA256"],
        "photoSHA256": source["photo_sha256"],
        "checkpoint": enc["checkpointSHA256"],
        "featuresSHA256": feature_digest,
        "maskSHA256": hashlib.sha256(
            (directory / "subject.png").read_bytes()
        ).hexdigest(),
        "nativeGuideHashes": hashes + guides + background_guides,
        "weights": dict(zip(NAMES, WEIGHTS)),
        "schema": "portrait-workshop-1",
    }
    raw = json.dumps(
        {**outline, "curves": curves, "order": order},
        separators=(",", ":"),
        allow_nan=False,
    ).encode()
    temp = packed.with_suffix(".tmp")
    temp.write_bytes(gzip.compress(raw, compresslevel=3, mtime=0))
    os.replace(temp, packed)
    meta = {
        **outline,
        "catalogSHA256": hashlib.sha256(raw).hexdigest(),
        "capacities": {k: len(v) for k, v in order.items()},
    }
    (directory / "catalog-info.json").write_text(json.dumps(meta))
    print("READY", key, meta["capacities"], flush=True)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("trial", type=Path)
    p.add_argument("study", type=Path)
    p.add_argument("--workers", type=int, default=4)
    p.add_argument("--wait-guides", action="store_true")
    p.add_argument("--keys", nargs="+")
    a = p.parse_args()
    keys = a.keys or read(a.study / "order.json")
    errors = []
    with ProcessPoolExecutor(a.workers) as pool:
        pending = list(keys)
        running = {}
        while pending or running:
            for k in pending[:]:
                directory = a.study / "packs" / k
                if (directory / "guides-ready.json").exists():
                    running[pool.submit(build, a.trial, a.study, k)] = k
                    pending.remove(k)
                elif not a.wait_guides:
                    errors.append((k, "guides missing"))
                    pending.remove(k)
            for f, k in list(running.items()):
                if f.done():
                    try:
                        f.result()
                    except Exception as e:
                        errors.append((k, str(e)))
                        print(k, traceback.format_exc(), flush=True)
                    del running[f]
            if pending or running:
                time.sleep(2)
    if errors:
        raise SystemExit(str(errors))
