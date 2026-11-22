"""Compare a Flow Edge basis with the same basis plus photo-guided curve edits."""

import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

import cv2
import numpy as np

from features import FEATURE_NAMES, PhotoFields
from geometry import (MIN_LENGTH, Proposal, cleaned_points, path_samples, propose_edits,
                      propose_joins, propose_new_curves)
from selector import conflict_groups, solve

DEFAULT_WEIGHTS = Path(__file__).with_name("initial-weights.json")
ARMS = ("control", "expanded")


def read_json(path):
    return json.loads(path.read_bytes())


def write_json(path, payload):
    path.write_text(json.dumps(payload, indent=2, allow_nan=False) + "\n", encoding="utf-8")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def content_hash(program):
    return bytes(program["contentHash"]["bytes"]).hex()


def load_source(source):
    info = read_json(source / "source.json")
    crop = np.asarray(info["crop_xywh"], dtype=float)
    if crop.shape != (4,) or not np.all(np.isfinite(crop)) or min(crop[:2]) < 0 or min(crop[2:]) <= 0:
        raise ValueError("Expected a finite positive crop inside the oriented source photograph.")
    if info.get("fieldHeight", 100) != 100 or info.get("penWidthField", 0.4) != 0.4:
        raise ValueError("This comparison uses a 100-unit field height and 0.4-unit line width.")
    extent = np.array([100 * crop[2] / crop[3], 100.0])
    if digest(source / "photo.png") != info["photo_sha256"]:
        raise ValueError("The source photograph differs from source.json.")
    refs = read_json(source / "refs.json")["references"]
    base, hashes = [], []
    for index, reference in enumerate(refs, 1):
        file = f"contour-{index}.program.json"
        if reference.get("file", file) != file:
            raise ValueError(f"Reference {index} is not registered to {file}.")
        program_file = source / file
        program = read_json(program_file)
        program_hash = content_hash(program)
        width, height = (program["fieldExtent"][axis] for axis in ("width", "height"))
        if (program_hash != reference["programHash"]
                or not np.allclose(reference["referenceCrop"], crop, atol=1e-6, rtol=0)
                or not np.allclose([width, height], extent, atol=1e-6, rtol=0)):
            raise ValueError(f"Control program or registration mismatch at {file}.")
        if "programObject" in reference and digest(program_file) != reference["programObject"]:
            raise ValueError(f"Serialized control program hash mismatch at {file}.")
        hashes.append(program_hash)
        for native_index, stroke in enumerate(program["strokes"]):
            points = np.array([[p["x"], height - p["y"]] for p in stroke["path"]["points"]])
            if (not np.all(np.isfinite(points)) or np.any(points < -1e-6)
                    or np.any(points > extent + 1e-6)):
                raise ValueError(f"Out-of-field source stroke {native_index} in {file}.")
            points = cleaned_points(np.clip(points, 0, extent))
            if len(points) < 2 or path_samples(points)[1] < MIN_LENGTH:
                continue
            base.append(Proposal(f"base:{index}:{native_index}", "base", points,
                                 ((index, native_index),)))
    if not base:
        raise ValueError("No valid source paths are available for the matched control.")
    return info, crop, extent, base, hashes


def load_photo(source, features_dir, crop, extent):
    crop_file = source / "crop.png"
    grayscale = cv2.imread(str(crop_file), cv2.IMREAD_GRAYSCALE)
    if grayscale is None:
        raise ValueError("Cannot decode the registered crop.")
    if not np.allclose(grayscale.shape[::-1], crop[2:], atol=1, rtol=0):
        raise ValueError("The crop raster dimensions differ from source.json.")
    encoder = read_json(features_dir / "encoder.json")
    if digest(crop_file) != encoder["photoSHA256"]:
        raise ValueError("DINO features describe a different crop raster.")
    feature_file = features_dir / "photo-features.npz"
    feature_sha = digest(feature_file)
    if encoder.get("featuresSHA256", feature_sha) != feature_sha:
        raise ValueError("Photo feature arrays differ from the encoder receipt.")
    with np.load(feature_file, allow_pickle=False) as arrays:
        patches, cls = arrays["patches"], arrays["cls"]
    if (patches.ndim != 3 or min(patches.shape[:2]) < 2 or cls.shape != (patches.shape[-1],)
            or not np.all(np.isfinite(patches)) or not np.all(np.isfinite(cls))):
        raise ValueError("Invalid photo feature arrays.")
    if encoder.get("patchGridWH", list(reversed(patches.shape[:2]))) != list(reversed(patches.shape[:2])):
        raise ValueError("Photo feature array dimensions disagree with encoder.json.")
    return PhotoFields(grayscale, patches, cls, extent), encoder, feature_sha


def describe_bank(base, photo):
    bank = base + list(propose_joins(base))
    control_size = len(bank)
    bank.extend(propose_edits(base, photo))
    bank.extend(propose_new_curves(base, photo))
    features, cells, samples, lengths = [], [], [], []
    for proposal in bank:
        proposal.points = cleaned_points(proposal.points)
        points, length = path_samples(proposal.points)
        descriptors, coverage = photo.describe(points, length, proposal.join_gap, proposal.deformation)
        features.append(descriptors)
        cells.append(coverage)
        samples.append(points)
        lengths.append(length)
    groups = conflict_groups(bank, samples, lengths)
    return bank, control_size, np.asarray(features), cells, lengths, groups


def proposal_record(index, proposal, features, cells, length, hashes):
    return {
        "index": index,
        "id": proposal.identifier,
        "operator": proposal.operator,
        "parents": [{"referenceIndex": ref, "strokeIndex": stroke, "programHash": hashes[ref - 1]}
                    for ref, stroke in proposal.parents],
        "joinGapField": proposal.join_gap,
        "lengthField": length,
        "features": features.tolist(),
        "coveredCells": cells.tolist(),
        "details": proposal.details,
    }


def run_native(tool, geometry, photo_path, box, arm, crop, count):
    path = box / f"{arm}.geometry.json"
    prefix = box / arm
    write_json(path, geometry)
    subprocess.run([tool, "import", path, photo_path, prefix, "unused"],
                   stdout=subprocess.DEVNULL, check=True, timeout=180)
    valid = read_json(prefix.with_suffix(".validation.json"))
    program = read_json(prefix.with_suffix(".program.json"))
    if (not valid["nativeProgramDecodePassed"] or not valid["nativeCarrierRoundtripPassed"]
            or valid["strokeCount"] != count or len(program["strokes"]) != count
            or not {"preview", "plot", "edit"}.issubset(valid["geometryCapabilities"])):
        raise RuntimeError(f"Native {arm} failed capability, decode, or exact-count checks.")

    width, height = crop[2:]
    extent = np.array([100 * width / height, 100])
    actual_extent = [program["fieldExtent"][axis] for axis in ("width", "height")]
    if not np.allclose(actual_extent, extent, atol=1e-8, rtol=0):
        raise RuntimeError(f"Native {arm} field extent differs from the registered crop.")
    for expected, actual in zip(geometry["strokes"], program["strokes"]):
        points = np.array([[p["x"], 100 - p["y"]] for p in actual["path"]["points"]])
        expected_points = np.asarray(expected["points"]) * 100 / height
        if (actual["style"]["nominalLineWidth"] != 0.4 or points.shape != expected_points.shape
                or not np.allclose(points, expected_points, atol=1e-8, rtol=0)):
            raise RuntimeError(f"Native {arm} changed stroke geometry or line width.")
    with tempfile.TemporaryDirectory(dir=box) as temporary:
        readback = Path(temporary) / "readback.png"
        subprocess.run([tool, "render", prefix.with_suffix(".program.json"), readback],
                       stdout=subprocess.DEVNULL, check=True, timeout=120)
        png = prefix.with_suffix(".png")
        if png.read_bytes() != readback.read_bytes():
            raise RuntimeError(f"Native {arm} changed on readback rendering.")
    if content_hash(program) != valid["programHash"]:
        raise RuntimeError(f"Native {arm} validation receipt refers to a different program.")
    # Keep only the comparison artifacts needed by reviewers and diagnosis.
    for suffix in (".prepared.png", ".raster.json", ".drawing.json"):
        prefix.with_suffix(suffix).unlink(missing_ok=True)
    return {
        "programHash": content_hash(program),
        "nativePNGsha256": digest(png),
        "nativeRerenderIdentical": True,
        "nativeProgramDecodePassed": True,
        "geometryCapabilities": valid["geometryCapabilities"],
        "drawingReference": valid["drawingReference"],
        "carrierRoundTrip": True,
        "strokeCount": count,
        "penWidthField": 0.4,
        "lengthMM": valid["totalLengthFieldUnits"],
    }


def compare(source, feature_dir, tool, output, count, weights, seconds, relative_gap=0.005):
    if output.exists():
        raise FileExistsError(f"Use a fresh output directory: {output}")
    start = time.monotonic()
    info, crop, extent, base, hashes = load_source(source)
    photo, encoder, feature_sha = load_photo(source, feature_dir, crop, extent)
    bank, control_size, features, cells, lengths, groups = describe_bank(base, photo)
    provenance = [proposal_record(i, p, features[i], cells[i], lengths[i], hashes)
                  for i, p in enumerate(bank)]
    report = {
        "schemaVersion": 1, "count": count, "source": info["photo_sha256"],
        "cropXYWH": crop.tolist(), "cropSHA256": encoder["photoSHA256"],
        "fieldExtentWH": extent.tolist(), "penWidthField": 0.4,
        "inputProgramHashes": hashes, "featureNames": list(FEATURE_NAMES),
        "initialWeights": weights.tolist(), "encoder": encoder,
        "photoFeaturesSHA256": feature_sha, "normalization": photo.normalization(),
        "bankSize": len(bank), "controlBankSize": control_size,
        "bankOperators": dict(Counter(proposal.operator for proposal in bank)),
        "geometryConflictConstraints": len(groups),
        "buildSeconds": time.monotonic() - start,
        "solverTimeLimitSecondsPerArm": seconds, "requestedRelativeGap": relative_gap,
        "results": {},
    }

    output.parent.mkdir(parents=True, exist_ok=True)
    working = Path(tempfile.mkdtemp(prefix=f".{output.name}-", dir=output.parent))
    try:
        write_json(working / "proposal-features.json", provenance)
        control = None
        for arm, size in zip(ARMS, (control_size, len(bank))):
            selected, statistics = solve(count, size, features, cells, photo.cell_affinity,
                                         groups, weights, seconds, control, relative_gap)
            if arm == "control":
                control = selected
            scale = crop[3] / 100
            strokes = [{"points": np.clip(bank[i].points * scale, 0, crop[2:]).tolist()} for i in selected]
            fingerprint = hashlib.sha256(json.dumps(strokes, separators=(",", ":")).encode()).hexdigest()
            metadata = {
                "arm": arm, "featureNames": list(FEATURE_NAMES), "weights": weights.tolist(),
                "strokeCount": count, "inputProgramHashes": hashes,
                "checkpointSHA256": encoder["checkpointSHA256"],
                "selectionSHA256": fingerprint, "objective": statistics["objective"],
                "relativeGap": statistics["relativeGap"], "sourceCropSHA256": encoder["photoSHA256"],
            }
            geometry = {
                "width": crop[2], "height": crop[3],
                "sourceCrop": dict(zip(("x", "y", "width", "height"), crop.tolist())),
                "title": "Hand-weighted fixed-count portrait, " + arm,
                "description": "Native portrait program selected using shared photo features.",
                "curveHead": metadata,
                "strokes": strokes,
            }
            render_start = time.monotonic()
            statistics.update(run_native(tool, geometry, source / "photo.png", working, arm, crop, count))
            statistics["renderSeconds"] = time.monotonic() - render_start
            statistics["selected"] = selected
            statistics["selectedProposals"] = [provenance[i] for i in selected]
            statistics["operatorCounts"] = dict(Counter(bank[i].operator for i in selected))
            statistics["selectionSHA256"] = fingerprint
            report["results"][arm] = statistics
        report["totalSeconds"] = time.monotonic() - start
        write_json(working / "results.json", report)
        working.rename(output)
    finally:
        if working.exists():
            shutil.rmtree(working)
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Registered photo and native Flow Edge source pack")
    parser.add_argument("features", type=Path, help="Directory with crop-registered NPZ and encoder.json")
    parser.add_argument("native_tool", type=Path, help="Local native import/render CLI")
    parser.add_argument("output", type=Path, help="Fresh directory for the comparison artifacts")
    parser.add_argument("--count", type=int, required=True, help="The exact stroke count in both arms")
    parser.add_argument("--solver-seconds", type=float, default=3.0)
    parser.add_argument("--solver-relative-gap", type=float, default=0.005)
    parser.add_argument("--weights", type=Path, default=DEFAULT_WEIGHTS)
    args = parser.parse_args()
    if args.count < 1 or not np.isfinite(args.solver_seconds) or args.solver_seconds <= 0:
        parser.error("Count and solver time must be positive and finite.")
    if not np.isfinite(args.solver_relative_gap) or args.solver_relative_gap < 0:
        parser.error("Solver relative gap must be nonnegative and finite.")
    try:
        saved = read_json(args.weights)
        weights = np.array(saved["weights"], dtype=float)
        if (saved["featureNames"] != list(FEATURE_NAMES) or weights.shape != (len(FEATURE_NAMES),)
                or not np.all(np.isfinite(weights)) or min(weights[-2:]) < 0):
            raise ValueError("Weight schema mismatch or negative coverage reward.")
        report = compare(args.source.resolve(), args.features.resolve(), args.native_tool.resolve(),
                         args.output.resolve(), args.count, weights, args.solver_seconds, args.solver_relative_gap)
    except (ValueError, TypeError, IndexError, KeyError, OSError, RuntimeError, subprocess.SubprocessError) as error:
        parser.exit(1, f"curve head: {error}\n")
    print(json.dumps({arm: {key: report["results"][arm][key] for key in
                            ("objective", "relativeGap", "operatorCounts", "strokeCount")}
                      for arm in ARMS}))


if __name__ == "__main__":
    main()
