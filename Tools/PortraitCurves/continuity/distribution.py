"""Budget-dependent marginal cost for returning to an already described facial region."""
from dataclasses import dataclass

import cv2
import numpy as np
from scipy import sparse
from scipy.ndimage import distance_transform_edt

from portrait import resample


# Off is the published continuity selector. Values are half-lives in strokes after ten.
HALF_LIVES = {"off": None, "gradual": 110., "quick": 24.}


def fade_amount(count, setting):
    half_life = HALF_LIVES[setting]
    if half_life is None:
        return 0.
    return 1. - 2. ** (-max(count - 10, 0) / half_life)


def compact_mark_edges(gray, face, face_width):
    """Require a contrasting band with visible inner and outer edges around a small contour."""
    found = np.zeros(gray.shape, np.uint8)
    smooth = cv2.GaussianBlur(np.uint8(np.clip(gray, 0, 1) * 255), (0, 0), .75)
    edges = cv2.Canny(smooth, 18, 50)
    edges[~face] = 0
    contours, _ = cv2.findContours(edges, cv2.RETR_LIST, cv2.CHAIN_APPROX_NONE)
    angle = np.arange(32) * (2 * np.pi / 32)
    unit = np.column_stack([np.cos(angle), np.sin(angle)])
    radii = np.array([.42, .54, .72, .82, .92, 1.02, 1.25, 1.40])
    for contour in contours:
        _, _, w, h = cv2.boundingRect(contour)
        size = max(w, h)
        if not max(5, face_width * .012) <= size <= face_width * .14:
            continue
        area = cv2.contourArea(contour)
        perimeter = cv2.arcLength(contour, True)
        if len(contour) < 5 or min(w, h) < .45 * size or 4 * np.pi * area < .48 * perimeter**2:
            continue
        center, axes, tilt = cv2.fitEllipse(contour)
        rad = np.deg2rad(tilt)
        rotation = np.array([[np.cos(rad), np.sin(rad)], [-np.sin(rad), np.cos(rad)]])
        ellipse = (unit * (np.asarray(axes) / 2)) @ rotation
        xy = np.asarray(center) + radii[:, None, None] * ellipse
        intensity = cv2.remap(gray, xy[:,:,0].astype("float32"), xy[:,:,1].astype("float32"),
                              cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE)
        inside, outside = intensity[:2].mean(0), intensity[-2:].mean(0)
        # Paired radial comparisons tolerate a lighting gradient across the nose.
        # A filled dark nostril lacks the return to a lighter interior.
        band = intensity[2:-2]
        contrast = np.maximum(np.minimum(inside, outside) - band,
                              band - np.maximum(inside, outside))
        # Require consistent light or dark polarity around most of the loop.
        dark = np.mean(np.minimum(inside, outside) - band > .065, axis=1)
        light = np.mean(band - np.maximum(inside, outside) > .065, axis=1)
        support = np.maximum(dark, light)
        i = int(support.argmax())
        if support[i] >= .69 and np.median(contrast[i]) > .09:
            rim = np.rint(center + radii[i+2] * ellipse).astype("int32")
            cv2.polylines(found, [rim], True, 1, max(2, round(size*.20)))
    return found.astype(bool) & face


@dataclass
class Distribution:
    region_matrix: sparse.csr_matrix
    first_pass_credit: np.ndarray
    regional_cost: np.ndarray
    target_adjustment: np.ndarray
    face_mm: np.ndarray
    nose_mm: np.ndarray


def measure(photo, qs, sources, groups, target_count):
    # Bound the ROI to the detected primary face. Foreground hands and rims own their ink.
    face = photo.mask(["faceContour", "leftEyebrow", "rightEyebrow"], .09)
    face &= (photo.seg == 11) & ~photo.blockers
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
    costs, face_mm, nose_mm = [], [], []
    for idx, (q, source) in enumerate(zip(qs, sources)):
        pts = resample(q, .22)
        mid = (pts[1:] + pts[:-1]) / (2*photo.scale)
        length = np.linalg.norm(np.diff(q, axis=0), axis=1).sum()
        step = length / len(mid)
        face_mm.append(step * photo.at(face, mid).sum())
        nose_mm.append(step * photo.at(nose, mid).sum())
        ordinary = np.bincount(photo.at(labels, mid), minlength=6)[1:] * step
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
    return Distribution(matrix, credits, np.asarray(costs), adjustment, np.array(face_mm), np.array(nose_mm))
