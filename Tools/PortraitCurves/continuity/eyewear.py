"""Trace visible eyewear ridges from the original registered luminance."""
import cv2
import numpy as np


def sample(image, points):
    x, y = np.rint(points).astype(int).reshape(-1, 2).T
    return image[y.clip(0, image.shape[0]-1), x.clip(0, image.shape[1]-1)].reshape(points.shape[:-1])


def lens_aperture(shape, eyes, span):
    mask = np.zeros(shape, np.uint8)
    for eye in eyes:
        cv2.fillConvexPoly(mask, cv2.convexHull(np.rint(eye).astype(np.int32)), 1)
    radius = max(1, round(.025*span))
    kernel = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (2*radius+1,)*2)
    return cv2.dilate(mask, kernel).astype(bool)


def parser_near_eyes(rims, centers, span, visible):
    """A parser hit inside an eyelid alone is common on faces without glasses."""
    y, x = np.where(rims & visible)
    if not len(x):
        return False
    pts = np.column_stack((x, y))
    offset = pts[:, None, :] - centers
    near = (np.linalg.norm(offset, axis=2).min(1) < .66*span)
    return near.sum() >= max(8, .008*span**2)


def radial_track(score, radii, span):
    """Choose a continuous measured ridge, allowing movement through gaps."""
    delta = abs(radii[:, None] - radii[None, :])/span
    transition = .62*delta + 4.5*np.maximum(0, delta-.025)
    parents = []
    n = len(score)
    total = np.zeros(len(radii))
    for row in np.tile(score, (2, 1)):
        moves = total[:, None] - transition
        parents.append(moves.argmax(axis=0))
        total = row + moves.max(axis=0)
    p = int(total.argmax())
    path = np.empty(2*n, dtype=int)
    for k in range(2*n-1, -1, -1):
        path[k] = p
        p = parents[k][p]
    return np.roll(path[n//2:n+n//2], n//2)


def ridge_runs(points, supported):
    if supported.all():
        return [np.vstack([points, points[:1]])]
    pivot = int(np.flatnonzero(~supported)[0])
    points = np.roll(points, -pivot, axis=0)
    supported = np.roll(supported, -pivot)
    changes = np.diff(np.r_[False, supported, False].astype(int))
    return [points[a:b] for a,b in zip(np.flatnonzero(changes==1), np.flatnonzero(changes==-1))]


def visible_pieces(arc, occluders):
    distances = np.r_[0, np.linalg.norm(np.diff(arc, axis=0), axis=1).cumsum()]
    uniform = np.linspace(0, distances[-1], int(np.ceil(distances[-1])) + 1)
    dense = np.column_stack([np.interp(uniform, distances, col) for col in arc.T])
    blocked = sample(occluders, dense)
    if not blocked.any():
        return [arc]
    changes = np.diff(np.r_[False, ~blocked, False].astype(int))
    starts = np.flatnonzero(changes == 1)
    stops = np.flatnonzero(changes == -1)
    return [dense[a:b:2] for a, b in zip(starts, stops) if b-a >= 6]


def photo_frame_arcs(gray, rims, occluders, regions):
    """Return open or closed photo-supported paths and the mask occupied by them."""
    blank = np.zeros(gray.shape, bool)
    if not all(name in regions for name in ("leftEye", "rightEye")):
        return [], blank
    eyes = [np.asarray(regions[name]) for name in ("leftEye", "rightEye")]
    if min(map(len, eyes)) < 3:
        return [], blank
    centers = np.stack([eye.mean(0) for eye in eyes])
    span = float(np.linalg.norm(centers[1]-centers[0]))
    if span < 16:
        return [], blank
    visible = ~occluders & ~lens_aperture(gray.shape, eyes, span)
    if not parser_near_eyes(rims, centers, span, visible):
        return [], blank
    eye_axis = (centers[1] - centers[0]) / span
    down = np.array([-eye_axis[1], eye_axis[0]])
    if down[1] < 0:
        down = -down
    radius = max(1, round(.008*span))
    smooth = cv2.GaussianBlur(gray, (0,0), radius)
    radial = np.linspace(.10*span, .77*span, max(28, min(192, round(.9*span))))
    angles = np.linspace(-np.pi, np.pi, 96, endpoint=False)
    unit = np.column_stack((np.cos(angles), np.sin(angles)))
    rim_score = []
    lower_support = 0
    results = []
    for i, center in enumerate(centers):
        other = centers[1-i]
        toward = (other-center)/span
        points = center + unit[:, None, :]*radial[:, None]
        near_side = ((points-center)@toward) < .54*span
        valid = sample(visible, points) & near_side
        inside = ((points >= 1) & (points < np.array(gray.shape[::-1])-1)).all(2)
        value = sample(smooth, points)
        strength = np.zeros(value.shape)
        for step in (.018, .036, .061, .085):
            gap = max(1.8, step*span)
            normal = unit[:,None,:]*gap
            dark = np.minimum(sample(smooth, points-normal), sample(smooth, points+normal))-value
            strength = np.maximum(strength, dark)
        strength[~(valid & inside)] = 0
        # Support needs a real narrow dark band on both sides. Saturate shadows
        # so a black patch cannot buy continuity through unsupported angles.
        track = radial_track(np.minimum(strength, .18), radial, span)
        ids = np.arange(len(angles))
        traced = points[ids, track]
        supported = strength[ids, track] > .027
        arcs = [arc for arc in ridge_runs(traced, supported) if len(arc) >= 11]
        rim_score.append(sum(len(arc) for arc in arcs))
        for arc in arcs:
            for piece in visible_pieces(arc, occluders):
                if np.linalg.norm(np.diff(piece, axis=0), axis=1).sum() > .15*span:
                    results.append(piece)
                    lower_support += np.count_nonzero((piece-center) @ down > .09*span)
    # Eyebrows can supply dark arcs and a spurious parser hit. Demand independent
    # evidence below the eye axis before granting the stronger eyewear weight.
    if max(rim_score, default=0) < 21 or lower_support < 4:
        return [], blank
    drawn = blank.astype(np.uint8)
    for arc in results:
        cv2.polylines(drawn, [np.rint(arc).astype(np.int32)], False, 1, max(2, round(.025*span)))
    return results, drawn.astype(bool) & ~occluders
