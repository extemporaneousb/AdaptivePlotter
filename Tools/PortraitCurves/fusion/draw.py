"""Emit one native drawing from a prepared photo using only a local checkpoint."""

import argparse
from pathlib import Path

import torch

from artist import Case, infer, render
from run import artist, read

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run", type=Path)
    parser.add_argument("photo", help="Registered case identifier, for example p046")
    parser.add_argument("output", type=Path)
    parser.add_argument(
        "--checkpoint", default="agent", choices=["base", "shuffled", "agent"]
    )
    parser.add_argument("--native", type=Path, required=True)
    parser.add_argument("--budget", type=int, default=256)
    args = parser.parse_args()
    if args.output.exists() and any(args.output.iterdir()):
        parser.error("choose an empty output directory")
    rows = {r["id"]: r for r in read(args.run / "manifest.json")}
    if args.photo not in rows:
        parser.error("photo is absent from the run manifest")
    torch.set_num_threads(3)
    torch.set_num_interop_threads(1)
    torch.use_deterministic_algorithms(True)
    case = Case(args.run, rows[args.photo], load_keepers=False)
    model = artist([case], args.run / (args.checkpoint + ".pt")).eval()
    result = render(case, infer(model, case), args.budget, args.output, args.native)
    print(
        f"{result['hash']}  {result['strokes']} strokes, {result['inkMM']:.1f} mm ink"
    )
