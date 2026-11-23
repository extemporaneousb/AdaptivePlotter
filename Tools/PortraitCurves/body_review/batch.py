#!/usr/bin/env python3
"""Render registered portraits and publish immutable drawings for local comment review."""
import argparse
from contextlib import contextmanager
import fcntl
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from base import crops, file_hash, load, prepare_all, publish_json

HERE = Path(__file__).resolve().parent
OFFLINE = ["/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)(deny network*)"]


@contextmanager
def batch_lock(session):
    with (session / ".batch.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError(f"A batch is already running in {session}") from None
        yield


def configuration(session, args):
    path = session / "settings.json"
    config = load(path) if path.is_file() else {}
    for key in ("trial", "artist", "cv_python", "order"):
        arg = getattr(args, key)
        if arg is None:
            continue
        value = str(arg.expanduser().absolute() if key == "cv_python" else arg.expanduser().resolve())
        if key in config and value != config[key]:
            raise ValueError(f"{key} differs from the session settings. Use another session for another input configuration.")
        config[key] = value
    if not {"trial", "artist", "cv_python"}.issubset(config):
        raise ValueError("First run needs --trial, --artist, and --cv-python.")
    for key in ("trial", "artist", "cv_python"):
        if not Path(config[key]).exists():
            raise FileNotFoundError(config[key])
    publish_json(path, config)
    return config


def registered_photos(trial, order):
    items = crops(trial / "inputs")
    by_id = {item["id"]: item for item in items}
    case_ids = [row["caseId"] for row in load(trial / "cohort.json")["cases"]]
    if len(set(case_ids)) != len(case_ids) or set(case_ids) != set(by_id):
        raise ValueError("Crop directories and cohort.json contain different photo IDs")
    if order:
        case_ids = load(Path(order))
        if len(case_ids) != len(by_id) or set(case_ids) != set(by_id):
            raise ValueError("Review order must list every photo exactly once.")
    return [by_id[key] for key in case_ids]


def refresh_pose(trial, session, items):
    tool = session / "tools" / "body_pose"
    tool.parent.mkdir(exist_ok=True)
    version = tool.with_suffix(".source-sha256")
    fingerprint = file_hash(HERE / "body_pose.swift")
    changed = not tool.is_file() or not version.is_file() or version.read_text().strip() != fingerprint
    if changed:
        subprocess.run(["swiftc", "-O", HERE / "body_pose.swift", "-o", tool], check=True)
    missing = []
    for item in items:
        f = session / "pose" / (item["id"] + ".json")
        if changed or not f.is_file() or load(f)["sourceHash"] != item["sourceHash"]:
            missing.append(item["id"])
    if missing:
        subprocess.run([*OFFLINE, tool, trial / "inputs", session / "pose", *missing], check=True)
    version.write_text(fingerprint + "\n")


def refresh_depth(trial, session, artist, items):
    model = session / "models/depth/model.onnx"
    if not model.is_file():
        raise FileNotFoundError("Install the pinned depth checkpoint with depth.py --prepare-model before offline rendering.")
    digest = file_hash(model)
    missing = []
    for item in items:
        stem = session / "depth" / item["id"]
        sidecar, array = stem.with_suffix(".json"), stem.with_suffix(".npz")
        info = load(sidecar) if sidecar.is_file() and array.is_file() else {}
        if (info.get("modelSHA256") != digest or info.get("cropSHA256") != item["sourceHash"]
                or info.get("mapSHA256") != file_hash(array)):
            missing.append(item["id"])
    if missing:
        subprocess.run([*OFFLINE, artist / "parsing/.venv/bin/python", HERE / "depth.py",
                        trial, session, "--offline", "--keys", *missing], check=True)


def publish_revision(session, item):
    key, source_hash = item["id"], item["sourceHash"]
    current = session / "drawings" / key
    report = load(current / "proportions.json")
    native = load(current / "program.json")
    program_hash = bytes(native["contentHash"]["bytes"]).hex()
    if source_hash != report["sourcePhotoSHA256"] or program_hash != report["programHash"]:
        raise ValueError(f"{key}: source or program identity mismatch")
    revision = current / "revisions" / program_hash
    revision.parent.mkdir(exist_ok=True)
    if not revision.exists():
        with tempfile.TemporaryDirectory(dir=revision.parent) as tmp:
            stage = Path(tmp) / "revision"
            stage.mkdir()
            for filename in ("program.json", "preview.png", "proportions.json"):
                shutil.copyfile(current / filename, stage / filename)
            os.rename(stage, revision)
    elif any(file_hash(revision / name) != file_hash(current / name) for name in ("preview.png", "program.json")):
        raise ValueError(f"{key}: different assets for the same native program")
    photo = session / "photos" / (source_hash + ".png")
    if not photo.exists():
        with tempfile.TemporaryDirectory(dir=photo.parent) as tmp:
            target = Path(tmp) / "crop.png"
            shutil.copyfile(item["path"], target)
            if file_hash(target) != source_hash:
                raise ValueError(f"{key}: source changed during batch")
            target.replace(photo)
    elif file_hash(photo) != source_hash:
        raise ValueError(f"{key}: stored crop checksum mismatch")
    return {
        "id": key, "title": item["title"], "photo": str(photo.relative_to(session)),
        "sourceHash": source_hash, "originalPhotoHash": item["originalPhotoHash"],
        "preview": str((revision / "preview.png").relative_to(session)),
        "previewHash": file_hash(revision / "preview.png"),
        "program": str((revision / "program.json").relative_to(session)),
        "programHash": program_hash, "baseProgramHash": report["sourceProgramHash"],
        "proportions": str((revision / "proportions.json").relative_to(session)),
        "strokes": len(native["strokes"]),
    }


def run(args):
    session = args.session.expanduser().resolve()
    session.mkdir(parents=True, exist_ok=True)
    with batch_lock(session):
        config = configuration(session, args)
        trial, artist = Path(config["trial"]), Path(config["artist"])
        registered = registered_photos(trial, config.get("order"))
        refresh_depth(trial, session, artist, registered)
        refresh_pose(trial, session, registered)
        prepare_all(session, artist, registered, args.jobs)
        ids = [x["id"] for x in registered]
        subprocess.run([*OFFLINE, config["cv_python"], HERE / "proportions.py",
                        session, *ids, "--artist", artist], check=True)
        (session / "photos").mkdir(exist_ok=True)
        manifest = {"schemaVersion": 1, "artist": "Regional Flow Edge",
                    "photos": [publish_revision(session, item) for item in registered]}
        publish_json(session / "manifest.json", manifest)
        print(f"Published {len(ids)} reviewable drawings in {session}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=Path)
    parser.add_argument("--trial", type=Path, help="Registered local cohort with inputs/ and cohort.json")
    parser.add_argument("--artist", type=Path, help="Local regional artist bundle containing draw_photo.py")
    parser.add_argument("--cv-python", type=Path, help="Python with NumPy, SciPy, OpenCV and Pillow")
    parser.add_argument("--order", type=Path, help="JSON list of every photo ID in the preferred order")
    parser.add_argument("--jobs", type=int, choices=range(1, 7), default=2)
    run(parser.parse_args())
