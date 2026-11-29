import unittest

import numpy as np
from scipy import sparse

from build import exposed_pieces, join_fragments
from compose import Search


class MaskFixture:
    scale = np.ones(2)
    seg = np.full((20, 24), 11)
    mouth = np.zeros((20, 24), bool)
    blockers = np.zeros((20, 24), bool)

    @staticmethod
    def at(field, xy):
        x,y = np.rint(xy).astype(int).T
        return field[y,x]

    @staticmethod
    def crosses_observed_edge(path):
        return np.zeros(len(path),bool)


class ContinuityTests(unittest.TestCase):
    def test_weak_gap_and_occluding_finger(self):
        p=MaskFixture()
        qs=[("regional flow",np.array([[2.,8.],[4.,8.],[8.,8.]])),
            ("regional flow",np.array([[10.,8.],[14.,8.],[17.,8.]]))]
        distance=np.zeros_like(p.seg)
        self.assertEqual(len(join_fragments(p,qs,distance)),1)
        p.blockers=p.blockers.copy()
        p.blockers[:,9]=True
        self.assertFalse(join_fragments(p,qs,distance))
        pieces=exposed_pieces(p,np.vstack([v for _,v in qs]))
        self.assertEqual(len(pieces),2)
        self.assertLess(pieces[0][-1,0],9)
        self.assertGreater(pieces[1][0,0],9)

    def test_photographed_crossing_and_mouth_block_join(self):
        p=MaskFixture()
        qs=[("regional flow",np.array([[2.,8.],[4.,8.],[8.,8.]])),
            ("regional flow",np.array([[10.,8.],[14.,8.],[17.,8.]]))]
        p.crosses_observed_edge=lambda path: abs(path[:,0]-9)<.2
        self.assertFalse(join_fragments(p,qs,np.zeros_like(p.seg)))
        p.crosses_observed_edge=MaskFixture.crosses_observed_edge
        p.mouth=p.mouth.copy()
        p.mouth[:,9]=True
        self.assertFalse(join_fragments(p,qs,np.zeros_like(p.seg)))

    def test_incremental_scores_equal_complete_recalculation(self):
        rng=np.random.default_rng(27)
        mat=sparse.csr_matrix((rng.random((29,130))<.11).astype(float))
        w=rng.random(130)
        linear=rng.normal(size=29)
        state=Search(mat,w,linear)
        for n in range(1,21):
            state.add()
            state.exchange(3)
            ref=Search(mat,w,linear,np.flatnonzero(state.selected))
            self.assertEqual(int(state.selected.sum()),n)
            np.testing.assert_allclose(state.gain,ref.gain,atol=1e-10)
            np.testing.assert_allclose(state.loss,ref.loss,atol=1e-10)
            self.assertAlmostEqual(state.score(),ref.score())


if __name__=="__main__":
    unittest.main()
