"""Native-path edits and independent photo-guided curve proposals."""

from dataclasses import dataclass, field

import cv2
import numpy as np
from scipy.ndimage import gaussian_filter1d
from scipy.spatial import cKDTree

from features import sample_field, unit

SAMPLE_STEP = 0.42
MIN_LENGTH = 1.2
MAX_JOIN_GAP = 1.6
MAX_SHIFT = 1.6


@dataclass
class Proposal:
    identifier: str
    operator: str
    points: np.ndarray
    parents: tuple = ()
    join_gap: float = 0.0
    deformation: float = 0.0
    details: dict = field(default_factory=dict)


def path_samples(points, step=SAMPLE_STEP):
    arc = np.r_[0, np.cumsum(np.linalg.norm(np.diff(points, axis=0), axis=1))]
    distance = np.linspace(0, arc[-1], max(4, int(np.ceil(arc[-1] / step)) + 1))
    samples = np.column_stack([np.interp(distance, arc, axis) for axis in points.T])
    return samples, float(arc[-1])


def propose_joins(base):
    """One well-aligned nearby continuation per endpoint, using the original ink."""
    endpoints = []
    tangents = []
    for stroke in base:
        samples, _ = path_samples(stroke.points)
        for direction in (samples, samples[::-1]):
            endpoints.append(direction[0])
            tangents.append(unit(direction[0] - direction[3]))
    tree = cKDTree(endpoints)
    seen = set()
    for i, start in enumerate(endpoints):
        choices = []
        for j in tree.query_ball_point(start, MAX_JOIN_GAP):
            first, second = base[i // 2], base[j // 2]
            if first is second or first.parents[0][0] != second.parents[0][0]:
                continue
            delta = endpoints[j] - start
            gap = np.linalg.norm(delta)
            if gap < 0.03:
                continue
            alignment = min(np.dot(tangents[i], delta / gap), np.dot(tangents[j], -delta / gap))
            if alignment > 0.72:
                choices.append((gap + 0.8 * (1 - alignment), j, gap))
        if not choices:
            continue
        _, j, gap = min(choices)
        key = tuple(sorted((i, j)))
        if key in seen:
            continue
        seen.add(key)
        first, second = base[i // 2], base[j // 2]
        points = np.vstack((first.points if i % 2 else first.points[::-1],
                            second.points[::-1] if j % 2 else second.points))
        yield Proposal(f"join:{first.identifier}:{i % 2}+{second.identifier}:{j % 2}",
                       "join", points, first.parents + second.parents, float(gap),
                       details={"sourceEndpoints": [i % 2, j % 2]})


def local_direction(points):
    tangents = unit(np.gradient(gaussian_filter1d(points, 1, axis=0, mode="nearest"), axis=0))
    return np.column_stack((-tangents[:, 1], tangents[:, 0]))


def propose_displacement(source, samples, normal, photo):
    """Find a supported smooth normal-offset profile for the entire source arc."""
    offsets = np.linspace(-MAX_SHIFT, MAX_SHIFT, 9)
    positions = samples[:, None, :] + normal[:, None, :] * offsets[None, :, None]
    support = photo.guidance(positions, normal[:, None, :])
    within = np.all((positions >= 0) & (positions <= photo.extent), axis=-1)
    values = np.where(within, support - 0.09 * (offsets / MAX_SHIFT)**2, -np.inf)

    states = np.arange(len(offsets))
    predecessors = np.clip(states[:, None] + [-1, 0, 1], states[0], states[-1])
    penalties = 0.13 * (predecessors != states[:, None])
    history = np.empty(values.shape, dtype=np.intp)
    best = values[0]
    for i, local in enumerate(values[1:], 1):
        options = best[predecessors] - penalties
        previous = options.argmax(axis=1)
        history[i] = predecessors[states, previous]
        best = local + options[states, previous]
    state = int(best.argmax())
    profile = np.empty(len(values))
    for i in range(len(profile) - 1, -1, -1):
        profile[i] = offsets[state]
        if i:
            state = history[i, state]
    profile = gaussian_filter1d(profile, 1.5, mode="nearest")
    moved = samples + normal * profile[:, None]
    if np.any(moved < 0) or np.any(moved > photo.extent):
        return None
    guide_gain = photo.guidance(moved, normal) - support[:, len(states) // 2]
    magnitude = np.abs(profile)
    if magnitude.max() < 0.55 or magnitude.mean() < 0.16 or guide_gain.mean() < 0.035:
        return None
    # Store the exact emitted displacement envelope and the guidance change.
    return Proposal(f"move:{source.identifier}", "move", moved, source.parents,
                    deformation=float(magnitude.mean() / MAX_SHIFT),
                    details={"meanDisplacementField": float(magnitude.mean()),
                             "maxDisplacementField": float(magnitude.max()),
                             "meanGuidanceGain": float(guide_gain.mean())})


def strongest_subarc(support, length, span_fractions):
    """Search contiguous windows on a uniform arc-length parameterization."""
    count = len(support)
    prefix = np.r_[0, np.cumsum(support)]
    options = []
    for fraction in span_fractions:
        width = max(4, round(fraction * (count - 1)) + 1)
        if width >= count or (width - 1) / (count - 1) * length < 2.0:
            continue
        scores = (prefix[width:] - prefix[:-width]) / width
        start = int(scores.argmax())
        # Small preference for keeping more of the parent stroke.
        options.append((scores[start] + 0.14 * fraction, start, start + width))
    return max(options, default=(0, 0, count))[1:]


def propose_trim(source, samples, length, normal, photo):
    """Trim one or both unsupported ends, preserving original geometry."""
    if length < 4.4:
        return None
    support = photo.guidance(samples, normal)
    start, stop = strongest_subarc(support, length, [0.44, 0.62, 0.80])
    gain = support[start:stop].mean() - support.mean()
    if gain < 0.07:
        return None
    fraction = np.array([start, stop - 1]) / (len(samples) - 1)
    original_segments = np.linalg.norm(np.diff(source.points, axis=0), axis=1)
    source_arc = np.r_[0, np.cumsum(original_segments)]
    low, high = fraction * source_arc[-1]
    ends = np.column_stack([np.interp([low, high], source_arc, axis) for axis in source.points.T])
    kept = np.vstack((ends[0], source.points[(source_arc > low) & (source_arc < high)], ends[1]))
    return Proposal(f"trim:{source.identifier}", "trim", kept, source.parents,
                    details={"retainedArcFraction": fraction.tolist(),
                             "meanGuidanceGain": float(gain)})


def propose_edits(base, photo):
    for source in base:
        samples, length = path_samples(source.points)
        if length < 2.5:
            continue
        normal = local_direction(samples)
        moved = propose_displacement(source, samples, normal, photo)
        if moved is not None:
            yield moved
        trimmed = propose_trim(source, samples, length, normal, photo)
        if trimmed is not None:
            yield trimmed


def seed_positions(photo):
    """Spread photo-only seeds through the crop, favoring strong isolated marks."""
    height, width = photo.image.shape
    strength = photo.trace_strength
    maxima = strength >= cv2.dilate(strength, np.ones((3, 3), np.uint8)) - 1e-6
    yy, xx = np.nonzero(maxima & (strength > 0.38))
    if not len(xx):
        return np.empty((0, 2))
    pixels = np.column_stack((xx, yy))
    field = (pixels + 0.5) / [width, height] * photo.extent
    affinity = sample_field(photo.affinity, field, photo.extent)
    # Unclipped response is useful for locating a center on a saturated strong band.
    gradient = np.linalg.norm(photo.gradient[yy, xx], axis=-1)
    response = np.minimum(2, np.maximum(gradient, photo.ridge[yy, xx]))
    scores = response * (0.70 + 0.30 * affinity)
    tiles = (field / 4.0).astype(int)
    chosen = []
    per_tile = {}
    for index in np.argsort(-scores, kind="stable"):
        tile = tuple(tiles[index])
        peers = per_tile.setdefault(tile, [])
        if len(peers) == 2 or any(np.linalg.norm(field[index] - xy) < 1.9 for xy in peers):
            continue
        peers.append(field[index])
        chosen.append(index)
    return field[chosen]


def trace_angle(photo, points):
    direction = sample_field(photo.trace_direction, points, photo.extent)
    return np.arctan2(direction[:, 1], direction[:, 0]) / 2 + np.pi / 2


def trace_side(photo, seeds, sign):
    """Follow the local edge/ridge tangent and stay near the strongest band."""
    steps = 30
    step = 0.56
    points = np.empty((steps + 1, len(seeds), 2))
    points[0] = seeds
    angles = trace_angle(photo, seeds)
    tangents = sign * np.column_stack([np.cos(angles), np.sin(angles)])
    previous = seeds
    active = np.ones(len(seeds), dtype=bool)
    lengths = np.zeros(len(seeds), dtype=int)
    for i in range(1, steps + 1):
        normal = np.column_stack([-tangents[:, 1], tangents[:, 0]])
        forward = previous + step * tangents
        offsets = np.array([0.0, -0.22, 0.22])
        choices = forward[:, None, :] + normal[:, None, :] * offsets[None, :, None]
        values = photo.guidance(choices, normal[:, None, :]) - [0.0, 0.055, 0.055]
        best = values.argmax(axis=1)
        index = np.arange(len(seeds))
        current = choices[index, best]
        angle = trace_angle(photo, current)
        proposed = np.column_stack([np.cos(angle), np.sin(angle)])
        align = np.sum(tangents * proposed, axis=-1)
        proposed *= np.where(align < 0, -1, 1)[:, None]
        inside = np.all((current > 0.25) & (current < photo.extent - 0.25), axis=-1)
        closes_loop = np.linalg.norm(current - seeds, axis=-1) < 0.65
        active &= (values[index, best] > 0.23) & (np.abs(align) > 0.55) & inside
        if i > 4:
            active &= ~closes_loop
        lengths[active] = i
        points[i] = current
        if not active.any():
            break
        tangents = unit(0.36 * tangents + 0.64 * proposed)
        previous = current
    return points, lengths


def propose_new_curves(base, photo):
    """Trace genuine new polylines from the photo and filter redundant coverage."""
    seeds = seed_positions(photo)
    if not len(seeds):
        return
    backward, back_length = trace_side(photo, seeds, -1)
    forward, fore_length = trace_side(photo, seeds, 1)
    # Source geometry participates only in the novelty check, after tracing.
    samples = [path_samples(stroke.points, 0.22)[0] for stroke in base]
    original = cKDTree(np.vstack(samples))
    candidates = []
    for i, seed in enumerate(seeds):
        points = np.vstack((backward[back_length[i]:0:-1, i], forward[:fore_length[i] + 1, i]))
        if len(points) < 6:
            continue
        points = gaussian_filter1d(points, 0.9, axis=0, mode="nearest")
        uniform, length = path_samples(points)
        guidance = photo.guidance(uniform, local_direction(uniform))
        start, stop = strongest_subarc(guidance, length, [0.42, 0.68])
        spans = [(0, len(uniform))]
        if stop - start < len(uniform) and guidance[start:stop].mean() > guidance.mean() + 0.06:
            spans.append((start, stop))
        for j, (first, last) in enumerate(spans):
            curve = uniform[first:last]
            distance = original.query(curve)[0]
            off_source = float((distance > 0.55).mean())
            if off_source < 0.24 or guidance[first:last].mean() < 0.35:
                continue
            score = float(guidance[first:last].mean() + 0.08 * min(length, 20) / 20)
            tile = tuple((curve.mean(axis=0) / 6).astype(int))
            details = {"seedXYField": seed.tolist(), "meanGuidance": float(guidance[first:last].mean()),
                       "fractionOver0.55FieldFromSource": off_source,
                       "meanDistanceFromSourceField": float(distance.mean()),
                       "tracedSubarc": [first, last]}
            candidates.append((score, i, j, tile, curve, details))

    # A finite per-region shortlist limits texture competitions and solver size.
    counts = {}
    for _, i, j, tile, curve, details in sorted(candidates, key=lambda item: (-item[0], item[1], item[2]))[:900]:
        count = counts.get(tile, 0)
        if count < 3:
            counts[tile] = count + 1
            yield Proposal(f"new:{i}:{j}", "new", curve, details=details)


def cleaned_points(points):
    return points[np.r_[True, np.linalg.norm(np.diff(points, axis=0), axis=1) > 1e-8]]
