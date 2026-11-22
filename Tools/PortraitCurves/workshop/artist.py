"""Deterministic selection and preference learning for a frozen workshop catalog."""

import gzip
import hashlib
import json
import math
from collections import Counter
from itertools import combinations

import numpy as np
from scipy.optimize import minimize
from scipy.special import expit

STROKE_FEATURES = [
    "path_extent",
    "oriented_luminance",
    "patch_boundary",
    "class_affinity",
    "continuity",
    "fine_structure",
    "bridge_cost",
    "deformation_cost",
    "eye_mouth_fraction",
]
LEGACY_FEATURES = STROKE_FEATURES + [
    "density",
    "density_squared",
    "background_ink",
    "background_ink_squared",
    "edited_stroke_fraction",
    "mean_length",
    "density_x_face_fraction",
]
OPERATIONS = ("move", "trim", "trace")
FEATURES = LEGACY_FEATURES + [op + "_fraction" for op in OPERATIONS]
BASELINE = {"id": "initial", "weights": [0.0] * len(FEATURES)}
SETTINGS = {"count": 1000, "edits": list(OPERATIONS), "background": 0, "face": 0}


def canonical(value):
    return json.dumps(
        value, sort_keys=True, separators=(",", ":"), allow_nan=False
    ).encode()


def digest(value):
    return hashlib.sha256(canonical(value)).hexdigest()


class Catalog:
    def __init__(self, root, key):
        pack = root / "packs" / key
        raw = gzip.decompress((pack / "workshop-catalog.json.gz").read_bytes())
        info = json.loads((pack / "workshop-info.json").read_bytes())
        self.hash = hashlib.sha256(raw).hexdigest()
        if info["catalogSHA256"] != self.hash:
            raise ValueError("Stroke catalog digest mismatch")
        self.data = json.loads(raw)
        self.curves = self.data["curves"]
        self.features = np.array([c["f"] + [c["facial"]] for c in self.curves])
        self.lengths = np.array([c["length"] for c in self.curves])
        self.edited = np.array(
            [c["op"] in ("new", "move", "trim") for c in self.curves]
        )
        self.operations = np.array(
            [[c["op"] == op for op in ("move", "trim", "new")] for c in self.curves]
        )
        self.order = {k: np.array(v, dtype=int) for k, v in self.data["order"].items()}
        self.modes = {}
        shared = self.order["on"]
        for n in range(len(OPERATIONS) + 1):
            for enabled in combinations(OPERATIONS, n):
                forbidden = [i for i, op in enumerate(OPERATIONS) if op not in enabled]
                eligible = ~self.operations[shared][:, forbidden].any(axis=1)
                self.modes[enabled] = shared[eligible]
        self.maximum = min(2000, len(self.order["off"]), len(self.modes[()]))
        if self.maximum < 1:
            raise ValueError("Subject stroke bank is empty")

    def normalize(self, value):
        if not isinstance(value, dict) or set(value) - {"guides"} != set(SETTINGS):
            raise ValueError("Expected count, edits, background and face settings")
        edits = value["edits"]
        if type(edits) is not bool:
            if (
                not isinstance(edits, list)
                or not all(op in OPERATIONS for op in edits)
                or len(set(edits)) != len(edits)
            ):
                raise ValueError("Expected a subset of move, trim and trace")
            value = dict(value, edits=[op for op in OPERATIONS if op in edits])
        if type(value.get("guides", True)) is not bool:
            raise ValueError("Expected an edge guide switch")
        maximum = self.maximum
        if value.get("guides", True):
            value = {k: v for k, v in value.items() if k != "guides"}
        else:
            if not isinstance(edits, list) or not edits:
                raise ValueError("Enable at least one stroke operation")
            ids = self.modes[tuple(value["edits"])]
            maximum = min(maximum, int(self.edited[ids].sum()))
            if value["background"] != 0:
                raise ValueError("Background paths require edge guides")
        for name, low, high in [
            ("count", 1, maximum),
            ("background", 0, 50),
            ("face", 0, 100),
        ]:
            if type(value[name]) is not int or not low <= value[name] <= high:
                raise ValueError(f"{name} must be an integer from {low} through {high}")
        return dict(value)

    def ranked_subject(self, edits, face, weights, guides=True):
        # Legacy all-or-nothing drawings retain their original ordering for replay.
        # Every new switch combination filters one common pen-aware priority order.
        if type(edits) is bool:
            ids = self.order["on" if edits else "off"]
        else:
            ids = self.modes[tuple(edits)]
        if not guides:
            ids = ids[self.edited[ids]]
        operation_weights = weights[len(LEGACY_FEATURES) :]
        if (
            not face
            and not any(weights[: len(STROKE_FEATURES)])
            and not any(operation_weights)
        ):
            return ids
        # Bounded adjustments retain the geometric diversity of the pen-aware selection.
        # A different checkpoint can change which individual strokes reach the page.
        learned = self.features[ids] @ np.asarray(weights[: len(STROKE_FEATURES)])
        if len(operation_weights):
            learned += self.operations[ids] @ np.asarray(operation_weights)
        shift = 0.14 * np.tanh(learned) + 0.23 * (face / 100) * self.features[ids, -1]
        ranks = np.arange(len(ids)) - len(ids) * shift
        return ids[np.argsort(ranks, kind="stable")]

    def select(self, settings, weights):
        cfg = self.normalize(settings)
        fg = self.ranked_subject(
            cfg["edits"], cfg["face"], weights, cfg.get("guides", True)
        )
        bg = self.order["background"]
        count = cfg["count"]
        fl = np.r_[0.0, np.cumsum(self.lengths[fg[:count]])]
        bl = np.r_[0.0, np.cumsum(self.lengths[bg[:count]])]
        # Each extra background path replaces a subject path. Both cumulative
        # lengths are monotone, so feasible background shares form a prefix.
        sizes = np.arange(min(count, len(bg)) + 1)
        ratios = bl[sizes] / (bl[sizes] + fl[count - sizes])
        b = int(
            np.searchsorted(ratios, cfg["background"] / 100 + 1e-12, side="right") - 1
        )
        ids = np.r_[fg[: count - b], bg[:b]]
        length = float(fl[count - b] + bl[b])
        share = float(bl[b] / length)
        avg = self.features[ids].mean(axis=0)
        density = math.log1p(count) / math.log1p(2000)
        vector = np.r_[
            avg,
            density,
            density * density,
            share,
            share * share,
            self.edited[ids].mean(),
            np.clip(length / count / 20, 0, 1),
            density * avg[-1],
            self.operations[ids].mean(axis=0),
        ]
        return (
            ids,
            vector,
            {
                "count": count,
                "subjectStrokes": count - b,
                "backgroundStrokes": b,
                "lengthMM": length,
                "subjectMM": float(fl[count - b]),
                "backgroundMM": float(bl[b]),
                "backgroundShare": share,
                "operationCounts": dict(
                    zip(OPERATIONS, self.operations[ids].sum(axis=0).tolist())
                ),
            },
        )

    def recommend(self, model):
        # All candidates use actual selected paths and the same display-time artist.
        weights = np.asarray(model["weights"])
        best = None
        for k in sorted({min(self.maximum, k) for k in [200, 600, 1000, 1500, 2000]}):
            for enabled in self.modes:
                for bg in [0, 10, 30]:
                    for face in [0, 60]:
                        cfg = dict(
                            count=k, edits=list(enabled), background=bg, face=face
                        )
                        _, v, _ = self.select(cfg, weights)
                        score = float(v[: len(weights)] @ weights)
                        if best is None or score > best[0]:
                            best = (score, cfg)
        for enabled, ids in self.modes.items():
            available = int(self.edited[ids].sum())
            if not available:
                continue
            for k in {min(available, size) for size in (24, 80, 200, self.maximum)}:
                for face in (0, 60):
                    cfg = dict(
                        count=k,
                        edits=list(enabled),
                        guides=False,
                        background=0,
                        face=face,
                    )
                    _, v, _ = self.select(cfg, weights)
                    score = float(v[: len(weights)] @ weights)
                    if score > best[0]:
                        best = (score, cfg)
        return best[1]


def preference_rows(events, records, metadata):
    # The most recent explicit assessment of a pair supersedes earlier ones.
    pairs = {}
    for e in events:
        if e["action"] not in ("prefer", "keep", "tie", "neither") or not e["anchor"]:
            continue
        a, b = e["drawing"], e["anchor"]
        key = (
            e["case"],
            *sorted((records[a]["programHash"], records[b]["programHash"])),
        )
        pairs[key] = e
    rows = []
    for event in pairs.values():
        if event["action"] not in ("prefer", "keep"):
            continue
        win, lose = event["drawing"], event["anchor"]
        if event["action"] == "keep":
            win, lose = lose, win
        case = event["case"]
        rows.append(
            {
                "case": case,
                "split": metadata[case]["split"],
                "winner": win,
                "loser": lose,
                "event": event["id"],
                "delta": (
                    np.array(records[win]["features"]) - records[lose]["features"]
                ).tolist(),
            }
        )
    return rows


def fit(rows):
    train = [r for r in rows if r["split"] == "train"]
    if not train:
        raise ValueError("A comparison on a training photo is needed before fitting.")
    x = np.array([r["delta"] for r in train])
    cases = Counter(r["case"] for r in train)
    sample = np.array([1 / len(cases) / cases[r["case"]] for r in train])

    def loss(w):
        scores = x @ w
        return (
            float(sample @ np.logaddexp(0, -scores) + 0.04 * (w @ w)),
            -(sample * expit(-scores)) @ x + 0.08 * w,
        )

    result = minimize(
        loss, np.zeros(x.shape[1]), jac=True, method="L-BFGS-B", options={"ftol": 1e-12}
    )
    if not result.success or not np.isfinite(result.x).all():
        raise ValueError("Preference fit failed")
    weights = result.x
    metrics = {}
    for split in ("train", "holdout", "comparison"):
        splitrows = [r for r in rows if r["split"] == split]
        margins = np.array([np.asarray(r["delta"]) @ weights for r in splitrows])
        metrics[split] = {
            "pairs": len(splitrows),
            "photos": len({r["case"] for r in splitrows}),
            "correct": int((margins > 1e-9).sum()),
            "ties": int((abs(margins) <= 1e-9).sum()),
            "logLoss": float(np.logaddexp(0, -margins).mean())
            if len(margins)
            else None,
        }
    model = {
        "features": FEATURES,
        "weights": weights.tolist(),
        "trainingEvents": sorted(r["event"] for r in train),
        "metrics": metrics,
        "method": "photo-balanced L2 pairwise logistic v1",
    }
    model["id"] = digest(model)
    return model
