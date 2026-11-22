"""Fit a new local curve-head weight file from one frozen judging session."""
import argparse
import hashlib
import json
from pathlib import Path

import numpy as np
from scipy.optimize import minimize
from scipy.special import expit


def fit(initial, examples, names, shrinkage):
    if shrinkage <= 0 or not np.isfinite(shrinkage):
        raise ValueError("Shrinkage must be finite and positive")
    differences = np.asarray(examples, dtype=float)
    if (differences.ndim != 2 or differences.shape[1] != len(initial)
            or not np.isfinite(differences).all() or not np.isfinite(initial).all()):
        raise ValueError("Invalid feature deltas or head weights")
    def objective(weights):
        margins = differences @ weights
        movement = weights - initial
        loss = np.logaddexp(0, -margins).mean() + shrinkage * (movement @ movement) / 2
        grad = -(expit(-margins) @ differences) / len(margins) + shrinkage * movement
        return loss, grad
    bounds = [(0, None) if n in ("grid_coverage", "affinity_coverage") else (None, None) for n in names]
    result = minimize(objective, initial, jac=True, method="L-BFGS-B", bounds=bounds)
    if not result.success:
        raise RuntimeError(result.message)
    return result.x


def learn(trial, export, output, shrinkage):
    schedule = json.loads((trial / "schedule.json").read_bytes())
    manifest_file = trial / "candidates.json"
    manifest = json.loads(manifest_file.read_bytes())
    records = json.loads(export.read_bytes())
    if records["candidateManifestSHA256"] != hashlib.sha256(manifest_file.read_bytes()).hexdigest():
        raise ValueError("These preferences belong to a different candidate manifest")
    head = schedule["initialHead"]
    names = head["featureNames"]
    if names != records["featureNames"] or names != manifest["featureNames"]:
        raise ValueError("Feature schema mismatch")
    cases = {row["caseId"]: row for row in manifest["cases"]}
    observations = {row["caseId"]: row for row in records["observations"]}
    seen, pair_ids, examples = set(), [], []
    for pair in records["pairs"]:
        cid = pair["caseId"]
        if cid in seen:
            raise ValueError("Duplicate pair in export")
        seen.add(cid)
        case = cases[cid]
        if case["split"] != "train":
            continue
        winner, loser = pair["winnerArm"], pair["loserArm"]
        if ({winner, loser} != {"control", "expanded"} or observations[cid]["outcome"] != winner
                or case[winner]["programHash"] != pair["winnerProgramHash"]
                or case[loser]["programHash"] != pair["loserProgramHash"]
                or case["strokeCount"] != pair["strokeCount"]):
            raise ValueError(f"Pair does not match the saved choice or registered programs in {cid}")
        delta = np.asarray(case[winner]["featureTotals"]) - np.asarray(case[loser]["featureTotals"])
        examples.append(delta / case["strokeCount"])
        pair_ids.append(cid)
    if not examples:
        raise ValueError("There are no decisive training choices yet")
    weights = fit(np.asarray(head["weights"], dtype=float), examples, names, shrinkage)
    # Keep the review slate and the hand-initialized head immutable.
    result = {"featureNames": names, "weights": weights.tolist(), "parentWeights": head["weights"],
              "trainingCaseIds": pair_ids, "preferenceExportSHA256": hashlib.sha256(export.read_bytes()).hexdigest(),
              "objective": "mean pairwise logistic loss on per-stroke feature differences plus L2 to initial head",
              "shrinkage": shrinkage}
    with output.open("x") as out:
        json.dump(result, out, indent=2, allow_nan=False)
        out.write("\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trial", type=Path)
    parser.add_argument("export", type=Path)
    parser.add_argument("new_weights", type=Path)
    parser.add_argument("--shrinkage", type=float, default=.15)
    args = parser.parse_args()
    learn(args.trial, args.export, args.new_weights, args.shrinkage)
