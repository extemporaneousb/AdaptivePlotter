# Offline portrait curve comparison

This experimental artist takes a registered RGB crop, two native Flow Edge guide programs and a requested number of pen-down strokes. It produces two legal native programs at the same budget. The control selects native paths and tangent-aligned joins. The expanded head can also keep a supported part of a path, move its interior toward nearby image structure, and trace a new curve from the photograph. Both pass through the same scorer, solver, native importer and preview.

## Drawing model

The frozen DINOv2 ViT-S/14 supplies a grid of 384-dimensional patch tokens. A second path through the grayscale crop preserves evidence below the patch scale. The model measures oriented gradients and dark narrow ridges in a field sampled at five pixels per field unit. It proposes local normal displacements up to 1.6 units. The independent tracer seeds at local maxima, follows ridge or edge tangents, then checks proposed arcs for redundancy against the original bank. A new arc has no native parent. A moved or trimmed arc records its native parent. Joins occupy both source paths. No historical accepted drawing or review choice is an inference input.

The ten shared coefficients are in [model/initial-weights.json](model/initial-weights.json). The score sums eight path features and two one-time rewards for covering cells of a 12 × 12 grid. At exact count K the integer program maximizes this score subject to shared-parent and near-duplicate conflicts. The control solution is feasible in the expanded bank. The expanded solver can reuse that incumbent if the larger search runs out of time. The model reports the incumbent, an upper bound, and the actual relative gap. The first pass requests a 0.5% relative gap with a three-second time limit per arm. Whenever either upper bound exceeds its incumbent, the certification pass re-solves both arms with zero requested gap and a 30-second limit per arm. The final manifest identifies the actual programs and bounds. The geometry is fixed-width and uses a 100-unit-high field. The trial uses a nominal 0.4 mm pen at a field height of 100 mm. Native code validates decoding and drawing exchange, including preview, edit and plot capabilities.

## Run locally

From the repository root on macOS, build the two native tools. Prepare a trial from an explicit source selection, then encode each crop with locally installed pretrained weights. The encoder expects Meta’s source checkout at `$DINO_CACHE/dinov2-da4b3825f0ed64b7398ace00c5062503811d0cff` and the original DINOv2 ViT-S/14 state dict at `$DINO_CACHE/vits14.pth`. It verifies the checkpoint digest. The scripts accept existing local Python environments. The encoder uses PyTorch, NumPy and Pillow. The head uses NumPy, OpenCV and SciPy with HiGHS MILP support. The viewer requires only the Python standard library. [DINOv2 model card](https://github.com/facebookresearch/dinov2/blob/main/MODEL_CARD.md)

```sh
swift build -c release --product PortraitCurveBases
swift build -c release --product PortraitCurveRenderer
python3 Tools/PortraitCurves/corpus/prepare.py --native .build/release/PortraitCurveBases \
  --selection "$SELECTION_JSON" --output "$TRIAL"
"$ENCODER_PYTHON" Tools/PortraitCurves/encode.py "$TRIAL" "$DINO_CACHE"
"$CURVE_PYTHON" Tools/PortraitCurves/run_session.py render "$TRIAL" \
  --native .build/release/PortraitCurveRenderer --workers 2
"$CURVE_PYTHON" Tools/PortraitCurves/run_session.py certify "$TRIAL" \
  --native .build/release/PortraitCurveRenderer --workers 2
python3 Tools/PortraitCurves/run_session.py assemble "$TRIAL"
python3 Tools/PortraitCurves/review/session.py install "$TRIAL"
```

For a single registered input at a different count or using a fitted head, call the underlying model. Use a fresh output directory to preserve previous programs. The two native ZIPs can be inspected or imported as drawings.

```sh
"$CURVE_PYTHON" Tools/PortraitCurves/model/curve_head.py \
  "$TRIAL/inputs/p009" "$TRIAL/features/p009" .build/release/PortraitCurveRenderer \
  "$NEW_PAIR" --count 40 --weights "$HEAD"
```

## Judge and learn

Open **Open Portrait Judging.command** in the trial folder. For each photo, pick the drawing you would keep. Record likeness, expression or line treatment separately when those distinctions matter. A tie, neither and a skipped comparison remain distinct. The viewer randomizes round order and balances sides within stroke budget. Every saved response belongs to the specific session, crop and native program pair. The slate and weights are frozen for the duration of judging.

The supplied 50-photo schedule balances 24, 40 and 80 strokes across different photos. Budget comparisons across photos therefore include subject and pose variation. Ten previously reviewed photos provide historical comparisons. Of the 40 fresh photos, 30 are allocated to training and ten to an evaluation set from distinct capture blocks. People recur across sessions. The protocol estimates preference within this collection. Each user sees one pair per photo. There is no separate style-reference pair in this session.

After judging, export the latest effective choices. An explicit fit writes **new** weights using only decisive keep preferences on the training split. It divides winner-minus-loser feature totals by stroke count, minimizes mean pairwise logistic loss with shrinkage toward the hand-set weights, and constrains the two coverage rewards to be nonnegative. The optional dimensions stay separate. The original session can be replayed and reviewed with its frozen weights. For evaluation, compare freshly rendered programs on held-out photos with sides re-randomized.

```sh
python3 "$TRIAL/review/session.py" export "$TRIAL"
"$CURVE_PYTHON" Tools/PortraitCurves/fit_preferences.py "$TRIAL" \
  "$TRIAL/review-preferences.json" "$TRIAL/fitted-weights.json"
```
