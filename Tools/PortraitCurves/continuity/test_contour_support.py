import unittest

import numpy as np
from scipy import sparse

from compose import Search, budget_series
from contour_support import ContourSupport, prepare


def line(x, y, x2, y2):
    return np.asarray([[x, y], [x2, y2]], float)


class RegisteredPhoto:
    scale = np.array([.1, .1])

    def __init__(self):
        self.blockers = np.zeros((200, 200), bool)

    @staticmethod
    def at(field, points):
        x, y = np.rint(points).astype(int).T
        return field[y.clip(0, field.shape[0]-1), x.clip(0, field.shape[1]-1)]

    @staticmethod
    def crosses_observed_edge(points):
        return np.zeros(len(points), bool)


class ContourSupportTests(unittest.TestCase):
    def test_whole_path_alignment_independent_agreement_and_rank(self):
        path = line(2, 4, 13, 4)
        passing = line(8, 2, 8, 9)
        relocated = line(2, 6, 13, 6)
        photo = RegisteredPhoto()
        unanimous = prepare(photo, [path, passing], {"flow": [path], "fusion": [path[::-1]]})
        one_method = prepare(photo, [path], {"flow": [path, relocated]})
        low_rank = prepare(photo, [path], {"flow": [relocated, path]})
        short_match = prepare(photo, [path], {"flow": [line(2, 4, 5, 4)]})
        self.assertGreater(unanimous.unary[0], one_method.unary[0])
        self.assertEqual(unanimous.unary[1], 0)
        self.assertGreater(one_method.unary[0], low_rank.unary[0])
        self.assertGreater(one_method.unary[0], short_match.unary[0])

    def test_strong_support_still_requires_a_clear_continuation(self):
        photo = RegisteredPhoto()
        first = line(2, 4, 7, 4)
        second = line(8.15, 4, 13, 4)
        crossing = line(7.45, 1, 7.45, 7.5)
        refs = {"flow": [line(2, 4, 13, 4)], "fusion": [line(2, 4, 13, 4)]}
        self.assertEqual(prepare(photo, [first, second, crossing], refs).pairs.tolist(), [[0, 1]])
        separate = {"flow": [line(2, 4, 7, 4), second]}
        farther = line(8.48, 4, 13, 4)
        self.assertFalse(len(prepare(photo, [first, farther], separate).pairs))
        photo.blockers[36:46, 73:80] = True
        self.assertFalse(len(prepare(photo, [first, second], refs).pairs))

    def test_ordered_photographed_corner_is_distinct_from_crossing_paths(self):
        photo = RegisteredPhoto()
        first = line(2, 4, 7, 4)
        second = line(7, 4, 7, 10)
        corner = np.array([[2., 4.], [7., 4.], [7., 10.]])
        seen = prepare(photo, [first, second], {"flow": [corner[::-1]]})
        self.assertEqual(seen.pairs.tolist(), [[0, 1]])
        self.assertEqual(seen.corner_pairs.tolist(), [True])
        self.assertFalse(len(prepare(photo, [first, second], {"flow": [first, second]}).pairs))
        photo.blockers[39:43, 69:72] = True
        self.assertFalse(len(prepare(photo, [first, second], {"flow": [corner]}).pairs))

    def test_distinct_ranked_contour_beats_another_variant(self):
        photo = RegisteredPhoto()
        path = line(2, 4, 13, 4)
        other = line(2, 7, 13, 7)
        # This alternative remains outside duplicate exclusion while describing
        # the same observed contour targets.
        variant = line(2, 4.50, 13, 4.50)
        paths = [path, variant, other]
        flow = prepare(photo, paths, {"flow": [path, other]})
        support = prepare(photo, paths, {"flow": [path, other], "fusion": [path[::-1], other]})
        self.assertFalse(support.conflicts[0, 1])
        self.assertEqual(support.coverage.shape, flow.coverage.shape)
        np.testing.assert_allclose(support.coverage_weights, flow.coverage_weights)
        self.assertEqual((support.coverage[0] != support.coverage[1]).nnz, 0)
        matrix = sparse.csr_matrix((3, 1))
        zeros = np.zeros(3)
        linear = np.array([1.4, 1.3, .7])
        baseline = budget_series(matrix, np.zeros(1), np.zeros(1, bool), linear, zeros, zeros,
                                 "balanced", 2)
        covered = budget_series(matrix, np.zeros(1), np.zeros(1, bool), linear, zeros, zeros,
                                "balanced", 2, contours=support, group_contours=False)
        self.assertEqual(baseline[2], [0,1])
        self.assertEqual(covered[2], [0,2])

    def test_saturated_conflicts_still_return_exact_counts_and_required_groups(self):
        # The highest-scoring center excludes both leaves. A count-first retry
        # finds the independent leaf pair before true saturation at count three.
        stars = sparse.csr_matrix([[0,1,1], [1,0,0], [1,0,0]])
        support = ContourSupport(np.zeros(3), stars, np.empty((0,2), int), np.empty(0))
        matrix = sparse.csr_matrix((3,1))
        weights = np.zeros(1)
        zeros = np.zeros(3)
        score = np.array([6., 2., 1.])
        full = budget_series(matrix, weights, weights.astype(bool), score, zeros, zeros,
                             "balanced", 3, contours=support)
        self.assertEqual(full, {1:[0], 2:[1,2], 3:[0,1,2]})
        # When distinct required cues exhaust the legal independent set, retain
        # both requirements and fill the final budget deterministically.
        required = (np.array([0]), np.array([1]))
        preserved = budget_series(matrix, weights, weights.astype(bool), score, zeros, zeros,
                                  "balanced", 3, face_groups=required, contours=support)
        self.assertEqual(preserved, {1:[0], 2:[0,1], 3:[0,1,2]})

    def test_reverse_near_duplicate_is_exclusive_in_exact_count_search(self):
        photo = RegisteredPhoto()
        paths = [line(2, 4, 13, 4), line(13, 4.34, 2, 4.34), line(2, 7, 13, 7)]
        support = prepare(photo, paths, {"flow": paths})
        self.assertTrue(support.conflicts[0, 1])
        self.assertFalse(support.conflicts[0, 2])
        matrix = sparse.csr_matrix((3, 1))
        zero = np.zeros(3)
        drawings = budget_series(matrix, np.zeros(1), np.zeros(1, bool), np.array([4.,3.,1.]), zero, zero,
                                 "balanced", 2, contours=support)
        self.assertEqual(drawings[2], [0, 2])

    def test_whole_pair_can_win_when_neither_single_swap_does(self):
        matrix = sparse.csr_matrix(np.eye(4))
        weights = np.zeros(4)
        linear = np.array([1.2, 1.2, 1., 1.])
        pairs = np.asarray([[2, 3]])
        contours = ContourSupport(np.zeros(4), sparse.csr_matrix((4,4)), pairs, np.array([.7]))
        overlap = matrix[pairs[:,0]].multiply(matrix[pairs[:,1]]).tocsr()
        search = Search(matrix, weights, linear, selected=[0,1], contours=contours, pair_overlap=overlap)
        old = search.score()
        self.assertEqual(search.exchange(3), 0)
        self.assertTrue(search.group_exchange())
        self.assertEqual(np.flatnonzero(search.selected).tolist(), [2,3])
        self.assertGreater(search.score(), old)
        np.testing.assert_allclose(search.gain, [1.2, 1.2, 1.7, 1.7])
        off = budget_series(matrix, weights, np.zeros(4, bool), linear, weights, weights,
                            "balanced", 2, contours=contours, group_contours=False)
        on = budget_series(matrix, weights, np.zeros(4, bool), linear, weights, weights,
                           "balanced", 2, contours=contours, group_contours=True)
        self.assertEqual(off[2], [0,1])
        self.assertEqual(on[2], [2,3])

    def test_shared_coverage_is_not_double_counted_in_a_group(self):
        matrix = sparse.csr_matrix([[0], [0], [1], [1]])
        weights = np.ones(1)
        linear = np.array([1., 1., .1, .1])
        pair = np.asarray([[2,3]])
        contours = ContourSupport(np.zeros(4), sparse.csr_matrix((4,4)), pair, np.array([.4]))
        overlap = matrix[pair[:,0]].multiply(matrix[pair[:,1]]).tocsr()
        search = Search(matrix, weights, linear, selected=[0,1], contours=contours, pair_overlap=overlap)
        self.assertFalse(search.group_exchange())
        self.assertEqual(np.flatnonzero(search.selected).tolist(), [0,1])
        self.assertEqual(search.score(), 2)


if __name__ == "__main__":
    unittest.main()
