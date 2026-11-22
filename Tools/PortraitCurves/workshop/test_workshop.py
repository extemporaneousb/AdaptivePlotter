import unittest

import numpy as np
from artist import BASELINE, FEATURES, SETTINGS, Catalog, fit, preference_rows


class WorkshopTests(unittest.TestCase):
    def setUp(self):
        c = Catalog.__new__(Catalog)
        c.order = {
            "off": np.arange(5),
            "on": np.arange(5),
            "background": np.arange(5, 9),
        }
        c.features = np.zeros((9, 9))
        c.features[3, -1] = 1
        c.lengths = np.array([3.0, 1.0, 5.0, 1.0, 2.0, 7.0, 2.0, 4.0, 1.0])
        c.edited = np.zeros(9, dtype=bool)
        c.operations = np.zeros((9, 3), dtype=bool)
        c.modes = {tuple(SETTINGS["edits"]): c.order["on"]}
        c.maximum = 5
        self.catalog = c

    def test_background_limit_uses_ink_distance_and_preserves_count(self):
        for requested in range(51):
            ids, _, m = self.catalog.select(
                dict(SETTINGS, count=5, background=requested), BASELINE["weights"]
            )
            self.assertEqual(len(set(ids)), 5)
            self.assertLessEqual(
                m["backgroundMM"], m["lengthMM"] * requested / 100 + 1e-8
            )
            self.assertEqual(m["subjectStrokes"] + m["backgroundStrokes"], 5)
        _, _, m = self.catalog.select(
            dict(SETTINGS, count=5, background=50), BASELINE["weights"]
        )
        self.assertGreater(m["backgroundMM"], 0)
        self.assertNotEqual(m["backgroundStrokes"] / 5, m["backgroundShare"])

    def test_revised_or_unpaired_judgments_do_not_create_losses(self):
        records = {
            k: {"programHash": k, "features": [v] * len(FEATURES)}
            for k, v in (("a", 1.0), ("b", 0.1))
        }

        def event(i, action):
            return {
                "id": i,
                "case": "p",
                "drawing": "a",
                "anchor": "b",
                "action": action,
            }

        meta = {"p": {"split": "train"}}
        pairs = preference_rows(
            [event("1", "save"), event("2", "prefer"), event("3", "tie")], records, meta
        )
        self.assertEqual(pairs, [])
        pair = preference_rows(
            [event("1", "prefer"), event("2", "keep")], records, meta
        )
        self.assertEqual([(p["winner"], p["loser"]) for p in pair], [("b", "a")])

    def test_guide_free_drawings_only_use_enabled_strokes(self):
        c = self.catalog
        c.modes[("trace",)] = np.arange(5)
        c.edited[2] = True
        c.operations[2, 2] = True
        cfg = dict(SETTINGS, edits=["trace"], guides=False, count=1)
        ids, _, metrics = c.select(cfg, BASELINE["weights"])
        self.assertEqual(ids.tolist(), [2])
        self.assertEqual(metrics["operationCounts"], {"move": 0, "trim": 0, "trace": 1})
        for invalid in (
            dict(cfg, count=2),
            dict(cfg, background=1),
            dict(cfg, edits=[]),
        ):
            with self.assertRaises(ValueError):
                c.select(invalid, BASELINE["weights"])

    def test_heldout_votes_do_not_change_the_fit(self):
        d = [1.0] + [0.0] * (len(FEATURES) - 1)
        train = {"case": "a", "split": "train", "event": "1", "delta": d}
        hold = {"case": "b", "split": "holdout", "event": "2", "delta": [-v for v in d]}
        m = fit([train, hold])
        self.assertEqual(fit([train])["weights"], m["weights"])
        self.assertGreater(m["weights"][0], 0)
        self.assertEqual(m["metrics"]["holdout"]["correct"], 0)
        with self.assertRaises(ValueError):
            fit([hold])


if __name__ == "__main__":
    unittest.main()
