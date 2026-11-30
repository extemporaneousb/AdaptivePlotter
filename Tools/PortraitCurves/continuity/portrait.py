"""Local photo evidence in registered top-left crop coordinates. Geometry uses millimetres."""
import json
from copy import copy

from eyewear import photo_frame_arcs
from lighting import correct_enclosed_arm, normalized_skin
from mouth import mouth_curves

import cv2
import numpy as np
from PIL import Image
from scipy.ndimage import gaussian_filter1d, median_filter


def read(path):
    return json.loads(path.read_bytes())


def blur(image, sigma):
    return cv2.GaussianBlur(np.asarray(image, np.float32), (0, 0), sigma)


def resample(path, step):
    length = np.r_[0, np.linalg.norm(np.diff(path, axis=0), axis=1).cumsum()]
    n = max(2, int(np.ceil(length[-1] / step)) + 1)
    at = np.linspace(0, length[-1], n)
    return np.column_stack([np.interp(at, length, z) for z in path.T])


def runs(path, keep, minimum=2):
    edges = np.diff(np.r_[False, keep, False].astype(int))
    return [path[a:b] for a, b in zip(np.where(edges == 1)[0], np.where(edges == -1)[0])
            if b - a >= minimum]


class Portrait:
    def __init__(self, crop, evidence, extent, pupil_case, scene=False, observed_features=False):
        gray = np.asarray(Image.open(crop).convert("L"))
        self.h, self.w = gray.shape
        self.scene = scene
        self.observed_features = observed_features
        self.gray = gray.astype(np.float32) / 255
        self.scale = np.array(extent) / [self.w, self.h]
        self.seg = np.array(Image.open(evidence / "parsing/portrait.png"))
        vision = read(evidence / "vision-features.json")["cases"]["portrait"]
        assert (vision["width"], vision["height"]) == (self.w, self.h) and self.seg.shape == gray.shape
        faces = (pupil_case or vision)["faces"]
        self.face_boxes = [f["bbox"] for f in faces]
        face = max(faces, key=lambda f: f["bbox"][2]) if faces else {}
        self.regions = {k: np.asarray(v) for k, v in face.get("regions", {}).items() if v}
        self.face_width = face.get("bbox", [0, 0, self.w / 3])[2]
        self.cloth = np.isin(self.seg, [4, 5, 6, 7, 17])
        print_file = evidence / "mark-detector/portrait/print.png"
        self.print_mask = np.zeros_like(gray, dtype=bool)
        if print_file.is_file():
            self.print_mask = np.asarray(Image.open(print_file).convert("L").resize((self.w, self.h))) > 100
        self.print_mask &= self.cloth
        if scene:
            self.repaired = correct_enclosed_arm(self.seg, self.gray, faces, vision["hands"])
        self.arms = np.isin(self.seg, [14, 15])
        self.rims = self.seg == 3
        # The parser also labels some pupils and translucent lens interiors.
        # Only photographed rim paths should block facial marks.
        self.blockers = cv2.erode(self.arms.astype("uint8"), np.ones((3, 3), "uint8")) > 0
        if not (scene and self.observed_features):
            self.blockers |= self.rims
        self.frame_arcs = []
        self.hand = self.arms.astype("uint8")
        for hand in vision["hands"]:
            for digit in ("index", "middle", "ring", "little", "thumb"):
                joints = ("CMC", "MP", "IP", "Tip") if digit == "thumb" else ("MCP", "PIP", "DIP", "Tip")
                for a, b in zip(joints, joints[1:]):
                    v, w = hand.get(digit + a), hand.get(digit + b)
                    if v and w and min(v[2], w[2]) >= .4:
                        thickness = max(2, round(.033 * self.face_width))
                        cv2.line(self.hand, tuple(np.rint(v[:2]).astype(int)), tuple(np.rint(w[:2]).astype(int)), 1, thickness)
        self.blockers |= self.hand.astype(bool) & (self.seg == 11)
        if scene:
            self.prepare_scene(faces)
            return
        features = self.mask(["leftEye", "rightEye", "outerLips", "nose", "leftEyebrow", "rightEyebrow"], .028)
        self.mouth = self.mask(["innerLips"], 0)
        self.features = features
        base = self.gray
        local = blur(base, max(3, self.face_width * .055))
        face_alpha = .84 * blur(self.seg == 11, 3)
        tone = (1 - face_alpha) * base + face_alpha * np.clip(.67 + 1.35 * (base - local), .05, .95)
        cloth_alpha = .90 * blur(self.cloth & ~self.print_mask, 2)
        tone = (1 - cloth_alpha) * tone + cloth_alpha * .71
        alpha = blur(features, 2)
        self.tone = (1 - alpha) * tone + alpha * np.clip(.64 + 2.1 * (base - local) + .32 * (base - .45), 0, 1)
        smooth = blur(base, max(.8, .006 * self.face_width))
        self.gradient = np.stack([cv2.Sobel(smooth, cv2.CV_32F, dx, dy)
                                  for dx, dy in [(1, 0), (0, 1)]], axis=-1)
        self.relief = local - smooth
        self.observed = self.observed_arcs()
        self.fit_visible_features()

    def fit_visible_features(self):
        self.crossing_field = np.zeros((self.h,self.w,2),np.float32)
        for name,q in self.observed:
            if name not in ("face object", "eyewear"):
                continue
            sample = resample(q,1.)
            if len(sample)<12:
                continue
            tangent=np.gradient(sample,axis=0)
            tangent/=np.maximum(1.e-7,np.linalg.norm(tangent,axis=1,keepdims=True))
            for pos,vec in zip(sample[4:-4:2],tangent[4:-4:2]):
                cv2.circle(self.crossing_field,tuple(np.rint(pos).astype(int)),2,tuple(vec),-1)
        self.curves = self.feature_curves()

    def prepare_scene(self, records):
        original = self.gray
        self.tone = original.copy()
        self.editable = np.zeros(original.shape, bool)
        self.protected = np.zeros(original.shape, bool)
        self.face_views = []
        frame_ink_union = np.zeros(original.shape, bool)
        self.features = np.zeros(original.shape, bool)
        self.mouth = np.zeros(original.shape, bool)
        used = np.zeros(original.shape, bool)
        for rec in sorted(records, key=lambda f: f["bbox"][0]):
            view = copy(self)
            view.regions = {k: np.asarray(v) for k,v in rec.get("regions", {}).items() if v}
            view.face_width = rec["bbox"][2]
            view.bbox = rec["bbox"]
            if self.observed_features:
                view.frame_arcs, frame_ink = photo_frame_arcs(original, self.rims, self.hand.astype(bool), view.regions)
                view.blockers = self.blockers | frame_ink
                frame_ink_union |= frame_ink
            view.mouth = view.mask(["innerLips"], 0)
            face = view.mask(["faceContour", "leftEyebrow", "rightEyebrow"], .075)
            x,y,w,h = view.bbox
            forehead = np.zeros(original.shape, np.uint8)
            cv2.ellipse(forehead, (round(x+.5*w),round(y+.37*h)), (max(1,round(.46*w)),max(1,round(.56*h))),
                        0,0,360,1,-1)
            face |= forehead.astype(bool) & (self.seg == 11)
            interior = view.mask(["faceContour", "leftEyebrow", "rightEyebrow"], 0)
            # A small secondary face is sometimes classified as background by the clothes parser.
            self.seg[interior & (self.seg == 0) & ~self.blockers] = 11
            view.skin = face & (self.seg == 11) & ~view.blockers & ~used
            used |= view.skin
            view.features = view.mask(["leftEye","rightEye","outerLips","leftEyebrow","rightEyebrow"], .014)
            plate, editable, protected = normalized_skin(original, view.skin, view.features, view.face_width)
            self.tone[editable] = plate[editable]
            self.editable |= editable
            self.protected |= protected
            self.features |= view.features
            self.mouth |= view.mouth
            self.face_views.append(view)
        self.blockers |= frame_ink_union
        self.tone[frame_ink_union] = original[frame_ink_union]
        self.editable &= ~frame_ink_union
        self.protected |= frame_ink_union
        self.set_gradients(self.tone)
        self.observed, self.curves = [], []
        observed_keys = set()
        # Every face has independent landmark fits and occlusion tests. Shared print and hand
        # cues can be seen by two passes, so count each photographed path only once.
        for i, view in enumerate(self.face_views):
            view.tone = self.tone
            view.set_gradients(self.tone)
            view.observed = view.observed_arcs()
            view.fit_visible_features()
            for name, path in view.observed:
                key = (name, path.tobytes())
                if key not in observed_keys:
                    self.observed.append((name,path))
                    observed_keys.add(key)
            self.curves.extend((f"{i+1}/{name}", path) for name,path in view.curves)
        if not self.face_views:
            self.observed = self.observed_arcs()
        self.crossing_field = np.zeros((*original.shape, 2), np.float32)
        for view in self.face_views:
            present = np.any(view.crossing_field != 0, axis=2)
            self.crossing_field[present] = view.crossing_field[present]

    def set_gradients(self, plate):
        smooth = blur(plate, max(.8, .006 * self.face_width))
        self.gradient = np.stack([cv2.Sobel(smooth, cv2.CV_32F, dx, dy)
                                  for dx,dy in [(1,0),(0,1)]], axis=-1)
        self.relief = blur(plate, max(3, self.face_width*.055)) - smooth

    def at(self, field, pts):
        x, y = np.rint(pts).astype(int).T
        return field[y.clip(0, self.h-1), x.clip(0, self.w-1)]

    def mask(self, names, pad):
        image = np.zeros((self.h, self.w), "uint8")
        for name in names:
            pts = self.regions.get(name)
            if pts is not None:
                cv2.fillConvexPoly(image, cv2.convexHull(np.rint(pts).astype("int32")), 1)
        r = round(self.face_width * pad)
        if r:
            image = cv2.dilate(image, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2*r+1, 2*r+1)))
        return image.astype(bool)

    def halves(self, contour):
        eye_axis = self.regions["rightEye"].mean(0) - self.regions["leftEye"].mean(0)
        eye_axis /= max(1e-7, np.linalg.norm(eye_axis))
        x = contour @ eye_axis
        loop = np.roll(contour, -x.argmin(), axis=0)
        end = (loop @ eye_axis).argmax()
        arcs = [loop[:end+1], np.vstack([loop[end:], loop[:1]])[::-1]]
        downward = np.array([-eye_axis[1], eye_axis[0]])
        return sorted(arcs, key=lambda q: q.mean(0) @ downward * (1 if downward[1] >= 0 else -1))

    def crosses_observed_edge(self, path):
        tangents=np.gradient(path,axis=0)
        tangents/=np.maximum(1e-7,np.linalg.norm(tangents,axis=1,keepdims=True))
        observed=self.at(self.crossing_field,path)
        return (np.linalg.norm(observed,axis=1)>.7) & (np.abs((observed*tangents).sum(1))<.42)

    def observed_arcs(self):
        """Follow photographed edges near the face and print without imposing an object shape."""
        size=max(1.,self.face_width*.005)
        canny=cv2.Canny(np.uint8(blur(self.tone if self.scene else self.gray,size)*255),14,42)
        contours,_=cv2.findContours(canny,cv2.RETR_LIST,cv2.CHAIN_APPROX_NONE)
        face=self.mask(["faceContour","leftEyebrow","rightEyebrow"],.10)
        inside_features=self.mask(["leftEye","rightEye","outerLips"],.016)
        primary=face | self.print_mask | (self.hand>0)
        paths=[("eyewear", arc) for arc in self.frame_arcs]
        for c in contours:
            if len(c)<16:
                continue
            # Canny chains may run back over their own pixels. Split at reversals.
            q=c[:,0].astype(float)
            v=q-np.roll(q,3,axis=0)
            v/=np.maximum(1e-7,np.linalg.norm(v,axis=1,keepdims=True))
            turn=(v*np.roll(v,-3,axis=0)).sum(1)
            keep=(turn>-.2) & self.at(primary,q)
            if keep.all():
                q=np.vstack([q,q[:1]])
                keep=np.ones(len(q),bool)
            else:
                start=np.flatnonzero(~keep)[0]
                q,keep=np.roll(q,-start,axis=0),np.roll(keep,-start)
            for arc in runs(q,keep,12):
                length=np.linalg.norm(np.diff(arc,axis=0),axis=1).sum()
                if length<self.face_width*.055:
                    continue
                arc=gaussian_filter1d(arc,1.35,axis=0,mode="nearest")
                if self.at(self.print_mask,arc).mean()>.6:
                    name="print ink"
                elif self.at(self.hand,arc).mean()>.55:
                    name="hand edge"
                elif self.at(face,arc).mean()>.78 and length>.17*self.face_width and self.at(inside_features,arc).mean()<.12:
                    name="face object"
                else:
                    continue
                paths.append((name,arc[::2]))
        return paths

    def trace(self, seed, dark):
        """Fit a continuous curve in a narrow normal strip; lighting gaps can be crossed."""
        p = resample(seed, 1.5)
        normal = np.gradient(p, axis=0)[:, ::-1] * [-1, 1]
        normal /= np.maximum(1e-6, np.linalg.norm(normal, axis=1, keepdims=True))
        r = max(2, min(8, round(.024 * self.face_width)))
        off = np.arange(-r, r+1)
        grid = p[:, None, :] + normal[:, None, :] * off[None, :, None]
        flat = grid.reshape(-1, 2)
        grad = self.at(self.gradient, flat).reshape(grid.shape)
        strength = np.abs((grad * normal[:, None, :]).sum(-1))
        if dark:
            strength += 2 * np.maximum(0, self.at(self.relief, flat).reshape(strength.shape))
        score = strength - .035 * np.abs(off)
        delta = abs(off[:, None] - off[None, :])
        transition = .10 * delta + .09 * np.maximum(0, delta - 1)
        previous = score[0]
        history = []
        for row in score[1:]:
            scores = previous[:, None] - transition
            history.append(scores.argmax(0))
            previous = scores.max(0) + row
        i = previous.argmax()
        sequence = [i]
        for parents in history[::-1]:
            i = parents[i]
            sequence.append(i)
        indices = sequence[::-1]
        if np.quantile(strength[np.arange(len(p)), indices], .60) < .054:
            return []
        line = p + normal * gaussian_filter1d(off[indices].astype(float), 1.3)[:, None]
        valid = ~self.at(self.blockers, line) & ~self.crosses_observed_edge(line)
        # Hair interrupts a facial contour at its visible overlap.
        valid &= self.at(self.seg, line) != 2
        return runs(line, valid, 3)

    def feature_curves(self):
        paths = []
        def fit(name, seed, dark=True):
            if len(seed) >= 2:
                for q in self.trace(seed,dark):
                    if name in ("mouth seam","teeth band","lower lip") and len(q)>4:
                        q=gaussian_filter1d(q,max(1.,self.face_width*.009),axis=0,mode="nearest")
                    paths.append((name,q))
        r = self.regions
        if not all(k in r for k in ("leftEye", "rightEye")):
            return paths
        for side in ("left", "right"):
            eye = r[side+"Eye"]
            upper, lower = self.halves(eye)
            fit(side+" lid", upper)
            fit(side+" lower lid", lower)
            brow = r.get(side+"Eyebrow")
            if brow is not None:
                fit(side+" brow", self.halves(brow)[0])
            mask = self.mask([side+"Eye"], 0) & ~self.blockers
            if mask.sum() < 12:
                continue
            center = r.get(side+"Pupil", [eye.mean(0)])[0]
            radius = max(2, np.ptp(eye, axis=0).max() * .26)
            mask &= (np.indices(mask.shape)[1]-center[0])**2 + (np.indices(mask.shape)[0]-center[1])**2 < radius**2
            if mask.sum() < 10 or np.ptp(self.gray[mask]) < .10:
                continue
            threshold = np.quantile(self.gray[mask], .48)
            contours, _ = cv2.findContours((mask & (self.gray <= threshold)).astype("uint8"), cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_NONE)
            if contours:
                c = max(contours, key=cv2.contourArea)
                if cv2.contourArea(c) >= 4:
                    q = gaussian_filter1d(c[:, 0].astype(float), 1, axis=0, mode="wrap")
                    paths.append((side+" iris", np.vstack([q, q[:1]])))
        if self.observed_features:
            paths.extend(mouth_curves(self))
        elif "outerLips" in r and "innerLips" in r:
            outer = self.halves(r["outerLips"])
            # The inner contour is a closed loop with short returns at each end.
            # A transverse return is not a tooth boundary. Fit the observed upper
            # and lower envelopes along the actual mouth chord, omitting those returns.
            start, end = outer[0][0], outer[0][-1]
            axis=end-start
            width=np.linalg.norm(axis)
            if width>4:
                axis=axis/width
                normal=axis[::-1]*[-1,1]
                if normal[1]<0:
                    normal=-normal
                inner=r["innerLips"]
                along=(inner-start)@axis/width
                height=(inner-start)@normal
                order=np.argsort(height)
                split=len(order)//2
                def envelope(indices):
                    t=np.r_[0.,along[indices],1.]
                    z=np.r_[0.,height[indices],0.]
                    # Smooth one span through the observed lip. Anchor the two
                    # corners, allowing curvature and asymmetry between them.
                    basis=np.column_stack([t*(1-t),t*(1-t)*(2*t-1)])
                    coef=np.linalg.lstsq(basis,z,rcond=None)[0]
                    u=np.linspace(0,1,max(8,round(width/3)))
                    offset=u*(1-u)*(coef[0]+coef[1]*(2*u-1))
                    return start+u[:,None]*(end-start)+offset[:,None]*normal
                fit("mouth seam",envelope(order[:split]))
                fit("lower lip",outer[1],False)
                inside=self.gray[self.mouth & ~self.blockers]
                if len(inside)>=10 and np.quantile(inside,.8)-np.quantile(inside,.2)>.12:
                    fit("teeth band",envelope(order[split:]),False)
        if "faceContour" in r:
            fit("jaw", r["faceContour"][2:-2], False)
        if "nose" in r:
            n = r["nose"]
            if len(n) >= 7:
                fit("nose base", n[2:7])
        return paths

    def boundaries(self):
        groups = [("silhouette", self.seg > 0), ("hair", self.seg == 2),
                  ("skin", self.seg == 11), ("garment", self.cloth),
                  ("hand", self.arms)]
        if not (self.scene and self.observed_features):
            groups.append(("frame", self.rims))
        for name, mask in groups:
            smooth = blur(mask, .7 if name == "frame" else 1.7) > .48
            contours, _ = cv2.findContours(smooth.astype("uint8"), cv2.RETR_LIST, cv2.CHAIN_APPROX_NONE)
            for c in contours:
                if len(c) < 12 or cv2.contourArea(c) < (5 if name == "frame" else 42):
                    continue
                q = c[:, 0]
                valid = ((q > 2) & (q < [self.w-3, self.h-3])).all(1)
                if not valid.all():
                    pivot = np.flatnonzero(~valid)[0]
                    q, valid = np.roll(q,-pivot,axis=0), np.roll(valid,-pivot)
                else:
                    q, valid = np.vstack([q,q[:1]]), np.r_[valid,True]
                for arc in runs(q, valid, 10):
                    q=gaussian_filter1d(arc.astype(float),1.4,axis=0,mode="nearest")
                    tangent=np.gradient(q,axis=0)
                    normal=tangent[:,::-1]*[-1,1]
                    normal/=np.maximum(1e-7,np.linalg.norm(normal,axis=1,keepdims=True))
                    # A hair-to-paper edge and a hair-to-cheek edge meet at a junction.
                    # They may address different forms, even on one parser contour.
                    left=self.at(self.seg,q+normal*3)
                    right=self.at(self.seg,q-normal*3)
                    pair=np.minimum(left,right).astype(int)*18+np.maximum(left,right)
                    pair=median_filter(pair,size=9,mode="nearest")
                    changes=np.flatnonzero(np.diff(pair))+1
                    parts=np.split(np.arange(len(q)),changes)
                    if name=="silhouette" and len(parts)<=4:
                        parts=[np.arange(len(q))]
                    for indices in parts:
                        if len(indices)<12:
                            continue
                        strength=np.abs((self.at(self.gradient,q[indices])*normal[indices]).sum(1))
                        if np.mean(strength>.085)<.21:
                            continue
                        yield name,q[indices][::2]
