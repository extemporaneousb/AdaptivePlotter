# Portrait stroke fusion

This offline research artist consumes registered native drawings, cached DINOv2 ViT-S/14 patch embeddings, parser labels and photometric samples. It emits a native DrawingProgram and a PNG preview through the existing NativePreview tool. The first experiment targets already prepared portrait crops. Its input preparation reads the November portrait trial exports. The production app and its library are independent of this tool.

## Model

A query is a native path or a foreground photo-cell seed. Duplicate sampled geometry carries all of its source-family flags. Each query attends to eleven neighboring queries and itself through three width-128 cross-attention blocks. The features include nine arc-length samples, their grayscale/gradient evidence, a histogram of material labels and a 384-component photo patch embedding. The head predicts selection, a copy/redraw decision and nine two-dimensional knot offsets. Accepted photo-cell queries generate new strokes. A copied polyline retains its native vertices to micrometre exchange precision. The decoder interpolates predicted knots for redraws and additions.

At inference we suppress nearly identical geometry and allocate a target stroke budget across five length bands using the registered clean drawing. This preserves some of the baseline's length distribution. Pen-down distance can differ between candidates. Up to 2,000 strokes can be requested. The available distinct geometry determines the achievable count.

## Run one saved model

Run from this directory. `run` below is the artifact directory, `native` is the existing Swift NativePreview executable, and `torch_python` is the Python with PyTorch, NumPy and Pillow. The experiment used PyTorch 2.2.2 on CPU. The weights, prepared features and native tool are local. Inference reads the clean drawing's length distribution and excludes keeper targets.

```sh
run="$HOME/Documents/Portrait-Stroke-Fusion-2026-11-28"
native="$HOME/Documents/Portrait-50-Workshop/tools/NativePreview"
torch_python="$HOME/Library/Application Support/PortraitStudio/SwiftSketchRuntime/venv/bin/python"
"$torch_python" draw.py "$run" p046 "$run/my-p046" --checkpoint agent --budget 256 --native "$native"
```

Choose an empty output directory. `base`, `agent` and `shuffled` refer to the pretrained, agent-feedback and shuffled-feedback checkpoints. Every export round-trips through Swift DrawingProgram decoding. `selection.json` records the proposal indices, actions, physical path length and native content hash.

## Reproduce the learning comparison

Use a fresh output directory. Preparation requires NumPy, Pillow and SciPy and the registered archives in Documents, including the previously built flow-probe and flow-judge-tool. The preparation script checks photo, crop, embedding and parsing registration, along with the hashes of keeper programs. Fifteen photos supply the archived sixteen treatments. Other registered keeper crops supply clean/rich Flow Edge and five additional color or tone treatments. The exact banks and supervision are listed per photo in the manifest.

```sh
docs="$HOME/Documents"
corpus_python="$docs/Portrait-Agent-Trial-2026-11-16/tools/venv/bin/python"
"$corpus_python" prepare.py "$docs" "$run"
"$torch_python" run.py pretrain "$run"
"$torch_python" run.py pairs "$run" --native "$native"
"$torch_python" run.py tune "$run" --labels "$run/teacher-labels.json"
"$torch_python" compare.py candidates "$run" --native "$native"
"$torch_python" compare.py transfer "$run" --choices "$run/sample-votes.json" --native "$native"
"$corpus_python" report.py "$run" "$docs"
```

Teacher ballots map blind pair identifiers to A, B or tie. Use the photo and native renders in `teacher/pair-*.jpg`. Ask which drawing better preserves the visible person's gaze, expression, geometry, significant clothing and occlusion. Ties are legal. Each preference step contrasts the mean latent vectors of the two differing stroke sets against the pretrained log odds. The 128 selection weights change. Geometry and the other weights stay frozen during this phase. The shuffled arm uses identical data and updates with permuted labels.

For the inference-time selection control, a teacher picks A, B, C or tie from each `selection-cards` image, recorded in `sample-votes.json`. A three-way tie defaults to the pretrained drawing. Fresh reviewers see only the `transfer-cards` JPGs in randomized order. Duplicate arms are shown once. `blind-ranks.json` stores a dictionary per reviewer keyed by card ID, with strings like `A=B>C`. `judge-notes.json` contains the reviewer observations keyed by held-out case under `heldout`. The report decodes the blind ballots and measures geometry agreement with registered held-out keepers using arc-length-weighted proximity F1 at one pen width. Multiple legitimate drawings can agree on the portrait while disagreeing under this geometric measure.

The November pilot saves the raw choices, blind keys, training loss history, all three checkpoints, native renders and the transfer report in the run directory. Fourteen training photos and eight held-out photos are split by the source corpus's subject groups. Known capture-session IDs are disjoint. Two photos have unknown session IDs, and the undated magnifier series appears on both sides. Prior development used photos in this corpus. This is a transfer check for this training run.

## Draw the whole registered crop

Build the two offline Swift tools from the repository root:

```sh
swift build -c release --product PortraitSceneFlow
swift build -c release --product WorkshopNativePreview
```

Set `crop` to the registered RGB PNG, `parsing` to its unmodified parser label
image, and `features` to its frozen DINOv2 ViT-S/14 patches. The parser
provenance register and DINO encoder receipt bind those inputs to the crop
hash. `scientific_python` needs NumPy, SciPy and Pillow. `torch_python` needs
PyTorch and NumPy. `checkpoint` is the frozen checkpoint file. The runner
stages each preparation or draw before replacing its generated outputs inside
`out`. A failed run leaves the previous successful outputs available.

```sh
"$scientific_python" Tools/PortraitCurves/fusion/whole_crop.py prepare \
  "$crop" "$parsing" "$features" "$out" \
  --parser-receipt "$parser_receipt" --encoder-receipt "$encoder_receipt" \
  --flow .build/release/PortraitSceneFlow
"$torch_python" Tools/PortraitCurves/fusion/whole_crop.py draw \
  "$out" "$checkpoint" --native .build/release/WorkshopNativePreview \
  --counts 16 32 50 80 128 200 320
```

The native analyzer retains the registered crop's full framing and disables the
Vision person matte. Its clean, rich and five channel or luminance trace
families fill the entire crop. Parser class zero stays available as model
evidence. All DINO cells can propose strokes, including those whose centers
land in parser class zero. This changes the proposal population and attention
neighborhoods presented to the same weights.

The draw command selects separately for every count using the clean whole-crop
length reference, then renders native programs and lists the exact native
membership and actual count. The standalone drawings can exchange earlier
strokes as the count changes. The independent `fusion/proposal-bank.json`
uses the declared counts 16, 32, 50, 80, 128, 200 and 320 regardless of the
rendered counts. The proposal receipt records the crop and feature hashes,
checkpoint hash, candidate count and geometry digest. Each path uses field
millimeters with a bottom-left origin.

To replay a rich Flow prefix, pass the saved native program. The native prefix
command preserves its first strokes, including their IDs, order and paths.
Its full-size export preserves the original program. Use `matte-on` in a
separate location to generate the historical person-matted bank on the same crop.

```sh
.build/release/PortraitSceneFlow prefix \
  "$out/flow/scene/rich/program.json" "$out/flow/prefixes" 16 32 50
.build/release/PortraitSceneFlow bank matte-on "$crop" "$out/flow/legacy"
```
