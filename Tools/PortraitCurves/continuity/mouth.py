"""Trace the inner mouth opening from registered landmarks and photographed edges."""
import cv2
import numpy as np
from scipy.interpolate import PchipInterpolator
from scipy.ndimage import gaussian_filter1d, median_filter


def envelopes(photo):
    upper, _ = photo.halves(photo.regions["outerLips"])
    start, finish = upper[[0, -1]]
    chord = finish - start
    width = np.linalg.norm(chord)
    if width < 5:
        return None
    axis = chord / width
    normal = axis[::-1] * [-1, 1]
    if normal[1] < 0:
        normal = -normal
    position = np.linspace(0, 1, max(9, int(np.ceil(width / 1.5)) + 1))
    profiles, limits = [], []

    for arc in photo.halves(photo.regions["innerLips"]):
        local = arc - start
        x = np.clip(local @ axis / width, 0, 1)
        y = local @ normal
        valid = (x > 0) & (x < 1)
        order, distinct = np.unique(x[valid], return_index=True)
        if len(order) < 2:
            return None
        heights = y[valid][distinct]
        profile = PchipInterpolator(np.r_[0, order, 1], np.r_[0, heights, 0])
        profiles.append(profile(position))
        limits.append((order[0], order[-1]))

    top, bottom = np.sort(profiles, axis=0)
    measured = (position >= max(v[0] for v in limits)) & (position <= min(v[1] for v in limits))
    return start + position[:, None] * chord, normal, top, bottom, measured, width


def sample(gray, points):
    grid = points[:, None, :] if points.ndim == 2 else points
    values = cv2.remap(gray, grid.astype("float32"), None, cv2.INTER_LINEAR,
                      borderMode=cv2.BORDER_REPLICATE)
    return values.reshape(points.shape[:-1])


def visible(photo, path):
    return (~photo.at(photo.blockers, path) & (photo.at(photo.seg, path) != 2)
            & ~photo.crosses_observed_edge(path))


def segments(path, keep, minimum):
    """Keep sufficiently long visible pieces, retaining actual occlusion gaps."""
    edges = np.flatnonzero(np.diff(np.r_[False, keep, False]))
    return [path[a:b] for a, b in edges.reshape(-1, 2) if b - a >= minimum]


def lower_edge(photo, base, normal, top, bottom, measured, width):
    # Treat sub-pen-width landmark separations as one seam. A lip outline cannot
    # establish whether the interior is open. Look for a distinct edge there.
    aperture = bottom - top
    mm_per_pixel = np.linalg.norm(normal * photo.scale)
    opening = (aperture * mm_per_pixel >= .55) & (aperture >= .035 * width)
    if (opening & measured).sum() < .18 * len(base):
        return None, []

    inner = base + bottom[:, None] * normal
    smoothed_gray = cv2.GaussianBlur(photo.gray, (0, 0), .65)
    probe = max(1.3, min(3., .016 * width))
    radius = max(1, int(round(.031 * width)))
    offsets = np.arange(-radius, radius + 1)
    points = inner[:, None, :] + offsets[None, :, None] * normal
    contrast = (sample(smoothed_gray, points + probe * normal)
                - sample(smoothed_gray, points - probe * normal))
    # A close upper and lower fit may snap to the same bright ridge. Only score
    # vertices that remain physically separate from the upper interior edge.
    separated = ((aperture[:, None] + offsets[None, :]) * mm_per_pixel >= .48)

    interior = base + (top + .55 * aperture)[:, None] * normal
    above = base + (top - probe)[:, None] * normal
    light_inside = sample(smoothed_gray, interior) - sample(smoothed_gray, above)
    observed = opening & measured & visible(photo, interior)
    teeth = (observed.sum() >= .18 * len(base)
             and np.median(light_inside[observed]) > .025
             and np.median(aperture[observed] * mm_per_pixel) > .8)
    gradient = -contrast if teeth else contrast
    evidence = np.where(separated, gradient - .006 * np.abs(offsets), -1.)
    choices = np.argmax(evidence, axis=1)
    displacement = gaussian_filter1d(median_filter(offsets[choices], 3).astype(float), 1.)
    path = inner + displacement[:, None] * normal
    final_contrast = (sample(smoothed_gray, path + probe * normal)
                      - sample(smoothed_gray, path - probe * normal))
    if teeth:
        final_contrast = -final_contrast
    keep = (opening & (final_contrast > .033) & visible(photo, path)
            & ((aperture + displacement) * mm_per_pixel >= .48))
    return ("teeth band" if teeth else "lower lip"), segments(path, keep, max(3, round(.10 * len(base))))


def corner_fit(position, height, mask):
    """Fit an asymmetric arch anchored at both detected mouth corners."""
    span = position * (1 - position)
    basis = np.column_stack([span, span * (2 * position - 1)])
    if mask.sum() < 3:
        return height
    coefficients = np.linalg.lstsq(basis[mask], height[mask], rcond=None)[0]
    return basis @ coefficients


def broad_aperture(photo, base, normal, top, bottom, measured, width):
    """Trace a supported full lower aperture, including where teeth cease to be visible."""
    mm_per_pixel = np.linalg.norm(normal * photo.scale)
    separation = bottom[measured] - top[measured]
    if (len(separation) < 3 or np.median(separation) < max(1.15 / mm_per_pixel, .085 * width)):
        return []

    position = np.linspace(0, 1, len(base))
    upper = corner_fit(position, top, measured)
    lower = corner_fit(position, bottom, measured)
    # In a broad opening the inner landmarks may surround the visible teeth.
    # Search farther toward the lower lip for the dark-to-light cavity edge.
    offsets = np.arange(-max(1, round(.025 * width)), max(2, round(.075 * width)) + 1)
    probes = base[:, None, :] + (lower[:, None] + offsets[None, :])[..., None] * normal
    gray = cv2.GaussianBlur(photo.gray, (0, 0), .8)
    radius = max(1.4, min(3., .018 * width))
    contrast = sample(gray, probes + radius * normal) - sample(gray, probes - radius * normal)
    index = np.argmax(contrast - .004 * np.abs(offsets), axis=1)
    edge = contrast[np.arange(len(base)), index] > .037
    reference = base + lower[:, None] * normal
    edge &= visible(photo, reference)
    central = (position >= .12) & (position <= .88)
    if not all((edge & half).sum() >= .45 * half.sum() for half in
               (central & (position <= .5), central & (position > .5))):
        return []

    # The photographic evidence can sharpen one side without importing a tooth
    # separator or specular highlight as a sharp excursion in the aperture.
    correction = corner_fit(position, offsets[index], edge & central)
    correction = np.clip(correction, -.015 * width, .045 * width)
    boundary = lower + correction
    line = base + boundary[:, None] * normal
    keep = visible(photo, line) & ((boundary - upper) * mm_per_pixel > .25)
    return segments(line, keep, max(3, round(.11 * len(base))))


def mouth_curves(photo):
    regions = photo.regions
    if any(len(regions.get(name, ())) < 4 for name in ("outerLips", "innerLips")):
        return []
    geometry = envelopes(photo)
    if geometry is None:
        return []
    base, normal, top, bottom, measured, width = geometry
    lower_name, lower = lower_edge(photo, base, normal, top, bottom, measured, width)
    opening = broad_aperture(photo, base, normal, top, bottom, measured, width)
    # A single closed seam is centered between the two essentially coincident
    # inner traces. For open mouths the upper cavity edge is the useful cue.
    interior = top if lower or opening else .5 * (top + bottom)
    # The short returns on an ordered inner loop can be almost transverse.
    # Fit the seam using its central span, leaving it free to curve asymmetrically.
    seam = corner_fit(np.linspace(0, 1, len(base)), interior, measured)
    paths = []
    for piece in photo.trace(base + seam[:, None] * normal, dark=True):
        if len(piece) > 4:
            piece = gaussian_filter1d(piece, max(1., photo.face_width * .009), axis=0, mode="nearest")
        paths.extend(("mouth seam", path) for path in segments(piece, visible(photo, piece), 3))
    if opening:
        # The broad lower edge carries the aperture shape. Avoid a duplicate
        # coincident cavity trace, and keep only teeth distinct at actual pen width.
        if lower_name == "teeth band":
            opening_points = np.vstack(opening)
            lower = [path for path in lower if
                     np.median(np.linalg.norm((path[:, None] - opening_points) * photo.scale, axis=-1).min(axis=1)) > .4]
            paths.extend((lower_name, path) for path in lower)
        return paths + [("lower lip", path) for path in opening]
    return paths + [(lower_name, path) for path in lower]
