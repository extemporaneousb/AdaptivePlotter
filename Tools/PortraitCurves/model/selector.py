"""Exact-count set selection with native-path and near-duplicate conflicts."""

from collections import defaultdict
import time

import numpy as np
from scipy.optimize import Bounds, LinearConstraint, milp
from scipy.sparse import coo_matrix
from scipy.spatial import cKDTree


def conflict_groups(bank, samples, lengths):
    """At most one use of a native constituent; also bar duplicated ink."""
    parents = defaultdict(list)
    for index, proposal in enumerate(bank):
        for parent in proposal.parents:
            parents[parent].append(index)
    groups = [group for group in parents.values() if len(group) > 1]
    bounds = np.array([np.r_[points.min(0), points.max(0)] for points in samples])
    parents_by_index = [set(proposal.parents) for proposal in bank]
    trees = [cKDTree(points) for points in samples]
    for i, (left, top, right, bottom) in enumerate(bounds):
        previous = bounds[:i]
        close = ((previous[:, 0] <= right + 0.42) & (previous[:, 1] <= bottom + 0.42)
                 & (previous[:, 2] >= left - 0.42) & (previous[:, 3] >= top - 0.42))
        for j in np.flatnonzero(close):
            if parents_by_index[i] & parents_by_index[j]:
                continue
            short, long = (i, j) if lengths[i] < lengths[j] else (j, i)
            distance = trees[long].query(samples[short], distance_upper_bound=0.64)[0]
            near_duplicate = lengths[short] >= 0.55 * lengths[long] and (distance < 0.42).mean() >= 0.85
            contained = (distance < 0.26).mean() >= 0.92
            if near_duplicate or contained:
                groups.append([j, i])
    return groups


def greedy_solution(count, values, coverage, rewards, groups):
    """Construct a feasible incumbent independently of the optimization backend."""
    by_index = [[] for _ in values]
    for group in groups:
        for index in group:
            by_index[index].append(group)

    for use_coverage in (True, False):
        selected = []
        unused = np.ones(len(values), dtype=bool)
        uncovered_reward = rewards.copy()
        for _ in range(count):
            if not unused.any():
                break
            marginal = np.einsum("ij,j->i", coverage, uncovered_reward) if use_coverage else 0
            index = int(np.where(unused, values + marginal, -np.inf).argmax())
            selected.append(index)
            unused[index] = False
            for group in by_index[index]:
                unused[group] = False
            uncovered_reward[coverage[index]] = 0
        if len(selected) == count:
            return sorted(selected)
    return None


def solve(count, size, features, cells, affinity, groups, weights, seconds, warm_start=None, relative_gap=0.005):
    if count > size:
        raise ValueError(f"Exact K={count} is impossible with {size} proposals.")
    features = features[:size]
    groups = [[i for i in group if i < size] for group in groups]
    groups = [group for group in groups if len(group) > 1]
    weights_local = weights[:features.shape[1]]
    weights_cover = weights[features.shape[1]:]
    values = np.einsum("ij,j->i", features, weights_local)
    rewards = weights_cover[0] + weights_cover[1] * affinity
    coverage = np.zeros((size, len(affinity)), dtype=bool)
    for index, cover in enumerate(cells[:size]):
        coverage[index, cover] = True

    def measure(selected):
        covered = np.flatnonzero(coverage[selected].any(axis=0))
        totals = np.r_[features[selected].sum(axis=0), len(covered), affinity[covered].sum()]
        return float(weights @ totals), covered, totals

    def valid(selected):
        indices = set(selected)
        return (len(indices) == count and all(0 <= i < size for i in indices)
                and all(sum(i in indices for i in group) <= 1 for group in groups))

    start = time.monotonic()
    candidates = []
    if warm_start is not None and valid(warm_start):
        candidates.append((measure(warm_start)[0], list(warm_start), "control incumbent"))
    greedy = greedy_solution(count, values, coverage, rewards, groups)
    if greedy is not None and valid(greedy):
        candidates.append((measure(greedy)[0], greedy, "deterministic greedy incumbent"))

    rows, cols, data, lows, highs = [], [], [], [], []

    def row(columns, coefficients, low, high):
        rows.extend([len(lows)] * len(columns))
        cols.extend(columns)
        data.extend(coefficients)
        lows.append(low)
        highs.append(high)

    row(range(size), [1] * size, count, count)
    for group in groups:
        row(group, [1] * len(group), -np.inf, 1)
    for cell in range(len(affinity)):
        members = np.flatnonzero(coverage[:, cell]).tolist()
        row(members + [size + cell], [-1] * len(members) + [1], -np.inf, 0)
    variables = size + len(affinity)
    matrix = coo_matrix((data, (rows, cols)), shape=(len(lows), variables)).tocsc()
    result = milp(-np.r_[values, rewards], integrality=np.r_[np.ones(size), np.zeros(len(affinity))],
                  bounds=Bounds(np.zeros(variables), np.ones(variables)),
                  constraints=LinearConstraint(matrix, lows, highs),
                  options={"time_limit": seconds, "mip_rel_gap": relative_gap})
    if result.x is not None:
        solution = np.flatnonzero(result.x[:size] > 0.5).tolist()
        if valid(solution):
            candidates.append((measure(solution)[0], solution, "HiGHS MILP incumbent"))

    if result.status == 2:
        if candidates:
            raise RuntimeError("HiGHS reported infeasibility despite a verified exact-count incumbent.")
        raise ValueError(f"No feasible exact K={count} under the native and overlap constraints.")
    if not candidates:
        raise RuntimeError(f"No feasible exact K={count} incumbent. HiGHS said: {result.message}")
    _, selected, provenance = max(candidates, key=lambda item: item[0])
    value, covered, totals = measure(selected)
    relaxed_bound = float(np.sort(values)[-count:].sum() + rewards.sum())
    bound = getattr(result, "mip_dual_bound", None)
    bounds = [relaxed_bound]
    if bound is not None and np.isfinite(bound):
        bounds.append(float(-bound))
    upper = min(bounds)
    if upper < value - 1e-5:
        raise RuntimeError("Solver bound falls below a verified feasible objective.")
    upper = max(upper, value)
    gap = (upper - value) / max(abs(value), 1e-9)
    raw_gap = getattr(result, "mip_gap", None)
    return selected, {
        "objective": value,
        "upperBound": upper,
        "relativeGap": gap,
        "approximate": gap > 1e-8,
        "status": result.message,
        "statusCode": int(result.status),
        "solverRelativeGap": float(raw_gap) if raw_gap is not None and np.isfinite(raw_gap) else None,
        "incumbentSource": provenance,
        "featureTotals": totals.tolist(),
        "coveredCells": covered.tolist(),
        "solverSeconds": time.monotonic() - start,
    }
