"""Grow a fixed native Flow prefix using uncovered evidence across a registered photograph."""

import argparse
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import tempfile

import cv2
import numpy as np
from PIL import Image
from scipy import sparse
from scipy.spatial import cKDTree

METHOD = "whole-crop-conditional-coverage-v1"
MARGINAL = np.array([1., .18, .035, 0.])
SAMPLE_MM = .32
SUPPORT_MM = .75
OCCUPATION_MM = .65
OCCUPATION_WEIGHT = .13


def native_paths(program, limit=None):
    """Read native x-right, y-up millimetres in stored pen order."""
    return [
        np.array([(point["x"], point["y"]) for point in stroke["path"]["points"]], dtype=float)
        for stroke in program["strokes"][:limit]
    ]


def _samples(path, step=SAMPLE_MM):
    span = np.linalg.norm(np.diff(path, axis=0), axis=1)
    ends = np.r_[0., span.cumsum()]
    ticks = np.linspace(0, ends[-1], max(3, int(np.ceil(ends[-1] / step)) + 1))
    points = np.column_stack([np.interp(ticks, ends, values) for values in path.T])
    return points, ends[-1]


def _signature(path, length):
    ticks, _ = _samples(path, length / 8 + 1e-8)
    center = tuple(np.floor(ticks.mean(axis=0) / .4).astype(int))
    return center, ticks


def _equivalent(neighborhood, center, ticks):
    """Find near-identical complete strokes, including reversed traversal."""
    return [
        index
        for dx in (-1, 0, 1) for dy in (-1, 0, 1)
        for index, prior in neighborhood.get((center[0]+dx, center[1]+dy), ())
        if min(np.linalg.norm(ticks - prior, axis=1).mean(),
               np.linalg.norm(ticks - prior[::-1], axis=1).mean()) < .28
    ]


def _directions(points):
    direction = np.gradient(points, axis=0)
    return direction / np.maximum(np.linalg.norm(direction, axis=1, keepdims=True), 1e-9)


def _validated_extent(extent):
    extent = np.asarray(extent, dtype=float)
    if extent.shape != (2,) or not np.isfinite(extent).all() or min(extent) <= 0:
        raise ValueError("Expected a finite positive native drawing extent")
    return extent


def _path(values, extent):
    points = np.asarray(values, dtype=float)
    if (points.ndim != 2 or points.shape[1] != 2 or len(points) < 2
            or not np.isfinite(points).all() or (points < 0).any() or (points > extent).any()):
        raise ValueError("Invalid native path for the registered extent")
    return points


def _photo_targets(crop, extent):
    with Image.open(crop) as original:
        shape = np.array(original.size)
        if not np.isclose(shape[0] / shape[1], extent[0] / extent[1], rtol=1e-6):
            raise ValueError("Drawing extent does not match the registered photo aspect")
        image = np.asarray(original.convert("RGB"))
    factor = min(1., 720 / max(shape))
    if factor < 1.:
        size = tuple(np.maximum(1, np.rint(shape * factor).astype(int)))
        image = cv2.resize(image, size, interpolation=cv2.INTER_AREA)
    size = np.array(image.shape[:2][::-1])
    scale = extent / size
    lab = cv2.cvtColor(image, cv2.COLOR_RGB2LAB)
    strength = np.zeros(lab.shape[:2], dtype=np.float32)
    broad = np.zeros_like(strength)
    angle = np.zeros_like(strength)
    for sigma in (.7, 1.55):
        for channel in cv2.split(lab):
            plate = cv2.GaussianBlur(channel, (0, 0), sigma)
            edge = cv2.Canny(plate, 17, 45, L2gradient=True) > 0
            grad_x = cv2.Sobel(plate, cv2.CV_32F, 1, 0)
            grad_y = cv2.Sobel(plate, cv2.CV_32F, 0, 1)
            magnitude = np.hypot(grad_x, grad_y) * edge
            update = magnitude > strength
            # Pixel-space gradient is x-right/y-down. The native tangent
            # perpendicular to it is (grad_y, grad_x) in y-up coordinates.
            angle[update] = np.arctan2(grad_x[update] * scale[0], grad_y[update] * scale[1])
            strength = np.maximum(strength, magnitude)
            if sigma > 1.:
                broad = np.maximum(broad, magnitude)
    y, x = np.nonzero(strength)
    points = (np.column_stack([x, size[1] - 1 - y]) + .5) * scale
    directions = np.column_stack([np.cos(angle[y, x]), np.sin(angle[y, x])])
    density = cv2.GaussianBlur((strength > 0).astype(np.float32), (0, 0),
                              2.5 / scale[0], sigmaY=2.5 / scale[1])
    contrast = np.minimum(1., strength[y, x] / 135.)
    persistent = cv2.dilate(broad, np.ones((3, 3), np.uint8))[y, x] > 0
    values = (.16 + .22 * contrast + .07 * persistent) / np.sqrt(1. + 12. * density[y, x])

    # Keep one oriented observation per small physical cell and direction.
    # Straight contours crossing a tight corner need distinct targets there.
    cell = np.floor(points / .50).astype(int)
    direction_bin = np.floor(np.mod(angle[y, x] + np.pi / 8, np.pi) / (np.pi / 4)).astype(int)
    keys = cell[:, 0] + (int(extent[0] / .50) + 1) * (cell[:, 1] + (int(extent[1] / .50) + 1) * direction_bin)
    priority = np.argsort(-values, kind="stable")
    _, representatives = np.unique(keys[priority], return_index=True)
    keep = priority[representatives]
    return points[keep], directions[keep], values[keep]


class _Coverage:
    def __init__(self, crop, extent):
        self.points, self.directions, evidence = _photo_targets(crop, extent)
        self.tree = cKDTree(self.points)
        self.width, height = np.floor(extent / OCCUPATION_MM).astype(int) + 1
        self.weights = np.r_[evidence, np.full(self.width * height, OCCUPATION_WEIGHT)]

    def describe(self, path):
        samples, length = _samples(path)
        tangents = _directions(samples)
        neighbors = self.tree.query_ball_point(samples, SUPPORT_MM)
        sizes = np.fromiter(map(len, neighbors), int)
        hits = np.fromiter((i for group in neighbors for i in group), int, count=int(sizes.sum()))
        matched_samples = np.repeat(np.arange(len(samples)), sizes)
        aligned = np.abs((self.directions[hits] * tangents[matched_samples]).sum(axis=1)) >= .72
        covered = np.unique(hits[aligned])
        support = np.zeros(len(samples), bool)
        support[matched_samples[aligned]] = True
        bounds = np.flatnonzero(np.diff(np.r_[True, support, True]))
        spacing = length / (len(samples) - 1)
        gap = max(np.diff(bounds)[::2], default=0) * spacing

        cells = np.floor(samples / OCCUPATION_MM).astype(int)
        occupied = np.unique(cells[:, 0] + self.width * cells[:, 1])
        targets = np.r_[covered, len(self.points) + occupied]
        coarse, _ = _samples(path, 1.15)
        segments = np.diff(coarse, axis=0)
        segments /= np.maximum(np.linalg.norm(segments, axis=1, keepdims=True), 1e-9)
        turn = np.arccos(np.clip((segments[1:] * segments[:-1]).sum(axis=1), -1, 1))
        abrupt = np.maximum(0, turn - 1.).sum()
        # Occupation cancels on the first stroke through a cell and charges repeats.
        # Weak evidence and unsupported bridges carry a cost at every density.
        linear = (-OCCUPATION_WEIGHT * len(occupied) - .055 * length
                  - .22 * length * (1. - support.mean())
                  - .16 * max(0., gap - 1.15) - .05 * abrupt)
        return targets, linear, support.mean()


@dataclass(frozen=True)
class CoverageBank:
    strokes: dict
    sources: dict
    matrix: sparse.csr_matrix
    columns: sparse.csc_matrix
    weights: np.ndarray
    linear: np.ndarray
    seed_rows: dict
    seed_conflicts: dict

    def select(self, seed_name, n, maximum):
        """Return residual IDs in append order, up to the positive-gain capacity."""
        seed = self.seed_rows[seed_name]
        if type(n) is not int or not 0 <= n <= len(seed) or type(maximum) is not int or maximum < 0:
            raise ValueError("Invalid seed length or stroke budget")
        if maximum <= n or not self.strokes:
            return ()
        keys = tuple(self.strokes)
        rows = self.matrix
        choices = len(keys)
        counts = np.asarray(rows[seed[:n]].sum(axis=0)).ravel().astype(np.int32)
        candidate_rows = rows[:choices]
        columns = self.columns
        gain = candidate_rows @ (self.weights * MARGINAL[counts.clip(0, 3)]) + self.linear
        for duplicates in self.seed_conflicts[seed_name][:n]:
            gain[duplicates] = -np.inf
        added = []
        for _ in range(min(choices, maximum - n)):
            best = int(np.argmax(gain))
            if gain[best] <= 1e-9:
                break
            added.append(keys[best])
            gain[best] = -np.inf
            targets = rows.indices[rows.indptr[best]:rows.indptr[best + 1]]
            targets = targets[counts[targets] < 3]
            before = counts[targets]
            counts[targets] += 1
            difference = self.weights[targets] * (MARGINAL[before + 1] - MARGINAL[before])
            starts = columns.indptr[targets]
            sizes = columns.indptr[targets + 1] - starts
            ends = sizes.cumsum()
            offsets = np.repeat(starts + sizes - ends, sizes) + np.arange(sizes.sum())
            affected = columns.indices[offsets]
            gain += np.bincount(affected, weights=np.repeat(difference, sizes), minlength=choices)
        return tuple(added)


def prepare(crop, extent, proposals, seeds):
    """Prepare native y-up candidate geometry and every eligible exact seed stroke."""
    extent = _validated_extent(extent)
    coverage = _Coverage(crop, extent)
    strokes, sources = {}, {}
    descriptions, linear = [], []
    neighborhood = {}
    for family, paths in proposals.items():
        for values in paths:
            path = _path(values, extent)
            length = np.linalg.norm(np.diff(path, axis=0), axis=1).sum()
            if length < .7:
                continue
            center, ticks = _signature(path, length)
            if _equivalent(neighborhood, center, ticks):
                continue
            targets, score, supported = coverage.describe(path)
            if supported < .24:
                continue
            index = len(strokes)
            key = f"curve-{index}"
            strokes[key] = path.copy()
            sources[key] = family
            descriptions.append(targets)
            linear.append(score)
            neighborhood.setdefault(center, []).append((index, ticks))
    seed_rows, seed_conflicts = {}, {}
    for name, program in seeds.items():
        field = program["fieldExtent"]
        if not np.allclose([field["width"], field["height"]], extent, rtol=0., atol=1e-8):
            raise ValueError(f"Seed {name} has a different native extent")
        rows, conflicts = [], []
        for values in native_paths(program, limit=47):
            path = _path(values, extent)
            length = np.linalg.norm(np.diff(path, axis=0), axis=1).sum()
            if length <= 0:
                raise ValueError(f"Seed {name} has a zero-length stroke")
            center, ticks = _signature(path, length)
            conflicts.append(_equivalent(neighborhood, center, ticks))
            targets, _, _ = coverage.describe(path)
            rows.append(len(descriptions))
            descriptions.append(targets)
        seed_rows[name] = np.asarray(rows, dtype=int)
        seed_conflicts[name] = conflicts
    offsets = np.r_[0, np.cumsum([len(ids) for ids in descriptions], dtype=int)]
    indices = np.concatenate(descriptions) if descriptions else np.array([], dtype=int)
    matrix = sparse.csr_matrix((np.ones(len(indices)), indices, offsets),
                               shape=(len(descriptions), len(coverage.weights)))
    return CoverageBank(strokes, sources, matrix, matrix[:len(strokes)].tocsc(), coverage.weights,
                        np.asarray(linear), seed_rows, seed_conflicts)


def _digest(content):
    return hashlib.sha256(content).hexdigest()


def _program_fields(files):
    programs = {}
    for name_and_path in files:
        name, path = name_and_path.split("=", 1)
        if name in programs:
            raise ValueError(f"Duplicate input family {name}")
        content = Path(path).read_bytes()
        programs[name] = (json.loads(content), _digest(content))
    return programs


def build(crop, region, seed_files, proposal_files, fusion_file, maximum):
    if min(region[:2]) < 0 or maximum < 0:
        raise ValueError("Expected a nonnegative crop origin and stroke budget")
    crop_hash = _digest(crop.read_bytes())
    with Image.open(crop) as im:
        if list(im.size) != region[2:]:
            raise ValueError("Crop pixels and registered rectangle have different dimensions")
    seeds = _program_fields(seed_files)
    proposals = _program_fields(proposal_files)
    field = next(iter(seeds.values()))[0]["fieldExtent"]
    extent = [field["width"], field["height"]]
    for name, (program, _) in [*seeds.items(), *proposals.items()]:
        field = program["fieldExtent"]
        if [field["width"], field["height"]] != extent:
            raise ValueError(f"Program {name} has a different native extent")
        if f"|image={crop_hash}|" not in program["source"]["sourceIdentifier"]:
            raise ValueError(f"Program {name} was not traced from the registered crop")
    for name, (program, _) in proposals.items():
        source = program["source"]["sourceIdentifier"]
        if "|face=false|" not in source or "|mask=false|" not in source:
            raise ValueError(f"Proposal family {name} must cover the full unmasked crop")
    families = {name: native_paths(program) for name, (program, _) in proposals.items()}
    provenance = {"method": METHOD, "codeSHA256": _digest(Path(__file__).read_bytes()),
                  "seedSHA256": {name: digest for name, (_, digest) in seeds.items()},
                  "proposalSHA256": {name: digest for name, (_, digest) in proposals.items()}}
    if fusion_file:
        content = Path(fusion_file).read_bytes()
        fusion = json.loads(content)
        if fusion["cropSHA256"] != crop_hash:
            raise ValueError("Frozen fusion proposals were not traced from the registered crop")
        # The native bridge and Python can evaluate the same ratio in a
        # different operation order. Keep the native extent authoritative.
        fused_extent = _validated_extent(fusion["extent"])
        if not np.allclose(fused_extent, extent, rtol=0., atol=1e-8):
            raise ValueError("Frozen fusion proposals have a different native extent")
        candidates = fusion["candidates"]
        encoded = json.dumps(candidates, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()
        if fusion["candidatesSHA256"] != _digest(encoded):
            raise ValueError("Frozen fusion proposal geometry does not match its receipt")
        families["frozen-fusion"] = [np.asarray(item["path"]).reshape(-1, 2) for item in candidates.values()]
        provenance["fusionSHA256"] = _digest(content)
        provenance["fusionCandidatesSHA256"] = fusion["candidatesSHA256"]
    bank = prepare(crop, extent, families, {name: program for name, (program, _) in seeds.items()})
    baseline = bank.select(next(iter(seeds)), 0, maximum)
    variants = {
        name: {str(n): baseline if n == 0 else bank.select(name, n, maximum)
               for n in range(len(rows) + 1)}
        for name, rows in bank.seed_rows.items()
    }
    used = set(baseline)
    for variant in variants.values():
        for order in variant.values():
            used.update(order)
    registration = {"extent": extent, "region": region, "cropSHA256": crop_hash}
    return {
        "coverage": {"type": "sequence", "order": baseline, **registration,
                     "strokes": {key: path.ravel().tolist() for key, path in bank.strokes.items() if key in used},
                     "sources": {key: family for key, family in bank.sources.items() if key in used},
                     "provenance": provenance},
        "hybrid": {"type": "conditional", "variants": variants, **registration, "provenance": provenance},
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("crop", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--region", type=int, nargs=4, required=True, metavar=("X", "Y", "W", "H"))
    parser.add_argument("--seed", action="append", required=True, metavar="NAME=PROGRAM")
    parser.add_argument("--program", action="append", default=[], metavar="FAMILY=PROGRAM")
    parser.add_argument("--fusion", type=Path)
    parser.add_argument("--maximum", type=int, default=561)
    args = parser.parse_args()
    result = build(args.crop, args.region, args.seed, args.program, args.fusion, args.maximum)
    with tempfile.TemporaryDirectory(dir=args.output.parent) as temporary:
        staged = Path(temporary) / args.output.name
        staged.write_text(json.dumps(result, separators=(",", ":"), allow_nan=False) + "\n")
        staged.replace(args.output)
