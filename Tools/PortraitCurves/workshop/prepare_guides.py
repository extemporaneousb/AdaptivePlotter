"""Prepare registered local Flow Edge proposals and subject masks for an interactive review."""

import argparse
import json
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import cv2
import numpy as np
from PIL import Image
from scipy.ndimage import distance_transform_edt


def read(path):
    return json.loads(path.read_bytes())


def mask_subject(alpha, source, landmarks):
    x, y, w, h = source["crop_xywh"]
    n, labels, stats, _ = cv2.connectedComponentsWithStats(
        (alpha >= 128).astype(np.uint8)
    )
    if n < 2:
        raise ValueError("No person in registered crop")
    box = landmarks.get("boundingBox")
    label = 0
    if box:
        col = int(np.clip(box["x"] + box["width"] / 2 - x, 0, w - 1))
        row = int(np.clip(box["y"] + box["height"] / 2 - y, 0, h - 1))
        label = int(labels[row, col])
    method = (
        "component containing face center"
        if label
        else "largest detected person component"
    )
    if not label:
        label = 1 + int(stats[1:, -1].argmax())
    if n == 2:
        return alpha, method
    nearest = distance_transform_edt(
        labels == 0, return_distances=False, return_indices=True
    )
    return np.where(labels[tuple(nearest)] == label, alpha, 0).astype(np.uint8), method


def windows(mask, source, scales, prefix):
    x, y, w, h = source["crop_xywh"]
    jobs = []
    for span, step in scales:
        side = round(h * span / 100)
        stride = max(1, round(h * step / 100))
        tw, th = min(w, side), min(h, side)

        def starts(size, length):
            return sorted({min(v, size - length) for v in range(0, size, stride)})

        for yy in starts(h, th):
            for xx in starts(w, tw):
                if mask[yy : yy + th, xx : xx + tw].mean() >= 0.06:
                    jobs.append(
                        {
                            "name": f"{prefix}{span:02}-{xx:03}-{yy:03}",
                            "rect": [x + xx, y + yy, tw, th],
                        }
                    )
    return jobs


def prepare(trial, study, key):
    base = trial / "inputs" / key
    dest = study / "packs" / key
    dest.mkdir(parents=True, exist_ok=True)
    if (dest / "guides-ready.json").exists():
        return
    source = read(base / "source.json")
    pgm = dest / "person.pgm"
    subprocess.run(
        [study / "tools/PersonMask", base / "photo.png", pgm],
        check=True,
        stdout=subprocess.DEVNULL,
    )
    x, y, w, h = source["crop_xywh"]
    with Image.open(pgm) as original:
        alpha = np.asarray(
            original.resize(
                tuple(source["originalSize"]), Image.Resampling.BILINEAR
            ).crop((x, y, x + w, y + h))
        )
    pgm.unlink()
    landmarks = base / "landmarks.json"
    matte, method = mask_subject(
        alpha, source, read(landmarks) if landmarks.exists() else {}
    )
    Image.fromarray(matte).save(dest / "subject.png")
    subject = matte >= 128
    jobs = windows(subject, source, [(52, 39), (31, 23), (19, 14)], "")
    jobs += windows(~subject, source, [(101, 100), (39, 31)], "context-")
    jobs_file = dest / "jobs.json"
    jobs_file.write_text(json.dumps(jobs))
    guides = dest / "guides"
    guides.mkdir(exist_ok=True)
    subprocess.run(
        [study / "tools/DenseGuides", base / "photo.png", jobs_file, guides], check=True
    )
    assert all((guides / (job["name"] + ".json")).exists() for job in jobs)
    (dest / "guides-ready.json").write_text(
        json.dumps(
            {
                "maskMethod": method,
                "subjectFraction": float(subject.mean()),
                "jobs": len(jobs),
                "cropSHA256": source["cropSHA256"],
            }
        )
    )
    print(key, len(jobs), method, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trial", type=Path)
    parser.add_argument("study", type=Path)
    parser.add_argument("--workers", type=int, default=3)
    parser.add_argument("--keys", nargs="+")
    args = parser.parse_args()
    keys = args.keys or [x["caseId"] for x in read(args.trial / "cohort.json")["cases"]]
    with ThreadPoolExecutor(args.workers) as pool:
        futures = {k: pool.submit(prepare, args.trial, args.study, k) for k in keys}
        errors = []
        for k, future in futures.items():
            try:
                future.result()
            except Exception as e:
                errors.append((k, str(e)))
                print(k, "FAILED", str(e), flush=True)
    if errors:
        raise SystemExit(str(errors))
