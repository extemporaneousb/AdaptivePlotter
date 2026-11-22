"""Encode registered portrait crops using a local DINOv2 ViT-S/14 checkpoint."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile

os.environ.setdefault("XFORMERS_DISABLED", "1")

import numpy as np
from PIL import Image
import torch
from torch.nn import functional as F


REVISION = "da4b3825f0ed64b7398ace00c5062503811d0cff"
CHECKPOINT = "b938bf1bc15cd2ec0feacfe3a1bb553fe8ea9ca46a7e1d8d00217f29aef60cd9"


def digest(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()


def load_encoder(cache, threads):
    sys.path.insert(0, str(cache / ("dinov2-" + REVISION)))
    from dinov2.hub.backbones import dinov2_vits14
    weights = cache / "vits14.pth"
    if digest(weights) != CHECKPOINT:
        raise ValueError("Unexpected DINOv2 ViT-S/14 checkpoint")
    torch.set_num_threads(threads)
    model = dinov2_vits14(pretrained=False)
    model.load_state_dict(torch.load(weights, map_location="cpu", weights_only=True))
    return model.eval().requires_grad_(False)


def encode(model, crop, dest):
    photo_hash = digest(crop)
    if dest.exists():
        receipt = json.loads((dest / "encoder.json").read_bytes())
        if (receipt["checkpointSHA256"] != CHECKPOINT or receipt["photoSHA256"] != photo_hash
                or receipt["featuresSHA256"] != digest(dest / "photo-features.npz")):
            raise ValueError(f"Stale features in {dest}")
        return
    with Image.open(crop) as img:
        w, h = img.size
        size = tuple(14 * max(1, round(v * 32 / max(w, h))) for v in (w, h))
        rgb = img.convert("RGB").resize(size, Image.Resampling.BICUBIC)
    x = torch.from_numpy(np.array(rgb)).permute(2, 0, 1).float() / 255
    mean = torch.tensor([.485, .456, .406])[:, None, None]
    std = torch.tensor([.229, .224, .225])[:, None, None]
    with torch.inference_mode():
        outputs = model.forward_features(((x - mean) / std).unsqueeze(0))
        local = F.normalize(outputs["x_norm_patchtokens"][0], dim=-1)
        global_token = F.normalize(outputs["x_norm_clstoken"][0], dim=-1)
    dest.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=dest.parent) as td:
        staged = Path(td) / "features"
        staged.mkdir()
        npz = staged / "photo-features.npz"
        np.savez_compressed(npz, patches=local.numpy().reshape(size[1] // 14, size[0] // 14, -1),
                            cls=global_token.numpy())
        receipt = {"encoder": "dinov2_vits14", "checkpointSHA256": CHECKPOINT, "upstream": REVISION,
                   "photoSHA256": photo_hash, "featuresSHA256": digest(npz), "torch": torch.__version__,
                   "frozenParameters": sum(p.numel() for p in model.parameters()), "encodedPixels": size,
                   "patchGridWH": [v // 14 for v in size], "dimensions": local.shape[-1]}
        (staged / "encoder.json").write_text(json.dumps(receipt, indent=2) + "\n")
        staged.rename(dest)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trial", type=Path)
    parser.add_argument("cache", type=Path, help="Directory with pinned DINO source and vits14.pth")
    parser.add_argument("--threads", type=int, default=4)
    parser.add_argument("--cases", nargs="+", help="Input pack directory names; default all registered packs")
    args = parser.parse_args()
    inputs = args.trial / "inputs"
    ids = args.cases or sorted(p.parent.name for p in inputs.glob("*/source.json") if not p.parent.name.startswith("."))
    net = load_encoder(args.cache.resolve(), args.threads)
    for case_id in ids:
        encode(net, inputs / case_id / "crop.png", args.trial / "features" / case_id)
        print(case_id, flush=True)
