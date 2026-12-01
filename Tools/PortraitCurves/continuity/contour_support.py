"""Agreement and compatible stroke groups from independently ranked photo drawings."""
from dataclasses import dataclass

import numpy as np
from scipy import sparse
from scipy.spatial import cKDTree

from portrait import resample


SAMPLE_MM = .38
SUPPORT_MM = .64
ALIGNMENT = np.cos(np.deg2rad(30.))
DUPLICATE_MM = .46


@dataclass(frozen=True)
class ContourSupport:
    unary: np.ndarray
    conflicts: sparse.csr_matrix
    pairs: np.ndarray
    bonuses: np.ndarray
    coverage: sparse.csr_matrix | None = None
    coverage_weights: np.ndarray | None = None
    corner_pairs: np.ndarray | None = None


def unit(vectors):
    return vectors / np.maximum(1e-8, np.linalg.norm(vectors, axis=-1, keepdims=True))


def oriented(points, tangents):
    # Double the angle so reversing the pen direction does not change the query.
    x, y = tangents.T
    return np.column_stack([points, .55 * (x*x-y*y), 1.10*x*y])


class Reference:
    """A local oriented index whose rank is normalized within one producer."""
    def __init__(self, paths):
        samples = [resample(path, SAMPLE_MM) for path in paths]
        self.tree = None
        if not samples:
            return
        self.points = np.vstack(samples)
        self.tangents = np.vstack([unit(np.gradient(path, axis=0)) for path in samples])
        rank = np.arange(len(paths)) / max(1, len(paths) - 1)
        counts = [len(path) for path in samples]
        self.weight = np.repeat(.3 + .7 * (1 - rank)**1.3, counts)
        self.stroke = np.repeat(np.arange(len(samples)), counts)
        self.arclength = np.concatenate([np.r_[0., np.linalg.norm(np.diff(path, axis=0), axis=1).cumsum()]
                                        for path in samples])
        self.tree = cKDTree(oriented(self.points, self.tangents))

    def matches(self, points, tangents):
        _, ids = self.tree.query(oriented(points, tangents), k=list(range(1, min(5, len(self.points)) + 1)))
        distance = np.linalg.norm(points[:, None] - self.points[ids], axis=-1)
        angle = np.abs(np.einsum("ij,ikj->ik", tangents, self.tangents[ids]))
        similarity = np.exp(-.65 * (distance / SUPPORT_MM)**2) * angle * self.weight[ids]
        return ids, np.where((distance <= SUPPORT_MM) & (angle >= ALIGNMENT), similarity, 0)

    def score(self, points, tangents):
        if self.tree is None:
            return np.zeros(len(points))
        return self.matches(points, tangents)[1].max(axis=1)

    def corner(self, endpoints, directions, gap):
        if self.tree is None:
            return None
        # Sample just inside both strokes, away from the tangent singularity at
        # a corner. The reference must enter and leave in those directions.
        inward = endpoints - .50 * directions
        traversal = directions * [[1.], [-1.]]
        ids, scores = self.matches(inward, traversal)
        for first in ids[0, scores[0] >= .26]:
            for second in ids[1, scores[1] >= .26]:
                if self.stroke[first] != self.stroke[second]:
                    continue
                delta = self.arclength[second] - self.arclength[first]
                if not .51 <= abs(delta) <= 1.75 + 1.5 * gap:
                    continue
                if min(np.sign(delta) * np.einsum("ij,ij->i", self.tangents[[first, second]], traversal)) < ALIGNMENT:
                    continue
                start, end = sorted((first, second))
                return self.points[start:end+1]
        return None


def conflicts(paths, lengths):
    """Identify near-coincident physical paths in either pen direction."""
    signatures = np.asarray([resample(path, length / 8 + 1e-8)
                             for path, length in zip(paths, lengths)])
    candidates = cKDTree(signatures.mean(axis=1)).query_pairs(.58, output_type="ndarray")
    first, second = candidates.T
    ratio = lengths[first] / lengths[second]
    close = (ratio >= .79) & (ratio <= 1. / .79)
    first, second = first[close], second[close]
    first_path, second_path = signatures[first], signatures[second]
    direct = np.linalg.norm(first_path - second_path, axis=-1)
    reverse = np.linalg.norm(first_path - second_path[:, ::-1], axis=-1)

    def similar(distance):
        # A single well-aligned intersection or close endpoint is not duplication.
        return (distance.mean(axis=1) <= DUPLICATE_MM) & (np.sum(distance < .58, axis=1) >= 8)

    duplicate = similar(direct) | similar(reverse)
    first, second = first[duplicate], second[duplicate]
    return sparse.csr_matrix((np.ones(2 * len(first), np.int8), (np.r_[first, second], np.r_[second, first])),
                             shape=(len(paths), len(paths)))


def connected_pairs(photo, samples, strength, indexes, duplicates, lengths):
    """Find independently supported continuations without constructing bridge ink."""
    endpoints = np.vstack([path[[0, -1]] for path in samples])
    movement = np.vstack([path[[0, -1]] - path[[min(3, len(path)-1), max(0, len(path)-4)]]
                          for path in samples])
    directions = unit(movement)
    candidates = cKDTree(endpoints).query_pairs(1.55, output_type="ndarray")
    first_path, second_path = candidates.T // 2
    independent = ((first_path != second_path) & (strength[first_path] >= .26) & (strength[second_path] >= .26))
    candidates = candidates[independent]
    first_path, second_path = candidates.T // 2
    duplicate = np.asarray(duplicates[first_path, second_path]).ravel() if len(first_path) else np.empty(0)
    pairs = {}
    for (a, b), i, j in zip(candidates[duplicate == 0], first_path[duplicate == 0], second_path[duplicate == 0]):
        displacement = endpoints[b] - endpoints[a]
        gap = np.linalg.norm(displacement)
        if gap < .19:
            aligned = directions[a] @ directions[b] <= -.72
            tangent = unit((directions[a] - directions[b])[None, :])[0]
        else:
            tangent = displacement / gap
            aligned = min(directions[a] @ tangent, -directions[b] @ tangent) >= .78

        # Existing paths remain separate. A hand or a photographed crossing can
        # break the relation even if their projected tangents happen to align.
        probes = np.linspace(endpoints[a], endpoints[b], max(3, int(np.ceil(gap /.12)) + 1))
        if gap < 1e-6:
            probes += np.linspace(-.09, .09, len(probes))[:, None] * tangent
        pixels = probes / photo.scale
        if photo.at(photo.blockers, pixels).any():
            continue
        if aligned:
            if photo.crosses_observed_edge(pixels).any():
                continue
            witness = np.maximum.reduce([ref.score(probes, np.broadcast_to(tangent, probes.shape))
                                         for ref in indexes])
            if witness.mean() < .29 or (witness < .18).mean() > .25:
                continue
        else:
            # An ordered reference can turn where a straight gap cannot.
            # End directions and adjacent reference arclength rule out merely
            # overlapping fragments and unrelated paths at an intersection.
            if gap > .94 or directions[a] @ directions[b] > .32:
                continue
            for ref in indexes:
                turn = ref.corner(endpoints[[a,b]], directions[[a,b]], gap)
                if turn is None:
                    continue
                turn_pixels = resample(turn, .12) / photo.scale
                if not photo.at(photo.blockers, turn_pixels).any() and not photo.crosses_observed_edge(turn_pixels).any():
                    break
            else:
                continue
        balance = min(lengths[i], lengths[j]) / max(lengths[i], lengths[j])
        value = (.22 + .74 * min(strength[i], strength[j])) * (.76 + .24 * np.sqrt(balance))
        pair = (i, j)
        # If either endpoint combination has a clear straight witness, it
        # also works without the ordered-corner extension.
        previous = pairs.get(pair, (0., True))
        pairs[pair] = max(value, previous[0]), previous[1] and not aligned
    # Keep a small bounded set of credible alternatives per stroke.
    degree = np.zeros(len(samples), int)
    kept = []
    for (i, j), (value, corner) in sorted(pairs.items(), key=lambda choice: (-choice[1][0], choice[0])):
        if min(degree[i], degree[j]) >= 4 or max(degree[i], degree[j]) >= 7:
            continue
        kept.append(((i, j), value, corner))
        degree[[i, j]] += 1
    return (np.asarray([pair for pair, _, _ in kept], dtype=int).reshape(-1, 2),
            np.asarray([value for _, value, _ in kept]),
            np.asarray([corner for _, _, corner in kept], dtype=bool))


def reference_coverage(paths, samples, tangents, references):
    """Distinct early reference arc targets with bounded reward per contour."""
    targets, directions, rewards = [], [], []
    for name, strength, decay in (("flow", 2.35, 33.), ("fusion", 1.4, 47.)):
        for rank, path in enumerate(references.get(name, ())[:192]):
            q = resample(path, .68)
            arc_length = np.linalg.norm(np.diff(q, axis=0), axis=1).sum()
            reward = strength * np.exp(-rank / decay) * min(1., np.sqrt(arc_length / 4))
            targets.append(q)
            directions.append(unit(np.gradient(q, axis=0)))
            rewards.extend(np.full(len(q), reward / len(q)))
    if not targets:
        return sparse.csr_matrix((len(paths), 0)), np.empty(0)
    targets, directions = np.vstack(targets), np.vstack(directions)
    weights = np.asarray(rewards)
    # Suppress coincident reference samples once across and within producers.
    # Use the stronger witness at each location instead of summing both.
    locations = cKDTree(targets)
    retained = np.ones(len(weights), bool)
    for i in np.argsort(-weights, kind="stable"):
        if not retained[i]:
            continue
        near = np.asarray(locations.query_ball_point(targets[i], .47))
        duplicate = near[(near != i) & (np.abs(directions[near] @ directions[i]) >= ALIGNMENT)]
        retained[duplicate] = False
        # This stronger sample was encountered first and stays in the index.
        retained[i] = True
    targets, directions, weights = targets[retained], directions[retained], weights[retained]

    tree = cKDTree(oriented(targets, directions))
    positions = np.vstack(samples)
    nearby = tree.query_ball_point(oriented(positions, tangents), .8)
    sizes = np.fromiter(map(len, nearby), int)
    target_ids = np.fromiter((j for row in nearby for j in row), int, count=int(sizes.sum()))
    sample_ids = np.repeat(np.arange(len(positions)), sizes)
    gap = np.linalg.norm(positions[sample_ids] - targets[target_ids], axis=1)
    alignment = np.abs(np.einsum("ij,ij->i", tangents[sample_ids], directions[target_ids]))
    match = (gap <= .56) & (alignment >= ALIGNMENT)
    path_ids = np.repeat(np.arange(len(paths)), [len(q) for q in samples])[sample_ids[match]]
    coverage = sparse.csr_matrix((np.ones(match.sum()), (path_ids, target_ids[match])),
                                 shape=(len(paths), len(targets)))
    coverage.data[:] = 1.
    return coverage, weights



def prepare(photo, paths_mm, references):
    """Use actual top-left millimetre paths. Each reference order is strongest first."""
    if len(paths_mm) == 0:
        return ContourSupport(np.empty(0), sparse.csr_matrix((0, 0)), np.empty((0, 2), int), np.empty(0))
    lengths = np.array([np.linalg.norm(np.diff(path, axis=0), axis=1).sum() for path in paths_mm])
    samples = [resample(path, SAMPLE_MM) for path in paths_mm]
    points = np.vstack(samples)
    tangents = np.vstack([unit(np.gradient(path, axis=0)) for path in samples])
    cuts = np.cumsum([len(path) for path in samples])[:-1]
    indexes = [Reference(references.get(name, ())) for name in ("flow", "fusion")]
    support = np.stack([ref.score(points, tangents) for ref in indexes])
    # Pool within each independently ranked method once. Both methods following
    # the same part of a contour strengthens evidence there. Coverage is measured
    # along the whole path so a short agreement spike cannot validate a long curve.
    common = .72 * support.max(axis=0) + .28 * support.min(axis=0)
    strength = []
    for match in np.split(common, cuts):
        dips = np.flatnonzero(np.diff(np.r_[False, match < .17, False]))
        gap = max((b-a for a,b in dips.reshape(-1, 2)), default=0)
        strength.append(float(match.mean() * (1 - .34 * gap / len(match))))
    strength = np.asarray(strength)
    duplicates = conflicts(paths_mm, lengths)
    pairs, bonuses, corners = connected_pairs(photo, samples, strength, indexes, duplicates, lengths)
    coverage, rewards = reference_coverage(paths_mm, samples, tangents, references)
    unary = .16 * np.minimum(4.5, np.sqrt(lengths)) * strength
    return ContourSupport(unary, duplicates, pairs, bonuses, coverage, rewards, corners)
