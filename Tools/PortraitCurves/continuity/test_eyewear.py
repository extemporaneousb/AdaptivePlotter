import unittest

import cv2
import numpy as np

from eyewear import photo_frame_arcs


class EyewearTests(unittest.TestCase):
    def setUp(self):
        self.centers = np.array([[50, 54], [108, 53]])
        eye = [[-11, 0], [-5, -4], [5, -4], [10, 0], [5, 4], [-5, 4]]
        self.regions = {
            name: center + eye
            for name, center in zip(("leftEye", "rightEye"), self.centers)
        }
        self.gray = np.full((108, 159), .68, np.float32)
        self.labels = np.zeros_like(self.gray, np.uint8)
        self.occluder = np.zeros_like(self.gray, bool)

    def trace(self):
        return photo_frame_arcs(self.gray, self.labels.astype(bool), self.occluder, self.regions)

    def test_labeled_pupils_do_not_create_frames(self):
        for x, y in self.centers:
            cv2.circle(self.labels, (x, y), 3, 1, -1)
            cv2.circle(self.gray, (x, y), 4, .12, -1)
        arcs, occupied = self.trace()
        self.assertFalse(arcs)
        self.assertFalse(occupied.any())

    def test_parser_hit_without_visible_dark_rim_is_rejected(self):
        self.labels[33:43, 51:58] = 1
        arcs, occupied = self.trace()
        self.assertFalse(arcs)
        self.assertFalse(occupied.any())

    def test_brow_and_parser_hit_do_not_create_frames(self):
        for x, y in self.centers:
            cv2.line(self.gray, (x-20, y-12), (x+20, y-12), .12, 3)
            self.labels[y-14:y-10, x-18:x+18] = 1
        arcs, occupied = self.trace()
        self.assertFalse(arcs)
        self.assertFalse(occupied.any())

    def test_real_frames_follow_photo_and_release_occlusion(self):
        for x, y in self.centers:
            cv2.ellipse(self.gray, (x, y+1), (22, 16), 5, 0, 360, .12, 3)
        self.labels[34:42, 45:59] = 1
        self.occluder[43:66, 64:76] = True
        arcs, occupied = self.trace()
        self.assertTrue(arcs)
        self.assertGreater(np.count_nonzero(occupied), 60)
        self.assertFalse(occupied[self.occluder].any())
        self.assertTrue(occupied[39:46, 103:115].any())
        self.assertFalse(occupied[50:58, 104:113].any())
        # The occluded rim must stay open at the hand, not invent a connecting line.
        self.assertTrue(any(np.linalg.norm(path[0]-path[-1]) > 10
                            for path in arcs if path[:, 0].mean() < 79))


if __name__ == "__main__":
    unittest.main()
