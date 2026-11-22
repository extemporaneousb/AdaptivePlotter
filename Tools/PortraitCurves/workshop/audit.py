"""Warm native previews and check catalog geometry, subject allocation and control endpoints."""

import argparse
import gzip
import hashlib
import json
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
from artist import OPERATIONS, SETTINGS
from PIL import Image
from session import Workshop, read


def region_fraction(points, extent, matte):
    delta = np.diff(points, axis=0)
    lengths = np.linalg.norm(delta, axis=1)
    n = np.maximum(1, np.ceil(lengths / 0.075).astype(int))
    mid = (np.arange(n.sum()) - np.repeat(np.cumsum(n) - n, n) + 0.5) / np.repeat(n, n)
    samples = np.repeat(points[:-1], n, axis=0) + mid[:, None] * np.repeat(
        delta, n, axis=0
    )
    ij = np.clip(
        (samples / extent * matte.shape[::-1]).astype(int),
        0,
        np.array(matte.shape[::-1]) - 1,
    )
    return matte[ij[:, 1], ij[:, 0]]


def audit_case(app, key):
    pack = app.root / "packs" / key
    catalog = app.catalog(key)
    extent = np.array(catalog.data["extent"])
    matte = np.asarray(Image.open(pack / "subject.png")) >= 128
    photo = app.trial / "inputs" / key / "crop.png"
    if hashlib.sha256(photo.read_bytes()).hexdigest() != catalog.data["cropSHA256"]:
        raise ValueError("Incorrect source crop")
    if not (pack / "overlay.jpg").exists():
        with Image.open(photo) as src:
            rgb = src.convert("RGB")
            Image.composite(
                Image.blend(rgb, Image.new("RGB", rgb.size, "#21a9bd"), 0.46),
                rgb,
                Image.fromarray(matte),
            ).save(pack / "overlay.jpg", quality=90)
    bg = set(catalog.order["background"].tolist())
    for i, c in enumerate(catalog.curves):
        points = np.asarray(c["xy"]).reshape(-1, 2) / 1000
        pixels = region_fraction(points, extent, matte)
        if (i in bg and pixels.any()) or (i not in bg and not pixels.all()):
            raise ValueError(f"{key} path {i} crosses the registered subject mask")
    cap = catalog.maximum
    configs = [
        dict(SETTINGS, count=min(cap, n), edits=e)
        for n in [1000, 2000]
        for e in [[], list(OPERATIONS)]
    ]
    configs += [
        dict(SETTINGS, count=min(cap, 1000), background=25),
        dict(SETTINGS, count=min(cap, 1000), face=100),
    ]
    configs += [
        dict(SETTINGS, count=cap, edits=list(enabled))
        for enabled in catalog.modes
        if 0 < len(enabled) < len(OPERATIONS)
    ]
    for enabled, ids in catalog.modes.items():
        if enabled:
            unique_edits = int(catalog.edited[ids].sum())
            configs.append(
                dict(
                    SETTINGS,
                    count=min(cap, unique_edits),
                    edits=list(enabled),
                    guides=False,
                )
            )
    results = []
    for cfg in configs:
        row = app.render(key, cfg, "initial")
        program = json.loads(
            gzip.decompress((app.drawings / row["id"] / "program.json.gz").read_bytes())
        )
        assert bytes(program["contentHash"]["bytes"]).hex() == row["programHash"]
        assert len(program["strokes"]) == cfg["count"]
        assert all(s["style"]["nominalLineWidth"] == 0.4 for s in program["strokes"])
        assert row["metrics"]["backgroundShare"] <= cfg["background"] / 100 + 1e-10
        for op, used in row["metrics"]["operationCounts"].items():
            if op not in cfg["edits"]:
                assert used == 0
        if not cfg.get("guides", True):
            assert sum(row["metrics"]["operationCounts"].values()) == cfg["count"]
        results.append(
            {
                "settings": cfg,
                "id": row["id"],
                "programHash": row["programHash"],
                "metrics": row["metrics"],
            }
        )
    baseline = results[1]["programHash"]
    mode_hashes = {
        tuple(r["settings"]["edits"]): r["programHash"]
        for r in results
        if r["settings"]["count"] == cap
        and r["settings"].get("guides", True)
        and not r["settings"]["face"]
        and not r["settings"]["background"]
    }
    if len(set(mode_hashes.values())) != 8:
        raise ValueError(
            f"{key} switches did not yield eight distinct drawings at {cap} strokes"
        )
    report = {
        "key": key,
        "catalogSHA256": catalog.hash,
        "maximum": cap,
        "independentOperationModes": len(mode_hashes),
        "withoutGuides": sum(not cfg.get("guides", True) for cfg in configs),
        "curvesChecked": len(catalog.curves),
        "renders": results,
        "editChangesGeometry": results[0]["programHash"] != baseline,
        "backgroundChangesGeometry": results[4]["programHash"] != baseline,
        "facialPriorityChangesGeometry": results[5]["programHash"] != baseline,
    }
    (pack / "workshop-audit.json").write_text(json.dumps(report, indent=2))
    print("AUDIT", key, cap, flush=True)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("study", type=Path)
    p.add_argument("--wait", action="store_true")
    p.add_argument("--workers", type=int, default=2)
    a = p.parse_args()
    app = Workshop(a.study)
    with ThreadPoolExecutor(a.workers) as pool:
        pending = set(app.order)
        running = {}
        errors = []
        while pending or running:
            for key in list(pending):
                pack = a.study / "packs" / key
                if (
                    (pack / "workshop-audit.json").exists()
                    and (pack / "workshop-info.json").exists()
                    and read(pack / "workshop-audit.json").get(
                        "independentOperationModes"
                    )
                    == 8
                    and read(pack / "workshop-audit.json").get("withoutGuides") == 7
                    and read(pack / "workshop-audit.json").get("catalogSHA256")
                    == read(pack / "workshop-info.json")["catalogSHA256"]
                ):
                    pending.remove(key)
                elif (pack / "workshop-info.json").exists():
                    running[pool.submit(audit_case, app, key)] = key
                    pending.remove(key)
                elif not a.wait:
                    raise ValueError("Missing catalog " + key)
            for f, key in list(running.items()):
                if f.done():
                    try:
                        f.result()
                    except Exception as e:
                        errors.append((key, str(e)))
                        print("ERROR", key, str(e), flush=True)
                    del running[f]
            if pending or running:
                time.sleep(1)
    if errors:
        raise SystemExit(str(errors))
    reports = [read(app.root / "packs" / k / "workshop-audit.json") for k in app.order]
    summary = {
        "photos": len(reports),
        "order": app.order,
        "nativeRenders": sum(len(r["renders"]) for r in reports),
        "photosWithSevenGuideFreeCombinations": sum(
            r["withoutGuides"] == 7 for r in reports
        ),
        "legalStrokesChecked": sum(r["curvesChecked"] for r in reports),
        "minimumMaxBudget": min(r["maximum"] for r in reports),
        "photosWithEightDistinctSwitchCombinations": sum(
            r["independentOperationModes"] == 8 for r in reports
        ),
        **{
            out: sum(r[field] for r in reports)
            for out, field in [
                ("photosWithEditEffect", "editChangesGeometry"),
                ("photosWithBackgroundEffect", "backgroundChangesGeometry"),
                ("photosWithFacialPriorityEffect", "facialPriorityChangesGeometry"),
            ]
        },
    }
    (app.root / "cohort-validation.json").write_text(json.dumps(summary, indent=2))
