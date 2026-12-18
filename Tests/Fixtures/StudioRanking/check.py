#!/usr/bin/env python3
"""Standalone Studio ranking audit. Requires the caller's external SHA-256 pin.

Trust boundary: the pin authenticates the supplied gradient grid, private keyed
anchor declarations, catalog cutoff, approved source references and preview PNG
digests. There are no original images, pixels, session key, approval records or
CoreGraphics in this reader. It verifies the disclosed graph and computations,
not the completeness of the private catalog or the native rendering itself.
It never installs a policy.
"""
import argparse
import hashlib
import json
import math
from pathlib import Path
import re
import struct
import unicodedata
import uuid


RUBRIC = "studio-crop-likeness/1"
RENDERER = "studio-population-canvas/1"
CONFIG = ("grid32-center-gradient-v1|midpoint-2-per-cell|log1p(strokes)/log(1501),"
          "log1p(length/diagonal)/log(20001),crowding,edge-coverage,tangent-agreement|"
          "default=5|ablation=eye,rim,face-contour|mean-loss|l2=0.04|gradient=256x0.45|"
          "no-bias|tie=slate-order")
HEX = re.compile("[0-9a-f]{64}")
PREFER = {"preferFirst", "preferSecond"}


def require(condition, why):
    if not condition:
        raise ValueError(why)


def sha(data):
    return hashlib.sha256(data).hexdigest()


class Number(float):
    """Preserve the Swift encoder's exact decimal spelling, including -0."""
    def __new__(cls, text):
        value = float.__new__(cls, text)
        require(math.isfinite(value), "nonfinite number")
        value.token = text
        return value


def encode(value):
    if isinstance(value, dict):
        return "{" + ",".join(encode(k) + ":" + encode(value[k]) for k in sorted(value)) + "}"
    if isinstance(value, list):
        return "[" + ",".join(map(encode, value)) + "]"
    if isinstance(value, Number):
        return value.token
    return json.dumps(value, ensure_ascii=False, allow_nan=False)


def digest(value):
    return sha(encode(value).encode("utf8"))


def load(directory, pin):
    if not HEX.fullmatch(pin):
        path = Path(pin)
        require(path.is_absolute() and path.stat().st_size < 1024, "expected external digest file")
        pin = path.read_text().strip()
    require(HEX.fullmatch(pin), "bad digest")
    root = Path(directory)
    file = root / "task.json"
    require(root.is_absolute() and not root.is_symlink() and list(root.iterdir()) == [file], "unexpected task layout")
    require(file.is_file() and not file.is_symlink() and file.stat().st_nlink == 1
            and file.stat().st_size <= 128 << 20, "invalid task file")
    data = file.read_bytes()
    require(sha(data) == pin, "external pin mismatch")
    task = json.loads(data, parse_float=Number, parse_int=lambda s: Number(s) if s == "-0" else int(s),
                      parse_constant=Number)
    require(digest(task) == pin, "noncanonical or duplicate JSON keys")
    return task


def text_bytes(value):
    raw = unicodedata.normalize("NFC", value).encode("utf8")
    require(raw, "empty source")
    return struct.pack(">I", len(raw)) + raw


def uid(item):
    return uuid.UUID(item["rawValue"]).bytes


def artwork(program, context, candidate, binding=None):
    """Reconstruct the binary APCB DrawingProgram digest and exact ordered JSON paths."""
    field, style = context["field"], context["style"]
    w, h = field["width"], field["height"]
    strokes = program["strokes"]
    require(program["schemaVersion"] == 1 and program["fieldExtent"] == field
            and 1 <= len(strokes) <= 1500, "program field or budget")
    if candidate:
        require(uid(program["id"]) == uuid.UUID(candidate).bytes, "wrong member program")
    payload = bytearray(b"APCB\x00\x01" + text_bytes("DrawingProgram") + uid(program["id"]))
    payload += struct.pack(">HddI", 1, w, h, len(strokes))
    paths, ids, size, last = [], set(), 0, -1
    for stroke in strokes:
        identity, order = uid(stroke["id"]), stroke["ordering"]
        require(identity not in ids and order > last and style == stroke["style"], "stroke ID/order/style")
        ids.add(identity)
        last = order
        points = stroke["path"]["points"]
        size += len(points)
        require(len(points) >= 2 and size <= 20000 and any(p != points[0] for p in points), "stroke budget")
        payload += identity + struct.pack(">I", len(points))
        for p in points:
            x, y = p["x"], p["y"]
            require(0 <= x <= w and 0 <= y <= h, "outside field")
            payload += struct.pack(">dd", x or 0.0, y or 0.0)
        payload += struct.pack(">d", style["nominalLineWidth"]) + uid(style["penProfileID"])
        payload += struct.pack(">BI", stroke["semanticRole"], order)
        paths.append(dict(id=stroke["id"], points=points, appearance=context["appearance"],
                          isFrame=False, width=style["nominalLineWidth"]))
    for key in ("kind", "sourceIdentifier"):
        payload += text_bytes(program["source"][key])
    code = sha(payload)
    require(code == bytes(program["contentHash"]["bytes"]).hex(), "program digest")
    bounds = dict(minX=0, minY=0, maxX=w, maxY=h)
    geometry = digest(dict(revision=RENDERER, paths=paths, field=bounds))
    if binding:
        require(code == binding["program"] and geometry == binding["geometry"]
                and size == binding["points"] and len(paths) == binding["strokes"], "ordered geometry")
    return [p["points"] for p in paths]


def features(paths, cells, field):
    """Integrate segment midpoint contributions in the frozen top-down grid."""
    w, h = field["width"], field["height"]
    ink = [0.0] * 1024
    length = total = agreement = 0.0
    for path in paths:
        for a, b in zip(path, path[1:]):
            x, y = a["x"] / w * 32, (1 - a["y"] / h) * 32
            dx, dy = b["x"] / w * 32 - x, (1 - b["y"] / h) * 32 - y
            distance = math.hypot(dx, dy)
            if distance == 0:
                continue
            length += math.hypot(a["x"] - b["x"], a["y"] - b["y"]) / math.hypot(w, h)
            total += distance
            count = math.ceil(2 * distance)
            amount = distance / count
            for s in range(count):
                t = (s + 0.5) / count
                idx = min(31, int(y + t * dy)) * 32 + min(31, int(x + t * dx))
                cell = cells[idx]
                ink[idx] += amount
                alignment = (dx * cell["tangentX"] + dy * cell["tangentY"]) / distance
                agreement += amount * cell["edge"] * alignment * alignment
    require(total > 0, "no visible ink")
    fraction = [min(1, v) for v in ink]

    def coverage(mask):
        region = [c["edge"] if not mask or c["regions"] & mask else 0 for c in cells]
        mass = sum(region)
        return sum(a * b for a, b in zip(region, fraction)) / mass if mass else 0

    return [math.log1p(len(paths)) / math.log(1501), math.log1p(length) / math.log(20001),
            max(0, 1 - sum(fraction) / total), coverage(0), min(1, agreement / total),
            coverage(1), coverage(2), coverage(4)]


def fit(rows):
    differences = sorted(row for row in rows if any(row))
    require(len(differences) <= 8192, "training budget")
    weights = [0.0] * 5
    if differences:
        for _ in range(256):
            ascent = [0.0] * 5
            for row in differences:
                p = 1 / (1 + math.exp(sum(a * b for a, b in zip(row, weights))))
                for i, delta in enumerate(row):
                    ascent[i] += p * delta
            weights = [w + 0.45 * (g / len(differences) - 0.04 * w) for w, g in zip(weights, ascent)]
    return len(differences), weights if max(map(abs, weights)) > 1e-12 else None


def grouping(task):
    names, groups, anchors = set(), {}, {}
    expected = ["heldOut" if "trial" in task else "training"]
    require(HEX.fullmatch(task["registry"]), "registry digest")
    for group in task["groups"]:
        key = group["id"]
        reservations = group["reservations"]
        require(reservations == sorted(set(reservations)) and set(reservations) <= {"heldOut", "training"},
                "invalid reservations")
        for name in [key] + group["aliases"]:
            require(HEX.fullmatch(name) and name not in names and name >= key, "group or alias collision")
            names.add(name)
        groups[key] = reservations
    require(groups.get(task["group"]) == expected, "split or reservation mismatch")
    require(set(groups) == {edge["group"] for edge in task["edges"]}, "incomplete group coverage")
    for edge in task["edges"]:
        require(edge["anchors"] and (not edge["excluded"] or edge["group"] != task["group"]),
                "empty or excluded selected group")
        for name in edge["anchors"]:
            require(HEX.fullmatch(name) and anchors.setdefault(name, edge["group"]) == edge["group"],
                    "connected anchors assigned to different groups")


def check_context(ctx):
    require(ctx["appearance"] == {"source": "unknown"} and "target" not in ctx
            and ctx["style"]["nominalLineWidth"] > 0 and
            ctx["budget"] == dict(maximumStrokes=1500, maximumPoints=20000, maximumFeedbackCalls=0),
            "appearance or budget")
    w, h = ctx["field"]["width"], ctx["field"]["height"]
    x, y = ctx["dimensions"]["width"], ctx["dimensions"]["height"]
    require(min(x, y, w, h) > 0 and ctx["inputToField"] == [w / x, 0, 0, 0, -h / y, h, 0, 0, 1],
            "field projection")
    for name in ("reference", "original", "raster", "preparation"):
        require(HEX.fullmatch(ctx[name]), "input commitment")


def exposure_id(code):
    ticket = bytearray(hashlib.sha256(("studio-display/2|" + code).encode()).digest()[:16])
    ticket[6] = ticket[6] & 15 | 128
    ticket[8] = ticket[8] & 63 | 128
    return str(uuid.UUID(bytes=bytes(ticket))).upper()


def validate_display(event, displays):
    proof, response = event["presentation"], event["response"]
    facts, code = proof["facts"], proof["digest"]
    ctx = facts["context"]
    check_context(ctx)
    require(digest(facts) == code and ctx["photo"] == event["photo"] and facts["version"] == 2
            and facts["rubric"] == RUBRIC == event["question"] and facts["renderer"] == RENDERER
            and facts["question"] == "Which drawing better captures the prepared photo?"
            and facts["purpose"] == ("diagnostic" if "diagnostic" in event["purpose"] else "ordinary"),
            "presentation proof")
    ticket = exposure_id(code)
    require(event["exposure"] == dict(id=ticket, epoch=facts["epoch"], presentation=facts["id"], digest=code)
            and ticket not in displays and facts["id"] not in displays, "stale or reused exposure")
    displays.update([ticket, facts["id"]])
    candidates, proofs = facts["candidates"], facts["commitments"]
    require(len(candidates) == len(proofs) == 2 and len({c["attempt"] for c in candidates}) == 2
            and [c["id"] for c in candidates] == response["targets"] and "drawing" not in response
            and event["signal"] not in {"panel", "save"} and not response.get("undoKill") and "rejection" not in event,
            "ordered targets")
    require(response["vote"] == "skip" or (proofs[0]["preview"] != proofs[1]["preview"]
            and event["signal"] in {"answer", "query"} and response["vote"] in PREFER | {"both", "neither", "clear"}),
            "alias or invalid terminal event")
    occurrences = []
    for c, binding in zip(candidates, proofs):
        require(1 <= binding["strokes"] <= 1500 and 2 * binding["strokes"] <= binding["points"] <= 20000
                and all(HEX.fullmatch(binding[k]) for k in ("program", "geometry", "preview")), "commitment")
        [(kind, source)] = c["source"].items()
        if kind == "member":
            marks = source["indices"]
            require(c["id"] == source["member"] and c["priorPreview"] and len(marks) == binding["strokes"]
                    and marks == sorted(set(marks)) and marks[0] >= 0, "population proof")
            occurrences.append((kind, source["member"], source["pool"], tuple(marks)))
        elif kind == "saved":
            ref = source["_0"]
            require(c["id"].lower() == ref["revision"] and c["priorPreview"], "saved occurrence")
            occurrences.append((kind, ref["digest"]))
        else:
            require(kind == "flow" and source["revision"] and c["id"] == c["attempt"]
                    and not any(key[0] == "flow" for key in occurrences), "flow attempt")
            occurrences.append((kind, source["revision"], c["attempt"], binding["geometry"]))
    return digest(ctx), tuple(sorted(occurrences))


def reason(event, task, trial, ordinary):
    signal = event["signal"]
    vote = event["response"]["vote"]
    if "diagnostic" in event["purpose"]:
        return "diagnostic"
    if signal != "answer":
        return {"panel": "selection", "query": "inspection"}.get(signal, signal)
    facts = event.get("presentation", {}).get("facts")
    if facts and facts["commitments"][0]["preview"] == facts["commitments"][1]["preview"]:
        return "alias"
    if vote in {"skip", "clear"}:
        return vote
    if vote not in PREFER:
        return "notPreference"
    if not facts:
        return "inspection"
    if not ordinary and "trial" not in event["purpose"]:
        return "nonOperator"
    if (not trial if "trial" in task else not ordinary):
        return "outsidePurpose"
    return "included" if facts["context"] == task["context"] else "outsideScope"


def ledger(task):
    decisions, latest, displays, support = {}, {}, set(), set()
    previous = None
    for n, (event, row) in enumerate(zip(task["events"], task["rows"]), 1):
        response = event["response"]
        key, vote, targets = response["id"], response["vote"], response["targets"]
        require(event["order"] == n and event["version"] == 1 and event.get("previous") == previous
                and event["photo"] == task["context"]["photo"] and key == row["id"] and key not in decisions
                and digest(event) == row["digest"] and len(set(targets)) == len(targets), "ledger chain")
        previous = row["digest"]
        ordinary = (event["purpose"] == {"ordinary": {}} and event["actor"] == "human"
                    and event["origin"] == "operatorInput")
        trial = ("trial" in task and event["purpose"] == {"trial": {"_0": task["trial"]}}
                 and event["signal"] == "answer")
        if trial:
            require(event["actor"] == "human" and event["origin"] == task["origin"] and
                    event["presentation"]["facts"]["context"] == task["context"], "trial support origin/scope")
            support.add(key)
        if "presentation" in event:
            scope = validate_display(event, displays)
        else:
            require(ordinary and "exposure" not in event and event["signal"] in {"panel", "save", "answer"}
                    and event["question"] == ("population-unverified/1" if len(targets) == 2 else "population-roster/1")
                    and (vote == "save") == ("drawing" in response) == (event["signal"] == "save"),
                    "direct decision")
            scope = event["basis"]["manifest"], tuple(sorted(targets))
        if vote not in {"skip", "save"} and "diagnostic" not in event["purpose"]:
            relation = event["actor"], event["origin"], encode(event["purpose"]), event["question"], scope
            prior = latest.get(relation)
            require(event.get("predecessor") == prior and
                    (vote != "clear" or prior or "presentation" not in event), "stale predecessor")
            if prior:
                decisions[prior] = "superseded"
            latest[relation] = key
        else:
            require("predecessor" not in event, "unexpected correction")
        decisions[key] = reason(event, task, trial, ordinary)
    require(sorted(support) == task["support"], "support set changed")
    return decisions


def slate(task):
    trials = "trial" in task
    ids, previews, geometry = set(), set(), set()
    for event, row in zip(task["events"], task["rows"]):
        if row["id"] in task["support"]:
            ids.update(event["response"]["targets"])
            previews.update(b["preview"] for b in event["presentation"]["facts"]["commitments"])
            for program in row.get("programs", []):
                geometry.add(digest([s["path"]["points"] for s in program["strokes"]]))
    require(len(task["slate"]) == len(task["slatePrograms"]) == len(task["slateAliases"]) <= 8192, "slate length")
    for group, programs, aliases in zip(task["slate"], task["slatePrograms"], task["slateAliases"]):
        require(len(group) == len(programs) == len(aliases) and (not trials or len(group) == 2), "slate shape")
        for identity, program, code in zip(group, programs, aliases):
            paths = digest(artwork(program, task["context"], identity))
            require(HEX.fullmatch(code) and (not trials or (identity not in ids and code not in previews
                    and paths not in geometry)), "support/query leakage")
            ids.add(identity)
            previews.add(code)
            geometry.add(paths)


def semantic(task):
    fields = ("context", "registry", "group", "trial", "origin", "featureRevision", "configuration",
              "evaluator", "rubric", "seed", "slate", "support", "image")
    value = {k: task[k] for k in fields if k in task}
    value["samples"] = []
    for event, row in zip(task["events"], task["rows"]):
        sample = dict(id=row["id"], order=event["order"], answer=event["response"]["vote"], reason=row["reason"])
        if "presentation" in event:
            sample["exposure"] = event["presentation"]["digest"]
        for key in ("first", "second"):
            if key in row:
                sample[key] = row[key]
        value["samples"].append(sample)
    return digest(value)


def verify(task):
    require(task["version"] == 1 and task["configuration"] == CONFIG
            and task["featureRevision"] == "studio-pairwise-logistic/1" and task["rubric"] == RUBRIC
            and task["evaluator"] == "crop-local/1|probability=logistic|tie=slate-order|aliases=rendered-png",
            "unsupported configuration")
    require(task["origin"] == "operatorInput" or (task["origin"] == "fixture" and "trial" in task),
            "invalid purpose")
    require(len(task["rows"]) == len(task["events"]) == task["cutoff"] <= 32768, "cutoff")
    grouping(task)
    check_context(task["context"])
    cells = task["image"]["cells"]
    require(len(cells) == 1024 and all(0 <= c["edge"] <= 1 and 0 <= c["regions"] <= 7 and
            math.hypot(c["tangentX"], c["tangentY"]) <= 1.0000001 for c in cells), "image grid")
    reasons = ledger(task)
    slate(task)
    differences = []
    for event, row in zip(task["events"], task["rows"]):
        require(row["reason"] == reasons[row["id"]], "eligibility reason")
        if row["reason"] != "included":
            require(set(row) == {"id", "digest", "reason"}, "training data on excluded row")
            continue
        facts = event["presentation"]["facts"]
        require(len(row["programs"]) == 2 and row["preferFirst"] is (event["response"]["vote"] == "preferFirst"),
                "preference mapping")
        pair = []
        for i, field in enumerate(("first", "second")):
            candidate = facts["candidates"][i]
            member = candidate["id"] if "member" in candidate["source"] else None
            paths = artwork(row["programs"][i], task["context"], member, facts["commitments"][i])
            expected = features(paths, cells, task["context"]["field"])
            require(len(row[field]) == 8 and all(0 <= actual <= 1 and abs(actual - target) <= 1e-10
                    for actual, target in zip(row[field], expected)), "feature mismatch")
            pair.append(expected)
        direction = 1 if row["preferFirst"] else -1
        differences.append([(x - y) * direction for x, y in zip(pair[0][:5], pair[1][:5])])
    require(semantic(task) == task["semantic"], "semantic digest")
    count, weights = fit(differences)
    return dict(events=len(reasons), included=len(differences), informative=count, coefficients=weights,
                semantic=task["semantic"], source=task["origin"], trial="trial" in task,
                trustedInputs=["external task pin", "image grid", "keyed anchors and cutoff",
                               "approval provenance", "native rendered preview hashes"])


def arguments():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", required=True)
    parser.add_argument("--pin", required=True)
    return vars(parser.parse_args())


if __name__ == "__main__":
    print(json.dumps(verify(load(**arguments())), allow_nan=False))
