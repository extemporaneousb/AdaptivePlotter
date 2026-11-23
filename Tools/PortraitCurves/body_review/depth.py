"""Run local relative inverse depth on the retained Portrait Curves crop rasters."""

import argparse
import hashlib
import io
import json
import shutil
import tempfile
import time
from pathlib import Path
from urllib.request import urlopen

import numpy as np
import onnxruntime as ort
from PIL import Image


MODEL_NAME = "Depth Anything V2 Small"
MODEL_REPO = "https://huggingface.co/open-noodle/depth-anything-v2-small"
MODEL_REVISION = "7eb4c709bd23da475b4b458582af1686110fd3ca"
MODEL_URL = f"{MODEL_REPO}/resolve/{MODEL_REVISION}/depth/model.onnx?download=true"
MODEL_SHA256 = "f5cc85d8bf3cee1f6b75b57690cf63657ee500373c3675ebe86362124f3767c7"
UPSTREAM = "https://github.com/DepthAnything/Depth-Anything-V2"
UPSTREAM_WEIGHTS = "https://huggingface.co/depth-anything/Depth-Anything-V2-Small-hf"
PAPER = "https://arxiv.org/abs/2406.09414"
SHORT_SIDE = 518
STRIDE = 14
MEAN = np.array([0.485, 0.456, 0.406], dtype=np.float32)
STD = np.array([0.229, 0.224, 0.225], dtype=np.float32)


def file_sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def write_json(path, payload):
    data = (json.dumps(payload, indent=2) + "\n").encode("utf-8")
    try:
        if path.read_bytes() == data:
            return
    except FileNotFoundError:
        pass
    with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
        draft = Path(tmp) / path.name
        draft.write_bytes(data)
        draft.replace(path)


def get_model(model_dir, offline):
    model = model_dir / "model.onnx"
    try:
        cached_sha = file_sha256(model)
    except FileNotFoundError:
        cached_sha = None
    if cached_sha == MODEL_SHA256:
        return model
    if offline:
        problem = "is missing" if cached_sha is None else "has a SHA-256 mismatch"
        raise ValueError(
            f"Depth model cache {problem} at {model}. Run with --prepare-model "
            "before offline generation."
        )

    model_dir.mkdir(parents=True, exist_ok=True)
    try:
        with tempfile.TemporaryDirectory(dir=model_dir) as tmp:
            draft = Path(tmp) / model.name
            with urlopen(MODEL_URL, timeout=90) as response, draft.open("wb") as handle:
                shutil.copyfileobj(response, handle)
            if file_sha256(draft) != MODEL_SHA256:
                raise ValueError("Downloaded ONNX graph does not match the pinned SHA-256")
            draft.replace(model)
    except OSError as exc:
        raise OSError(f"Could not cache the pinned model at {model}: {exc}") from exc
    return model


def load_model(model, threads):
    options = ort.SessionOptions()
    options.intra_op_num_threads = threads
    try:
        runtime = ort.InferenceSession(
            str(model), sess_options=options, providers=["CPUExecutionProvider"]
        )
    except Exception as exc:
        raise RuntimeError(f"ONNX Runtime could not load {model}: {exc}") from exc
    graph_io = [
        (tensor.name, tensor.shape, tensor.type)
        for tensor in runtime.get_inputs() + runtime.get_outputs()
    ]
    if graph_io != [
        ("pixel_values", [1, 3, "height", "width"], "tensor(float)"),
        ("predicted_depth", [1, "height", "width"], "tensor(float)"),
    ]:
        raise ValueError(f"Unexpected Depth Anything V2 graph signature {graph_io}")
    write_json(
        model.parent / "provenance.json",
        {
            "name": MODEL_NAME,
            "upstream": UPSTREAM,
            "upstreamWeights": UPSTREAM_WEIGHTS,
            "paper": PAPER,
            "export": MODEL_REPO,
            "exportRevision": MODEL_REVISION,
            "downloadURL": MODEL_URL,
            "sha256": MODEL_SHA256,
            "license": "Apache-2.0",
            "graphIO": graph_io,
            "precision": "fp32",
            "provider": runtime.get_providers()[0],
            "onnxRuntimeVersion": ort.__version__,
            "input": {
                "shortSidePixels": SHORT_SIDE,
                "dimensionMultiple": STRIDE,
                "resampling": "BICUBIC",
                "channels": "RGB",
                "mean": MEAN.tolist(),
                "std": STD.tolist(),
            },
            "output": {
                "quantity": "affine-ambiguous relative inverse depth",
                "largerIsCloser": True,
                "metric": False,
                "resampling": "BICUBIC in float32",
            },
        },
    )
    return runtime


def infer(runtime, image):
    width, height = image.size
    scale = SHORT_SIDE / min(image.size)
    net_width, net_height = [
        STRIDE * round(dimension * scale / STRIDE) for dimension in image.size
    ]
    resized = image.resize((net_width, net_height), Image.Resampling.BICUBIC)
    rgb = np.asarray(resized, dtype=np.float32) / 255
    rgb = (rgb - MEAN) / STD
    tensor = np.ascontiguousarray(rgb.transpose(2, 0, 1)[None])
    prediction, = runtime.run(["predicted_depth"], {"pixel_values": tensor})
    if prediction.shape != (1, net_height, net_width):
        raise ValueError(f"Unexpected relative depth shape {prediction.shape}")
    restored = Image.fromarray(prediction[0]).resize(
        (width, height), Image.Resampling.BICUBIC
    )
    depth = np.asarray(restored, dtype=np.float32)
    if not np.isfinite(depth).all() or np.ptp(depth) == 0:
        raise ValueError("Depth field is non-finite or constant")
    return depth, (net_width, net_height)


def process_case(runtime, trial, output, case):
    started = time.perf_counter()
    key = case["caseId"]
    crop_path = trial / "inputs" / key / "crop.png"
    crop_bytes = crop_path.read_bytes()
    crop_sha = hashlib.sha256(crop_bytes).hexdigest()
    if crop_sha != case["cropSHA256"]:
        raise ValueError(f"Retained crop hash mismatch for {key}")
    with Image.open(io.BytesIO(crop_bytes)) as image:
        orientation = image.getexif().get(274, 1)
        if (
            image.format != "PNG"
            or image.mode != "RGB"
            or image.size != tuple(case["cropXYWH"][2:])
            or orientation != 1
        ):
            raise ValueError(f"Unexpected orientation, format, or geometry for {key}")
        depth, network_size = infer(runtime, image)

    map_path = output / f"{key}.npz"
    with tempfile.TemporaryDirectory(dir=output) as tmp:
        draft = Path(tmp) / map_path.name
        np.savez_compressed(draft, inverse_depth=depth)
        map_sha = file_sha256(draft)
        draft.replace(map_path)
    elapsed = time.perf_counter() - started
    write_json(
        output / f"{key}.json",
        {
            "caseId": key,
            "cropPath": str(crop_path.resolve()),
            "cropSHA256": crop_sha,
            "cropXYWH": case["cropXYWH"],
            "originalSize": case["originalSize"],
            "sourceOrientation": case["sourceOrientation"],
            "cropExifOrientation": orientation,
            "networkSizeWH": list(network_size),
            "mapShapeYX": list(depth.shape),
            "axisOrder": "row y then column x; top-left origin, image pixel centers",
            "modelSHA256": MODEL_SHA256,
            "mapSHA256": map_sha,
            "mapKey": "inverse_depth",
            "mapDtype": "float32",
            "largerIsCloser": True,
            "relativeDepthQuantiles": np.percentile(depth, [0, 5, 50, 95, 100]).tolist(),
            "processingSeconds": round(elapsed, 3),
        },
    )
    print(f"{key} {depth.shape[1]}×{depth.shape[0]} ({elapsed:.2f} s)", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trial", type=Path, help="Existing Portrait Curves session")
    parser.add_argument("session", type=Path, help="Destination body review session")
    parser.add_argument("--keys", nargs="+", help="Process selected cohort case IDs")
    parser.add_argument("--threads", type=int, default=4, help="ONNX CPU threads")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument(
        "--prepare-model", action="store_true", help="Cache and validate the model only"
    )
    mode.add_argument(
        "--offline", action="store_true", help="Require a verified cached model"
    )
    args = parser.parse_args()
    if args.threads < 1:
        parser.error("--threads must be positive")
    if not args.prepare_model:
        cohort = json.loads((args.trial / "cohort.json").read_bytes())
        cases = {case["caseId"]: case for case in cohort["cases"]}
        keys = args.keys or cases
        unknown = set(keys) - set(cases)
        if unknown:
            parser.error(f"Unknown case IDs: {', '.join(sorted(unknown))}")
    try:
        model = get_model(args.session / "models" / "depth", offline=args.offline)
        runtime = load_model(model, args.threads)
    except (OSError, RuntimeError, ValueError) as exc:
        parser.exit(1, f"Depth model setup failed. {exc}\n")
    if args.prepare_model:
        print(f"Verified depth model cache at {model}", flush=True)
        return
    output = args.session / "depth"
    output.mkdir(parents=True, exist_ok=True)
    for key in keys:
        process_case(runtime, args.trial, output, cases[key])


if __name__ == "__main__":
    main()
