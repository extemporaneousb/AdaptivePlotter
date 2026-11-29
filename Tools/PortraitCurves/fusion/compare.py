"""Blind best-of-three selection and independently assess checkpoint transfer."""

import argparse
from pathlib import Path

import numpy as np
import torch
from PIL import Image, ImageDraw, ImageOps

from artist import infer, render
from run import SEED, artist, cases, read, save, variation


def comparison_card(dest, case, options):
    paths = [case.root / "photo.png"] + [p / "preview.png" for p in options]
    # Locate the face from parser evidence sampled on the registered curves.
    face = case.feat[:, 27 + 11].numpy() > 0.55
    pts = case.paths.numpy()[face].reshape(-1, 2) / case.extent.numpy()
    rect = np.array([0.0, 0.0, 1.0, 1.0])
    if len(pts):
        lo, hi = np.quantile(pts, [0.025, 0.975], axis=0)
        margin = 0.18 * (hi - lo)
        rect = np.r_[np.maximum(0, lo - margin), np.minimum(1, hi + margin)]
    size = (360, 280)
    board = Image.new("RGB", (len(paths) * size[0], size[1] * 2 + 28), "white")
    draw = ImageDraw.Draw(board)
    for i, path in enumerate(paths):
        with Image.open(path) as raw:
            im = raw.convert("RGB")
            box = tuple(np.rint(rect * np.tile(im.size, 2)).astype(int))
            detail = im.crop(box)
            for j, original in enumerate([im, detail]):
                scaled = ImageOps.contain(
                    original, (size[0] - 4, size[1] - 4), Image.Resampling.LANCZOS
                )
                board.paste(
                    scaled,
                    (
                        i * size[0] + (size[0] - scaled.width) // 2,
                        25 + j * size[1] + (size[1] - scaled.height) // 2,
                    ),
                )
            draw.text(
                (i * size[0] + 8, 5), "Photo" if i == 0 else chr(64 + i), fill="black"
            )
    board.save(dest, quality=93)


def candidates(root, native, budget):
    data = cases(root, "test")
    model = artist(data, root / "base.pt").eval()
    rng = np.random.default_rng(SEED + 5)
    key = {}
    folder = root / "selection-cards"
    folder.mkdir(exist_ok=True)
    for i, c in enumerate(data, 1):
        out = infer(model, c)
        arms = ["base", "sample1", "sample2"]
        for j, arm in enumerate(arms):
            noise = variation(c, out, rng) if j else None
            render(c, out, budget, c.root / arm, native, noise)
        rng.shuffle(arms)
        k = f"sample-{i:02d}"
        comparison_card(folder / (k + ".jpg"), c, [c.root / a for a in arms])
        key[k] = {"case": c.record["id"], "arms": arms}
    save(root / "sample-key.json", key)


def transfer(root, native, budget, choices):
    data = cases(root, "test")
    models = {
        name: artist(data, root / (name + ".pt")).eval()
        for name in ["agent", "shuffled"]
    }
    skey = read(root / "sample-key.json")
    picks = read(choices)
    if picks.keys() != skey.keys() or any(
        v not in ["A", "B", "C", "tie"] for v in picks.values()
    ):
        raise ValueError("one best-of-three vote per case is required")
    key = {}
    folder = root / "transfer-cards"
    folder.mkdir(exist_ok=True)
    rng = np.random.default_rng(SEED + 6)
    for i, c in enumerate(data, 1):
        for arm, m in models.items():
            render(c, infer(m, c), budget, c.root / arm, native)
        k = f"sample-{i:02d}"
        pick = picks[k]
        best = "base" if pick == "tie" else skey[k]["arms"][ord(pick) - 65]
        assert skey[k]["case"] == c.record["id"]
        arms = list(dict.fromkeys(["base", "agent", "shuffled", best]))
        rng.shuffle(arms)
        k = f"held-{i:02d}"
        comparison_card(folder / (k + ".jpg"), c, [c.root / a for a in arms])
        key[k] = {"case": c.record["id"], "arms": arms, "bestOfThree": best}
    save(root / "transfer-key.json", key)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("stage", choices=["candidates", "transfer"])
    p.add_argument("run", type=Path)
    p.add_argument("--native", type=Path, required=True)
    p.add_argument("--budget", type=int, default=256)
    p.add_argument("--choices", type=Path)
    args = p.parse_args()
    torch.set_num_threads(3)
    torch.set_num_interop_threads(1)
    torch.use_deterministic_algorithms(True)
    if args.stage == "candidates":
        candidates(args.run, args.native, args.budget)
    else:
        transfer(args.run, args.native, args.budget, args.choices)
