#!/usr/bin/env python3
"""Exercise the trace reader on isolated, synthetic JSON Lines files."""

import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from uuid import uuid4

SCRIPT = Path(__file__).with_name("summarize_population_trace.py")


def uid():
    return str(uuid4()).upper()


ROOT, A, B, LEFT, RIGHT = (uid() for _ in range(5))


def event(kind, current, **other):
    return dict(version=1, date="2026-12-13T09:00:00Z", kind=kind, round=current, targets=[LEFT, RIGHT], **other)


def generation(current, previous=None, root=ROOT, depth=0, learned=False):
    cards = [dict(id=uid(), family="flow", strokes=n, coverage=n / 100, featureCoverage=0.7,
                  ink=n / 10, fixed=0.2, parents=[]) for n in (12, 16)]
    if learned:
        for card in cards:
            card["learned"] = -0.5
    return event("birth" if previous else "founders", current, root=root, previous=previous,
                 study="styles", seed=str(2**64 - 1), depth=depth, automatic=True, eligible=2 + depth,
                 distinctStrokes=28 - depth, drawings=cards, rounds=2 if learned else int(previous is not None))


class TraceTests(unittest.TestCase):
    def summarize(self, *files, status=0):
        with tempfile.TemporaryDirectory() as directory:
            paths = []
            for i, events in enumerate(files):
                path = Path(directory) / f"fixture-{i}.jsonl"
                path.write_bytes(b"".join(e if isinstance(e, bytes) else json.dumps(e).encode() + b"\n"
                                         for e in events))
                paths.append(path)
            output = subprocess.run([sys.executable, "-B", SCRIPT, *paths], capture_output=True, text=True)
            self.assertEqual(output.returncode, status, output.stderr)
            self.assertNotIn(directory, output.stdout)
            self.assertNotIn("private", output.stdout)
            return json.loads(output.stdout)

    def test_branches_and_training_events(self):
        result = self.summarize([
            generation(A, ROOT, depth=1, learned=True),
            event("question", A, matched=True), event("timeout", A, matched=True),
            event("question", A, matched=False), event("decision", A, vote="skip"),
            event("decision", ROOT, vote="preferFirst", observations=7),
            dict(event("decision", A, vote="reject"), targets=[LEFT]),
            dict(event("decision", A, vote="clear"), targets=[LEFT]),
        ], [generation(ROOT), generation(B, ROOT, depth=1)])
        run, = result["runs"]
        self.assertEqual((run["births"], run["maxDepth"]), (2, 1))
        self.assertEqual((run["judgments"], run["timeouts"], run["skips"]), (2, 1, 1))
        self.assertEqual(run["questions"], {"matched": 1, "other": 1})
        self.assertEqual(run["decisionsByVote"]["clear"], 1)
        founder, branch, sibling = run["trajectory"]
        self.assertEqual([row["scoring"] for row in run["trajectory"]], ["unscored", "learned", "fixed"])
        self.assertEqual(branch["previous"], sibling["previous"])
        self.assertEqual(branch["previous"], founder["round"])
        self.assertEqual(branch["activity"]["timeouts"], 1)
        self.assertNotIn("activity", sibling)
        self.assertEqual(branch["distinctStrokes"], 27)
        self.assertEqual(branch["seed"], str(2**64 - 1))
        self.assertAlmostEqual(branch["visibleMean"]["coverage"], 0.14)
        self.assertAlmostEqual(branch["visibleMean"]["ink"], 1.4)
        self.assertEqual(branch["visibleMean"]["learned"], -0.5)

    def test_panel_events_distinguish_resampling_from_votes_and_births(self):
        initial = event("panel", ROOT, distinctStrokes=22, resampled=False)
        rotated = dict(initial, resampled=True, targets=[RIGHT, LEFT], drawings=[
            dict(id=RIGHT, strokes=19, family="A"), dict(id=LEFT, strokes=9, family="B")])
        result = self.summarize([generation(ROOT), initial, rotated,
                                 dict(rotated, targets=[LEFT, LEFT])], status=1)
        self.assertEqual(len(result["issues"]), 1)
        run, = result["runs"]
        self.assertEqual((run["resamples"], run["births"], run["judgments"]), (1, 0, 0))
        row, = run["trajectory"]
        self.assertEqual(row["distinctStrokes"], 28)
        self.assertEqual([panel["distinctStrokes"] for panel in row["panels"]], [22, 22])
        self.assertNotIn("maxStrokes", row["panels"][0])
        latest = row["panels"][1]
        self.assertEqual((latest["meanStrokes"], latest["maxStrokes"], latest["families"]), (14, 19, 2))
        self.assertEqual(row["panels"][0]["drawingIDs"], row["panels"][1]["drawingIDs"][::-1])

    def test_partial_runs_do_not_invent_associations(self):
        result = self.summarize([
            event("decision", B, vote="preferSecond"), generation(A, B, depth=8),
            event("question", uid(), matched=False), generation(LEFT, root=LEFT)])
        self.assertEqual([run["judgments"] for run in result["runs"]], [1, 0])
        unlinked, = result["unlinkedRounds"]
        self.assertEqual(unlinked["questions"]["other"], 1)

    def test_invalid_records_preserve_valid_evidence(self):
        result = self.summarize([generation(ROOT), b'private\n', dict(generation(A), version=2),
                                 event("decision", ROOT, vote="private"), b'{"kind":"decision"'], status=1)
        self.assertEqual([issue["line"] for issue in result["issues"]], [2, 3, 4, 5])
        self.assertEqual(result["issues"][-1]["reason"], "unterminated line")
        self.assertEqual(result["runs"][0]["judgments"], 0)


if __name__ == "__main__":
    unittest.main()
