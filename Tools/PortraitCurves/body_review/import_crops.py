#!/usr/bin/env python3
"""Create a new registered cohort from a directory of already-framed portrait photos."""
import argparse
import os
from pathlib import Path
import tempfile

from PIL import Image, ImageOps
from base import file_hash, publish_json


def register(source, target):
    if target.exists():
        raise ValueError(f"Choose a new corpus directory: {target}")
    images = sorted(p for p in source.iterdir() if p.is_file() and
                    p.suffix.lower() in {".png", ".jpg", ".jpeg", ".webp", ".tif", ".tiff"})
    if not images:
        raise ValueError("No supported images found.")
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target.parent) as staging:
        corpus = Path(staging) / "cohort"
        cases = []
        for index, photo in enumerate(images, 1):
            key = f"p{index:03}"
            folder = corpus / "inputs" / key
            folder.mkdir(parents=True)
            with Image.open(photo) as raw:
                rgb = ImageOps.exif_transpose(raw).convert("RGB")
            original = rgb.size
            rgb.thumbnail((1200, 1200), Image.Resampling.LANCZOS)
            if min(rgb.size) < 128:
                raise ValueError(f"{photo.name}: short side below the artist's 128-pixel minimum")
            crop = folder / "crop.png"
            rgb.save(crop)
            digest = file_hash(crop)
            case = {"caseId": key, "cropSHA256": digest, "cropXYWH": [0, 0, *rgb.size],
                    "originalSize": list(original), "sourceOrientation": "up"}
            cases.append(case)
            publish_json(folder / "source.json", {**case, "id": key, "title": photo.stem,
                         "photo_sha256": file_hash(photo), "sourceFilename": photo.name,
                         "normalizedSize": list(rgb.size), "crop_xywh": case["cropXYWH"]})
        publish_json(corpus / "cohort.json", {"count": len(cases), "cases": cases})
        os.rename(corpus, target)
    print(f"Registered {len(cases)} source photos under {target}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("target", type=Path)
    args = parser.parse_args()
    register(args.source.expanduser().resolve(), args.target.expanduser().resolve())
