import unittest

import cv2
import numpy as np
from scipy import sparse

from compose import budget_series
from lighting import normalized_skin, correct_enclosed_arm
from scene import visible_paths
from serve import native_paths


class CropSceneTests(unittest.TestCase):
    def test_native_export_of_fractional_field_edge(self):
        path = [[0, 0, 102576, 100000]]
        self.assertEqual(native_paths(path,[102.57576,100]), [[0,0,102575,100000]])
        self.assertEqual(path, [[0,0,102576,100000]])
        with self.assertRaises(ValueError):
            native_paths([[0,0,102577,100000]],[102.57576,100])

    def test_face_lighting_preserves_surroundings_eye_and_opaque_insert(self):
        yy,xx=np.mgrid[:180,:180]
        face=(xx-90)**2+(yy-90)**2<70**2
        eye=(xx-72)**2+(yy-65)**2<8**2
        images=[]
        for slope in (-.19,.19):
            g=np.float32(.48+slope*(xx-90)/90)
            cv2.circle(g,(106,96),6,.96,-1)
            cv2.circle(g,(100,70),5,.10,2)
            original=g.copy()
            plate,editable,protected=normalized_skin(g,face,eye,140.)
            np.testing.assert_array_equal(plate[~editable],original[~editable])
            self.assertFalse(editable[~face].any())
            self.assertTrue(protected[eye].all())
            self.assertTrue(protected[96,106])
            self.assertTrue(protected[70,105])
            images.append((original,plate))
        cheek=(xx>44)&(xx<63)&(yy>81)&(yy<101)
        before=np.abs(images[0][0]-images[1][0])[cheek].mean()
        after=np.abs(images[0][1]-images[1][1])[cheek].mean()
        self.assertLess(after,before*.3)

    def test_parser_correction_needs_enclosure_weak_edge_and_no_hand_evidence(self):
        gray=np.full((100,100),.45,np.float32)
        segmentation=np.full(gray.shape,11,np.uint8)
        cv2.circle(segmentation,(60,60),7,15,-1)
        face=dict(bbox=[10,10,80,80],regions={'faceContour':[[10,10],[90,10],[90,90],[10,90]]})
        self.assertTrue(correct_enclosed_arm(segmentation.copy(),gray,[face],[])[60,60])
        opaque=gray.copy()
        opaque[segmentation==15]=.05
        self.assertFalse(correct_enclosed_arm(segmentation.copy(),opaque,[face],[]).any())
        hand={'a':[42,42,.8],'b':[80,41,.9],'c':[60,80,.9]}
        self.assertFalse(correct_enclosed_arm(segmentation.copy(),gray,[face],[hand]).any())
        segmentation[60,60:]=15
        self.assertFalse(correct_enclosed_arm(segmentation.copy(),gray,[face],[]).any())

    def test_clip_does_not_connect_along_crop_edge(self):
        q=np.array([[4.,3.],[-3.,3.],[-3.,8.],[4.,8.]])
        pieces=visible_paths(q,[10,10])
        self.assertEqual(len(pieces),2)
        np.testing.assert_array_equal(pieces[0],[[4,3],[0,3]])
        np.testing.assert_array_equal(pieces[1],[[0,8],[4,8]])

    def test_missing_face_cue_enters_and_survives_search(self):
        m=sparse.eye(12,format='csr')
        weights=np.arange(12,0,-1,dtype=float)
        zeros=np.zeros(12)
        groups=[np.array([6,7]),np.array([9,11])]
        result=budget_series(m,weights,zeros.astype(bool),zeros,zeros,zeros,'balanced',12,face_groups=groups)
        for n,ids in result.items():
            self.assertEqual(n,len(set(ids)))
            for group in groups[:n]:
                self.assertTrue(set(group)&set(ids))
