import unittest

import cv2
import numpy as np

from compose import Search
from distribution import fade_amount, measure
from portrait import Portrait


class FeatureFadeTests(unittest.TestCase):
    def test_fade_schedule(self):
        for mode in ("off", "gradual", "quick"):
            for count in range(1, 11):
                self.assertEqual(fade_amount(count, mode), 0)
        self.assertEqual(fade_amount(1000, "off"), 0)
        self.assertEqual(fade_amount(34, "quick"), .5)
        self.assertEqual(fade_amount(120, "gradual"), .5)

    def test_late_rim_and_shadow_compete_with_same_alternative(self):
        yy, xx = np.mgrid[:140, :140]
        shade = (.59 - .25 * np.exp(-((xx-68)/20)**2 - ((yy-70)/35)**2)).astype("float32")
        # Fix the candidate bank, feature locations, existing ink and all base scores.
        theta = np.linspace(0, 2*np.pi, 90)
        arc = np.stack((70 + 5*np.cos(theta), 70 + 5*np.sin(theta)), axis=1) * .1
        competing = np.array([[1., 1.], [4., 1.]])
        inner_edge = (arc - 7.) * .69 + 7.
        paths = [np.array([[5., 5.4], [9., 5.4]]), arc, competing, arc, inner_edge]
        sources = ["regional flow", "regional flow", "regional flow", "trace/nose base", "regional flow"]
        for kind, thickness, expected in [("shadow", 0, 2), ("disk", -1, 2), ("rim", 2, 1)]:
            with self.subTest(cue=kind):
                photo = Portrait.__new__(Portrait)
                photo.w = photo.h = 140
                photo.face_width = 120
                photo.seg = np.zeros(shade.shape, np.uint8)
                photo.seg[20:120, 20:120] = 11
                photo.blockers = np.zeros(shade.shape, bool)
                photo.scale = np.full(2, .1)
                photo.regions = {
                    "faceContour": np.array([[20,20], [119,20], [119,119], [20,119]]),
                    "nose": np.array([[48,51], [92,51], [92,86], [48,86]]),
                }
                photo.gray = shade.copy()
                if thickness:
                    cv2.circle(photo.gray, (70,70), 5, .12, thickness)
                dist = measure(photo, paths, sources, [], 0)
                self.assertAlmostEqual(dist.nose_mm[1], dist.nose_mm[3], places=6)
                self.assertGreater(dist.nose_mm[1], 3.)
                self.assertEqual(dist.regional_cost[3], 0.)
                # The nose already has a cue. Allow the same weak base preference
                # for the arc in all three images and keep the comparison at one slot.
                base = np.array([0., .12, 0., -10., -10.])
                selector = Search(dist.region_matrix, dist.first_pass_credit,
                                  base - dist.regional_cost, selected=[0])
                self.assertEqual(selector.add(), expected)
                if kind == "rim":
                    # Inner edge and centerline describe the same detected mark.
                    shared = dist.region_matrix[:, -1].toarray().ravel()
                    np.testing.assert_array_equal(shared[[1, 2, 4]], [1, 0, 1])
                    self.assertEqual(selector.count[-1], 1)
                    self.assertLess(selector.marginal[selector.count[-1]], .2)
