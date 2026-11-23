"""Prepare registered Regional Flow Edge bases, retaining the existing local artist."""
import concurrent.futures
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,79}\Z")


def file_hash(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def load(path):
    return json.loads(path.read_text())


def publish_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", dir=path.parent, delete=False) as stream:
        json.dump(value, stream, ensure_ascii=False, indent=2)
        stream.write("\n")
    os.replace(stream.name, path)


def crops(inputs):
    items = []
    for photo in sorted(inputs.glob("*/crop.png")):
        key = photo.parent.name
        if not ID.fullmatch(key):
            raise ValueError(f"Invalid crop ID {key!r}")
        meta_path = photo.parent / "source.json"
        meta = load(meta_path) if meta_path.exists() else {}
        digest = file_hash(photo)
        if meta.get("cropSHA256", digest) != digest:
            raise ValueError(f"Crop hash mismatch for {key}")
        items.append({"id": key, "title": meta.get("title", key), "path": str(photo),
                      "sourceHash": digest, "originalPhotoHash": meta.get("photo_sha256")})
    if not items:
        raise ValueError(f"No subject directories containing crop.png under {inputs}")
    return items


def base_ready(output, digest):
    provenance = output / "provenance.json"
    if not provenance.exists():
        return False
    if load(provenance)["inputSHA256"] != digest:
        raise ValueError(f"{output} holds a different source. Use a fresh session for a changed crop.")
    return all((output / name).is_file() for name in (
        "automatic/paths.json", "automatic/program.json", "automatic/preview.png",
        "evidence/subject.png", "evidence/parsing/portrait.png", "evidence/vision-features.json"))


def prepare_one(session, artist, item):
    key = item["id"]
    output = session / "base" / key
    if base_ready(output, item["sourceHash"]):
        return
    reference = artist / "new-portrait"
    if (reference / "provenance.json").exists() and load(reference / "provenance.json")["inputSHA256"] == item["sourceHash"]:
        with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
            stage = Path(tmp) / "base"
            shutil.copytree(reference, stage)
            os.replace(stage, output)
    else:
        command = ["/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)(deny network*)",
                   str(artist / "draw_photo.py"), item["path"], str(output)]
        with (session / "logs" / f"{key}-artist.log").open("w") as log:
            subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, check=True)
    if not base_ready(output, item["sourceHash"]):
        raise ValueError(f"Artist produced an incomplete base for {key}")
    print(f"{key} regional drawing ready", flush=True)


def prepare_all(session, artist, items, jobs):
    (session / "base").mkdir(parents=True, exist_ok=True)
    (session / "logs").mkdir(parents=True, exist_ok=True)
    errors = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as pool:
        futures = {pool.submit(prepare_one, session, artist, item): item["id"] for item in items}
        for future in concurrent.futures.as_completed(futures):
            try:
                future.result()
            except (OSError, ValueError, subprocess.SubprocessError) as error:
                key = futures[future]
                print(f"{key}: {error}", flush=True)
                errors.append(key)
    if errors:
        raise RuntimeError("Unfinished bases: " + ", ".join(sorted(errors)))


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=Path)
    parser.add_argument("--inputs", required=True, type=Path)
    parser.add_argument("--artist", required=True, type=Path)
    parser.add_argument("--jobs", type=int, default=2)
    args = parser.parse_args()
    prepare_all(args.session.resolve(), args.artist.resolve(), crops(args.inputs.resolve()), args.jobs)
