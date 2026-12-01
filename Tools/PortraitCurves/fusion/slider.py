"""Compute each frozen-fusion slider position with the original fixed-count selector."""

import argparse
import hashlib
import json
from pathlib import Path
from tempfile import TemporaryDirectory

import numpy as np
import torch

from artist import Artist, Case, infer, select, selected_paths


def file_hash(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def count_series(root, checkpoint, maximum):
    if not 1 <= maximum <= 2000:
        raise ValueError("The maximum stroke count must be between 1 and 2000")
    record = json.loads((root / "whole-crop-inputs.json").read_bytes())
    case = Case(root / "fusion", {"id": "scene"}, load_keepers=None)
    for name, filename in (("fusionInputsSHA256", "features.npz"), ("cleanReferenceSHA256", "clean.npy")):
        if file_hash(case.root / filename) != record[name]:
            raise ValueError(f"Stale whole-crop input {filename}")
    model = Artist(case.feat.shape[1])
    model.load_state_dict(torch.load(checkpoint, weights_only=True, map_location="cpu"))
    outputs = infer(model.eval(), case)
    reference = np.load(case.root / "clean.npy")
    # The decoded path for a given proposal does not depend on the requested count.
    # The membership does. Reuse paths, call the production selector for each K.
    _, edited, geometry = select(case, outputs, 1, length_reference=reference)
    height = float(case.extent[1])
    paths = {}
    for candidate, _, xy in selected_paths(case, range(len(edited)), edited, geometry):
        points = xy.astype(float) / 1000
        points[:, 1] = height - points[:, 1]
        paths[candidate] = points.ravel().tolist()
    counts, shortfalls, used = {}, {}, set()
    for k in range(1, maximum + 1):
        ids, _, _ = select(case, outputs, k, length_reference=reference)
        valid = [i for i in ids if i in paths]
        if len(valid) == k:
            counts[str(k)] = [f"fusion-{i}" for i in valid]
            used.update(valid)
        else:
            shortfalls[str(k)] = len(valid)
    return dict(counts=counts, strokes={f"fusion-{i}": paths[i] for i in sorted(used)},
                shortfalls=shortfalls, requestedMaximum=maximum,
                fieldExtent=case.extent.numpy().tolist(), cropSHA256=record["inputHashes"]["crop"],
                checkpointSHA256=file_hash(checkpoint), artistSHA256=file_hash(Path(__file__).with_name("artist.py")))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scene", type=Path)
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--maximum", type=int, required=True)
    args = parser.parse_args()
    torch.set_num_threads(2)
    torch.set_num_interop_threads(1)
    torch.use_deterministic_algorithms(True)
    result = count_series(args.scene, args.checkpoint, args.maximum)
    with TemporaryDirectory(dir=args.output.parent) as temporary:
        staged = Path(temporary) / "counts.json"
        staged.write_text(json.dumps(result, separators=(",", ":"), allow_nan=False) + "\n")
        staged.replace(args.output)


if __name__ == "__main__":
    main()
