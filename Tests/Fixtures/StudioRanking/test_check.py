#!/usr/bin/env python3
"""Run the independent audit with in-memory mutations after transport validation."""
import json
import sys

sys.dont_write_bytecode = True
import check


def rechain(task):
    previous = None
    for event, row in zip(task["events"], task["rows"]):
        if previous:
            event["previous"] = previous
        if "presentation" in event:
            proof = event["presentation"]
            proof["digest"] = check.digest(proof["facts"])
            event["exposure"].update(id=check.exposure_id(proof["digest"]), digest=proof["digest"])
        previous = row["digest"] = check.digest(event)
    task["semantic"] = check.semantic(task)


def run(directory, pin):
    task = check.load(directory, pin)
    check.verify(task)
    included = next(i for i, row in enumerate(task["rows"]) if row["reason"] == "included")
    failed = []
    original = check.encode(task)

    def reject(name, mutate, refresh=True):
        copy = json.loads(original, parse_float=check.Number, parse_int=lambda s: check.Number(s) if s == "-0" else int(s))
        event, row = copy["events"][included], copy["rows"][included]
        mutate(copy, event, row)
        if refresh:
            rechain(copy)
        try:
            check.verify(copy)
        except ValueError as error:
            failed.append([name, str(error)])
        else:
            raise AssertionError(f"accepted {name}")

    def alias(task, event, row):
        a, b = event["presentation"]["facts"]["commitments"]
        a["preview"] = b["preview"]

    def split(task, event, row):
        node = next(group for group in task["groups"] if group["id"] == task["group"])
        node["reservations"] = ["heldOut", "training"]

    def connect(task, event, row):
        selected = next(edge for edge in task["edges"] if edge["group"] == task["group"])
        key = check.sha(b"incompatible split")
        task["groups"].append(dict(id=key, aliases=[], reservations=["training"]))
        task["edges"].append(dict(group=key, anchors=selected["anchors"], excluded=False))

    reject("changed features", lambda t, e, r: r["first"].__setitem__(0, 0.99))
    reject("wrong side", lambda t, e, r: r.update(preferFirst=not r["preferFirst"]))
    reject("stale ticket", lambda t, e, r: e["exposure"].update(epoch=e["response"]["id"]))
    reject("supersession fork", lambda t, e, r: e.update(predecessor=e["response"]["id"]))
    reject("reordered targets", lambda t, e, r: e["response"]["targets"].reverse())
    reject("geometry swap", lambda t, e, r: r["programs"].reverse())
    reject("alias", alias)
    reject("wrong actor", lambda t, e, r: e.update(actor="agent"))
    reject("arbitrary exclusion", lambda t, e, r: r.update(reason="inspection"))
    reject("partition collision", split)
    reject("excluded anchor", lambda t, e, r: next(a for a in t["edges"] if a["group"] == t["group"]).update(excluded=True))
    reject("hidden bridge", connect)
    reject("semantic digest", lambda t, e, r: t.update(semantic=check.sha(b"altered")), refresh=False)
    reject("event digest", lambda t, e, r: r.update(digest=check.sha(b"altered")), refresh=False)
    if "trial" in task and task["slate"]:
        reject("query ID leak", lambda t, e, r: t["slate"][0].__setitem__(0, e["response"]["targets"][0]))
        reject("query alias leak", lambda t, e, r: t["slateAliases"][0].__setitem__(0,
               e["presentation"]["facts"]["commitments"][0]["preview"]))
    print(json.dumps(dict(rejected=len(failed), controls=failed)))


if __name__ == "__main__":
    run(**check.arguments())
