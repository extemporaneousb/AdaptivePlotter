"""Regression checks for geometry reach and the matched-count selector."""

import unittest
from unittest.mock import patch

import cv2
import numpy as np
from scipy.optimize import OptimizeResult

from features import PhotoFields
from geometry import Proposal, cleaned_points, path_samples, propose_edits, propose_new_curves
from selector import conflict_groups, solve


class CurveGeometryTests(unittest.TestCase):
    def test_photo_creates_off_source_curves_and_repairs_a_native_path(self):
        extent = np.array([100., 100.])
        rng = np.random.default_rng(42)
        raster = np.clip(242 + rng.normal(0, 4, (500, 500)), 0, 255).astype(np.uint8)
        x = np.linspace(100, 410, 75)
        y = 120 + 35 * np.sin(x / 78)
        cv2.polylines(raster, [np.column_stack((x, y)).astype(np.int32)],
                      False, 20, 4, cv2.LINE_AA)
        cv2.line(raster, (110, 260), (390, 260), 50, 4)
        photo = PhotoFields(raster, np.ones((5, 5, 16)), np.ones(16), extent)
        native = cleaned_points(np.array([[10., 51.], [10., 51.], [87., 51.]]))
        self.assertEqual(len(native), 2)
        source = Proposal("base:1:0", "base", native, ((1, 0),))
        edits = {proposal.operator: proposal for proposal in propose_edits([source], photo)}
        self.assertEqual(set(edits), {"move", "trim"})
        move, trim = edits["move"], edits["trim"]
        for proposal in edits.values():
            self.assertEqual(proposal.parents, source.parents)
            self.assertGreater(proposal.details["meanGuidanceGain"], 0)
        distance = np.abs(move.points[:, 1] - 51)
        self.assertGreater(distance.max(), 0.55)
        self.assertLessEqual(distance.max(), 1.6 + 1e-8)
        self.assertTrue(np.all(trim.points[:, 1] == 51))
        self.assertLess(path_samples(trim.points)[1], path_samples(native)[1])

        new = list(propose_new_curves([source], photo))
        self.assertTrue(all(not proposal.parents for proposal in new))
        self.assertTrue(any(proposal.details["fractionOver0.55FieldFromSource"] == 1
                            and 16 < proposal.points[:, 1].mean() < 32
                            and np.ptp(proposal.points[:, 1]) > 2
                            for proposal in new))
        for proposal in [*edits.values(), *new]:
            self.assertTrue(np.all((0 <= proposal.points) & (proposal.points <= extent)))


class ExactCountTests(unittest.TestCase):
    def setUp(self):
        def segment(y):
            return np.array([[8., y], [20., y]])

        bank = [
            Proposal("base:1:0", "base", segment(10), ((1, 0),)),
            Proposal("base:1:1", "base", segment(30), ((1, 1),)),
            Proposal("move:base:1:0", "move", segment(13), ((1, 0),)),
            Proposal("new:0:0", "new", segment(10)),
        ]
        samples, lengths = zip(*(path_samples(p.points) for p in bank))
        self.conflicts = conflict_groups(bank, samples, lengths)
        self.features = np.array([[1.], [2.], [5.], [-1.]])
        self.cells = [np.array([i % 2]) for i in range(4)]
        self.affinity = np.array([0.25, 0.75])
        self.weights = np.array([1., 0.5, 0.5])

    def solve(self, size, warm_start=None):
        return solve(2, size, self.features, self.cells, self.affinity, self.conflicts,
                     self.weights, 1., warm_start)

    def test_source_reuse_and_geometry_duplicates_conflict(self):
        self.assertIn([0, 2], self.conflicts)
        self.assertIn([0, 3], self.conflicts)
        control, result_a = self.solve(2)
        treatment, result_b = self.solve(4, control)
        self.assertEqual(control, [0, 1])
        self.assertEqual(treatment, [1, 2])
        self.assertGreater(result_b["objective"], result_a["objective"])

    def test_time_limit_keeps_exact_feasible_incumbent_and_bound(self):
        timeout = OptimizeResult(status=1, x=None, message="time limit", mip_dual_bound=None)
        with patch("selector.milp", return_value=timeout):
            ids, receipt = self.solve(4, [0, 1])
        self.assertEqual(ids, [1, 2])
        self.assertGreaterEqual(receipt["upperBound"], receipt["objective"])
        self.assertEqual(receipt["incumbentSource"], "deterministic greedy incumbent")


if __name__ == "__main__":
    unittest.main()
