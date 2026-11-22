"""Independently bind finished portrait pairs to their carriers and source crops."""

import argparse
from collections import Counter
from hashlib import sha256
from io import BytesIO
import json
import math
from pathlib import Path
import sys
import tempfile
from zipfile import ZipFile

import numpy as np
from PIL import Image, ImageOps
from scipy.spatial import cKDTree

from features import GRID
from geometry import cleaned_points, path_samples

# Reuse the independent canonical program encoder, not the Swift verifier.
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "DrawingExchange"))
from reader import program_digest

ARMS = ("control", "expanded")
OPERATORS = ("base", "join", "move", "trim", "new")
PRODUCER = "adaptiveplotter.portrait-curve-head"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sha(raw):
    return sha256(raw).hexdigest()


def crop_values(rect):
    return [rect[key] for key in ("x", "y", "width", "height")]


def read(path):
    return json.loads(path.read_bytes())


def pixels(raw, mode):
    with Image.open(BytesIO(raw)) as image:
        image.verify()
    with Image.open(BytesIO(raw)) as image:
        return np.asarray(ImageOps.exif_transpose(image).convert(mode))


def manifest(raw):
    pairs = [line.split("  ", 1) for line in raw.decode("utf-8").splitlines()]
    entries = {name: digest for digest, name in pairs}
    require(len(entries) == len(pairs), "Duplicate manifest entries.")
    return entries


def carrier_payload(path):
    with ZipFile(path) as carrier:
        members = carrier.namelist()
        require(len(members) == len(set(members)), "Duplicate ZIP entries.")
        assets = {name: carrier.read(name) for name in members}
    require(assets["bagit.txt"] == b"BagIt-Version: 1.0\nTag-File-Character-Encoding: UTF-8\n",
            "Wrong BagIt header.")
    payload = manifest(assets["manifest-sha256.txt"])
    tags = manifest(assets["tagmanifest-sha256.txt"])
    require(set(payload) == {name for name in assets if name.startswith("data/")},
            "BagIt payload closure mismatch.")
    require(set(tags) == {"bagit.txt", "manifest-sha256.txt"}
            and set(assets) == set(payload) | set(tags) | {"tagmanifest-sha256.txt"},
            "BagIt tag closure mismatch.")
    for name, digest in (payload | tags).items():
        require(sha(assets[name]) == digest, f"Wrong manifest digest for {name}.")
    return assets


def area_axis(image, size, axis):
    """Area-integrate a pixel raster onto a new number of evenly spaced cells."""
    image = np.moveaxis(image, axis, 0)
    limits = np.linspace(0, len(image), size + 1)
    indices = limits.astype(int)
    weights = (limits - indices).reshape((-1,) + (1,) * (image.ndim - 1))
    padded = np.concatenate([np.zeros_like(image[:1]), np.cumsum(image, axis=0)], axis=0)
    integral = padded[indices] + weights * image[np.minimum(indices, len(image) - 1)]
    return np.moveaxis(np.diff(integral, axis=0) * size / len(image), 0, axis)


def check_raster(prepared, raster, registered, cohort, source_to_input, input_to_field):
    geom = prepared["analysisGeometry"]
    crop = cohort["cropXYWH"]
    x, y, width, height = crop
    raster_h, raster_w = raster.shape
    require(crop_values(geom["crop"]) == crop, "Native prepared crop differs from registered crop.")
    require([geom["decodedWidth"], geom["decodedHeight"]] == cohort["originalSize"],
            "Native decoder resolution differs from this crop audit's source basis.")
    require((geom["rasterWidth"], geom["rasterHeight"]) == (raster_w, raster_h)
            and (prepared["width"], prepared["height"]) == (raster_w, raster_h),
            "Native raster dimensions differ from preparation record.")
    require(np.all(np.isfinite(raster) & (raster >= 0) & (raster <= 1))
            and np.array_equal(raster.ravel(), prepared["luminance"]),
            "Prepared pixel object differs from preparation receipt.")
    native_digest = sha(np.floor(raster * 255 + .5).astype(np.uint8).tobytes())
    provenance = prepared["provenance"].split("|")
    require(f"image={cohort['sourceSHA256']}" in provenance and f"raster={native_digest}" in provenance,
            "Native preparation source or quantized pixel digest disagrees.")
    require(np.allclose(source_to_input,
                        [raster_w / width, 0, -x * raster_w / width,
                         0, raster_h / height, -y * raster_h / height, 0, 0, 1],
                        atol=1e-9, rtol=0), "Native source-to-raster transform differs.")
    require(np.allclose(input_to_field, [100 * width / height / raster_w, 0, 0,
                                         0, -100 / raster_h, 100, 0, 0, 1],
                        atol=1e-9, rtol=0), "Native raster-to-field transform differs.")
    reference_luminance = registered @ np.array([.299, .587, .114]) / 255
    reference = area_axis(area_axis(reference_luminance, raster_h, 0), raster_w, 1)
    if geom["contrastApplied"]:
        reference = np.clip((reference - geom["contrastLow"]) /
                            (geom["contrastHigh"] - geom["contrastLow"]), 0, 1)
    # This comparison uses an independent RGB-to-gray conversion, so allow
    # the tonal differences from CoreGraphics' DeviceGray color conversion.
    correlation = float(np.corrcoef(raster.ravel(), reference.ravel())[0, 1])
    require(correlation >= .90, f"Prepared pixels do not match registered crop content: r={correlation:.4f}.")
    return correlation


def audit_carrier(out, arm, cohort, geometry, registered, expected_source, expected_program, validation):
    path = out / f"{arm}.zip"
    assets = carrier_payload(path)
    exchange = json.loads(assets["data/exchange.json"])
    require(exchange["kind"] == "drawing" and len(exchange["roots"]) == 1, "Not a standalone drawing carrier.")

    def record(kind, ref):
        name = f"data/{kind}s/{ref['issuer']}/{ref['revision']}/{kind}.json"
        data = assets[name]
        require(sha(data) == ref["digest"], f"Wrong {kind} reference digest.")
        return json.loads(data)

    def object_bytes(digest):
        data = assets[f"data/objects/sha256/{digest}"]
        require(sha(data) == digest, "Wrong object-address digest.")
        return data

    descriptors = {entry["object"]: entry for entry in exchange["assets"]}
    all_objects = [name.rsplit("/", 1)[1] for name in assets if name.startswith("data/objects/sha256/")]
    require(len(descriptors) == len(exchange["assets"]) and set(descriptors) == set(all_objects),
            "Wrong indexed object closure.")
    for digest, descriptor in descriptors.items():
        require(len(object_bytes(digest)) == descriptor["byteLength"], "Wrong indexed object length.")
    root = exchange["roots"][0]
    require(root == validation["drawingReference"], "Unexpected carrier drawing revision.")
    drawing = record("drawing", root)
    require(drawing["producer"]["id"] == PRODUCER
            and drawing["representation"]["programHash"] == validation["programHash"],
            "Unexpected carrier drawing producer or program.")
    require(object_bytes(drawing["representation"]["object"]) == expected_program,
            "Carrier did not preserve original native program bytes.")
    producer_path = out / f"{arm}.producer.json"
    packed_producer = object_bytes(drawing["producer"]["record"])
    require(packed_producer == producer_path.read_bytes(), "Carrier did not preserve original producer bytes.")
    producer = json.loads(packed_producer)
    require(producer["profile"] == PRODUCER + "/1"
            and producer["geometrySHA256"] == sha((out / f"{arm}.geometry.json").read_bytes())
            and producer["curveHead"] == geometry["curveHead"]
            and crop_values(producer["sourceCrop"]) == cohort["cropXYWH"]
            and producer["photoSHA256"] == cohort["sourceSHA256"],
            "Packed producer does not bind expected geometry, head, crop and source.")
    version = drawing["input"]
    require(version["state"] == "present", "Drawing is missing its prepared input.")
    inp = record("input", version["ref"])
    original = record("photo", inp["photo"])["original"]
    require(original["object"] == cohort["sourceSHA256"]
            and object_bytes(original["object"]) == expected_source,
            "Carrier did not preserve the registered source photo bytes.")
    prep = json.loads(object_bytes(inp["preparation"]["record"]))
    for op in inp["operations"]:
        if op["kind"] in ("crop", "scale", "contrast"):
            require(json.loads(object_bytes(op["parameters"]["object"])) == prep["analysisGeometry"],
                    "Packed input operation differs from preparation record.")
    require({"crop", "scale"} <= {op["kind"] for op in inp["operations"]},
            "Required framing operations are missing.")
    layout = inp["raster"]["arrayLayout"]
    require(layout["dtype"] == "float64" and layout["byteOrder"] == "little"
            and layout["layout"] == "row-major" and inp["mask"]["state"] == "none",
            "Unexpected prepared raster profile.")
    raw_raster = object_bytes(inp["raster"]["object"])
    raster = np.frombuffer(raw_raster, dtype="<f8").reshape(layout["shape"])
    r = check_raster(prep, raster, registered, cohort, inp["sourceToInput"], inp["inputToField"])
    return {"carrierSHA256": sha(path.read_bytes()), "rasterSHA256": sha(raw_raster),
            "preparedPixelCorrelation": r, "programObjectSHA256": sha(expected_program),
            "producerObjectSHA256": sha(packed_producer)}


def source_paths(source, cohort):
    paths = []
    for i, (expected_hash, expected_blob) in enumerate(zip(
            cohort["baselineProgramHashes"], cohort["baselineProgramSHA256s"]), 1):
        data = (source / f"contour-{i}.program.json").read_bytes()
        native = json.loads(data)
        require(sha(data) == expected_blob and program_digest(native) == expected_hash,
                "Flow Edge source program differs from cohort.")
        paths.append([cleaned_points(np.array([[p["x"], 100 - p["y"]] for p in stroke["path"]["points"]]))
                      for stroke in native["strokes"]])
    return paths


def audit_proposal(record, points, paths, input_hashes, original):
    operator = record["operator"]
    require(operator in OPERATORS, "Unknown output operator.")
    refs = record["parents"]
    require(len(refs) == {"base": 1, "join": 2, "move": 1, "trim": 1, "new": 0}[operator],
            "Wrong number of native parents for output operator.")
    parents = []
    for parent in refs:
        index = parent["referenceIndex"] - 1
        require(parent["programHash"] == input_hashes[index], "Wrong native parent digest.")
        parents.append(paths[index][parent["strokeIndex"]])
    if operator == "base":
        require(np.allclose(parents[0], points, rtol=0, atol=1e-8), "Base changed geometry.")
    elif operator == "join":
        a, b = record["details"]["sourceEndpoints"]
        left = parents[0] if a else parents[0][::-1]
        right = parents[1][::-1] if b else parents[1]
        gap = np.linalg.norm(left[-1] - right[0])
        require(.03 <= gap <= 1.6 and abs(gap - record["joinGapField"]) < 1e-8
                and np.allclose(np.vstack([left, right]), points, rtol=0, atol=1e-8),
                "Joined geometry does not preserve source paths or bridge bound.")
    elif operator == "move":
        samples, _ = path_samples(parents[0])
        shift = np.linalg.norm(samples - points, axis=1)
        details = record["details"]
        require(.55 <= shift.max() <= 1.6 + 1e-8
                and abs(shift.max() - details["maxDisplacementField"]) < 1e-8
                and abs(shift.mean() - details["meanDisplacementField"]) < 1e-8,
                "Moved path disagrees with displacement envelope.")
    elif operator == "trim":
        arc = np.r_[0, np.cumsum(np.linalg.norm(np.diff(parents[0], axis=0), axis=1))]
        start, end = np.asarray(record["details"]["retainedArcFraction"]) * arc[-1]
        endpoints = np.column_stack([np.interp([start, end], arc, axis) for axis in parents[0].T])
        expected = cleaned_points(np.vstack([endpoints[0], parents[0][(arc > start) & (arc < end)],
                                             endpoints[1]]))
        require(0 <= start < end <= arc[-1] and end - start < arc[-1]
                and np.allclose(expected, points, rtol=0, atol=1e-8), "Trim changed parent geometry.")
    else:
        dist = original.query(points)[0]
        fraction = float((dist > .55).mean())
        require(fraction >= .24 and abs(fraction - record["details"]["fractionOver0.55FieldFromSource"]) < 1e-8,
                "New candidate missing verified off-source points.")
    return [(parent["referenceIndex"], parent["strokeIndex"]) for parent in refs]


def audit_pair(trial, cohort, schedule, registry):
    cid = cohort["caseId"]
    count = schedule["budgets"][cid]
    source = trial / "inputs" / cid
    out = (trial / registry["resultsPath"]).parent
    for arm in ARMS:
        require(trial / registry[arm]["imagePath"] == out / f"{arm}.png"
                and trial / registry[arm]["programPath"] == out / f"{arm}.program.json",
                "Registered preview or program differs from the audited carrier directory.")
    source_raw = (source / "photo.png").read_bytes()
    crop_raw = (source / "crop.png").read_bytes()
    require(sha(source_raw) == cohort["sourceSHA256"] and sha(crop_raw) == cohort["cropSHA256"],
            "Source or crop differs from the registered cohort digest.")
    require(trial / registry["photoPath"] == source / "crop.png"
            and registry["strokeCount"] == count,
            "Displayed source crop or stroke count differs from the cohort.")
    x, y, w, h = cohort["cropXYWH"]
    extent = np.array([100 * w / h, 100])
    crop = pixels(crop_raw, "RGB")
    require(np.array_equal(pixels(source_raw, "RGB")[y:y+h, x:x+w], crop),
            "Displayed crop pixels differ from the registered source rectangle.")
    paths = source_paths(source, cohort)
    eligible = [stroke for pack in paths for stroke in pack
                if len(stroke) > 1 and path_samples(stroke)[1] >= 1.2]
    tree = cKDTree(np.vstack([path_samples(stroke, .22)[0] for stroke in eligible]))
    result = read(out / "results.json")
    ledger = read(out / "proposal-features.json")
    feature_dir = trial / "features" / cid
    encoder = read(feature_dir / "encoder.json")
    require(encoder == result["encoder"] and encoder["photoSHA256"] == cohort["cropSHA256"]
            and sha((feature_dir / "photo-features.npz").read_bytes())
            == encoder["featuresSHA256"] == result["photoFeaturesSHA256"],
            "Encoder receipt or actual features differ from registered crop.")
    require(result["inputProgramHashes"] == cohort["baselineProgramHashes"]
            and result["cropXYWH"] == cohort["cropXYWH"] and result["count"] == count
            and result["featureNames"] == schedule["initialHead"]["featureNames"]
            and result["initialWeights"] == schedule["initialHead"]["weights"],
            "Results differ from declared comparison inputs.")
    outputs, previews, preview_bytes = {}, {}, {}
    for arm in ARMS:
        stats = result["results"][arm]
        geometry = read(out / f"{arm}.geometry.json")
        validation = read(out / f"{arm}.validation.json")
        program_raw = (out / f"{arm}.program.json").read_bytes()
        program = json.loads(program_raw)
        png = (out / f"{arm}.png").read_bytes()
        require(program_digest(program) == bytes(program["contentHash"]["bytes"]).hex()
                == stats["programHash"] == registry[arm]["programHash"],
                "Native canonical program digest mismatch.")
        require(program["source"]["kind"] == PRODUCER
                and program["source"]["sourceIdentifier"] ==
                "geometry-sha256=" + sha((out / f"{arm}.geometry.json").read_bytes()),
                "Native program does not bind expected compile input.")
        require(np.allclose([program["fieldExtent"]["width"], program["fieldExtent"]["height"]],
                            extent, atol=1e-8, rtol=0),
                "Native field extent differs from registered crop.")
        require(sha(png) == stats["nativePNGsha256"]
                and len(program["strokes"]) == len(geometry["strokes"]) == len(stats["selected"]) == count,
                "Preview digest or exact count mismatch.")
        head = geometry["curveHead"]
        fingerprint = sha(json.dumps(geometry["strokes"], separators=(",", ":")).encode())
        require(fingerprint == head["selectionSHA256"] == stats["selectionSHA256"]
                and crop_values(geometry["sourceCrop"]) == cohort["cropXYWH"]
                and head["sourceCropSHA256"] == cohort["cropSHA256"]
                and head["strokeCount"] == count and head["arm"] == arm
                and head["inputProgramHashes"] == cohort["baselineProgramHashes"]
                and head["checkpointSHA256"] == result["encoder"]["checkpointSHA256"]
                and head["featureNames"] == result["featureNames"] and head["weights"] == result["initialWeights"],
                "Head receipt differs from geometry, schedule or registered inputs.")
        require([ledger[i] for i in stats["selected"]] == stats["selectedProposals"],
                "Output provenance differs from the proposal ledger.")
        active, covered, parents = Counter(), set(), []
        for index, (stroke, compiled, proposal) in enumerate(zip(
                program["strokes"], geometry["strokes"], stats["selectedProposals"])):
            points = np.asarray(compiled["points"]) * 100 / h
            native = np.array([[p["x"], 100 - p["y"]] for p in stroke["path"]["points"]])
            require(np.allclose(points, native, atol=1e-8, rtol=0)
                    and stroke["style"]["nominalLineWidth"] == .4 and stroke["ordering"] == index,
                    "Native stroke geometry, pen width or order differs from compile input.")
            parents.extend(audit_proposal(proposal, points, paths, cohort["baselineProgramHashes"], tree))
            active[proposal["operator"]] += 1
            samples, length = path_samples(points)
            indices = np.clip((samples / extent * GRID).astype(int), 0, GRID - 1)
            cells = set(indices[:, 0] + GRID * indices[:, 1])
            require(cells == set(proposal["coveredCells"])
                    and math.isclose(length, proposal["lengthField"], abs_tol=1e-8),
                    "Native stroke length or covered grid cells disagree with provenance.")
            covered.update(cells)
        require(dict(active) == stats["operatorCounts"] and covered == set(stats["coveredCells"])
                and len(parents) == len(set(parents)) and (arm != "control" or set(active) <= {"base", "join"}),
                "Operator, coverage or native constituent count mismatch.")
        objective = float(np.dot(result["initialWeights"], stats["featureTotals"]))
        gap = (stats["upperBound"] - objective) / max(abs(objective), 1e-9)
        require(math.isclose(objective, stats["objective"], abs_tol=1e-8)
                and math.isclose(gap, stats["relativeGap"], abs_tol=1e-8) and gap >= -1e-8
                and head["relativeGap"] == stats["relativeGap"] and head["objective"] == stats["objective"],
                "Solver objective or relative gap arithmetic mismatch.")
        packed = audit_carrier(out, arm, cohort, geometry, crop, source_raw, program_raw, validation)
        packed.update(operatorCounts=dict(active), coveredCells=len(covered), relativeGap=stats["relativeGap"],
                      objective=objective, requestedRelativeGap=result["requestedRelativeGap"],
                      timeCapSeconds=result["solverTimeLimitSecondsPerArm"])
        outputs[arm] = packed
        previews[arm] = pixels(png, "RGB")
        preview_bytes[arm] = png
    require(outputs["control"]["rasterSHA256"] == outputs["expanded"]["rasterSHA256"],
            "Both arms must retain the same prepared pixels.")
    require(outputs["expanded"]["objective"] >= outputs["control"]["objective"] - 1e-8,
            "Expanded objective falls below the control incumbent.")
    return {"caseId": cid, "count": count, "arms": outputs,
            "byteIdenticalPreview": preview_bytes["control"] == preview_bytes["expanded"],
            "pixelIdenticalPreview": np.array_equal(previews["control"], previews["expanded"])}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trial", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    cohort = read(args.trial / "cohort.json")["cases"]
    schedule = read(args.trial / "schedule.json")
    registry = {row["caseId"]: row for row in read(args.trial / "candidates.json")["cases"]}
    if set(registry) != {row["caseId"] for row in cohort}:
        parser.error("Candidate registry differs from registered cohort.")
    rows = []
    for case in cohort:
        try:
            rows.append(audit_pair(args.trial, case, schedule, registry[case["caseId"]]))
        except (ArithmeticError, KeyError, ValueError, OSError) as error:
            parser.exit(1, f"{case['caseId']}: {error}\n")
    summary = {}
    for arm in ARMS:
        data = [row["arms"][arm] for row in rows]
        counts = {op: [entry["operatorCounts"].get(op, 0) for entry in data] for op in OPERATORS}
        summary[arm] = {
            "operators": {op: {"total": sum(ns), "minPerCase": min(ns), "maxPerCase": max(ns),
                                "casesWithUse": sum(n > 0 for n in ns)} for op, ns in counts.items()},
            "minimumPreparedPixelCorrelation": min(entry["preparedPixelCorrelation"] for entry in data),
            "maxRelativeGap": max(entry["relativeGap"] for entry in data),
            "gapsAbove1e-8": sum(entry["relativeGap"] > 1e-8 for entry in data),
            "coveredCellsRange": [min(entry["coveredCells"] for entry in data),
                                  max(entry["coveredCells"] for entry in data)],
        }
    evidence = {"pairs": len(rows), "carriers": 2 * len(rows), "summary": summary,
                "byteIdenticalPairs": sum(row["byteIdenticalPreview"] for row in rows),
                "pixelIdenticalPairs": sum(row["pixelIdenticalPreview"] for row in rows), "rows": rows}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=args.output.parent) as temporary:
        staged = Path(temporary) / "audit.json"
        staged.write_text(json.dumps(evidence, indent=2, allow_nan=False) + "\n")
        staged.replace(args.output)
    print(json.dumps({k: v for k, v in evidence.items() if k != "rows"}, indent=2))


if __name__ == "__main__":
    main()
