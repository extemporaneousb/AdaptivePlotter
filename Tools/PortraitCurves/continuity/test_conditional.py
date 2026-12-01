"""Regression checks for exact-seed conditional coverage."""

from copy import deepcopy
from dataclasses import replace
import hashlib
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import numpy as np
from PIL import Image, ImageDraw

from conditional import build, prepare


def program(paths, crop_hash=None, masked=False):
    doc = {
        "fieldExtent": {"width": 20., "height": 20.},
        "strokes": [
            {"id": f"native-{i}", "ordering": i, "style": {"nominalLineWidth": .4},
             "path": {"points": [{"x": x, "y": y} for x, y in points]}}
            for i, points in enumerate(paths)
        ],
    }
    if crop_hash:
        doc["source"] = {"sourceIdentifier": f"flow|image={crop_hash}|face=false|mask={str(masked).lower()}|flow-edge"}
    return doc


class ConditionalTests(unittest.TestCase):
    def setUp(self):
        self.directory = TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.crop = self.root / "crop.png"
        image = Image.new("RGB", (180, 180), "white")
        draw = ImageDraw.Draw(image)
        draw.rectangle((15, 33, 160, 45), fill="black")
        draw.rectangle((27, 117, 146, 126), fill="black")
        image.save(self.crop)
        self.upper = [(2., 16.4), (17., 16.4)]
        self.lower = [(3.5, 7.0), (15.5, 7.0)]
        self.seed = program([self.upper])

    def test_appends_same_sequence_at_larger_budgets(self):
        before = deepcopy(self.seed)
        paths = {"scene": [self.upper[::-1], self.upper, self.lower]}
        bank = prepare(self.crop, [20., 20.], paths, {"flow": self.seed})
        self.assertEqual(len(bank.strokes), 2)
        self.assertEqual(bank.select("flow", 0, 1), ("curve-0",))
        self.assertEqual(bank.select("flow", 0, 2), ("curve-0", "curve-1"))
        self.assertEqual(bank.select("flow", 1, 0), ())
        self.assertEqual(bank.select("flow", 1, 1), ())
        self.assertEqual(bank.select("flow", 1, 2), ("curve-1",))
        self.assertEqual(bank.select("flow", 1, 1000), ("curve-1",))
        self.assertEqual(self.seed, before)

    def test_lock_blocks_reversed_duplicate_with_positive_direct_gain(self):
        paths = {"scene": [self.upper[::-1]]}
        bank = prepare(self.crop, [20., 20.], paths, {"flow": self.seed})
        high_evidence = replace(bank, weights=bank.weights * 100)
        unguarded = replace(high_evidence, seed_conflicts={"flow": [[]]})
        self.assertEqual(unguarded.select("flow", 1, 2), ("curve-0",))
        self.assertEqual(high_evidence.select("flow", 1, 2), ())

    def test_initial_choice_changes_for_seed_that_is_not_in_candidate_bank(self):
        bank = prepare(self.crop, [20., 20.], {"scene": [self.upper, self.lower]},
                       {"flow": program([[(2.8, 16.4), (16.2, 16.4)]])})
        self.assertEqual(bank.seed_conflicts["flow"], [[]])
        self.assertEqual(bank.select("flow", 0, 1), ("curve-0",))
        self.assertEqual(bank.select("flow", 1, 2), ("curve-1",))

    def test_pure_blank_is_an_honest_capacity_limit(self):
        Image.new("RGB", (180, 180), "white").save(self.crop)
        bank = prepare(self.crop, [20., 20.], {"scene": [self.upper]}, {"flow": self.seed})
        self.assertEqual(bank.select("flow", 0, 50), ())
        self.assertEqual(bank.select("flow", 1, 50), ())

    def test_legacy_paths_only_contribute_when_explicitly_locked(self):
        digest = hashlib.sha256(self.crop.read_bytes()).hexdigest()
        legacy = self.root / "legacy.json"
        legacy.write_text(json.dumps(program([self.upper], digest, masked=True)))
        scene = self.root / "scene.json"
        scene.write_text(json.dumps(program([self.lower], digest)))
        result = build(self.crop, [0, 0, 180, 180], [f"legacyFlow={legacy}"],
                       [f"native={scene}"], None, 5)
        self.assertEqual(result["coverage"]["order"], ("curve-0",))
        self.assertEqual(result["coverage"]["strokes"]["curve-0"], [3.5, 7., 15.5, 7.])
        self.assertEqual(result["hybrid"]["variants"]["legacyFlow"],
                         {"0": ("curve-0",), "1": ("curve-0",)})
        with self.assertRaisesRegex(ValueError, "full unmasked crop"):
            build(self.crop, [0, 0, 180, 180], [f"legacyFlow={legacy}"],
                  [f"historical-matte={legacy}"], None, 5)

    def test_stale_fusion_is_rejected_even_with_same_extent(self):
        digest = hashlib.sha256(self.crop.read_bytes()).hexdigest()
        scene = self.root / "scene.json"
        scene.write_text(json.dumps(program([self.lower], digest)))
        stale = self.root / "stale.json"
        stale.write_text(json.dumps({"cropSHA256": "0" * 64, "extent": [20, 20], "candidates": {}}))
        with self.assertRaisesRegex(ValueError, "not traced from the registered crop"):
            build(self.crop, [0, 0, 180, 180], [f"flow={scene}"], [], stale, 5)

        stale.write_text(json.dumps({"cropSHA256": digest, "extent": [20, 21], "candidates": {}}))
        with self.assertRaisesRegex(ValueError, "different native extent"):
            build(self.crop, [0, 0, 180, 180], [f"flow={scene}"], [], stale, 5)

        body = {"cropSHA256": digest, "extent": [20, 20], "candidates": {},
                "candidatesSHA256": "0" * 64}
        stale.write_text(json.dumps(body))
        with self.assertRaisesRegex(ValueError, "geometry does not match its receipt"):
            build(self.crop, [0, 0, 180, 180], [f"flow={scene}"], [], stale, 5)

        body["candidates"] = {"proposal": {"path": [3.5, 7., 15.5, 7.]}}
        encoded = json.dumps(body["candidates"], sort_keys=True, separators=(",", ":")).encode()
        body["candidatesSHA256"] = hashlib.sha256(encoded).hexdigest()
        stale.write_text(json.dumps(body))
        result = build(self.crop, [0, 0, 180, 180], [f"flow={scene}"], [], stale, 5)
        self.assertEqual(result["coverage"]["sources"], {"curve-0": "frozen-fusion"})


if __name__ == "__main__":
    unittest.main()
