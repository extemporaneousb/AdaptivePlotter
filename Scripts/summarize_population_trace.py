#!/usr/bin/env python3
"""Summarize Portrait Studio's v1 JSONL traces. Counts are events, not training rows."""

from __future__ import annotations

import argparse
import json
import math
from collections import Counter, defaultdict
from pathlib import Path
from statistics import fmean
from uuid import UUID

PAIR_VOTES = {"preferFirst", "preferSecond", "both", "neither", "skip"}
LABELS = {"parent", "reject"}
VOTES = PAIR_VOTES | LABELS | {"clear", "save"}


def require(valid):
    if not valid:
        raise ValueError("invalid trace event")


def identifier(value):
    require(isinstance(value, str))
    return str(UUID(value)).upper()


def snapshot(event):
    """Summarize the frozen slots. Panel events reflect the operator’s sample."""
    drawings = event["drawings"]
    require(isinstance(drawings, list) and drawings)
    for key in ("depth", "distinctStrokes", "rounds", "eligible"):
        require(type(event[key]) is int and event[key] >= 0)
    for key in ("automatic", "migrated"):
        require(key not in event or type(event[key]) is bool)
    require(isinstance(event["study"], str) and isinstance(event["seed"], str)
            and event["seed"].isascii() and event["seed"].isdecimal() and int(event["seed"]) < 2**64)
    for drawing in drawings:
        require(type(drawing["strokes"]) is int and drawing["strokes"] > 0)
    require(max(d["strokes"] for d in drawings) <= event["distinctStrokes"] <= sum(d["strokes"] for d in drawings))

    means = {}
    for key in ("strokes", "coverage", "featureCoverage", "ink", "fixed", "learned"):
        if key == "learned" and not any(key in d for d in drawings):
            continue
        values = [d[key] for d in drawings]
        require(all(type(v) in (int, float) and math.isfinite(v) for v in values))
        means[key] = fmean(values)

    fields = ("depth", "study", "seed", "eligible", "distinctStrokes", "position", "automatic",
              "migrated", "rounds", "observations", "comparisons", "recommendedRounds")
    result = {k: event[k] for k in fields if k in event}
    result["visibleMean"] = means
    result["scoring"] = "unscored" if not event["rounds"] else "learned" if "learned" in means else "fixed"
    return result


def totals(counts):
    return {
        "questions": {"matched": counts["matched"], "other": counts["other"]},
        "timeouts": counts["timeout"],
        "resamples": counts["resample"],
        "judgments": sum(counts[v] for v in (PAIR_VOTES | LABELS) - {"skip"}),
        "skips": counts["skip"],
        "decisionsByVote": {v: counts[v] for v in sorted(VOTES) if counts[v]},
    }


def summarize(paths):
    generations, roots = {}, {}
    activity = defaultdict(Counter)
    panels = defaultdict(list)
    issues = []

    def record(event):
        require(isinstance(event, dict) and type(event["version"]) is int and event["version"] == 1)
        kind, current = event["kind"], identifier(event["round"])
        for key in ("observations", "comparisons", "recommendedRounds", "position"):
            require(key not in event or (type(event[key]) is int and event[key] >= 0))
        if kind in ("founders", "birth"):
            root = identifier(event["root"])
            previous = identifier(event["previous"]) if kind == "birth" else None
            row = snapshot(event)
            require(current not in generations and current != previous)
            require((root == current and previous is None and row["depth"] == 0) or
                    (root != current and previous is not None and row["depth"] > 0))
            # A resumed trace can start partway down an existing branch.
            links = [root, current, previous] if previous else [root]
            require(all(roots.get(link, root) == root for link in links))
            roots.update(dict.fromkeys(links, root))
            generations[current] = dict(round=current, previous=previous, **row)
            return
        if kind == "panel":
            targets = event["targets"]
            require(isinstance(targets, list) and len(targets) <= 6)
            ids = [identifier(t) for t in targets]
            require(len(set(ids)) == len(ids) and type(event["resampled"]) is bool)
            strokes = event["distinctStrokes"]
            require(type(strokes) is int and strokes >= 0)
            panel = dict(drawingIDs=ids, distinctStrokes=strokes, resampled=event["resampled"])
            if "drawings" in event:
                cards = event["drawings"]
                require(isinstance(cards, list) and [identifier(d["id"]) for d in cards] == ids)
                counts = [d["strokes"] for d in cards]
                require(all(type(n) is int and n > 0 for n in counts))
                require(max(counts, default=0) <= strokes <= sum(counts))
                require(all(isinstance(d["family"], str) and d["family"] for d in cards))
                panel.update(meanStrokes=fmean(counts) if counts else None,
                             maxStrokes=max(counts, default=None), families=len({d["family"] for d in cards}))
            panels[current].append(panel)
            activity[current]["resample"] += int(event["resampled"])
            return
        if kind in ("question", "timeout"):
            require(type(event["matched"]) is bool)
            label = "timeout" if kind == "timeout" else "matched" if event["matched"] else "other"
            n = 2
        else:
            require(kind == "decision" and event["vote"] in VOTES)
            label = event["vote"]
            n = 2 if label in PAIR_VOTES else 1
        targets = event["targets"]
        require(isinstance(targets, list) and len(targets) == n and len({identifier(t) for t in targets}) == n)
        activity[current][label] += 1

    for number, path in enumerate(paths, 1):
        try:
            with path.open("rb") as stream:
                for line, raw in enumerate(stream, 1):
                    try:
                        if not raw.endswith(b"\n"):
                            reason = "unterminated line"
                        else:
                            record(json.loads(raw))
                            continue
                    except (json.JSONDecodeError, UnicodeDecodeError):
                        reason = "invalid JSON"
                    except (KeyError, TypeError, ValueError, OverflowError, RecursionError):
                        reason = "invalid v1 event"
                    issues.append(dict(input=number, line=line, reason=reason))
        except OSError:
            issues.append(dict(input=number, reason="cannot read input"))

    trajectories, counts = defaultdict(list), defaultdict(Counter)
    for current, row in generations.items():
        root = roots[current]
        if current in panels:
            row["panels"] = panels[current]
        if current in activity:
            row["activity"] = totals(activity[current])
            counts[root].update(activity.pop(current))
        trajectories[root].append(row)
    # A review can belong to a parent round whose birth is in another process.
    unlinked = []
    for current, events in activity.items():
        if current in roots:
            counts[roots[current]].update(events)
        else:
            unlinked.append(dict(round=current, panels=panels.get(current, []), **totals(events)))
    runs = []
    for root, rows in trajectories.items():
        rows.sort(key=lambda row: row["depth"])
        runs.append(dict(root=root, births=sum(row["previous"] is not None for row in rows),
                         maxDepth=rows[-1]["depth"], trajectory=rows, **totals(counts[root])))
    return dict(runs=runs, unlinkedRounds=unlinked, issues=issues)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("traces", type=Path, nargs="+", help="One or more population-*.jsonl files")
    result = summarize(parser.parse_args().traces)
    print(json.dumps(result, allow_nan=False, indent=2))
    return int(bool(result["issues"]))


if __name__ == "__main__":
    raise SystemExit(main())
