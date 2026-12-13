# Portrait Studio

Portrait Studio owns authoring and the photo library. Choose a crop, compare different ways to
make marks, breed drawings from the same pool of strokes, then save and edit a winner. Send the selected revision to AdaptivePlotter for placement and execution.

[Product Contract](PRODUCT_CONTRACT.md) defines the operator controls and evidence.
[Drawing Exchange](DRAWING_EXCHANGE.md) defines the files the apps exchange.

## Build and open

```sh
make portrait-studio-app
```

`make portrait-studio-app` builds and signs the optimized application pair,
then refreshes and verifies the [Desktop shortcuts](../README.md#desktop-release).
Quit both Desktop apps normally before updating. The command leaves them closed.
For a local Studio-only debug build use `make portrait-studio-app APP_CONFIGURATION=debug`.
`make validate-portrait-studio-app` checks a local bundle without publishing.
To check the optimized configuration use `make validate-portrait-studio-app APP_CONFIGURATION=release`.

Use the same `SWIFT_FLAGS` and configuration for custom scratch builds. Local
validation checks the signature and exact source executable. The bundle identifier
is `com.bullard.PortraitStudio`, version 0.1.0, and it requires macOS 14 or later.
Its Info.plist contains the camera permission wording. Launch the signed bundle
explicitly. The raw SwiftPM executable lacks that application identity.

Portrait Studio opens the following authoring library by default.

```text
~/Library/Application Support/PortraitStudio/DrawingLibrary/
```

Use `--library` with an absolute directory to open a different catalog in Studio.
AdaptivePlotter keeps its received revisions and job records in its machine-local
storage. Both apps can run together. The [offline conversion instructions](#recover-historical-photos-and-plotted-drawings)
cover previous formats.

Camera capture retains frame identity, capture time, acquisition session and original
pixels. Retries reuse the same capture identity. Independent captures remain distinct.

The top row has **Photo Booth**, **Photos**, **Drawing**, and one right-aligned
**Send to Plotter** action. **File → Import Photo…** imports one original;
**File → Import Photo Set…** imports several original images or an existing curated
photo-collection folder. Import and export commands belong to the active window.

**Drawing** opens the crop editor when you click a photo. In **Photos**, use
**Crop & draw…** on the selected original. Import takes you straight to Drawing.
**Photo Booth** shows the camera and the latest still. Frame it there and choose
**Draw this photo** to continue in Drawing. All three routes share a single
population workflow. Choosing a photo or editing the frame runs no drawing artist.

No camera starts at launch or on tab changes. **Live preview** selects the available
FaceTime camera by default, or the only available camera; a valid explicit choice
survives **Refresh cameras**. With several other cameras, choose one. **Refresh cameras**
and **Start preview** / **Restart preview** sit directly below the selector.
**Start preview** acquires only the selected Studio camera. Click the large
**Capture photo** button below the preview or press **Space** while live Photo Booth
is open. The shutter stays below its status text as the preview shrinks with the window.
Repeated captures reuse the owned session without refresh, freeze separate immutable
originals, and update the crop pane. **Stop camera**,
leaving Photo Booth, and closing Studio cancel capture, clear illumination and release
Studio's session. File-photo authoring works without a camera. Explicit capture uses the
existing camera acquisition owner. Quit cancels and joins generation and fitting,
stops capture and waits for durable work. The standalone app has no controller,
calibration, motion, paper-clearance or mechanical Learning controls.

## Edit a retained Drawing

In Portrait Studio, open **Photos** and choose **Drawings**, or select a photo
and follow its prepared inputs to their drawings. A photo can have zero or more
drawings. Photo rows show their images and drawing rows preview their strokes.
Titles are optional. Titles and training annotations belong to the catalog. The original pixels,
date facts and photo identity are immutable.
Studio restores the selected revision by its exact reference.

Select a retained drawing and choose **Edit**. Click to delete a whole stroke,
use **Lasso** for a selection, or choose **Restore**; Undo/Redo and **Restore All**
remain local until **Done**. **Original** shows the opening drawing. Done saves
an immutable child with the exact parent and surviving stroke IDs/points. Done
with no membership change retains the base without creating a duplicate child.
Removing every stroke cannot be saved. Unsupported preview/edit actions remain
unavailable rather than dropping their requirements. No Photo overlay or pen-width
entry is required by this editor.

**Cancel** before saving discards the local draft without writing. During an admitted
save the button says **Close**: the save can finish, but a closed sheet or changed
selection cannot adopt its late result. After a save error, choose Done again to
retry the same intent; abandoning a draft releases local preparations without deleting committed
data or recovery journals. Editing alone does not send to the plotter or record a
Flow choice/ranking. Use the handoff action to prepare a saved revision or
**Export Drawing** to write a portable copy.

## Send to Plotter

Select a visible drawing and choose the top-row **Send to Plotter**. It is disabled
for a photo-only or empty selection, a stale source/region, an unsupported or empty
drawing, generation/loading, local edit recovery, or an active handoff. A valid
unplaced drawing can be sent independently of Plotter's connection, calibration or
current motion. Changing tabs, photos, regions or revisions cancels stale handoff
publication; the exact selected revision is rechecked across asynchronous work.
Studio records a Prepare request for the exact revision. It opens the running
Plotter or the sibling AdaptivePlotter bundle on a cold launch. The destination
shows the reference drawing and reports any missing tip registration or Drawing
Boundary. Once placement is available, review the prepared drawing in the
plotter's Drawing panel. Opening a Drawing Exchange document in Studio selects
the imported revision in Drawing.

Prepare and document opening issue no Start/controller commands. Explicit native
**Draw** uses the existing Run owner and durably binds the exact request, Drawing,
reviewed plan and one attempt before effects. File handoff remains Prepare-only.
A cached preparation response is a recorded snapshot; current submission facts
must still match. Recovery reconciles that attempt without another dispatch.

A pending request is durable before handoff. If the open event/reply is lost, relaunch
republishes it; the running destination's Prepare-only recovery can consume it without
another open event or foreground action. Closing a source view with already-admitted
work can leave that durable Prepare queued. Valid replies retire only client pending
files/records, not the engine's facts. Imports remain explicit: no generic ZIP association
is installed by these declarations. Exact Drawing bytes/connections and unknown nominal
width remain intact. Signed native interaction and physical execution remain separate
acceptance steps; agent checks use disposable owners/offscreen callbacks/helper processes.

For the developer's disposable protocol check, the current script builds the real
non-device helper and runs the two affected suites serially:

```sh
bash Scripts/test_drawing_destination.sh \
  --scratch-path /absolute/disposable/swift-scratch \
  --xunit-output /absolute/disposable/destination-tests.xml \
  --jobs 4 --evidence-directory /absolute/disposable/refusals
```

This does not launch either app. It is not a production execution command. Current
process/log/XML/refusal artifacts and scope are in
[Current Evidence](CURRENT_EVIDENCE.md#dx-12-local-destination-and-prepare-software-receipt-2026-11-08).

## Build a portfolio

1. Click a photo in **Drawing**. Choose **Face**, **Whole photo** or **Custom**.
   Drag a new rectangle, move it from inside or resize a corner. **Previous** shows
   thumbnails of that exact photo's earlier crops, including older Flow sessions,
   with their background setting. The draft stays local until generation. Without a
   detected face, automatic framing uses the whole image. **Draw background** off
   uses the person mask when available. Check the warning if segmentation fails.
2. Choose a study. **Mark styles** starts with Flow structure, Flow with tone,
   Contour, Sketch and two combinations that vary line coverage. The number of
   distinct drawings depends on the usable strokes in this crop.
   **Facial detail** and **Feature lines** compare matched pairs. A controlled
   comparison changes only strokes classified in one region. Whole strokes may
   cross its boundary. There is no synthetic glasses template. If a crop lacks
   the necessary evidence, change the study or reframe.
3. **Generate population** saves the round with its exact crop and line pool.
   Click a drawing to inspect it at larger size. **Parent** selects a breeder,
   thumbs down rejects it, and pressing either again clears that label. With
   **Compare pairs**, click the image you prefer, choose **Both** to use both
   parents, **Neither** to reject both or **Skip** to leave the pair alone.
   A pair win supplies a relative preference. Browsing supplies no judgment.
4. Choose **Evolve**. One parent produces variations of its own paths. Multiple
   parents permit crossover. The first parent stays visible as a reference.
   Counts show strokes, removals and additions relative to that reference.
   Click to inspect the artist breakdown and score. **Compare with parent**
   puts that variant beside the reference for voting. Choose **Once** to step by
   hand or pick 1, 3, 6 or 10 seconds between visible generations. The first
   change is immediate. **Pause** freezes the gallery. **Resume** or **Step**
   breeds from the highest-ranked eligible descendants. A run pauses after
   12 steps. A vote ends automatic selection. **History** lets you branch from
   earlier generations. For an archive, **Crop** starts over from its frame.
5. **Auto rounds** runs zero to five scored rounds before each visible generation.
   Zero is the default. This is independent of the clock. **Learn** ranks by the
   local utility fitted to eligible judgments. With learning off or no informative
   weights, ranking uses the fixed score. Initial controlled pairs bypass scoring.
6. **Save** publishes the reviewed paths as a native Drawing and opens **Edit**,
   **Export Drawing** or **Send to Plotter**. Check the actual pen, placement and
   approved plan before running. Studio cannot certify physical ink from an image.

**Hierarchy** shows ancestry and a separate **Saved drawings** branch. **+N**
expands a branch containing N descendant drawings. **−N** collapses the whole
branch. Empty branches have no disclosure. Members count once per generation
and a separately listed saved revision counts as its own row. In flat mode,
generations appear directly under the photo. The slider above the photo list
sets thumbnail size from 48 to 160 points and persists between launches.
**Expand all** and **Collapse all** control loaded photos. **Group by date**
adds headings and **More Photos** loads more originals. Identity follows
the exact Photo reference, even for originals with identical pixels.

## Review earlier Flow sets

Opening a saved Flow set or a Flow result keeps its original editing, comparison
and training evidence accessible. **Crop & draw** reuses its framing for a new
population. The historical checkpoint and its reports describe Flow data only.

1. **Prune** opens the frozen drawing. Click to Delete removes an entire polyline;
   Lasso selects whole intersecting polylines for Delete Selected. **Restore**
   recovers original lines. Undo/Redo retain their operation relationships.
   **Original**, **Photo**, zoom and Fit provide inspection; **Return to editing**
   exits comparison explicitly, and opening an edit clears inherited comparisons.
   Any disabled editor reports its local reason. A separate running Plotter has no
   authority over Studio line editing. There is no drawing,
   replacement or reshaping tool: every target is an exact subset of its basis.
2. **Finish pruning** declares the current kept/removed mask to be the intended
   training target. It is not a Save button: every preceding edit is already on
   disk. An unfinished edit supplies explicit correction labels only; finishing
   supplies target-membership supervision for the entire mask. Further edits create
   a new unfinished revision.
3. In **Rank**, request random sets from this round, this photo, the selected
   drawing's revisions, or the whole portfolio. Rank 1 is the favorite. Equal ranks
   are explicit ties; unranked items remain unknown. Each rank change is autosaved.
   **Neither / none worth keeping** and **Skip** are distinct retained outcomes and
   do not fabricate pairwise preferences. **Compare this set** freezes one current
   version of each included panel drawing; it does not substitute older intermediate
   masks. Random version sets deduplicate exact source/ordered-geometry/style/mask combinations, ignoring generated IDs and provenance.
   Two-item sets prefer pairs with no current judgment; when exhausted, revise a
   previous comparison or create another version. Previous comparisons reopen their
   exact presentation and latest judgment.
4. Under **Flow training**, **Fit portfolio** freezes a dataset revision, fits
   the two historical components and retains the report and compatible checkpoint.
   Activation preserves the historical model selection. Population scoring uses
   its own explicit votes and has no dependency on these checkpoints.

Photo and portfolio coverage report effective choices/comparisons, artistic rankings,
remove/keep labels and completed targets. Counts do not treat generated alternatives,
undone edits or inherited masks as new approvals. Comparison counts precede numeric
feature-degeneracy filtering; actual fit reports give usable observation counts.
The most recent fit attempt, most recent usable checkpoint and currently active
checkpoint remain distinct. Feedback changes are compared with exact frozen fit
inputs, including withdrawals, exclusions and declared grouping changes; browsing,
renaming and unrelated unlabelled photos do not make a model stale. A failed attempt
never consumes pending feedback.

The status bar distinguishes busy work, committed revision and persistence errors.
A failed mutation never reports success; it retains pending intent and reconciles
the durable library state before retrying when the commit outcome is uncertain. The
acknowledged in-memory state stays unchanged until reconciliation succeeds.
Originals, generation history and judgments are autosaved. Save promotes a
population member to the Drawing gallery. Source identity declarations and training exclusions are also retained.

In **Photos**, choose a Photo to edit its optional title, subject/session
and training exclusion. These fields replace the Curate popover and use the same
neutral metadata authority. Accepted edits drain before shutdown. Exclusion retains
images, descendants and judgments; subject identity is never inferred from appearance.
**Crop & draw…** uses the photo’s exact reference and preserves its dates and
cleared metadata. Supported PNG/JPEG sources remain authorable; raw/unsupported sources
stay browsable/exportable with an explicit authoring refusal. Photos show capture,
import-fallback or unknown date truthfully, with exact prepared Inputs and branches.
Source-free Drawings remain available in the global Drawings collection without a Photo.

**Attempts** belongs to the selected Drawing. Declared portable result snapshots,
staged raw bindings and verified current raw evidence are distinguished; snapshot or
binding counts do not prove physical attempts or ink. Stored environment is displayed
rather than borrowed from the current controller mode. Missing evidence remains
unavailable. Plotter keeps Stop accessible while Studio browses or edits.

In AdaptivePlotter, open **Execution History** in the Drawing panel or **Review Run**
after execution. Select a job-bound attempt and choose **Export Run Result** to
write its Drawing Exchange ZIP with the retained staged, interrupted or terminal evidence. It does not create a new attempt. Missing/corrupt evidence
produces a visible refusal while recovery and possible-ink facts stay retained.

The retained drawing browser in **Photos** and **Drawing** offers **Import Result** and export of an exact mounted result. The read-only inspector shows job/attempt identity, recorded frontiers,
missing reasons and separately attributed annotations. Open an original image
explicitly to preview it; unsupported or oversized previews keep the retained
original available for export. Unknown annotations do not invent a physical
interpretation. A returned result cannot authorize local retry, redraw or model
activation. Existing sealed snapshots are immutable.

## What the artist learns

Each genotype is a sorted set of whole path IDs in a single immutable pool.
The phenotype is the corresponding ordered list of centerlines, drawn with one
opaque pen. An observed rim can survive unchanged across the entire lineage.
No operation after parent selection may add a path outside the union of its
parents. A single-parent branch can only lose marks. To recover discarded
detail, return to an earlier generation and branch from a richer parent.

Only explicit decisions train the local preference model. Excluding a photo
removes its examples from future fits without erasing history. A saved or
edited Drawing retains its own provenance. Edits never retroactively change
the population's training targets.

### Research basis

- [Sims, Artificial Evolution for Computer Graphics](https://karlsims.com/papers/siggraph91-backup.html)
  used perceptual selection to explore procedural images. Here the operator
  can select several breeders and retain an unchanged reference.
- [Secretan et al., Picbreeder](https://pubmed.ncbi.nlm.nih.gov/20964537/)
  explored branching from existing images. Here previous generations stay
  available, even when a later branch loses the likeness. This implementation
  uses local stroke sets instead of evolving neural networks.
- [Mouret and Clune, Illuminating search spaces by mapping elites](https://arxiv.org/abs/1504.04909)
  motivate diversity in the initial gallery. An earlier family quota could
  preserve unwanted styles. Selection now ranks eligible offspring directly.
- [Koyama, Sato and Goto, Sequential Gallery](https://staff.aist.go.jp/m.goto/PAPER/ACMSIGGRAPH2020koyama.pdf)
  study choices in a gallery to reduce burdensome design queries. Studio
  combines simultaneous inspection with paired decisions. It does not implement
  the paper's Bayesian plane search.
- [Style and Abstraction in Portrait Sketching](https://studios.disneyresearch.com/wp-content/uploads/2019/03/Style-and-Abstraction-in-Portrait-Sketching.pdf)
  reports preferential reduction of detail by artists. This motivates a test
  with face-classified marks thinned while the surrounding and feature strokes
  remain identical. The classification can be wrong, especially in a rotated
  crop or with strong glare. The test does not presume the preferred outcome.
- [DiPaola's Evolving Darwin's Gaze](https://www.darwinsgaze.com/artwork.php)
  illustrates the difference between targeting resemblance and exploring
  alternative portraits. Fixed scoring here measures only visual and path proxies.

### Implementation and experiments

`PortraitImageAnalyzer` prepares one oriented source with face and person
evidence. `PopulationMarkField` derives shared tone and region fields on the
selected crop at a maximum of 320 pixels. `PopulationArtist` supplies the
dispatch, title, path budget and three initial inclusion fractions. To add a
family, implement a field method, return drafts through `finish`, register the
case and test normalization, travel order, blank input and archive decoding.
Persisted layer names and the pool's own order keep historical indices stable.

- **Flow structure** uses observed contrast and continuity along ridges.
- **Flow + tone** adds tensor-guided streamlines to a subset of observed Flow
  structure. The two layers share one orientation field and trace pass.
- **Contour** and **Sketch** call the existing luminance contour and
  difference-of-Gaussians centerline kernels on that same crop.
- **Contour coverage** and **Flow + coverage** preferentially fill uncovered
  areas with supported contours and sketch lines. The second starts with
  observed Flow feature lines. Neither constructs a glasses template.

Stippling, wave, facet and generic engraving layers remain decodable for
historical studies. Pools lacking a field-space width are review-only. Existing
native Drawings still open. No prior line IDs are reinterpreted.

### From candidate geometry to the machine

Before indexing, Studio measures paths in the Drawing field, 100 units tall
with width set by the crop aspect ratio. The single nominal stroke width in
this field defaults to 0.4. The geometry pass trims repeated collinear ink,
splits without bridging, skips redundant samples below 1% of that width and
requires a whole stroke at least one width long. It suppresses overlapping
near-parallel runs within 15 degrees and 1.5 widths of centerline spacing.
Crossings are allowed. A precomputed conflict graph prevents combinations
from reintroducing overlapping strokes. If the graph exceeds its work budget,
the same predicate admits individual whole paths. Save checks the geometry
again and refuses invalid ink without modifying the reviewed drawing.

At final placement AdaptivePlotter checks the immutable wire schedule against
the last completed controller configuration. Each population stroke must span
at least one configured motor step in X or Y using cumulative serialized moves,
including paths that return to their start. Missing or invalid axis readback
blocks approval. Checks repeat before baseline effects and dispatch. This is
a necessary representability check. It cannot establish contact, mechanical
accuracy or physical separation for a particular nib on paper. A field width
is independent of millimeters. A small placement can still merge details.
Unknown physical width remains valid.

### Selection and scoring

Mark styles samples up to six distinct sets. Controlled studies present up to
three pairs. Facial detail varies the face-classified subset, feature lines
substitutes Flow for a different feature treatment. Each pair's left/right
order is seeded. These are within-photo contrasts. Long strokes can cross a
region boundary, and greater ink can itself affect preference. Neither leading
a comparison nor matching a diagnostic establishes better portrait quality.

When more bases qualify than fit, controlled studies shuffle the eligible
styles by seed before forming pairs. The unscored gallery also samples by seed
if more than six candidates are available. The first human-directed generation
prioritizes selected parents whose paths have yet to enter an accepted child.
A selected specimen can survive intact if crossover keeps failing. Only the
first selected reference is protected through subsequent automatic selection.

Evolution alternates regional and spatial cuts, assigning a whole line to its
sampled region or midpoint tile. Mutation removes a local patch with a target
of 2.5–10% of strokes. It favors keeping salient lines and reserves a strong
stroke in each occupied feature tile when other choices exist. This is a
coarse spatial heuristic. A pupil can still disappear. A clock step ranks
changed descendants from the last displayed generation and uses at most the
original number of breeders. Reference copies are excluded from this ranking.
A sparse pool may produce fewer than six drawings. A one-line parent has no
distinct nonempty subset and cannot evolve alone.

Each scored round considers up to 18 drawings and retains up to six including
the protected reference when applicable. A 12 × 12 grid integrates sampled
length along each polyline. The fixed score is

```text
  0.38 feature coverage + 0.30 overall coverage + 0.32 length-weighted salience
− 0.18 crowding − 0.08 face ink share − 0.06 min(1, stroke count / 4000)
```

Coverage uses occupied pool cells as denominator. Without feature evidence the
feature term uses overall coverage. Crowding counts ink above 0.7 normalized
length per tile. The weights have no calibration against judgment or plot time.

The optional local ranker uses direct positive and negative votes and pairwise
feature differences under a regularized logistic loss. Features include ink
share by family and region, a 6 × 6 density map, straightness, vertical travel,
coverage, salience and lift burden. A relative win produces one difference row.
Both and Neither give direct labels. Skip, automatic steps and saves give none.
Correcting the same pair supersedes its earlier comparison. Comparisons against
different opponents remain separate. The fit takes 24 full-batch steps with
weight decay. An informative model supplies the ranking utility, with the
fixed score breaking ties. Weights and observation count are frozen with the
search. The earlier Flow model has a different feature space and remains
associated with its historical evidence. No generalization result is implied.

### Durability and evaluation

The existing Drawing Library stores `adaptiveplotter.portrait-population/1`
navigation rows with exact Photo reference, crop, root and previous generation.
Two content-addressed assets store the ordered pool with analysis evidence and
the search with its survivor lists, scores' component metrics, seed and parent
IDs. Children reference the same pool. A branch records which review event IDs
existed when it was created. Only the selected pool needs to be opened.
`adaptiveplotter.portrait-review/1` records the offered order, feature vectors,
dated actions, exact targets and saved Drawing references. A save and its event
commit atomically. The native producer binds the member, pool digest, crop and
generation. Edits produce immutable native children. No plotter operation is
part of generation, review, retention or fitting.

For a prospective evaluation, reserve unseen people and lighting conditions
before tuning. Sample crops with and without glasses. Randomize pair sides and
compare the fixed score, learned utility and unscored panels at equal review
budgets. Record time to first keeper, the fraction of panels with no keeper,
repeat-vote agreement, strokes and pen travel. Report per-person results and
separate ties, skips and rejections. Hold out all versions of the same original
and connected subject/session groups. Inspect physical output separately before
treating microstroke density as a reliable proxy for ink.

### Local performance checks

Run a single-crop trial on a local image with

```sh
PORTRAIT_POPULATION_IMAGE="/absolute/path/to/photo.jpg" swift test -c release --no-parallel --filter PortraitPopulationBenchmark
```

This opt-in test creates a disposable Library. The first panel timer begins after
photo retention and includes analysis, mark construction, the Library commit
and vector preview preparation. The restore step reads the stored pool, verifies
the exact member order and geometry indices, then branches with learning and
three automatic rounds enabled. It records retention separately. The one-image
trial supplies synthetic votes only within its temporary Library.

Measure release builds on the target machine. Debug geometry validation has
a substantially different cost. These measurements exclude display compositing
and physical plotting.

Run the focused suites with `swift test --no-parallel --filter 'Population|SidebarCollapseTests|FlowExplorationTreeTests'`.
Opt-in offscreen shell checks use `PORTRAIT_NATIVE_AX_CHECK=1` and
`--filter PortraitStudioShellTests`. They use a disposable catalog, fake driver
and fake destination.

### Historical Flow reports

Earlier Flow Edge recipes use spacing, minimum line length, simplification,
tone density, coherence, edge threshold, rectilinearity, tone support, structure
support, evidence scale, seed irregularity and angularity. Their optional mark
recipe includes wave, polygon, loop and scale coordinates. Frozen historical
drawings remain readable with their original geometry.

The fitted artist has two components:

- **Drawing preference:** regularized Bradley–Terry logistic utility over recipe,
  photo evidence and actual output geometry. Rankings train score differences.
  Features include quadratic parameter terms, photo interactions, stroke/path
  burden, straightness, turning and spatial coverage of the exact retained mask.
  Two differently pruned versions of one recipe therefore have different features.
- **Line deletion:** regularized logistic prediction using stroke geometry,
  sampled image evidence, landmark-relative support, local neighbors, recipe and
  photo interactions. Explicit remove/restore decisions and completed target masks
  supply direct supervision. Explicitly ranked masks on the same exact basis also
  train pairwise aggregate stroke utility. Comparisons across different bases
  cannot identify which deletion caused a preference and do not supply this loss.

A choice made to refine is weaker evidence than an explicit artistic ranking.
Only the chosen item is compared with the offered alternatives; no ties among
unchosen items are inferred. Ranked lists are weighted per presentation rather than
pretending all their pairwise comparisons are independent judgments. Observations
are reweighted by source-group burden. Single-source observations receive equal
aggregate group weight; arbitrary cross-photo comparisons do not guarantee exact
balance between their source groups. Generated model removals are proposals,
not human labels, until corrected or explicitly completed as a target.

The version-two implementation uses 153 drawing features and 106 stroke features with fixed
normalization. Photo interactions matter: additive photo features alone would
cancel when comparing two drawings of the same photo. These are small generalized
linear models, not a trained image encoder or a claim of complete artistic
understanding. The model can select Flow Edge constructions and exact subsets;
it cannot invent a line absent from the generated basis.

The score-difference formulation follows the
[Bradley–Terry preference likelihood described by Park et al.](https://proceedings.mlr.press/v37/park15.pdf).
[Regularized logistic regression](https://scikit-learn.org/stable/modules/linear_model.html#logistic-regression)
and [grouped evaluation](https://scikit-learn.org/stable/modules/cross_validation.html)
provide the statistical basis; the runtime implementation is local Swift and does
not require Python, a cloud API, pretrained weights or network access.

## Historical Flow fitting, evaluation and deployment

Train freezes an exact feature-only task before fitting. It pins canonical human
feedback, exact feature/label bytes, producer receipts, extractor and trainer versions,
recipe, curation, seed/configuration and group/split assignments. The fitter reads only
that manifest's dependencies; it does not look up a current UUID or re-extract geometry.
Later edits or grouping/exclusion changes affect only future fits. Missing, corrupt or
unsupported frozen dependencies produce an unavailable result, not regeneration.
There is no additional setup, width declaration or required field.

The coverage display and freeze use the same effective-supervision resolver. Explicit
rankings, partial ranks, Neither and Skip remain distinct; unranked is unknown. Choose
records only the selected direction against offered alternatives, not loser-versus-loser
judgments. Remove/Restore and Finish pruning retain their existing explicit-label rules.
Choose/prune retains the requested Drawing first, then commits canonical feedback and
navigation atomically; acknowledgement waits for both. A failed feedback phase can leave
that explicitly requested Drawing retained without claiming a saved judgment. Rank
retains features and optional display previews, not compared Drawing geometry. The
portable training task excludes those previews, source photos and the UI portfolio view.

Connectivity is frozen across every source before exclusions, including unlabelled
bridges: exact encoded-source-byte identity and connected declared subject/session
groups stay together. Equal decoded pixels across different encodings are not established
as equivalent here. Three or more groups reserve a deterministic held-out subset;
smaller fits remain experimental. Comparisons crossing the split are excluded. Source
counts, observation counts, training loss, held-out loss and baseline loss remain separate.
Mostly one person's photographs cannot establish generalization to new subjects.

A missing component remains inactive. In particular, remove-only corrections do
not create a deletion classifier by labeling all untouched lines as positive.
The user must provide keep evidence through Restore, a completed target, or
attributable ranked mask alternatives. A preference-only checkpoint can recommend
results while leaving every generated line available. If neither component can be
fit, the report is retained without a deployable checkpoint.

The retained fitting configuration includes trainer/renderer/feature/recipe
revisions, regularization, iteration limit, convergence tolerance, seed and the
inference policy. Training uses L2 regularization 0.015, at most 700 full-batch
iterations and gradient tolerance 1e-7. Checkpoints bind the ordered digests of
training examples and rankings rather than duplicating the complete dataset in a
second giant JSON allocation. The frozen task reader and local trainer accept up to
ten million logical feature values and 20,000 comparisons or deletion observations.
Examples that share verified stroke features reuse the same backing storage. If a
selection exceeds the limit, the full portfolio remains available for a smaller fit.

Deployment proposes removal at probability 0.65 or above. If that would remove
every line, it retains the line with the lowest deletion probability, breaking
exact ties by original order. Probabilities, threshold, policy and checkpoint
identity are retained with the proposal. The ranker evaluates the actual masked
output; it recommends a result without deleting the exploration alternatives.
Cancellation returns no new active model. Invalid or incompatible checkpoints
are refused before activation. Archived version-one checkpoints remain readable
with their original identities and reports, but require a new fit for version-two
inference. Reopening a portfolio never relabels or rerenders its old artwork.

Deletion reports retain precision/recall and correction rate for the actual
deployment threshold and nonempty safeguard, alongside the keep-all correction
baseline where held-out direct labels exist. Reports also show explicit remove/keep
counts separately for training and holdout; old reports without these fields display
unknown coverage. A checkpoint remains experimental unless both heads improve their
holdout losses, the deletion holdout includes both classes, and deployed correction
burden improves on keep-all. A remove-only holdout cannot measure false deletions.
Pairwise and binary log losses measure prediction, not physical ink or artistic acceptance. A successful fixture fit and
activation prove the complete software loop; a human preference improvement still
requires held-out human judgments. Validation-fixture portfolios are visibly marked
and cannot masquerade as the artist's real preferences.

Fit readiness means the saved feedback can supply an optimization objective; it
does not mean the fitted model will be useful. The October 31 genuine-feedback copy
fit proposed none of the 78 intended removals on its only completed 306-stroke target,
matching keep-all even in sample. More unlabelled generation cannot fix that evidence
gap. Complete intentional pruning targets and rank alternatives on additional photos,
then compare correction burden on excluded groups. The exact diagnostic and its
limits are recorded in [Current Evidence](CURRENT_EVIDENCE.md).

## Drawing Library format and durability

The Drawing Library uses SQLite schema 12 (`adaptiveplotter.drawing-library/1`)
for transactional metadata, and `objects/sha256/<digest>` for immutable assets.
Copy the entire closed directory to back it up. The database alone omits its objects.

One writer owns publication and restart recovery. The app verifies its selected
catalog before writes and refuses authoring when the Flow graph fails admission.
Generated drawings retain bounded private closures in the shared object store.
Closing or navigating does not evict durable history. Older pre-CAS closures
remain readable on selection. Missing or corrupt geometry stays unavailable.

One live Flow graph has one session header and a unique order within each history
category. Multiple session headers can also mean overlapping history ordinals.
Deleting just the extra headers does not repair those ordinals. Reconciliation
requires closed catalogs with resolved publication journals and at most one
compatible Flow graph. Archive conflicting graphs before selecting one to keep
active. Catalog Photos, retained Drawings and canonical assessments have separate
identities from Flow navigation.

A curated `.flowphotos` folder contains `photo-collection.json` and original bytes
at `images/<sha256>.asset`. Its schema-one entries retain names, image hashes/sizes,
original JSON provenance and optional known acquisition-session keys. Loading
checks bounded counts/sizes, safe paths, image decoding and all hashes. Import is
one atomic source-only transaction, deduplicated by exact image hash and idempotent
on retry. Existing sources, names, grouping, selections and judgments are preserved.
The original manifest is retained as a hash-addressed portfolio object, so the
source collection is not required after import.

## Drawing exchange and physical evidence

**Export Drawing** writes the immutable revision and its required dependencies as
a Drawing Exchange ZIP. See [Drawing Exchange](DRAWING_EXCHANGE.md) for the
carrier, optional physical width and exact-reference rules. Use a full Library
backup to preserve training data.

Placement and explicit **Draw** happen in AdaptivePlotter. The raw DrawingEvidence
archive owns execution, possible-ink and no-redraw authority. Selecting, editing or
exporting in Studio does not issue physical effects. See [Send to Plotter](#send-to-plotter)
and the [hardware runbook](ATTENDED_HARDWARE_RUNBOOK.md).

## Recover historical photos and plotted drawings

From the repository, run the converter with a new output directory. The default sources are the
old Portrait Library SQLite catalog and the adjacent DrawingEvidence archive in Application
Support. Include the Flow portfolio to recover its photos and their acquisition metadata.

```sh
python3 Scripts/convert_historical_drawings.py "$HOME/Documents/Recovered Drawings" \
  --portfolio "$HOME/Documents/Flow Edge Portfolio.flowportfolio"
```

Open the resulting `DrawingLibrary` directory with Studio's existing `--library` launch argument
after quitting that Studio instance. In **Photos**, select a photo to browse its prepared inputs and exact
drawings, or use **Drawings** for the full list. Expand **Historical plot runs** on a recovered
drawing to inspect recorded status, stroke counts and operator no-ink confirmations.
Choose the top-row **Send to Plotter** to send the selected revision.

The default selection includes all source photo occurrences, catalog drawings associated with
execution or possible ink, and the saved transfers. The adjacent `conversion.json` maps the old
IDs to current Photo and Drawing refs and indexes the copied raw evidence by run ID and digest.
The `Plot Photographs` folder contains viewable PNGs of retained live terminal frames from
linked runs. The report records each original frame digest and capture reference.
Quarantined runs retain their original reason. An interrupted attempt may have no terminal
record. Only the recorded ink-verified frontier supports a verified stroke count.

Use `--drawing ID` for an additional catalog drawing or Flow candidate or pruning revision, `--all-drawings` for
all stored candidate programs and nonempty Flow pruning revisions, `--photo-library DIRECTORY` for another catalog's photos, or
`--package FILE.portraitdrawing.json` for a frozen Flow export or line edit. These options are
offline imports into a fresh directory. Existing libraries, portfolio journals and evidence
stay at their original paths. Fully removed drawings appear in the report as
empty masks. A missing preparation stays explicitly unavailable.

### Recover an existing artist portfolio

For the two catalogs created by the earlier apps, quit both apps and reconcile
their contents into a new directory. Then recover the original Flow Edge
decisions against the photo and drawing references from the first conversion.

```sh
recovery_dir="$HOME/Documents/Studio Catalog Recovery"
app_data="$HOME/Library/Application Support"
python3 Tools/DrawingExchange/reconcile_catalogs.py \
  --authoritative "$app_data/PortraitStudio/DrawingLibrary" \
  --received "$app_data/AdaptivePlotter/DrawingLibrary" \
  --output "$recovery_dir/DrawingLibrary"
swift build -c release --product HistoricalDrawingImport
python3 Tools/DrawingExchange/recover_flow_learning.py \
  --archive "$HOME/Documents/Flow Edge Portfolio.flowportfolio" \
  --references "$HOME/Documents/Recovered Drawing Archive/conversion.json" \
  --library "$recovery_dir/DrawingLibrary" \
  --importer "$(swift build -c release --show-bin-path)/HistoricalDrawingImport" \
  --receipt "$recovery_dir/flow-recovery.json"
```

The recovered library includes the original choices, rankings and stroke edits.
Studio uses those decisions in its current training inputs. The original fit
reports, checkpoints and their frozen training documents retain their original
bytes and provenance. The importer also freezes the recovered decisions, fits the
current trainer and verifies that the task reopens. The receipt identifies the new
fit. The artist controls activation in Studio. Open a recovered library with
`--library`. The
importer’s `--export-flow-history LIBRARY ARCHIVE_ID NEW_DIRECTORY` command
recreates the original portfolio from the recovered catalog. Use the archive
ID in the recovery receipt.

## Offline curve judging experiment

The offline portrait curve tool creates matched native drawings at an exact stroke count from a registered photo and Flow Edge guides. Its expanded head can shorten, move or originate curves. A separate local review session saves blind preferences and exports examples for fitting the head. See the [curve model and judging workflow](../Tools/PortraitCurves/README.md).

## Historical research and baseline

The tag `portrait-studio-baseline-2026-10-11` remains a reproducible reference for
Flow Edge, Contour and Sketch renderer outputs. `make portrait-baseline-check`
checks those frozen kernels; it does not restore their old UI. Earlier SwiftSketch
feasibility, face-framing comparisons and sparse-surface exercises are recorded in
[Current Evidence](CURRENT_EVIDENCE.md). Their existing libraries and signed bundles
remain historical evidence. The current Flow Edge workspace does not launch their workers or
route new authoring through their separate Artists, Review or Save Drawing flows.

Native layout regression checks run with `make native-layout-test` (also included
in `make journey-test`). The bounded-workspace fixture covers all authoring stages
at both sizes, including fresh ranking pairs and pruning canvas bounds. Production
hosts retain the minimum-size and larger-size geometry, photo/branch scrolling,
workspace identity and render-count checks; shared sidebar OCR runs once per size.
These owned offscreen windows do not establish attended interaction or camera use.
Set `PORTRAIT_NATIVE_AX_CHECK=1` only on an AX-capable test host to include the
native accessibility interaction checks. `make quick-test` excludes these native
journeys; use both targets when changing Portrait layout.

Run `make drawing-architecture-test` after changing package dependencies. It
passes SwiftPM's evaluated manifest to the dependency contract test, retaining the
Drawing and artist transitive-closure assertions without a nested SwiftPM process
inside the normal unit suite. `SWIFT_FLAGS` applies to its Swift test invocation.
