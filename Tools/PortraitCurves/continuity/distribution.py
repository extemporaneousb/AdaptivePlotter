"""Budget-dependent marginal cost for returning to an already described facial region."""
from dataclasses import dataclass

import cv2
import numpy as np
from scipy import sparse
from scipy.ndimage import distance_transform_edt

from portrait import resample
from lighting import compact_mark_edges


# Off is the published continuity selector. Values are half-lives in strokes after ten.
HALF_LIVES = {"off": None, "gradual": 110., "quick": 24., "strong": 16., "deep": 10.}
REPEAT_MULTIPLIER = {"strong": 2.5, "deep": 6.}


def fade_amount(count, setting):
    half_life = HALF_LIVES[setting]
    if half_life is None:
        return 0.
    return 1. - 2. ** (-max(count - 10, 0) / half_life)


@dataclass
class Distribution:
    region_matrix: sparse.csr_matrix
    first_pass_credit: np.ndarray
    regional_cost: np.ndarray
    target_adjustment: np.ndarray
    face_mm: np.ndarray
    nose_mm: np.ndarray
    secondary_cost: np.ndarray = None


def measure(photo, qs, sources, groups, target_count):
    faces = getattr(photo, "face_views", ())
    if faces:
        parts = [measure_face(view, qs, sources, groups, target_count) for view in faces]
        adjustment = np.stack([p.target_adjustment for p in parts])
        return Distribution(sparse.hstack([p.region_matrix for p in parts], format="csr"),
                            np.concatenate([p.first_pass_credit for p in parts]),
                            sum(p.regional_cost for p in parts),
                            adjustment.min(0).clip(max=0) + adjustment.max(0).clip(min=0),
                            sum(p.face_mm for p in parts), sum(p.nose_mm for p in parts),
                            sum(p.secondary_cost for p in parts))
    return measure_face(photo, qs, sources, groups, target_count)


def measure_face(photo, qs, sources, groups, target_count):
    # Bound the ROI to the detected primary face. Foreground hands and rims own their ink.
    face = photo.mask(["faceContour", "leftEyebrow", "rightEyebrow"], .09)
    face &= (photo.seg == 11) & ~photo.blockers
    if hasattr(photo, "skin"):
        face = photo.skin
    nose = face & photo.mask(["nose", "noseCrest"], .018)
    marks = compact_mark_edges(photo.gray, face, photo.face_width)
    mark_count, mark_labels, stats, _ = cv2.connectedComponentsWithStats(marks.astype(np.uint8))
    if mark_count > 1:
        # Match either edge of the band with the same 0.62 mm tolerance used for
        # face objects. Preserve separate nearby marks and their undilated diameters.
        distance, nearest = distance_transform_edt(~marks, sampling=photo.scale[::-1], return_indices=True)
        mark_labels = np.where((distance <= .62) & face, mark_labels[tuple(nearest)], 0)
    # Each observed loop offers one shared coverage target, irrespective of how many
    # paths follow it. Crossing the mark on the way to another feature earns no credit.
    mark_diameters = stats[1:, [cv2.CC_STAT_WIDTH, cv2.CC_STAT_HEIGHT]].mean(axis=1)
    mark_min_mm = .34 * np.pi * mark_diameters * photo.scale.mean()
    labels = np.zeros(photo.seg.shape, np.uint8)
    labels[face] = 1
    for label, names in [(2, ["leftEye", "leftEyebrow"]), (3, ["rightEye", "rightEyebrow"]),
                         (4, ["outerLips"])]:
        labels[face & photo.mask(names, .02)] = label
    labels[nose] = 5
    labels[marks] = 0
    # Preserve a true silhouette even where a side-view nose lies inside its landmark ROI.
    subject = (photo.seg != 0).astype(np.uint8)
    border = cv2.morphologyEx(subject, cv2.MORPH_GRADIENT, np.ones((5, 5), np.uint8))
    labels[border > 0] = 0

    # For each region, the first candidate can spend the first few mm at no net cost.
    # Later curves in the same region consume overlapping credit, including parallel shadows
    # that never hit exactly the same image pixels.
    bin_mm = .4
    rates = np.array([.035, .068, .068, .060, .21])  # utility per ordinary mm
    widths = np.array([.30, .19, .19, .29, .16]) * photo.face_width * photo.scale.mean()
    caps = np.maximum(1, np.rint(widths / bin_mm).astype(int))
    offsets = np.r_[0, caps.cumsum()]
    credits = np.repeat(rates*bin_mm, caps)
    rows, cols = [], []
    costs, face_mm, nose_mm, secondary = [], [], [], []
    for idx, (q, source) in enumerate(zip(qs, sources)):
        pts = resample(q, .22)
        mid = (pts[1:] + pts[:-1]) / (2*photo.scale)
        length = np.linalg.norm(np.diff(q, axis=0), axis=1).sum()
        step = length / len(mid)
        face_mm.append(step * photo.at(face, mid).sum())
        nose_mm.append(step * photo.at(nose, mid).sum())
        ordinary = np.bincount(photo.at(labels, mid), minlength=6)[1:] * step
        optional_trace = source.startswith("trace/") and any(v in source for v in ("lower lid", "teeth band", "lower lip"))
        secondary.append(float(ordinary.sum()) * .024 if optional_trace else 0.)
        if source.startswith("trace/") or source in ("boundary/silhouette", "boundary/frame", "boundary/hand"):
            ordinary.fill(0)
        bins = np.rint(ordinary / bin_mm).astype(int)
        costs.append(float((rates * bin_mm) @ bins))
        mark_lengths = np.bincount(photo.at(mark_labels, mid), minlength=mark_count)[1:] * step
        follows = np.flatnonzero((mark_lengths >= mark_min_mm) & (mark_lengths >= .5 * length))
        rows.extend([idx] * len(follows))
        cols.extend(offsets[-1] + follows)
        for region, count in enumerate(np.minimum(bins, caps)):
            rows.extend([idx] * count)
            cols.extend(range(offsets[region], offsets[region]+count))

    adjustment = np.zeros(target_count)
    start = 0
    for points, _, _, _, name in groups:
        end = start + len(points)
        if name in ("face detail", "face object"):
            ordinary = photo.at(labels, points / photo.scale)
            adjustment[start:end] = np.where(ordinary == 5, -.94, np.where(ordinary > 0, -.64, 0))
        elif name in ("hand edge", "print ink", "hand detail", "print detail"):
            adjustment[start:end] = .24
        start = end
    credits = np.r_[credits, np.full(mark_count - 1, 1.8)]
    matrix = sparse.csr_matrix((np.ones(len(rows)), (rows, cols)), shape=(len(qs), len(credits)))
    return Distribution(matrix, credits, np.asarray(costs), adjustment, np.array(face_mm), np.array(nose_mm), np.array(secondary))
