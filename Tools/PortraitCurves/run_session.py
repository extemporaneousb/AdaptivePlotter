"""Run matched, independently budgeted portrait programs and assemble the judging manifest."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import math
import os
from pathlib import Path
import random
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
ARMS = ("control", "expanded")


def read(path):
    return json.loads(path.read_bytes())


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def publish(path, obj):
    """Retry a frozen session without replacing a different schedule or candidate key."""
    data = json.dumps(obj, indent=2, allow_nan=False) + "\n"
    with tempfile.TemporaryDirectory(dir=path.parent) as td:
        staged = Path(td) / "complete"
        staged.write_text(data)
        try:
            os.link(staged, path)
        except FileExistsError:
            if path.read_text() != data:
                raise ValueError(f"Frozen session differs from {path}")


def schedule():
    rng = random.Random(101)
    budgets = []
    for _ in range(17):
        group = [24, 40, 80]
        rng.shuffle(group)
        budgets.extend(group)
    return {f"p{i:03}": k for i, k in enumerate(budgets[:50], 1)}


def snapshot(trial, weights):
    plan = {"profile": "portrait-curve-comparison/1", "penWidthMM": .4, "fieldHeightMM": 100,
            "budgets": schedule(), "initialHead": read(weights), "weightsSHA256": digest(weights),
            "comparison": "Both arms have the same score. Expanded can also trim, displace and originate curves."}
    publish(trial / "schedule.json", plan)
    return plan


def render_one(trial, args, plan, cid):
    k = plan["budgets"][cid]
    original = trial / "drawings" / cid
    refine = args.command == "certify"
    if refine:
        first = read(original / "results.json")["results"]
        if all(first[arm]["relativeGap"] <= 1e-8 for arm in ARMS):
            return
    target = (trial / "certified" / cid) if refine else original
    result = target / "results.json"
    if result.is_file():
        validate_run(trial, plan, cid, target)
        return
    target.parent.mkdir(parents=True, exist_ok=True)
    solver_args = ["--solver-seconds", str(args.solver_seconds if args.solver_seconds is not None else (30 if refine else 3))]
    if refine:
        solver_args.extend(["--solver-relative-gap", "0"])
    subprocess.run([sys.executable, str(ROOT / "model/curve_head.py"),
                    str(trial / "inputs" / cid), str(trial / "features" / cid),
                    str(args.native.resolve()), str(target), "--count", str(k),
                    "--weights", str(args.weights.resolve()), *solver_args],
                   check=True)
    validate_run(trial, plan, cid, target)
    print(f"Validated {cid} at K={k}", flush=True)


def validate_run(trial, plan, cid, out):
    relative = out.relative_to(trial)
    source = trial / "inputs" / cid
    r = read(out / "results.json")
    info = read(source / "source.json")
    encoder = read(trial / "features" / cid / "encoder.json")
    photo_hash = digest(source / "photo.png")
    crop_hash = digest(source / "crop.png")
    if info["photo_sha256"] != photo_hash or encoder["photoSHA256"] != crop_hash:
        raise ValueError(f"{cid} has a stale photo or feature grid")
    names = plan["initialHead"]["featureNames"]
    if r["featureNames"] != names or r.get("weights", r.get("initialWeights")) != plan["initialHead"]["weights"]:
        raise ValueError(f"{cid} has a different scoring head")
    native_hashes = [bytes(read(source / f"contour-{i}.program.json")["contentHash"]["bytes"]).hex() for i in (1, 2)]
    if r["inputProgramHashes"] != native_hashes:
        raise ValueError(f"{cid} has different Flow Edge inputs")
    k = plan["budgets"][cid]
    row = dict(caseId=cid, photoPath=f"inputs/{cid}/crop.png", title=info["title"], strokeCount=k,
               penWidthMM=.4, sourceSHA256=photo_hash, cropSHA256=crop_hash,
               sourceCrop=info["crop_xywh"], resultsPath=str(relative / "results.json"))
    for arm in ARMS:
        arm_result = r["results"][arm]
        program = read(out / f"{arm}.program.json")
        program_hash = bytes(program["contentHash"]["bytes"]).hex()
        if len(program["strokes"]) != k or program_hash != arm_result["programHash"]:
            raise ValueError(f"{cid}/{arm} count or program mismatch")
        if program["source"]["kind"] != "adaptiveplotter.portrait-curve-head" or any(
                s["style"]["nominalLineWidth"] != .4 for s in program["strokes"]):
            raise ValueError(f"{cid}/{arm} has the wrong native producer or pen")
        x, y, w, h = info["crop_xywh"]
        if not (program["fieldExtent"]["height"] == 100 and math.isclose(program["fieldExtent"]["width"], 100*w/h)):
            raise ValueError(f"{cid}/{arm} field extent disagrees with source crop")
        png = out / f"{arm}.png"
        if digest(png) != arm_result["nativePNGsha256"] or not arm_result["carrierRoundTrip"]:
            raise ValueError(f"{cid}/{arm} has no matching native carrier/preview")
        totals = arm_result["featureTotals"]
        if len(totals) != len(names) or not all(math.isfinite(v) for v in totals):
            raise ValueError(f"{cid}/{arm} invalid drawing features")
        row[arm] = {"imagePath": str(png.relative_to(trial)), "programPath": str(relative / f"{arm}.program.json"),
                    "programHash": program_hash, "selectionSHA256": arm_result["selectionSHA256"],
                    "featureTotals": totals}
    return row


def assemble(trial, plan):
    cohort = read(trial / "cohort.json")["cases"]
    ids = [e["caseId"] for e in cohort]
    if sorted(ids) != list(plan["budgets"]):
        raise ValueError("Cohort and 50-photo schedule disagree")
    rows = []
    for entry in cohort:
        cid = entry["caseId"]
        out = trial / "drawings" / cid
        if any(read(out / "results.json")["results"][arm]["relativeGap"] > 1e-8 for arm in ARMS):
            out = trial / "certified" / cid
            if not (out / "results.json").is_file():
                raise ValueError(f"{cid} requires the certify step before installing the judging slate")
        row = validate_run(trial, plan, cid, out)
        for key in ("sourceSHA256", "cropSHA256"):
            if entry[key] != row[key]:
                raise ValueError(f"Unmatched {key} in {entry['caseId']}")
        row.update(split=entry["split"], group=entry["group"])
        rows.append(row)
    if len({r["sourceSHA256"] for r in rows}) != len(rows) or len({r["cropSHA256"] for r in rows}) != len(rows):
        raise ValueError("Duplicate original or registered crop")
    publish(trial / "candidates.json", {"version": 1, "featureNames": plan["initialHead"]["featureNames"], "cases": rows})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("plan", "render", "certify", "assemble"))
    parser.add_argument("trial", type=Path)
    parser.add_argument("--native", type=Path, help="Path to the built PortraitCurveRenderer executable")
    parser.add_argument("--weights", type=Path, default=ROOT / "model/initial-weights.json")
    parser.add_argument("--workers", type=int, default=2)
    parser.add_argument("--solver-seconds", type=float, help="Per-arm time cap, normally 3s first pass or 30s certification")
    parser.add_argument("--cases", nargs="+", help="Render selected case IDs; defaults to the full 50")
    args = parser.parse_args()
    trial = args.trial.resolve()
    trial.mkdir(parents=True, exist_ok=True)
    plan = snapshot(trial, args.weights)
    if args.command in ("render", "certify"):
        if not args.native or not args.native.is_file():
            parser.error("render requires --native")
        for var in ("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "VECLIB_MAXIMUM_THREADS"):
            os.environ[var] = "1"
        with ThreadPoolExecutor(max_workers=args.workers) as pool:
            list(pool.map(lambda cid: render_one(trial, args, plan, cid), args.cases or sorted(plan["budgets"])))
    if args.command == "assemble":
        assemble(trial, plan)
