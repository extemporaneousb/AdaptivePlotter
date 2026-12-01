"""Local cross-attention over registered curves with a copy/redraw/create output head."""

import hashlib
import json
import subprocess

import numpy as np
import torch
from torch import nn
from torch.nn import functional as F

WIDTH = 128
KNOTS = 9


class Block(nn.Module):
    def __init__(self):
        super().__init__()
        self.attention = nn.MultiheadAttention(WIDTH, 4, batch_first=True)
        self.norm1 = nn.LayerNorm(WIDTH)
        self.norm2 = nn.LayerNorm(WIDTH)
        self.feed = nn.Sequential(
            nn.Linear(WIDTH, 2 * WIDTH), nn.GELU(), nn.Linear(2 * WIDTH, WIDTH)
        )

    def forward(self, query, context):
        update = self.attention(query, context, context, need_weights=False)[0]
        query = self.norm1(query + update)
        return self.norm2(query + self.feed(query))


class Artist(nn.Module):
    def __init__(self, features):
        super().__init__()
        self.photo = nn.Linear(384, WIDTH)
        self.stroke = nn.Linear(features + 2 * KNOTS + 4, WIDTH)
        self.blocks = nn.ModuleList(Block() for _ in range(3))
        self.keep = nn.Linear(WIDTH, 1)
        self.edit = nn.Linear(WIDTH, 1)
        self.curve = nn.Linear(WIDTH, KNOTS * 2)
        nn.init.zeros_(self.curve.weight)
        nn.init.zeros_(self.curve.bias)

    def forward(self, paths, evidence, patches, extent):
        mid = paths.mean(-2)
        relative = (paths - mid.unsqueeze(-2)) / 8
        local = (mid - mid[:, :1]) / 8
        coords = torch.cat([relative.flatten(-2), mid / extent, local, evidence], -1)
        context = self.stroke(coords) + self.photo(12 * patches)
        query = context[:, :1]
        for block in self.blocks:
            query = block(query, context)
        query = query[:, 0]
        delta = 24 * torch.tanh(self.curve(query).reshape(-1, KNOTS, 2) / 12)
        return self.keep(query)[:, 0], self.edit(query)[:, 0], paths[:, 0] + delta


class Case:
    def __init__(self, root, record, load_keepers=True):
        self.root = root / "cases" / record["id"]
        self.record = record
        with np.load(self.root / "features.npz") as a:
            self.paths = torch.from_numpy(a["anchor"])
            self.feat = torch.from_numpy(a["feat"])
            self.extent = torch.from_numpy(a["extent"])
            grid = torch.from_numpy(a["dino"]).reshape(-1, 384)
            self.dino = grid[a["cell"]]
            self.nbr = torch.from_numpy(a["nbr"])
            self.vertices = a["vertices"]
            self.offsets = a["offsets"]
            target_count = len(record["teachers"]) if load_keepers else int(load_keepers is not None)
            self.pairs = [
                (a["ids" + str(i)], a["target" + str(i)])
                for i in range(target_count)
            ]

    def batch(self, ids):
        n = self.nbr[ids]
        return self.paths[n], self.feat[n], self.dino[n], self.extent

    def original(self, index):
        return self.vertices[self.offsets[index] : self.offsets[index + 1]]


def loss_batch(model, case, rng, synthetic):
    # Draw keeper and native teachers separately so plentiful native paths cannot drown out keepers.
    i = (
        int(rng.integers(1, len(case.pairs)))
        if len(case.pairs) > 1 and rng.random() < 0.75
        else 0
    )
    ids, targets = case.pairs[i]
    chosen = rng.choice(len(ids), min(40, len(ids)), replace=False)
    good = ids[chosen]
    bad = rng.choice(
        np.setdiff1d(np.arange(len(case.paths)), ids), len(good) * 2, replace=False
    )
    paths, feat, patch, extent = case.batch(np.r_[good, bad])
    n = len(good)
    goal = torch.from_numpy(targets[chosen])
    if synthetic:
        # Known target is either intact, split into overlapping halves, displaced,
        # or represented by a straight photo query after dropping the target.
        u = torch.linspace(0, 1, KNOTS)[:, None]
        for j in range(n):
            y = goal[j]
            action = int(rng.integers(4))
            flag = feat[j, 0, -1]
            flag.zero_()
            if action == 0:
                paths[j, 0] = y
            elif action == 1:
                paths[j, 0] = F.interpolate(
                    y[:6].T[None], size=KNOTS, mode="linear", align_corners=True
                )[0].T
                paths[j, 1] = F.interpolate(
                    y[4:].T[None], size=KNOTS, mode="linear", align_corners=True
                )[0].T
            elif action == 2:
                paths[j, 0] = y + torch.tensor(rng.uniform(-3, 3, 2), dtype=y.dtype)
            else:
                direction = F.normalize(y[-1] - y[0], dim=0)
                paths[j, 0] = y.mean(0) + 4 * (u - 0.5) * direction
                feat[j, 0, -18:] = 0
                flag.fill_(1)
    keep, edit, pred = model(paths, feat, patch, extent)
    anchor = paths[:n, 0]
    change = (torch.linalg.vector_norm(goal - anchor, dim=-1).amax(-1) > 0.32) | (
        feat[:n, 0, -1] > 0.5
    )
    geom = F.smooth_l1_loss(pred[:n], goal)
    tangent = F.smooth_l1_loss(torch.diff(pred[:n], dim=1), torch.diff(goal, dim=1))
    ranking = F.softplus(-keep[:n]).mean() + F.softplus(keep[n:]).mean()
    return (
        ranking
        + 0.7 * F.binary_cross_entropy_with_logits(edit[:n], change.float())
        + 0.6 * geom
        + 0.3 * tangent
    )


def infer(model, case):
    values = []
    with torch.inference_mode():
        for ids in torch.arange(len(case.paths)).split(192):
            values.append([a.numpy() for a in model(*case.batch(ids))])
    return [np.concatenate(v) for v in zip(*values)]


def spline(knots):
    # Interpolating cubics used only to sample the head's predicted vertices.
    padded = np.concatenate([knots[:1], knots, knots[-1:]])
    a, b, c, d = [padded[i : i + len(knots) - 1] for i in range(4)]
    t = np.linspace(0, 1, 5, endpoint=False)[None, :, None]
    pts = 0.5 * (
        2 * b[:, None]
        + (-a + c)[:, None] * t
        + (2 * a - 5 * b + 4 * c - d)[:, None] * t * t
        + (-a + 3 * b - 3 * c + d)[:, None] * t**3
    )
    return np.concatenate([pts.reshape(-1, 2), knots[-1:]])


def select(case, outputs, budget, noise=None, *, length_reference=None):
    scores, edit, curves = outputs
    order = np.argsort(-(scores if noise is None else scores + noise), kind="stable")
    # Try the registered clean program's proportions before filling any
    # remaining slots from overflow. Length bins use nine clipped knots.
    anchors = case.paths.numpy()
    free = case.feat[:, -1].numpy() > 0.5
    edited = (edit > 0) | free
    geometry = np.where(edited[:, None, None], curves, anchors)
    geometry = np.clip(geometry, 0, case.extent.numpy())
    lengths = np.linalg.norm(np.diff(geometry, axis=1), axis=-1).sum(1)
    target = case.pairs[0][1] if length_reference is None else length_reference
    base_len = np.linalg.norm(np.diff(target, axis=1), axis=-1).sum(1)
    bounds = np.array([2.0, 5.0, 12.0, 25.0])
    bins = np.searchsorted(bounds, lengths)
    fractions = np.bincount(np.searchsorted(bounds, base_len), minlength=5) / len(
        base_len
    )
    quotas = np.diff(np.r_[0, np.rint(budget * np.cumsum(fractions)).astype(int)])
    used = np.zeros(5, int)
    chosen = []
    cells = {}

    def take(idx):
        p = geometry[idx]
        loc = tuple(np.floor(p.mean(0)).astype(int))
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for other in cells.get((loc[0] + dx, loc[1] + dy), ()):
                    q = geometry[other]
                    if (
                        min(
                            np.linalg.norm(p - q, axis=1).mean(),
                            np.linalg.norm(p - q[::-1], axis=1).mean(),
                        )
                        < 0.55
                    ):
                        return False
        cells.setdefault(loc, []).append(idx)
        chosen.append(int(idx))
        return True

    overflow = []
    for i in order:
        if lengths[i] < 0.7:
            continue
        if used[bins[i]] >= quotas[bins[i]]:
            overflow.append(i)
        elif take(i):
            used[bins[i]] += 1
        if len(chosen) == budget:
            break
    for i in overflow:
        if len(chosen) == budget:
            break
        take(i)
    return chosen, edited, geometry


def selected_paths(case, ids, edited, geometry):
    """Materialize the same bounded micrometre geometry for exports and proposal sources."""
    extent = case.extent.numpy()
    for i in ids:
        action = "add" if i >= len(case.offsets) - 1 else "redraw" if edited[i] else "copy"
        p = case.original(i) if action == "copy" else spline(geometry[i])
        xy = np.minimum(
            np.maximum(np.rint(1000 * p), 0), np.floor(1000 * extent.astype(float))
        ).astype(int)
        xy = xy[np.r_[True, np.any(np.diff(xy, axis=0), axis=1)]]
        if len(xy) >= 2:
            yield int(i), action, xy


def render(case, outputs, budget, dest, native, noise=None, *, length_reference=None):
    if not 1 <= budget <= 2000:
        raise ValueError("native budget must be between 1 and 2000")
    ids, edited, geometry = select(
        case, outputs, budget, noise, length_reference=length_reference
    )
    extent = case.extent.numpy()
    lines, actions, kept = [], [], []
    for i, action, xy in selected_paths(case, ids, edited, geometry):
        lines.append(xy.ravel().tolist())
        actions.append(action)
        kept.append(i)
    dest.mkdir(parents=True, exist_ok=True)
    payload = json.dumps([extent.tolist(), lines], separators=(",", ":")).encode()
    h = hashlib.sha256(payload).hexdigest()
    paths = {"extent": extent.tolist(), "paths": lines, "geometryID": h}
    (dest / "paths.json").write_text(json.dumps(paths, separators=(",", ":")))
    ret = subprocess.run(
        [native, dest / "paths.json", dest], check=True, capture_output=True, text=True
    )
    program = json.loads((dest / "program.json").read_bytes())
    assert (
        len(program["strokes"]) == len(kept)
        and ret.stdout.strip() == bytes(program["contentHash"]["bytes"]).hex()
    )
    ink = (
        sum(
            np.linalg.norm(np.diff(np.array(x).reshape(-1, 2), axis=0), axis=1).sum()
            for x in lines
        )
        / 1000
    )
    record = {
        "ids": kept,
        "actions": actions,
        "strokes": len(kept),
        "inkMM": ink,
        "hash": ret.stdout.strip(),
    }
    (dest / "selection.json").write_text(json.dumps(record))
    return record
