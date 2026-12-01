"""Prepare and draw frozen stroke fusion on every pixel of a registered crop."""

import argparse
import fcntl
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

PROPOSAL_COUNTS = (16, 32, 50, 80, 128, 200, 320)


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def read(path):
    return json.loads(path.read_bytes())


def save(path, data):
    path.write_text(json.dumps(data, separators=(",", ":"), allow_nan=False) + "\n")


def publish(staged, output, parts):
    """Install complete worker-owned outputs and restore the prior set on error."""
    prior = Path(tempfile.mkdtemp(prefix=".previous-", dir=output))
    removed, installed = [], []
    try:
        for part in parts:
            source, dest, backup = staged / part, output / part, prior / part
            dest.parent.mkdir(parents=True, exist_ok=True)
            if dest.exists() or dest.is_symlink():
                backup.parent.mkdir(parents=True, exist_ok=True)
                dest.rename(backup)
                removed.append((backup, dest))
            source.rename(dest)
            installed.append((dest, source))
    except OSError:
        for dest, source in reversed(installed):
            dest.rename(source)
        for backup, dest in reversed(removed):
            backup.rename(dest)
        shutil.rmtree(prior)
        raise
    shutil.rmtree(prior)


def prepare(args):
    with tempfile.TemporaryDirectory(prefix=".prepare-", dir=args.output) as folder:
        staged = Path(folder)
        prepare_into(args, staged)
        publish(staged, args.output, ("flow/scene", "fusion", "whole-crop-inputs.json"))


def prepare_into(args, output):
    import numpy as np
    from PIL import Image

    from prepare import channel_plates, paths, sample, stroke_inputs

    hashes = {
        "crop": digest(args.crop),
        "parsing": digest(args.parsing),
        "photoFeatures": digest(args.features),
    }
    parser = read(args.parser_receipt)
    parser_matches = [
        row for row in parser["images"]
        if row["input_sha256"] == hashes["crop"] and row["mask_sha256"] == hashes["parsing"]
    ]
    if not parser_matches:
        raise ValueError("Parser receipt does not register these labels to the crop")
    encoder = read(args.encoder_receipt)
    if (encoder["photoSHA256"], encoder["featuresSHA256"]) != (hashes["crop"], hashes["photoFeatures"]):
        raise ValueError("Encoder receipt does not register these features to the crop")
    hashes.update(
        parserReceipt=digest(args.parser_receipt),
        encoderReceipt=digest(args.encoder_receipt),
        encoderCheckpoint=encoder["checkpointSHA256"],
    )
    bank = output / "flow" / "scene"
    subprocess.run([args.flow, "bank", "matte-off", args.crop, bank], check=True)
    raw = read(bank / "raw.json")
    if raw["personMask"]["status"] != "notRequested":
        raise ValueError("Expected the native analyzer to retain the entire crop")
    plates = channel_plates(raw, args.crop)
    plate_file = bank / "plates.json"
    save(plate_file, {name: values.ravel().tolist() for name, values in plates.items()})
    subprocess.run([args.flow, "treatments", bank, plate_file], check=True)
    with Image.open(args.crop) as image, Image.open(args.parsing) as parser_mask:
        photo = np.asarray(image.convert("L"), dtype=np.float32) / 255
        region = np.asarray(parser_mask)
    if photo.shape != region.shape:
        raise ValueError("Parser labels must align with the registered crop")
    with np.load(args.features) as evidence:
        grid = evidence["patches"]
    if grid.ndim != 3 or grid.shape[2] != 384:
        raise ValueError("Expected a DINOv2 ViT-S/14 patch grid")
    field = read(bank / "rich" / "program.json")["fieldExtent"]
    extent = np.array([field["width"], field["height"]])
    expected = [100 * (photo.shape[1] / photo.shape[0]), 100.0]
    if not np.allclose(extent, expected, rtol=0, atol=1e-8):
        raise ValueError("Native field extent differs from the registered crop")
    source_files = {
        name: bank / name / "program.json" for name in ("native", "rich", *plates)
    }
    sources = {name: path for name, path in source_files.items() if path.exists()}
    for name, path in sources.items():
        provenance = read(path)["source"]["sourceIdentifier"]
        if f"|image={hashes['crop']}|" not in provenance or "|mask=false|" not in provenance:
            raise ValueError(f"Native source {name} does not describe this unmasked crop")
    families = {name: paths(path, extent) for name, path in sources.items()}
    clean = np.asarray([sample(line) for line in families["native"]], dtype=np.float32)
    if not len(clean):
        raise ValueError("Clean Flow reference offers no usable paths")
    inputs = stroke_inputs(
        families, photo, region, grid, extent, include_background_seeds=True
    )
    case = output / "fusion" / "cases" / "scene"
    case.mkdir(parents=True, exist_ok=True)
    np.savez_compressed(case / "features.npz", **inputs)
    np.save(case / "clean.npy", clean)
    record = {
        "inputHashes": hashes,
        "flowBinarySHA256": digest(args.flow),
        "wholeCrop": True,
        "personMaskStatus": raw["personMask"]["status"],
        "analysisSize": [raw["width"], raw["height"]],
        "fieldExtent": extent.tolist(),
        "referenceLayers": read(bank / "layers.json"),
        "photoSeeds": int(len(inputs["anchor"]) - len(inputs["offsets"]) + 1),
        "proposalCount": len(inputs["anchor"]),
        "families": {
            name: {"count": len(families[name]), "programSHA256": digest(path)}
            for name, path in sources.items()
        },
        "fusionInputsSHA256": digest(case / "features.npz"),
        "cleanReferenceSHA256": digest(case / "clean.npy"),
    }
    save(output / "whole-crop-inputs.json", record)


def draw(args):
    with tempfile.TemporaryDirectory(prefix=".draw-", dir=args.output) as folder:
        staged = Path(folder)
        root = staged / "fusion"
        shutil.copytree(args.output / "fusion" / "cases", root / "cases")
        draw_into(args, root)
        publish(staged, args.output, ("fusion",))


def draw_into(args, root):
    import numpy as np
    import torch

    from artist import Artist, Case, infer, render, select, selected_paths

    torch.set_num_threads(2)
    torch.set_num_interop_threads(1)
    torch.use_deterministic_algorithms(True)
    case = Case(root, {"id": "scene"}, load_keepers=None)
    record = read(args.output / "whole-crop-inputs.json")
    if (digest(case.root / "features.npz") != record["fusionInputsSHA256"]
            or digest(case.root / "clean.npy") != record["cleanReferenceSHA256"]):
        raise ValueError("Frozen inference inputs changed after preparation")
    clean = np.load(case.root / "clean.npy")
    model = Artist(case.feat.shape[1])
    weights = args.checkpoint.read_bytes()
    model.load_state_dict(torch.load(io.BytesIO(weights), map_location="cpu", weights_only=True))
    outputs = infer(model.eval(), case)
    logits, _, _ = outputs
    order = np.argsort(-logits, kind="stable")
    atomic_rank = np.empty_like(order)
    atomic_rank[order] = np.arange(1, len(order) + 1)
    def proposal(index, action, points):
        return {
            "path": points,
            "logit": float(logits[index]),
            "rank": int(atomic_rank[index]),
            "action": action,
        }

    checkpoint_sha = hashlib.sha256(weights).hexdigest()
    canonical = {}
    canonical_counts = {}
    for count in PROPOSAL_COUNTS:
        indices, edited, geometry = select(case, outputs, count, length_reference=clean)
        materialized = list(selected_paths(case, indices, edited, geometry))
        canonical_counts[count] = len(materialized)
        for index, action, xy in materialized:
            xy = xy.astype(float) / 1000
            xy[:, 1] = 100 - xy[:, 1]
            canonical.setdefault(f"fusion-{index}", proposal(index, action, xy.ravel().tolist()))
    canonical_bytes = json.dumps(
        canonical, sort_keys=True, separators=(",", ":"), allow_nan=False
    ).encode()
    proposal_bank = root / "proposal-bank.json"
    save(proposal_bank, {
        "cropSHA256": record["inputHashes"]["crop"],
        "extent": record["fieldExtent"],
        "inferenceExtent": case.extent.tolist(),
        "checkpointSHA256": checkpoint_sha,
        "fusionInputsSHA256": record["fusionInputsSHA256"],
        "scope": "Deterministic union of selections from the declared proposal schedule",
        "proposalCounts": list(PROPOSAL_COUNTS),
        "actualCounts": canonical_counts,
        "candidatesSHA256": hashlib.sha256(canonical_bytes).hexdigest(),
        "candidates": canonical,
    })

    retained = {}
    rows = {}
    for budget in sorted(set(args.counts)):
        directory = root / str(budget)
        selected = render(case, outputs, budget, directory, args.native, length_reference=clean)
        program = read(directory / "program.json")
        chosen = []
        strokes = program["strokes"]
        if not (len(selected["ids"]) == len(selected["actions"]) == len(strokes)):
            raise ValueError(f"Native output does not match selection at budget {budget}")
        for i, action, stroke in zip(selected["ids"], selected["actions"], strokes):
            sid = f"fusion-{i}"
            coords = [coordinate for point in stroke["path"]["points"] for coordinate in (point["x"], point["y"])]
            entry = proposal(i, action, coords)
            entry["selectedCounts"] = []
            if sid in retained:
                if any(retained[sid][k] != entry[k] for k in ("path", "logit", "rank", "action")):
                    raise ValueError(f"Proposal {i} changed across budgets")
            else:
                retained[sid] = entry
            retained[sid]["selectedCounts"].append(budget)
            chosen.append(sid)
        rows[str(budget)] = {
            "actualCount": selected["strokes"],
            "penDownMM": selected["inkMM"],
            "selected": chosen,
            "programSHA256": digest(directory / "program.json"),
            "previewSHA256": digest(directory / "preview.png"),
        }
    save(root / "candidates.json", {
        "cropSHA256": record["inputHashes"]["crop"],
        "candidates": retained,
    })
    save(root / "receipt.json", {
        "checkpointSHA256": checkpoint_sha,
        "proposalBankSHA256": digest(proposal_bank),
        "nativePreviewSHA256": digest(args.native),
        "torchVersion": torch.__version__,
        "selection": "Frozen keep logits, original five clean-reference bins, near-duplicate suppression",
        "rows": rows,
    })


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    stages = parser.add_subparsers(dest="stage", required=True)
    setup = stages.add_parser("prepare")
    setup.add_argument("crop", type=Path)
    setup.add_argument("parsing", type=Path)
    setup.add_argument("features", type=Path)
    setup.add_argument("output", type=Path)
    setup.add_argument("--flow", type=Path, required=True)
    setup.add_argument("--parser-receipt", type=Path, required=True)
    setup.add_argument("--encoder-receipt", type=Path, required=True)
    inference = stages.add_parser("draw")
    inference.add_argument("output", type=Path)
    inference.add_argument("checkpoint", type=Path)
    inference.add_argument("--native", type=Path, required=True)
    inference.add_argument("--counts", nargs="+", type=int, required=True)
    args = parser.parse_args()
    if args.stage == "draw" and any(not 1 <= count <= 2000 for count in args.counts):
        parser.error("all counts must be between 1 and 2000")
    args.output.mkdir(parents=True, exist_ok=True)
    with (args.output / ".whole-crop.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if args.stage == "prepare":
            prepare(args)
        else:
            draw(args)


if __name__ == "__main__":
    main()
