#!/usr/bin/env python3
"""Freeze the fixed local contour cohort into legacy-compatible input packs."""

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
from io import BytesIO
from itertools import combinations
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from PIL import Image, ImageChops, ImageOps


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read_json(path):
    return json.loads(path.read_bytes())


def write_json(path, data, *, pretty=True):
    layout = {"indent": 2} if pretty else {"separators": (",", ":")}
    path.write_text(json.dumps(data, **layout) + "\n", encoding="utf-8")


def verified_object(root, digest):
    data = (root / digest).read_bytes()
    if sha(data) != digest:
        raise ValueError(f"Object digest mismatch for {digest}")
    return data


def source_crop(program):
    value = program["source"]["sourceIdentifier"]
    return tuple(map(float, re.search(r"crop=\(([^)]+)\)", value)[1].split(",")))


def validate_program(base, receipt, photo_digest, crop):
    if receipt["extra"]["sourceSHA256"] != photo_digest or not (
        receipt["nativeProgramDecodePassed"] and receipt["nativeCarrierRoundtripPassed"]
    ):
        raise ValueError("Native base validation receipt does not bind the source")
    program = read_json(base)
    field = program["fieldExtent"]
    _, _, width, height = crop
    if not (source_crop(program) == tuple(crop) and field["height"] == 100
            and abs(field["width"] - 100 * width / height) < 1e-8):
        raise ValueError("Native base does not use the exact source crop and 100 mm field")
    program_hash = bytes(program["contentHash"]["bytes"]).hex()
    if program_hash != receipt["programHash"]:
        raise ValueError("Native base program hash differs from receipt")
    for stroke in program["strokes"]:
        points = stroke["path"]["points"]
        if (stroke["style"]["nominalLineWidth"] != 0.4 or len(points) < 2
                or any(not 0 <= point["x"] <= field["width"]
                       or not 0 <= point["y"] <= field["height"] for point in points)):
            raise ValueError("Native base stroke width or geometry is invalid")
    return program, {
        "programHash": program_hash, "recordDigest": receipt["drawingReference"]["digest"],
        "referenceCrop": list(source_crop(program)), "file": base.name,
        "programObject": sha(base.read_bytes()),
    }


def exact_crop(fractions, size):
    def stable(start_fraction, stop_fraction, total):
        origin = round(start_fraction * total)
        span = round(stop_fraction * total) - origin
        # Use nearby integers that survive Vision's normalized CGRect integral crop.
        possible = []
        for x in range(max(0, origin - 4), min(total, origin + 5)):
            for w in range(max(1, span - 4), min(total - x + 1, span + 5)):
                fraction = x / total
                start = fraction * total
                width = min(w / total, 1 - fraction) * total
                if math.floor(start) == x and math.ceil(start + width) == x + w:
                    possible.append((abs(x - origin) + abs(w - span), x, w))
        _, x, w = min(possible)
        return x, w

    left, top, right, bottom = fractions
    x, w = stable(left, right, size[0])
    y, h = stable(top, bottom, size[1])
    return [x, y, w, h]


def landmark_box(analysis, crop, kinds):
    if not analysis:
        return None
    x, y, w, h = crop
    points = [(p["x"], p["y"]) for region in analysis["regions"] if region["kind"] in kinds
              for p in region["points"]]
    if not points or any(not (x <= px <= x + w and y <= py <= y + h) for px, py in points):
        return None
    xs, ys = zip(*points)
    tight_width = max(xs) - min(xs)
    tight_height = max(ys) - min(ys)
    padding = max(5, 0.15 * max(tight_width, tight_height))
    l, t = max(x, min(xs) - padding), max(y, min(ys) - padding)
    r, b = min(x + w, max(xs) + padding), min(y + h, max(ys) + padding)
    return [(l - x) / w, (t - y) / h, (r - l) / w, (b - t) / h]


def prior_is_registered(prior, photo_digest, crop):
    try:
        for index in (1, 2):
            validate_program(prior / f"contour-{index}.program.json",
                             read_json(prior / f"contour-{index}.validation.json"),
                             photo_digest, crop)
        return True
    except ValueError:
        return False


def legacy_paths(program):
    extent = program["fieldExtent"]
    return [
        [[round(100 * p["x"] / extent["width"], 4),
          round(100 * (1 - p["y"] / extent["height"]), 4)]
         for p in stroke["path"]["points"]]
        for stroke in program["strokes"]
    ]


def validate_legacy_paths(program, paths):
    extent = program["fieldExtent"]
    for stroke, path in zip(program["strokes"], paths, strict=True):
        for point, (x, y) in zip(stroke["path"]["points"], path, strict=True):
            if not (abs(x - 100 * point["x"] / extent["width"]) <= 0.000051
                    and abs(y - 100 * (1 - point["y"] / extent["height"])) <= 0.000051):
                raise ValueError("Normalized contour differs from the native program")


def prepare(case, args):
    case_id = case["caseId"]
    destination = args.output / "inputs" / case_id
    objects = args.library / "objects/sha256"
    rec_digest = case["recordDigest"]
    record_bytes = verified_object(objects, rec_digest)
    record = json.loads(record_bytes)
    original = record["original"]
    photo_digest = original["object"]
    original_bytes = verified_object(objects, photo_digest)
    capture_digest = (record.get("captureFacts") or {}).get("object")
    capture_bytes = verified_object(objects, capture_digest) if capture_digest else None
    capture = json.loads(capture_bytes) if capture_bytes else {}
    capture_declared_hash = capture.get("sourceSHA256", capture.get("imageSHA256"))
    if capture_declared_hash and capture_declared_hash != photo_digest:
        raise ValueError(f"Capture facts do not identify original {case_id}")
    with Image.open(BytesIO(original_bytes)) as image:
        if image.format != "PNG":
            raise ValueError("This cohort requires original PNG bytes")
        upright = ImageOps.exif_transpose(image).convert("RGB")
    prior = args.pilot / "inputs" / case["priorPack"] if "priorPack" in case else None
    prior_source = read_json(prior / "source.json") if prior else {}
    if prior and prior_source["photo_sha256"] != photo_digest:
        raise ValueError("Prior pack and catalog refer to different original photos")
    crop = prior_source["crop_xywh"] if prior else exact_crop(case["cropFractionsLTRB"], upright.size)
    x, y, w, h = crop
    if not destination.exists():
        with tempfile.TemporaryDirectory(dir=destination.parent, prefix=f".{case_id}-") as scratch:
            stage = Path(scratch) / "pack"
            stage.mkdir()
            (stage / "photo.png").write_bytes(original_bytes)
            (stage / "photo.record.json").write_bytes(record_bytes)
            if capture_bytes:
                (stage / "capture-facts.json").write_bytes(capture_bytes)
            upright.crop((x, y, x + w, y + h)).save(stage / "crop.png")

            cached = prior and prior_is_registered(prior, photo_digest, crop)
            references = []
            backend = "archived native pilot" if cached else "local native Flow Edge"
            landmarks = None
            if not cached:
                native = Path(scratch) / "native"
                result = subprocess.run([str(args.native), str(stage / "photo.png"), str(native), *map(str, crop)],
                                        capture_output=True, text=True)
                if result.returncode:
                    raise RuntimeError(result.stderr[:3000])
                landmarks = read_json(native / "rich.landmarks.json")

            for index, mode in enumerate(("rich", "clean"), 1):
                prefix = prior / f"contour-{index}" if cached else native / mode
                stem = stage / f"contour-{index}"
                for suffix in ("program.json", "validation.json", "recipe.json", "png"):
                    old = Path(f"{prefix}.{suffix}")
                    if old.is_file():
                        shutil.copyfile(old, Path(f"{stem}.{suffix}"))
                receipt = read_json(Path(f"{stem}.validation.json"))
                program, reference = validate_program(Path(f"{stem}.program.json"), receipt, photo_digest, crop)
                reference["origin"] = f"{backend} {mode}"
                reference["paths"] = legacy_paths(program)
                references.append(reference)
            if landmarks:
                write_json(stage / "landmarks.json", landmarks)
            write_json(stage / "refs.json", {
                "coordinateSystem": "0 to 100 on each axis, top-left of crop",
                "references": references,
            }, pretty=False)
            source = {
                "id": case_id, "caseId": case_id, "title": case.get("title", prior_source.get("title")),
                "crop_xywh": crop, "photo_sha256": photo_digest,
                "cropSHA256": sha((stage / "crop.png").read_bytes()),
                "sourceOrientation": original["orientation"], "originalSize": list(upright.size),
                "photoRecord": {**record["ref"], "digest": rec_digest},
                "captureSessionID": capture.get("captureSessionID"),
                "captureTime": record["acquired"].get("time", {}).get("wallTime"),
                "eyeBox": prior_source.get("eyeBox") if prior else landmark_box(
                    landmarks, crop, {"leftEye", "rightEye", "leftEyebrow", "rightEyebrow"}),
                "mouthBox": prior_source.get("mouthBox") if prior else landmark_box(
                    landmarks, crop, {"innerLips", "outerLips"}),
                "featureBoxProvenance": "pilot annotation" if prior else "Vision, may be unavailable or refer to another visible face",
                "penWidthField": 0.4, "penWidthMM": 0.4, "fieldHeight": 100, "strokeCeiling": 200,
                "nativeBackend": backend,
                "references": [{k: v for k, v in r.items() if k != "paths"} for r in references],
            }
            if prior:
                source["previousPack"] = case["priorPack"]
                source["sourceSelectionReason"] = prior_source.get("sourceSelectionReason")
            write_json(stage / "source.json", source)
            write_json(stage / "pack-validation.json", {
                "id": case_id, "sourceSHA256": photo_digest, "originalPhotoVerified": True,
                "captureSessionID": source["captureSessionID"],
                "nativePreparationCrop": dict(zip(("x", "y", "width", "height"), crop)),
                "referencePathCounts": [len(r["paths"]) for r in references],
                "penOverFieldHeight": 0.004, "nativeZipReadback": True,
            })
            os.rename(stage, destination)

    source = read_json(destination / "source.json")
    if (source["photo_sha256"] != photo_digest
            or sha((destination / "photo.png").read_bytes()) != photo_digest):
        raise ValueError("Published photo bytes differ from original")
    if source["crop_xywh"] != crop:
        raise ValueError("Published crop differs from the current selection. Use a fresh output directory.")
    with Image.open(destination / "crop.png") as clipped:
        if ImageChops.difference(upright.crop((x, y, x + w, y + h)), clipped.convert("RGB")).getbbox():
            raise ValueError("Published crop pixels differ from the registered original")
    pixel_digest = sha(upright.tobytes())
    tiny = upright.convert("L").resize((17, 16), Image.Resampling.LANCZOS).tobytes()
    pixel_pairs = (row * 17 + column for row in range(16) for column in range(16))
    signature = sum((tiny[i] > tiny[i + 1]) << bit for bit, i in enumerate(pixel_pairs))
    paths = read_json(destination / "refs.json")["references"]
    if len(paths) != 2 or len({ref["programHash"] for ref in paths}) != 2:
        raise ValueError("Expected two distinct baseline references")
    for index, reference in enumerate(paths, 1):
        program_path = destination / f"contour-{index}.program.json"
        receipt = read_json(destination / f"contour-{index}.validation.json")
        program, ref = validate_program(program_path, receipt, photo_digest, crop)
        if (ref["programHash"] != reference["programHash"]
                or ref["programObject"] != reference["programObject"]
                or ref["programObject"] != source["references"][index - 1]["programObject"]):
            raise ValueError("Published program differs from declared program object")
        validate_legacy_paths(program, reference["paths"])
    result = {
        "caseId": case_id, "title": source["title"], "split": case["split"],
        "group": case["group"], "subjectGroup": case["subjectGroup"],
        "captureSessionID": capture.get("captureSessionID"),
        "captureTime": record["acquired"].get("time", {}).get("wallTime"),
        "photoRecordDigest": rec_digest, "captureFactsDigest": capture_digest,
        "sourceSHA256": photo_digest, "orientedRGBSHA256": pixel_digest,
        "cropSHA256": sha((destination / "crop.png").read_bytes()), "cropXYWH": crop,
        "sourceOrientation": original["orientation"], "originalSize": list(upright.size),
        "baselineBackend": source.get("nativeBackend", "archived native pilot"),
        "baselineProgramHashes": [ref["programHash"] for ref in paths],
        "baselineProgramSHA256s": [ref["programObject"] for ref in paths],
        "baselineStrokeCounts": [len(ref["paths"]) for ref in paths],
        "priorPilotPack": case.get("priorPack"),
        "visibleChallenges": case.get("visibleChallenges"),
    }
    return result, signature


def summarize(values, args):
    values.sort(key=lambda value: value[0]["caseId"])
    cases = [value[0] for value in values]
    known = [case["captureSessionID"] for case in cases if case["captureSessionID"] is not None]
    if not (len({case["sourceSHA256"] for case in cases}) == len(cases)
            == len({case["orientedRGBSHA256"] for case in cases}) and len(set(known)) == len(known)):
        raise ValueError("Exact original, decoded pixel or known camera session duplicated")
    known_pilot = {read_json(p)["photo_sha256"] for p in (args.pilot / "inputs").glob("*/source.json")}
    if any(case["sourceSHA256"] in known_pilot for case in cases if case["split"] != "comparison"):
        raise ValueError("A train or holdout photo is present in the earlier pilot")
    train_groups = {case["group"] for case in cases if case["split"] == "train"}
    holdout_groups = {case["group"] for case in cases if case["split"] == "holdout"}
    if train_groups & holdout_groups:
        raise ValueError("A capture appearance block straddles train and holdout")
    near = [
        {"first": a["caseId"], "second": b["caseId"], "dHashDistanceOf256": (ha ^ hb).bit_count()}
        for (a, ha), (b, hb) in combinations(values, 2) if (ha ^ hb).bit_count() <= 34
    ]
    result = {
        "cases": cases,
        "count": len(cases),
        "libraryKind": "local Portrait Studio CAS, source records opened read-only",
        "basisFieldHeightMM": 100,
        "basisStrokeWidthAtThatScaleMM": 0.4,
        "knownDistinctCaptureSessionCount": len(known),
        "unknownCaptureSessionCount": len(cases) - len(known),
        "confirmedTrainHoldoutBlockIntersection": sorted(train_groups & holdout_groups),
        "nearDuplicateScreen": {
            "criterion": "17x16 luminance difference hash, full upright photo, flag Hamming distance <=34 of 256",
            "pairs": near,
            "limits": "Scene-sensitive screen. Distinct frame hashes and capture IDs alone do not establish independence."
        },
        "annotation": {
            "group": "Coarse capture-appearance block from retained times and source thumbnails; provisional when timestamps are missing.",
            "subjectGroup": "Provisional visual alias for the intended subject. Same person can recur across sessions. Aliases are not verified identities.",
            "split": "30 train and 10 holdout original-photo cases missing from the earlier pilot input hashes, plus 10 previously assessed pilot comparison cases excluded from fit.",
            "population": "Curated convenience sample of a few recurring people, predominantly one adult, from existing local captures. Held-out capture blocks can share people with train. No unseen-identity or population claim.",
            "photoSelection": "Sources selected from contact sheets for pose, hand, glasses, expression, and upper-body variation. Earlier candidate scores were not used to choose the 40 additions.",
        },
    }
    with tempfile.TemporaryDirectory(dir=args.output, prefix=".cohort-building-") as scratch:
        path = Path(scratch) / "cohort.json"
        write_json(path, result)
        os.replace(path, args.output / "cohort.json")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--native", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True, help="write inputs and cohort.json here")
    parser.add_argument("--selection", type=Path, required=True)
    parser.add_argument("--library", type=Path,
                        default=Path.home() / "Library/Application Support/PortraitStudio/DrawingLibrary")
    parser.add_argument("--pilot", type=Path, default=Path.home() / "Documents/Portrait-Six-Candidate-Pilot-2026-11-18")
    parser.add_argument("--jobs", type=int, default=2)
    args = parser.parse_args()
    (args.output / "inputs").mkdir(parents=True, exist_ok=True)
    cases = read_json(args.selection)["cases"]
    identifiers = [case["caseId"] for case in cases]
    if len(set(identifiers)) != len(identifiers) or any(
        not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*", case_id) for case_id in identifiers
    ):
        raise ValueError("Selection case IDs must be unique and safe directory names")
    values = []
    failures = []
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        jobs = {pool.submit(prepare, case, args): case["caseId"] for case in cases}
        for future in as_completed(jobs):
            case_id = jobs[future]
            try:
                value = future.result()
                values.append(value)
                print(f"{case_id} ready {value[0]['baselineStrokeCounts']}", flush=True)
            except Exception as error:
                failures.append(case_id)
                print(f"{case_id} {type(error).__name__}: {error}", flush=True)
    if failures:
        raise SystemExit(f"Incomplete inputs for {', '.join(sorted(failures))}")
    summarize(values, args)


if __name__ == "__main__":
    main()
