"""Build a registered, read-only corpus from native portrait research exports."""

import argparse
import hashlib
import json
import shutil
import subprocess
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter
from scipy.optimize import linear_sum_assignment
from scipy.spatial import cKDTree, distance

FAMILIES = [
    "native",
    "negative",
    "gray",
    "red",
    "green",
    "blue",
    "stencil",
    "poster",
    "flats",
    "keyline",
    "darkroom",
    "plates",
    "step",
    "paper",
    "direction",
    "screen",
    "rich",
    "seed",
]
NODES = 9
TEST_GROUPS = {"C", "F", "G"}


def read(path):
    return json.loads(path.read_bytes())


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def save(path, obj):
    path.write_text(json.dumps(obj, separators=(",", ":"), allow_nan=False))


def sample(path):
    lens = np.r_[0.0, np.cumsum(np.linalg.norm(np.diff(path, axis=0), axis=1))]
    t = np.linspace(0, lens[-1], NODES)
    return np.stack([np.interp(t, lens, col) for col in path.T], axis=1)


def paths(file, extent):
    obj = read(file)
    assert np.allclose(
        [obj["fieldExtent"]["width"], obj["fieldExtent"]["height"]], extent
    )
    lines = []
    for s in obj["strokes"]:
        assert s["style"]["nominalLineWidth"] == 0.4
        xy = np.array(
            [[p["x"], 100 - p["y"]] for p in s["path"]["points"]], dtype=np.float32
        )
        if len(xy) > 1 and np.linalg.norm(np.diff(xy, axis=0), axis=1).sum() > 0.05:
            lines.append(xy)
    return lines


def channel_plates(raw, crop):
    """Return person-matted RGB channels, posterized luminance and a median stencil."""
    w, h = raw["width"], raw["height"]
    person = raw.get("personMask") or {}
    alpha = np.asarray(person["alpha"]).reshape(h,w) if person.get("status") == "applied" and person.get("alpha") is not None else np.ones((h,w))
    with Image.open(crop) as image:
        rgb = np.asarray(image.convert("RGB").resize((w,h),Image.Resampling.BOX)) / 255
    raw_gray = np.asarray(raw["luminance"]).reshape(h,w)
    gray = np.clip(1 - (1 - raw_gray) / np.maximum(.00001,alpha), 0, 1)
    foreground = gray[alpha > .75]
    if not foreground.size:
        foreground = gray[alpha > .5]
    if not foreground.size:
        foreground = gray.ravel()
    images = {k: rgb[:,:,i] for i,k in enumerate(("red","green","blue"))}
    images.update(poster=np.rint(gaussian_filter(gray,1)*3)/3,
                  stencil=(gray > np.median(foreground)).astype(float))
    return {k:1-alpha*(1-v) for k,v in images.items()}


def extra_banks(docs, src, pack, dest):
    """Supply channel and broad tone transforms for crops outside the 16-plate archive."""
    probe = docs / "Portrait-Drawing-History-2026-11-23/method/flow-probe"
    flow = docs / "Portrait-Flow-Judge-2026-11-24/method/flow-judge-tool"
    banks = {}
    with tempfile.TemporaryDirectory() as name:
        tmp = Path(name)
        subprocess.run(
            [probe, "prepare", pack / "photo.png", tmp, *map(str, src["crop_xywh"])],
            check=True,
        )
        raw = read(tmp / "raw.json")
        crop = raw["analysisGeometry"]["crop"]
        assert [crop[x] for x in ["x", "y", "width", "height"]] == src["crop_xywh"]
        images = channel_plates(raw, pack / "crop.png")
        for k, image in images.items():
            raw["luminance"] = image.ravel().tolist()
            save(tmp / "edit.json", raw)
            subprocess.run(
                [
                    flow,
                    "bank",
                    tmp / "edit.json",
                    pack / "contour-2.recipe.json",
                    tmp / "bank.json",
                ],
                check=True,
            )
            count = len(read(tmp / "bank.json")["paths"])
            if count:
                save(tmp / "ids.json", list(range(count)))
                subprocess.run(
                    [
                        flow,
                        "export",
                        tmp / "edit.json",
                        pack / "contour-2.recipe.json",
                        tmp / "ids.json",
                        dest / k,
                    ],
                    check=True,
                )
                banks[k] = dest / (k + ".program.json")
    return banks


def match_targets(anchors, target):
    # Each target gets a distinct anchor. Direction and stroke list order are immaterial.
    a, t = anchors.reshape(len(anchors), -1), target.reshape(len(target), -1)
    direct = distance.cdist(t, a, "sqeuclidean")
    reverse = distance.cdist(target[:, ::-1].reshape(t.shape), a, "sqeuclidean")
    rows, cols = linear_sum_assignment(np.minimum(direct, reverse))
    flipped = direct[rows, cols] > reverse[rows, cols]
    aligned = target[rows].copy()
    aligned[flipped] = aligned[flipped, ::-1]
    return cols, aligned


def stroke_inputs(families, photo, region, grid, extent, *, include_background_seeds=False):
    full, family, seen = [], [], {}
    for source, curves in families.items():
        for line in curves:
            seq = np.rint(sample(line) * 100).astype("int32")
            key = min(seq.tobytes(), seq[::-1].tobytes())
            if key in seen:
                family[seen[key]][FAMILIES.index(source)] = 1
                continue
            flags = np.zeros(len(FAMILIES), dtype=np.float32)
            flags[FAMILIES.index(source)] = 1
            seen[key] = len(full)
            full.append(line)
            family.append(flags)
    anchors = [sample(line) for line in full]
    # A photo-cell query can create ink even without a traced path. Historical
    # runs seed foreground cells. Scene runs opt in to all cells.
    gy, gx = np.gradient(gaussian_filter(photo, 2))
    gh, gw = grid.shape[:2]
    for y, x in np.ndindex(gh, gw):
        center = extent * np.array([(x + 0.5) / gw, (y + 0.5) / gh])
        iy, ix = np.minimum(
            (center[::-1] / extent[::-1] * photo.shape).astype(int),
            np.array(photo.shape) - 1,
        )
        if not include_background_seeds and region[iy, ix] == 0:
            continue
        tangent = np.array([-gy[iy, ix], gx[iy, ix]])
        norm = np.linalg.norm(tangent)
        tangent = tangent / norm if norm > 1e-6 else np.array([1.0, 0.0])
        anchors.append(
            np.clip(
                center + np.linspace(-2, 2, NODES)[:, None] * tangent, 0, extent
            )
        )
        flags = np.zeros(len(FAMILIES))
        flags[-1] = 1
        family.append(flags)
    if not anchors:
        raise ValueError("Crop offers no traced curves or foreground patch seeds")
    anchors = np.asarray(anchors, dtype=np.float32)
    centers = anchors.mean(axis=1)
    neighbors = cKDTree(centers).query(centers, k=min(20, len(centers)))[1].reshape(len(centers),-1)
    # Keep local cross-family evidence, including the query itself.
    neighbors = np.array(
        [
            [i] + [int(v) for v in candidates if v != i][:11]
            for i, candidates in enumerate(neighbors)
        ]
    )
    uv = np.clip(anchors / extent, 0, 1)
    sy, sx = photo.shape
    ij = np.rint(uv * [sx - 1, sy - 1]).astype(int)
    iy, ix = ij[:, :, 1], ij[:, :, 0]
    intensity = np.stack(
        [
            photo[iy, ix],
            np.clip(12 * gx[iy, ix], -1, 1),
            np.clip(12 * gy[iy, ix], -1, 1),
        ],
        axis=-1,
    )
    segment = np.eye(18, dtype=np.float32)[region[iy, ix]].mean(axis=1)
    loc = np.minimum((uv.mean(axis=1) * [gw, gh]).astype(int), [gw - 1, gh - 1])
    base_features = np.concatenate(
        [intensity.reshape(len(anchors), -1), segment, np.array(family)], axis=1
    )
    arrays = {
        "anchor": anchors,
        "feat": base_features.astype("float32"),
        "dino": grid.astype("float32"),
        "cell": loc[:, 1] * gw + loc[:, 0],
        "nbr": neighbors,
        "extent": extent.astype("float32"),
        "vertices": np.concatenate(full) if full else np.empty((0,2),dtype=np.float32),
        "offsets": np.cumsum([0] + [len(p) for p in full]),
    }
    return arrays


def prepare(docs, out):
    trial = docs / "Portrait-Curve-Judging-2026-11-21"
    plates = docs / "Portrait-Photo-Plates-2026-11-24/cases"
    keep_root = docs / "Portrait-Six-Candidate-Pilot-2026-11-18/p2s-frozen-trial/render"
    manifest = read(keep_root / "keepers.json")
    keep_cases = {(r["sourceSHA256"], r["cropSHA256"]): r for r in manifest["cases"]}
    rows = []
    for item in read(trial / "cohort.json")["cases"]:
        k = item["caseId"]
        pack = trial / "inputs" / k
        src = read(pack / "source.json")
        keeper_case = keep_cases.get((src["photo_sha256"], src["cropSHA256"]))
        if not (plates / k).exists() and keeper_case is None:
            continue
        dest = out / "cases" / k
        dest.mkdir(parents=True, exist_ok=True)
        assert (
            digest(pack / "crop.png") == src["cropSHA256"]
            and digest(pack / "photo.png") == src["photo_sha256"]
        )
        shutil.copyfile(pack / "crop.png", dest / "photo.png")
        extent = np.array([100 * src["crop_xywh"][2] / src["crop_xywh"][3], 100.0])
        feat = trial / "features" / k
        enc = read(feat / "encoder.json")
        assert (enc["photoSHA256"], enc["featuresSHA256"]) == (
            src["cropSHA256"],
            digest(feat / "photo-features.npz"),
        )
        grid = np.load(feat / "photo-features.npz")["patches"]
        ev = docs / "Portrait-Body-Review-2026-11-22/base" / k / "evidence"
        parsing = read(ev / "parsing/provenance.json")["images"][0]
        assert digest(ev / "inputs/portrait/crop.png") == src["cropSHA256"]
        assert digest(ev / "parsing/portrait.png") == parsing["mask_sha256"]
        region = np.asarray(Image.open(ev / "parsing/portrait.png"))
        photo = (
            np.asarray(Image.open(pack / "crop.png").convert("L"), dtype=np.float32)
            / 255
        )
        assert photo.shape == region.shape
        families = {
            "native": pack / "contour-2.program.json",
            "rich": pack / "contour-1.program.json",
        }
        if (plates / k).exists():
            record = read(plates / k / "record.json")
            assert (
                record["crop"] == src["cropSHA256"]
                and record["source"] == src["photo_sha256"]
            )
            families.update(
                {
                    p.parent.name: p
                    for p in sorted((plates / k).glob("*/drawing.program.json"))
                }
            )
        else:
            families.update(extra_banks(docs, src, pack, dest))
        arrays = stroke_inputs({source: paths(file, extent) for source,file in families.items()},
                               photo, region, grid, extent)
        anchors = arrays["anchor"]
        full_count = len(arrays["offsets"]) - 1
        sources = [("clean", pack / "contour-2.program.json")]
        if keeper_case:
            assert keeper_case["cropXYWH"] == src["crop_xywh"]
            for r in manifest["keepers"]:
                if r["case"] == keeper_case["case"]:
                    p = keep_root / "keeper" / r["slot"] / "candidate.program.json"
                    assert (
                        bytes(read(p)["contentHash"]["bytes"]).hex() == r["programHash"]
                    )
                    sources.append((r["slot"], p))
        for i, (_, file) in enumerate(sources):
            target = np.asarray(
                [sample(p) for p in paths(file, extent)], dtype=np.float32
            )
            arrays["ids" + str(i)], arrays["target" + str(i)] = match_targets(
                anchors, target
            )
        np.savez_compressed(dest / "features.npz", **arrays)
        row = {
            "id": k,
            "title": src["title"],
            "subject": item["subjectGroup"],
            "session": item["captureSessionID"],
            "group": item["group"],
            "split": "test" if item["subjectGroup"] in TEST_GROUPS else "train",
            "crop": src["cropSHA256"],
            "source": src["photo_sha256"],
            "encoder": enc["checkpointSHA256"],
            "banks": {k: digest(v) for k, v in families.items()},
            "teachers": [
                {"name": n, "hash": bytes(read(p)["contentHash"]["bytes"]).hex()}
                for n, p in sources
            ],
            "curves": full_count,
            "seeds": len(anchors) - full_count,
        }
        rows.append(row)
        print(k, row["split"], full_count, len(sources) - 1, flush=True)
    for key in ["source", "subject", "session"]:
        sets = [
            {r[key] for r in rows if r["split"] == sp and r[key]}
            for sp in ["train", "test"]
        ]
        assert not sets[0] & sets[1], key
    assert len({r["encoder"] for r in rows}) == 1
    save(out / "manifest.json", rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("documents", type=Path)
    parser.add_argument("run", type=Path)
    args = parser.parse_args()
    prepare(args.documents, args.run)
