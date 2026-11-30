import unittest

import cv2
import numpy as np

from mouth import mouth_curves
from portrait import Portrait


class VisibleMouthTests(unittest.TestCase):
    @staticmethod
    def portrait(opening, teeth=False, occluded=False, painted=True):
        photo = Portrait.__new__(Portrait)
        photo.h, photo.w = 140, 160
        photo.face_width = 120
        photo.scale = np.array([.16, .16])
        photo.seg = np.full((photo.h, photo.w), 11)
        photo.blockers = np.zeros((photo.h, photo.w), bool)
        photo.crossing_field = np.zeros((photo.h, photo.w, 2), np.float32)
        if occluded:
            photo.blockers[:, 74:87] = True
        photo.regions = {
            "leftEye": np.array([[50, 34], [60, 34]]),
            "rightEye": np.array([[100, 34], [110, 34]]),
        }
        # Keep an asymmetric expression and a distinctly separate outer lip in all
        # conditions. Only some of the portraits actually show an inner opening.
        def seam(x):
            displacement = (x - 80) / 48
            return 75 - .05 * (x - 80) + 7 * (1 - displacement**2) * (1 + .2 * displacement)

        x = np.array([32., 47., 61., 80., 96., 110., 128.])
        outer = np.c_[x, seam(x) - [0, 4, 7, 8, 7, 4, 0]]
        bottom = np.c_[x, seam(x) + [0, 9, 17, 19, 17, 9, 0]]
        photo.regions["outerLips"] = np.vstack([outer, bottom[-2:0:-1]])
        x = np.array([53., 67., 83., 101., 111.])
        inner = np.c_[x, seam(x)]
        lower = np.c_[x, seam(x) + opening * np.array([.7, .92, 1., .91, .67])]
        photo.regions["innerLips"] = np.vstack([inner, lower[::-1]])
        yy, xx = np.indices((photo.h, photo.w))
        height = seam(xx)
        photo.gray = np.full(height.shape, .58, np.float32)
        if painted:
            across = (xx >= 32) & (xx <= 128)
            photo.gray[across & (abs(yy - height) < 1.5)] = .10
            if opening >= 5:
                cavity = opening * (1 - ((xx - 80) / 61)**2)
                inside = across & (yy > height + 1) & (yy < height + cavity)
                photo.gray[inside] = .86 if teeth else .11
                if teeth:
                    shadow = across & (yy >= height + cavity) & (yy < height + cavity + 4)
                    photo.gray[shadow] = .19
            photo.gray = cv2.GaussianBlur(photo.gray, (0, 0), .8)
        photo.set_gradients(photo.gray)
        return photo

    def test_closed_mouth_has_one_path_with_no_outer_lower_lip(self):
        pieces = mouth_curves(self.portrait(opening=1.))
        self.assertEqual([name for name, _ in pieces], ["mouth seam"])
        _, seam = pieces[0]
        self.assertGreater(seam.mean(0)[1], (seam[0, 1] + seam[-1, 1]) / 2)

    def test_visible_dark_opening_and_teeth_have_distinct_inner_lines(self):
        dark = mouth_curves(self.portrait(opening=12.))
        light = mouth_curves(self.portrait(opening=12., teeth=True))
        self.assertIn("mouth seam", [name for name, _ in dark])
        self.assertIn("lower lip", [name for name, _ in dark])
        self.assertIn("mouth seam", [name for name, _ in light])
        self.assertIn("teeth band", [name for name, _ in light])
        for group, name in ((dark, "lower lip"), (light, "teeth band")):
            path = max((p for k, p in group if k == name), key=len)
            self.assertGreater(np.ptp(path[:, 0]), 32)
            self.assertLess(path[:, 1].max(), 98)

    def test_broad_toothy_opening_keeps_lower_arch_beyond_teeth(self):
        pieces = mouth_curves(self.portrait(opening=12., teeth=True))
        seam = next(path for name, path in pieces if name == "mouth seam")
        lower = max((path for name, path in pieces if name == "lower lip"), key=len)
        teeth = max((path for name, path in pieces if name == "teeth band"), key=len)
        self.assertGreater(np.ptp(lower[:, 0]), .8 * np.ptp(seam[:, 0]))
        self.assertGreater(np.ptp(lower[:, 0]), 1.4 * np.ptp(teeth[:, 0]))
        self.assertGreater(lower[:, 1].max(), teeth[:, 1].max())

    def test_landmarks_alone_do_not_draw_an_open_mouth(self):
        self.assertFalse(mouth_curves(self.portrait(opening=12., painted=False)))
        closed = self.portrait(opening=1.)
        closed.regions["innerLips"] = self.portrait(opening=12.).regions["innerLips"]
        self.assertEqual([name for name, _ in mouth_curves(closed)], ["mouth seam"])

    def test_lower_line_and_seam_stop_at_occluding_finger(self):
        pieces = mouth_curves(self.portrait(opening=12., occluded=True))
        for _, path in pieces:
            self.assertTrue(np.max(path[:, 0]) < 74 or np.min(path[:, 0]) >= 86.5)
        self.assertEqual(sum(name == "mouth seam" for name, _ in pieces), 2)
        lower = [path for name, path in pieces if name == "lower lip"]
        self.assertTrue(any(np.max(path[:, 0]) < 74 for path in lower))
        self.assertTrue(any(np.min(path[:, 0]) >= 86.5 for path in lower))


if __name__ == "__main__":
    unittest.main()
