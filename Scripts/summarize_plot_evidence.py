#!/usr/bin/env python3
"""Read-only aggregate of completed v4 drawing records. No camera, device, or network access."""

import argparse
import base64
from collections import Counter
import hashlib
import json
import math
from pathlib import Path
import re
import statistics


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def payload(path, version, key):
    envelope = json.loads(path.read_bytes())
    require(envelope["schemaVersion"] == version, "unsupported archive version")
    data = base64.b64decode(envelope["payload"], validate=True)
    require(hashlib.sha256(data).hexdigest() == envelope[key], "index checksum mismatch")
    return json.loads(data)


def checked_blob(directory, digest, suffix):
    require(re.fullmatch("[a-f0-9]{64}", digest), "invalid object name")
    path = directory / (digest + suffix)
    require(not directory.is_symlink() and not path.is_symlink() and path.is_file(), "missing or linked object")
    data = path.read_bytes()
    require(hashlib.sha256(data).hexdigest() == digest, "object checksum mismatch")
    return data


def scales(intent):
    context = intent["context"]
    extent = context["program"]["fieldExtent"]
    placement = intent["plan"]["placement"]
    matrix = context["registration"]["cameraFromMachine"]
    a, b, c, d = (matrix[k] for k in ("m11", "m12", "m21", "m22"))
    pixels = math.sqrt(abs(a * d - b * c))
    w, h, scale = extent["width"], extent["height"], placement["uniformScale"]
    require(all(math.isfinite(v) and v > 0 for v in (pixels, w, h, scale)), "invalid scale")
    width, height = w * scale, h * scale
    if geometry := placement.get("cameraGeometry"):
        require(geometry["cameraFromMachine"] == matrix, "registration mismatch")
        # For DrawingCameraGeometry's correction K, |K u| = |A R90 u| / sqrt(|det A|).
        # Measure edge lengths after the recorded rotation. Never regenerate paths.
        cs, sn = math.cos(placement["rotationRadians"]), math.sin(placement["rotationRadians"])
        width *= math.hypot(b * cs - a * sn, d * cs - c * sn) / pixels
        height *= math.hypot(a * cs + b * sn, c * cs + d * sn) / pixels
    return w / h, width, height, pixels


def bounds(values):
    if not values:
        return None
    return dict(min=min(values), median=statistics.median(values), max=max(values))


def summarize(root):
    index = root / "DrawingEvidence" / "drawing-run-evidence-v1.json"
    archive = payload(index, 4, "payloadSHA256")
    materials = root / "DrawingMaterials" / "index-v1.json"
    profile_count = len(payload(materials, 1, "sha256")["records"]) if materials.exists() else None
    records = index.with_suffix(".json.records")
    media = index.with_suffix(".json.media")
    totals, sizes, plan_widths = Counter(), Counter(), Counter()
    ratios, widths, heights, projections = [], [], [], []
    seen = set()
    for ref in archive["records"]:
        row = json.loads(checked_blob(records, ref["sha256"], ".json"))
        require(row["recordID"]["rawValue"] == ref["id"] and ref["id"] not in seen, "record identity mismatch")
        seen.add(ref["id"])
        if "completed" not in row["executionDisposition"]:
            continue
        totals["completed"] += 1
        if plan := row["plan"].get("executionPlan"):
            require(plan["contentHash"] == row["plan"]["contentHash"], "plan mismatch")
            nominal = {s["style"]["nominalLineWidth"] for s in plan["strokes"]}
            require(all(math.isfinite(w) and w > 0 for w in nominal), "invalid nominal width")
            plan_widths[str(next(iter(nominal))) if len(nominal) == 1 else "mixed"] += 1
        if row["role"] != 3:  # BorderValidationEvidenceRole.ordinaryDrawing
            continue
        totals["ordinary"] += 1
        if not (attempt := row.get("attemptEvidence")):
            continue
        intent = attempt["intent"]
        ctx = intent["context"]
        program = ctx["program"]
        require(intent["role"] == 3 and intent["runID"] == row["runID"] and intent["plan"] == plan and
                program["contentHash"] == row["program"]["contentHash"] == plan["sourceProgramContentHash"],
                "attempt mismatch")
        ratio, width, height, pixels = scales(intent)
        ratios.append(ratio)
        widths.append(width)
        heights.append(height)
        projections.append(pixels * max(s["style"]["nominalLineWidth"] for s in program["strokes"]))
        totals["selected_profile"] += int(ctx.get("materialProfile") is not None)
        totals["camera_corrected"] += int(bool(plan["placement"].get("cameraGeometry")))
        totals["with_terminal_frames"] += int(bool(attempt["terminalFrames"]))
        for sample in attempt["terminalFrames"]:
            frame = sample["frame"]
            data = checked_blob(media, frame["frameSHA256"], ".pixels")
            require(len(data) == sample["byteCount"] == frame["height"] * frame["rowBytes"], "frame length mismatch")
            require(type(frame["width"]) is int and type(frame["height"]) is int, "invalid dimensions")
            sizes[f"{frame['width']}x{frame['height']}"] += 1
            totals["live_terminal_frames"] += int("live" in sample["source"])

    return {
        "archive_revision": int(archive["revision"]),
        "terminal_records": len(seen),
        "completed": totals["completed"],
        "completed_plans_by_nominal_width_mm": dict(plan_widths),
        "material_revisions_on_file": profile_count,
        "ordinary_completed": totals["ordinary"],
        "ordinary_completed_with_intent": {
            "count": len(widths),
            "camera_corrected": totals["camera_corrected"],
            "with_selected_profile": totals["selected_profile"],
            "authored_aspect": bounds(ratios),
            "controller_width_mm": bounds(widths),
            "controller_height_mm": bounds(heights),
            "widest_nominal_line_reference_px": bounds(projections),
            "with_terminal_frames": totals["with_terminal_frames"],
            "verified_terminal_frame_bytes_by_size": dict(sizes),
            "live_terminal_frames": totals["live_terminal_frames"],
        },
        "limits": "Commanded field edges and nominal camera projections only. Frame checksums cannot establish ink or physical scale.",
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path.home() / "Library/Application Support/AdaptivePlotter")
    try:
        print(json.dumps(summarize(parser.parse_args().root), indent=2, allow_nan=False))
    except (OSError, KeyError, ValueError, TypeError, OverflowError) as error:
        parser.error(f"No complete summary. Check archive version, checksums and media ({type(error).__name__}).")
