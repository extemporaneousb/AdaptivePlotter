"""Immutable native previews, atomic local feedback, and versioned preference checkpoints."""

import gzip
import hashlib
import json
import os
import re
import sqlite3
import subprocess
import tempfile
import threading
import uuid
from contextlib import closing
from datetime import datetime, timezone
from functools import lru_cache
from pathlib import Path

from artist import (
    BASELINE,
    FEATURES,
    LEGACY_FEATURES,
    SETTINGS,
    Catalog,
    canonical,
    digest,
    fit,
    preference_rows,
)

ANCHOR = dict(SETTINGS, edits=[])


def now():
    return datetime.now(timezone.utc).isoformat()


def valid_id(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{64}", value):
        raise ValueError("Unknown drawing or checkpoint identifier")
    return value


def read(path):
    return json.loads(path.read_bytes())


class Workshop:
    def __init__(self, root, db=None):
        self.root = Path(root).resolve()
        self.trial = Path((self.root / "source-trial.txt").read_text().strip())
        self.order = read(self.root / "order.json")
        self.meta = {c["caseId"]: c for c in read(self.trial / "cohort.json")["cases"]}
        if len(self.order) != 50 or set(self.order) != set(self.meta):
            raise ValueError("Cohort/order mismatch")
        self.drawings = self.root / "drawings"
        self.drawings.mkdir(exist_ok=True)
        self.db = db or self.root / "judgments.sqlite"
        self.locks = [threading.Lock() for _ in range(32)]
        self.render_slots = threading.BoundedSemaphore(3)
        self.catalog = lru_cache(maxsize=5)(lambda key: Catalog(self.root, key))
        with closing(self.connect()) as con, con:
            con.executescript("""
                CREATE TABLE IF NOT EXISTS events(id TEXT PRIMARY KEY, case_id TEXT NOT NULL, data TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS favorites(case_id TEXT PRIMARY KEY, drawing TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS models(id TEXT PRIMARY KEY,data TEXT NOT NULL);
            """)

    def connect(self):
        con = sqlite3.connect(self.db, timeout=25)
        con.execute("PRAGMA synchronous=FULL")
        return con

    def check_case(self, key):
        if key not in self.meta:
            raise ValueError("Unknown photo")
        return key

    def model(self, mid):
        if mid == "initial":
            return BASELINE
        valid_id(mid)
        with closing(self.connect()) as con:
            row = con.execute("SELECT data FROM models WHERE id=?", (mid,)).fetchone()
        if row is None:
            raise ValueError("Unknown model")
        return json.loads(row[0])

    def state(self):
        with closing(self.connect()) as con:
            return {
                "favorites": dict(con.execute("SELECT case_id,drawing FROM favorites")),
                "reviewed": [
                    r[0] for r in con.execute("SELECT DISTINCT case_id FROM events")
                ],
                "models": [
                    json.loads(r[0])
                    for r in con.execute("SELECT data FROM models ORDER BY rowid DESC")
                ],
                "decisiveTrain": sum(r["split"] == "train" for r in self.rows(con)),
            }

    @lru_cache(maxsize=1)
    def manifest(self):
        entries = []
        for key in self.order:
            pack = self.root / "packs" / key
            info = read(pack / "workshop-info.json")
            capacities = info.get("operationCapacities")
            if capacities is None:
                cat = self.catalog(key)
                capacities = dict(
                    zip(
                        ("move", "trim", "trace"),
                        cat.operations[cat.order["on"]].sum(axis=0).tolist(),
                    )
                )
            entries.append(
                {
                    "case": key,
                    "operationCapacities": capacities,
                    "maximum": min(
                        2000,
                        info["capacities"]["off"],
                        info["capacities"].get(
                            "noOperations", info["capacities"]["on"]
                        ),
                    ),
                    "split": self.meta[key]["split"],
                    "maskMethod": read(pack / "guides-ready.json")["maskMethod"],
                }
            )
        return {"cases": entries, "features": FEATURES}

    def record(self, rid):
        path = self.drawings / valid_id(rid) / "record.json"
        if not path.is_file():
            raise ValueError("Unknown drawing")
        return read(path)

    def render(self, key, settings, mid):
        self.check_case(key)
        model = self.model(mid)
        cat = self.catalog(key)
        cfg = cat.normalize(settings)
        ident = digest(
            {"schema": 1, "catalog": cat.hash, "settings": cfg, "model": mid}
        )
        dest = self.drawings / ident
        with self.locks[int(ident[:2], 16) % len(self.locks)]:
            if dest.exists():
                return self.record(ident)
            ids, features, metrics = cat.select(cfg, model["weights"])
            paths = [cat.curves[i]["xy"] for i in ids]
            geometry_id = digest(
                {
                    "source": cat.data["cropSHA256"],
                    "extent": cat.data["extent"],
                    "pen": 0.4,
                    "paths": paths,
                }
            )
            record = {
                "id": ident,
                "case": key,
                "settings": cfg,
                "model": mid,
                "catalog": cat.hash,
                "sourceSHA256": cat.data["photoSHA256"],
                "cropSHA256": cat.data["cropSHA256"],
                "maskSHA256": cat.data["maskSHA256"],
                "geometryID": geometry_id,
                "featureNames": FEATURES,
                "features": features.tolist(),
                "metrics": metrics,
                "penMM": 0.4,
                "fieldHeightMM": 100,
            }
            with (
                self.render_slots,
                tempfile.TemporaryDirectory(dir=self.drawings) as temp,
            ):
                stage = Path(temp) / "drawing"
                stage.mkdir()
                inp = Path(temp) / "input.json"
                inp.write_bytes(
                    canonical(
                        {
                            "geometryID": geometry_id,
                            "paths": paths,
                            "extent": cat.data["extent"],
                        }
                    )
                )
                result = subprocess.run(
                    [self.root / "tools/NativePreview", inp, stage],
                    check=True,
                    capture_output=True,
                    text=True,
                    timeout=90,
                )
                record["programHash"] = valid_id(result.stdout.strip())
                program = (stage / "program.json").read_bytes()
                record["programFileSHA256"] = hashlib.sha256(program).hexdigest()
                record["previewSHA256"] = hashlib.sha256(
                    (stage / "preview.png").read_bytes()
                ).hexdigest()
                (stage / "program.json.gz").write_bytes(
                    gzip.compress(program, compresslevel=3, mtime=0)
                )
                (stage / "program.json").unlink()
                (stage / "selected-indices.json").write_bytes(canonical(ids.tolist()))
                (stage / "record.json").write_bytes(canonical(record))
                try:
                    os.rename(stage, dest)
                except OSError:
                    if not dest.is_dir():
                        raise
                    if self.record(ident)["programHash"] != record["programHash"]:
                        raise ValueError("Native replay mismatch")
        return record

    def judge(self, payload):
        required = {
            "token",
            "case",
            "drawing",
            "anchor",
            "expectedFavorite",
            "action",
            "plotToday",
        }
        if set(payload) != required:
            raise ValueError("Incomplete judgment")
        token = str(uuid.UUID(payload["token"]))
        key = self.check_case(payload["case"])
        action = payload["action"]
        if action not in (
            "save",
            "prefer",
            "keep",
            "tie",
            "neither",
            "skip",
        ) or payload["plotToday"] not in ("", "yes", "no", "unsure"):
            raise ValueError("Unknown judgment")
        current = self.record(payload["drawing"])
        anchor = self.record(payload["anchor"])
        if current["case"] != key or anchor["case"] != key:
            raise ValueError("Cross-photo judgment")
        paired = action in ("prefer", "keep", "tie", "neither")
        if paired and current["programHash"] == anchor["programHash"]:
            raise ValueError("Choose two distinct drawings for a comparison.")
        with closing(self.connect()) as con, con:
            con.execute("BEGIN IMMEDIATE")
            existing = con.execute(
                "SELECT data FROM events WHERE id=?", (token,)
            ).fetchone()
            if existing:
                if json.loads(existing[0])["requestDigest"] != digest(payload):
                    raise ValueError("Judgment token already used")
                return json.loads(existing[0])
            previous = con.execute(
                "SELECT drawing FROM favorites WHERE case_id=?", (key,)
            ).fetchone()
            previous = previous[0] if previous else None
            if previous != payload["expectedFavorite"]:
                raise ValueError(
                    "The favorite changed in another tab. Reload this photo."
                )
            if previous and previous != anchor["id"]:
                raise ValueError("Reference differs from saved favorite")
            if not previous and (
                anchor["model"] != "initial"
                or anchor["settings"]
                not in [
                    dict(
                        ANCHOR, count=min(1000, self.catalog(key).maximum), edits=edits
                    )
                    for edits in ([], False)
                ]
            ):
                raise ValueError("Unknown starting reference")
            event = {
                "id": token,
                "case": key,
                "action": action,
                "drawing": current["id"],
                "anchor": anchor["id"],
                "plotToday": payload["plotToday"],
                "previousFavorite": previous,
                "time": now(),
                "requestDigest": digest(payload),
            }
            fav = (
                current["id"]
                if action in ("save", "prefer")
                else anchor["id"]
                if action == "keep"
                else previous
            )
            if fav:
                con.execute("INSERT OR REPLACE INTO favorites VALUES(?,?)", (key, fav))
            con.execute(
                "INSERT INTO events VALUES(?,?,?)", (token, key, json.dumps(event))
            )
        return event

    def observations(self, con):
        events = [
            json.loads(row[0])
            for row in con.execute("SELECT data FROM events ORDER BY rowid")
        ]
        ids = {e[k] for e in events for k in ("drawing", "anchor")}
        records = {rid: self.record(rid) for rid in ids}
        # Upgrade old feature vectors in memory from their exact, immutable selected paths.
        # This keeps earlier votes and checkpoints usable across the switch split.
        for rid, record in records.items():
            if record["featureNames"] == LEGACY_FEATURES:
                cat = self.catalog(record["case"])
                if cat.hash != record["catalog"]:
                    raise ValueError(
                        "Recorded stroke catalog differs from installed catalog"
                    )
                selected = read(self.drawings / rid / "selected-indices.json")
                record["features"] += cat.operations[selected].mean(axis=0).tolist()
                record["featureNames"] = FEATURES
        return events, records

    def rows(self, con):
        return preference_rows(*self.observations(con), self.meta)

    def train(self):
        with closing(self.connect()) as con, con:
            con.execute("BEGIN IMMEDIATE")
            model = fit(self.rows(con))
            con.execute(
                "INSERT OR IGNORE INTO models VALUES(?,?)",
                (model["id"], json.dumps(model)),
            )
        return model

    def export(self):
        with closing(self.connect()) as con, con:
            con.execute("BEGIN")
            events, records = self.observations(con)
            return {
                "schema": "portrait-workshop-export/1",
                "photos": self.meta,
                "order": self.order,
                "features": FEATURES,
                "events": events,
                "drawings": records,
                "pairs": preference_rows(events, records, self.meta),
                "favorites": dict(con.execute("SELECT case_id,drawing FROM favorites")),
                "models": [
                    json.loads(r[0])
                    for r in con.execute("SELECT data FROM models ORDER BY rowid")
                ],
            }
