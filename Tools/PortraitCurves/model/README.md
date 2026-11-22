# Fixed-count curve head

Run the head from the local study environment with NumPy, SciPy and OpenCV.

```sh
python Tools/PortraitCurves/model/curve_head.py \
  SOURCE_PACK FEATURES_DIR .build/release/PortraitCurveRenderer OUTPUT_DIR --count 40
```

`SOURCE_PACK` has `source.json`, `refs.json`, `photo.png`, `crop.png` and the ordered
native `contour-N.program.json` references. `FEATURES_DIR` has the crop-registered
encoder receipt and its `photo-features.npz`. The output directory must be fresh.
Each arm emits a native program, PNG, Drawing Exchange ZIP, compile input, producer
record and validation receipt. The shared proposal ledger and `results.json` map
solver indices to operator IDs, source program/stroke indices and native output order.

The control has original Flow Edge paths and tangent-aligned pairs joined across gaps
up to 1.6 field units. The expanded arm uses the same bank and adds three operators.

- **Move** follows the local normal of an arc-length resampled parent path. A bounded
  dynamic program searches nearby edge or dark-ridge support, penalizes displacement
  and transitions, and smooths the chosen offsets. It emits at most one moved
  alternative per source path.
- **Trim** keeps a contiguous portion of its original polyline with stronger photo
  support, dropping weak ends. The retained arc interval is present in the ledger.
- **New** seeds independent traces on the photo's fine gradient and dark ridges,
  follows locally supported tangents in both directions, and rejects variants
  with too little geometric reach beyond the original paths. Source paths enter
  that novelty check after tracing. No facial labels, heuristically detected facial
  landmarks or target drawing supply the new coordinates.

The 100-unit-high field is fixed by the photo crop. Both arms use identical features,
coefficient values, conflict rules and exact count. The shared score gives path
extent the largest positive coefficient for legible structure at low counts. It
also rewards oriented luminance and coherent dark detail. DINO contributes a patch
boundary feature and a within-photo class-token affinity proxy. A small crop-wide
central prior enters the fine detail feature. Spatial coverage rewards distinct
cells, while bridge length and displacement carry costs. Each of the ten weights
is fixed in `initial-weights.json`; the coverage weights must be nonnegative.
The head's preset has no fitted parameters.

The solver disallows multiple uses of a source path and near-duplicate centerlines.
It searches the finite bank with a wall-clock budget per arm. Reported gaps use
the strongest available upper bound and the exact measured objective of the
returned feasible set. A time-limited run can keep the deterministic fallback
or, in the expanded arm, the feasible control selection. A higher objective
reflects the hand-coded scoring rule. It does not establish likeness or preference.

Use `audit_native.py TRIAL_ROOT OUTPUT_JSON` on a completed trial with a candidate
registry. It reads the final carrier paths from the registry, validates the retained
photo and prepared crop against the input cohort, compares native geometry and
producer bytes, and summarizes the displayed pairs and solver evidence.
