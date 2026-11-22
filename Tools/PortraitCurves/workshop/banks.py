"""Produce nested, pen-width-aware subject and context stroke sequences."""

import hashlib
import heapq
import sys
from dataclasses import dataclass
from pathlib import Path

import cv2
import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "model"))
from curve_head import read_json as read
from features import FEATURE_NAMES
from geometry import (
    Proposal,
    cleaned_points,
    path_samples,
    propose_edits,
    propose_joins,
    propose_new_curves,
)

WEIGHTS = np.r_[
    read(Path(__file__).resolve().parents[1] / "model/initial-weights.json")["weights"],
    1.15,
    1.35,
]
NAMES = list(FEATURE_NAMES) + ["fresh_pen_footprint_fraction", "remaining_tonal_demand"]
SCALE = 8
MIN_PATH = 1.2
MIN_FRESH = 0.46


class Foreground:
    def __init__(self, raw, extent, photo):
        self.extent = extent
        self.shape = tuple(np.ceil(extent[::-1] * SCALE).astype(int))
        self.mask = (
            cv2.resize(raw, self.shape[::-1], interpolation=cv2.INTER_LINEAR) >= 128
        )
        self.source_mask = raw >= 128
        # Clearance covers the pen radius and the half-diagonal of a footprint pixel.
        dist = cv2.distanceTransform(
            np.pad(self.mask.astype("uint8"), 1), cv2.DIST_L2, cv2.DIST_MASK_PRECISE
        )[1:-1, 1:-1]
        self.safe = dist / SCALE >= 0.32
        self.tone_grid = tuple(np.ceil(np.array(self.shape) / 16).astype(int))
        yy, xx = np.indices(self.shape)
        ids = (yy // 16 * self.tone_grid[1] + xx // 16).ravel()
        gray = cv2.resize(photo.image, self.shape[::-1], interpolation=cv2.INTER_LINEAR)
        counts = np.bincount(ids, weights=self.mask.ravel())
        dark = np.bincount(ids, weights=((1 - gray) * self.mask).ravel()) / np.maximum(
            1, counts
        )
        self.target = counts * np.clip(0.035 + 0.72 * dark**1.65, 0, 1)
        self.tone_ids = ids
        rv = np.arange(-2, 3)
        self.offsets = np.array(np.meshgrid(rv, rv)).reshape(2, -1).T

    def indices(self, points):
        return np.clip(
            np.floor(points * SCALE).astype(int), [0, 0], np.array(self.shape[::-1]) - 1
        )

    def clip(self, points):
        if len(points) < 2:
            return None
        arc = np.r_[0.0, np.cumsum(np.linalg.norm(np.diff(points, axis=0), axis=1))]
        if arc[-1] < MIN_PATH:
            return None
        steps = np.linspace(0, arc[-1], int(np.ceil(arc[-1] / 0.09)) + 1)
        samples = np.column_stack([np.interp(steps, arc, points[:, i]) for i in [0, 1]])
        inds = self.indices(samples)
        safe = self.safe[inds[:, 1], inds[:, 0]] & np.all(
            (samples >= 0) & (samples <= self.extent), axis=1
        )
        if not safe.all():
            hits = np.flatnonzero(np.diff(np.r_[0, safe, 0])).reshape(-1, 2)
            if not len(hits):
                return None
            start, stop = max(hits, key=lambda pair: pair[1] - pair[0])
            if steps[stop - 1] - steps[start] < MIN_PATH:
                return None
            points = np.vstack(
                [
                    samples[start],
                    points[(arc > steps[start]) & (arc < steps[stop - 1])],
                    samples[stop - 1],
                ]
            )
            samples = samples[start:stop]
        # At most one retained subarc per parent, even if clipping crosses several mask islands.
        candidates = (
            np.floor(samples[:, None, :] * SCALE).astype(int) + self.offsets[None, :, :]
        )
        delta = (candidates + 0.5) / SCALE - samples[:, None, :]
        ix = candidates[(delta * delta).sum(axis=2) <= 0.20**2]
        ix = ix[(ix >= 0).all(axis=1) & (ix < self.shape[::-1]).all(axis=1)]
        ink = np.unique(ix[:, 1] * self.shape[1] + ix[:, 0]).astype(np.int32)
        if not len(ink) or not self.mask.ravel()[ink].all():
            return None
        return points, ink


@dataclass
class Candidate:
    proposed: Proposal
    features: list
    local: float
    cells: np.ndarray
    ink: np.ndarray
    tone: np.ndarray
    tone_counts: np.ndarray
    length: float


def load_tiles(paths, crop, extent, start_index):
    tile_hashes = []
    output = []
    for tile_num, path in enumerate(paths, start_index):
        tile = read(path)
        tile_hashes.append(tile["programHash"])
        x, y, w, h = tile["crop"]
        offset = (np.array([x, y]) - crop[:2]) * 100 / crop[3]
        size = np.array([w, h]) * 100 / crop[3]
        for i, raw in enumerate(tile["paths"]):
            pts = cleaned_points(np.array(raw) * h / crop[3] + offset)
            if len(pts) < 2:
                continue
            # Only take complete paths from a tile interior; preserve original crop edges.
            lower = np.min(pts, axis=0) - offset
            upper = offset + size - np.max(pts, axis=0)
            if np.any((lower < 0.35) & (offset > 0.1)) or np.any(
                (upper < 0.35) & (offset + size < extent - 0.1)
            ):
                continue
            if np.linalg.norm(np.diff(pts, axis=0), axis=1).sum() < MIN_PATH:
                continue
            output.append(
                Proposal(f"tile:{path.stem}:{i}", "base", pts, ((tile_num, i),))
            )
    return output, tile_hashes


def make_bank(paths, crop, extent, base, photo, mask, edits=True):
    tile_base, tile_hashes = load_tiles(paths, crop, extent, 3)
    photo.trace_strength[
        cv2.resize(
            mask.mask.astype("uint8"),
            photo.trace_strength.shape[::-1],
            interpolation=cv2.INTER_NEAREST,
        )
        == 0
    ] = 0
    # Original long-range paths and joins stay available alongside finer native paths.
    pool = base + (list(propose_joins(base)) if base else []) + tile_base
    seen = set()
    bank = []

    def add(proposal):
        result = mask.clip(proposal.points)
        if result is None:
            return
        pts, ink = result
        signature = hashlib.blake2b(ink.tobytes(), digest_size=16).digest()
        if signature in seen:
            return
        seen.add(signature)
        proposal.points = pts
        uniform, length = path_samples(pts)
        f, cells = photo.describe(
            uniform, length, proposal.join_gap, proposal.deformation
        )
        tone, tone_counts = np.unique(mask.tone_ids[ink], return_counts=True)
        bank.append(
            Candidate(
                proposal,
                f,
                float(WEIGHTS[:8] @ f),
                cells,
                ink,
                tone,
                tone_counts,
                length,
            )
        )

    for p in pool:
        add(p)
    control = len(bank)
    if not edits:
        return bank, control, tile_hashes
    # Apply the expensive deformation search to full-crop paths and the strongest
    # long native detail paths. Coverage scoring and all eligibility rules are shared.
    detail = sorted(
        (
            c
            for c in bank
            if c.proposed.identifier.startswith("tile:") and c.length >= 3
        ),
        key=lambda c: -c.local,
    )[:1200]
    edit_base = [
        c.proposed
        for c in bank
        if c.proposed.operator == "base"
        and not c.proposed.identifier.startswith("tile:")
    ]
    for p in propose_edits(edit_base + [c.proposed for c in detail], photo):
        add(p)
    for p in propose_new_curves(base, photo):
        add(p)

    return bank, control, tile_hashes


def choose(bank, limit, mask, affinity, maximum):
    used = set()
    painted = np.zeros(mask.mask.size, dtype=bool)
    cell_rewards = WEIGHTS[8] + WEIGHTS[9] * affinity.copy()
    received = np.zeros_like(mask.target)

    def evaluate(i):
        c = bank[i]
        if any(parent in used for parent in c.proposed.parents):
            return None
        fresh = 1 - painted[c.ink].mean()
        if fresh < MIN_FRESH:
            return None
        unmet = np.clip(
            (mask.target[c.tone] - received[c.tone])
            / np.maximum(1, mask.target[c.tone]),
            0,
            1,
        )
        demand = np.average(unmet, weights=c.tone_counts)
        return (
            c.local
            + cell_rewards[c.cells].sum()
            + WEIGHTS[10] * fresh
            + WEIGHTS[11] * demand
        )

    # Re-evaluate stale bounds on demand. All three set-dependent rewards only decrease.
    heap = [
        (-float(c.local + cell_rewards[c.cells].sum() + WEIGHTS[10:].sum()), i)
        for i, c in enumerate(bank[:limit])
    ]
    heapq.heapify(heap)
    order = []
    scores = []
    while heap and len(order) < maximum:
        _, i = heapq.heappop(heap)
        value = evaluate(i)
        if value is None:
            continue
        if heap and value < -heap[0][0] - 1e-9:
            heapq.heappush(heap, (-value, i))
            continue
        c = bank[i]
        order.append(i)
        scores.append(float(value))
        fresh = c.ink[~painted[c.ink]]
        np.add.at(received, mask.tone_ids[fresh], 1)
        painted[fresh] = True
        cell_rewards[c.cells] = 0
        used.update(c.proposed.parents)
    return order, scores
