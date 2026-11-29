"""Train, judge offline, and render the local stroke-fusion pilot."""

import argparse
import json
from pathlib import Path

import numpy as np
import torch
from PIL import Image, ImageDraw, ImageOps
from torch.nn import functional as F

from artist import Artist, Case, infer, loss_batch, render

SEED = 48127


def read(file):
    return json.loads(file.read_bytes())


def save(file, obj):
    file.write_text(json.dumps(obj, indent=2, allow_nan=False))


def cases(root, split):
    return [
        Case(root, r, load_keepers=split == "train")
        for r in read(root / "manifest.json")
        if r["split"] == split
    ]


def artist(corpus, weights=None):
    model = Artist(corpus[0].feat.shape[1])
    if weights:
        model.load_state_dict(
            torch.load(weights, weights_only=True, map_location="cpu")
        )
    return model


def pretrain(root, steps):
    corpus = cases(root, "train")
    rng = np.random.default_rng(SEED)
    torch.manual_seed(SEED)
    model = artist(corpus)
    opt = torch.optim.AdamW(model.parameters(), lr=0.00045)
    losses = []
    for step in range(steps):
        # Warm up on disrupted strokes. Mix in real proposal-to-teacher assignments.
        synthetic = step < steps // 4 or rng.random() < 0.32
        case = corpus[int(rng.integers(len(corpus)))]
        loss = loss_batch(model, case, rng, synthetic)
        opt.zero_grad()
        loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(), 2.0)
        opt.step()
        losses.append(float(loss.detach()))
        if (step + 1) % 50 == 0:
            print(
                "step",
                step + 1,
                "mean loss",
                round(float(np.mean(losses[-50:])), 4),
                flush=True,
            )
    torch.save(model.state_dict(), root / "base.pt")
    save(
        root / "pretraining.json",
        {
            "seed": SEED,
            "losses": losses,
            "parameters": sum(p.numel() for p in model.parameters()),
            "train": [c.record["id"] for c in corpus],
            "steps": steps,
        },
    )


def variation(c, outputs, rng):
    # Coherent exploration across scales, parser regions, appearance and source banks.
    def standardized(x):
        return (x - x.mean(0)) / np.maximum(x.std(0), 0.03)

    regions = c.feat[:, 27:45].numpy()
    families = c.feat[:, 45:].numpy()
    length = np.log1p(np.linalg.norm(np.diff(c.paths.numpy(), axis=1), axis=2).sum(1))
    direction = (
        1.3 * regions @ rng.normal(size=regions.shape[1])
        + 0.9 * families @ rng.normal(size=families.shape[1])
        + 0.65 * standardized(length) * rng.normal()
        + 0.65 * standardized(c.dino.numpy() @ rng.normal(size=384))
        + 0.4 * standardized(outputs[1]) * rng.normal()
    )
    return direction + 0.35 * rng.gumbel(size=len(direction))


def sheet(dest, panels):
    cell_w, cell_h = 370, 320
    board = Image.new("RGB", (cell_w * len(panels), cell_h + 32), "white")
    draw = ImageDraw.Draw(board)
    for i, (file, label) in enumerate(panels):
        with Image.open(file) as img:
            image = ImageOps.contain(
                img.convert("RGB"), (cell_w - 4, cell_h - 4), Image.Resampling.LANCZOS
            )
            board.paste(
                image,
                (
                    cell_w * i + (cell_w - image.width) // 2,
                    (cell_h - image.height) // 2,
                ),
            )
        draw.text((cell_w * i + 8, cell_h + 4), label, fill="#182624")
    board.save(dest, quality=91)


def teach_pairs(root, native, budget):
    corpus = cases(root, "train")
    model = artist(corpus, root / "base.pt").eval()
    rng = np.random.default_rng(SEED + 1)
    dest = root / "teacher"
    dest.mkdir(exist_ok=True)
    mapping = {}
    for c in corpus:
        out = infer(model, c)
        for repeat in range(2):
            key = f"pair-{len(mapping) + 1:02d}"
            opts = []
            for j in range(2):
                folder = dest / key / str(j)
                render(c, out, budget, folder, native, variation(c, out, rng))
                opts.append(folder)
            rng.shuffle(opts)
            mapping[key] = {
                "case": c.record["id"],
                "folders": [str(p.relative_to(root)) for p in opts],
            }
            sheet(
                dest / (key + ".jpg"),
                [(c.root / "photo.png", "Photo")]
                + [(p / "preview.png", v) for p, v in zip(opts, ["A", "B"])],
            )
    save(root / "teacher-key.json", mapping)


def tune(root, labels):
    corpus = {c.record["id"]: c for c in cases(root, "train")}
    mapping = read(root / "teacher-key.json")
    votes = read(labels)
    if set(votes) != set(mapping) or any(
        v not in ["A", "B", "tie"] for v in votes.values()
    ):
        raise ValueError("expected one A, B or tie for each blind pair")
    data = []
    base = artist(list(corpus.values()), root / "base.pt").eval()
    # Cache latent features of the actual proposals whose membership differs.
    # This pilot fine-tunes only the selection head, leaving geometry identical.
    for key, record in mapping.items():
        if votes[key] == "tie":
            continue
        case = corpus[record["case"]]
        lists = [
            set(read(root / p / "selection.json")["ids"]) for p in record["folders"]
        ]
        diffs = [sorted(a - b) for a, b in [lists, lists[::-1]]]
        if not all(diffs):
            continue
        latents = []

        def capture(module, args, latents=latents):
            latents.append(args[0].detach().mean(0))

        hook = base.keep.register_forward_pre_hook(capture)
        with torch.no_grad():
            for ids in diffs:
                base(*case.batch(ids))
        hook.remove()
        data.append((latents[0] - latents[1], 1 if votes[key] == "A" else -1))
    if len(data) < 2:
        raise ValueError("insufficient decisive preference pairs")
    features = torch.stack([p[0] for p in data])
    targets = torch.tensor([p[1] for p in data], dtype=torch.float32)
    rng = np.random.default_rng(SEED + 2)
    perm = rng.permutation(len(targets))
    for name, y in [("agent", targets), ("shuffled", targets[perm])]:
        m = artist(list(corpus.values()), root / "base.pt")
        start = m.keep.weight.detach().clone()
        opt = torch.optim.Adam([m.keep.weight], lr=0.007)
        for _ in range(80):
            # Relative to the pretraining policy. The label-free prior receives zero log odds.
            delta = (m.keep.weight - start)[0]
            logit = features @ delta
            loss = F.softplus(-y * logit).mean() + 0.14 * delta.square().sum()
            opt.zero_grad()
            loss.backward()
            opt.step()
        torch.save(m.state_dict(), root / (name + ".pt"))
    save(
        root / "feedback.json",
        {
            "decisive": len(data),
            "ties": list(votes.values()).count("tie"),
            "shuffledLabelsChanged": int((targets != targets[perm]).sum()),
            "updatedWeights": base.keep.weight.numel(),
            "shuffleSeed": SEED + 2,
        },
    )


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("stage", choices=["pretrain", "pairs", "tune"])
    p.add_argument("run", type=Path)
    p.add_argument("--native", type=Path)
    p.add_argument("--labels", type=Path)
    p.add_argument("--steps", type=int, default=450)
    p.add_argument("--budget", type=int, default=256)
    args = p.parse_args()
    torch.set_num_threads(3)
    torch.set_num_interop_threads(1)
    torch.use_deterministic_algorithms(True)
    if args.stage == "pretrain":
        pretrain(args.run, args.steps)
    elif args.stage == "pairs":
        teach_pairs(args.run, args.native, args.budget)
    elif args.stage == "tune":
        tune(args.run, args.labels)
