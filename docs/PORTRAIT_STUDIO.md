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

## What can draw in Studio?

There are three starting points in **Drawing**. Each can produce an ordinary
Drawing for the same editor, export and plotter handoff.

| Action | Input | Output and feedback |
| --- | --- | --- |
| **Generate population** | Current crop and one of seven studies | Explore combinations of marks, evolve and save individual winners. Explicit eligible votes update a preference model for this photo. |
| **Prompt Codex** | Instructions and a blank field or prepared crop | Review the compiled result before saving. A compatible just-saved photo result can be compared with a matched Flow drawing. Each remote request needs consent. |
| **Author Stroke** | Text or a local .stroke file | Check and save a source-free Drawing. Diagnostics identify invalid input. |

**Artists** selects a study by the marks it can use. The catalog has fourteen
live entries. Seven trace pixels, five transform another source's strokes,
SwiftSketch predicts curves locally and Flow extension varies endpoints during
evolution. A study can use several sources. Selecting an artist does not guarantee
a solo drawing or that every member will include its strokes. Four older IDs
remain readable in existing records. The separate **Redraw** command requires a
supported saved Flow recipe and its source. Editing a drawing does not imply
that its producer supports regeneration or learns from the edit.

## Author a Stroke drawing

In **Drawing** or **Photos**, choose **Author Stroke**. Type in the scratch
editor or choose **Open .stroke File…** for an existing source. Choose **Check
and Save** to validate and retain a new source-free Drawing. Correct a reported
line and column in the editor and try again. Diagnostics identify the stroke when
available. Malformed UTF-8 appears as replacement characters in the editor.
The first validation uses the exact file bytes so its diagnostic points to the
original source. A validation failure leaves the Library and current selection
intact. Closing during a save cancels a request still waiting for the Library.
A save the Library has already accepted can finish after the editor closes.
If a save reports a Library error, **Retry Save** uses the same save intent.

```text
FIELD 100 100
STROKE 10 10 50 85 90 10
STROKE 30 40 70 40
```

The first line sets field width and height. Every following stroke gives pen-down
X Y pairs in path order, from the lower-left origin with X to the right and Y up.
To close a stroke, give its first point again as its last point. Studio supplies
its black reference style with nominal line width 0.4 and leaves the physical
pen width unknown. Stroke files have a 4 MiB input limit. See the full
[Stroke v1 syntax and limits](DRAWING_EXCHANGE.md#stroke-v1-authoring-text).

The saved Drawing uses the normal Library preview, **Edit** and Done controls.
Each membership save retains an exact parent. That parent carries the successfully
submitted source in its producer receipt, including original spacing and line
endings. **Export Stroke** writes canonical v1 text for a supported selection.
Reimport gives the paths in the same order and direction under Studio's Stroke
style, with fresh program and stroke IDs. Use **Export Drawing** to preserve the
exact revision, source receipt, ancestry and pen style. It also handles Drawings
whose styles, roles or size cannot be represented by Studio's Stroke export.

**Send to Plotter** prepares the exact retained revision in AdaptivePlotter.
Stroke validation checks the artwork in its authored field. AdaptivePlotter
reports placement and controller-resolution requirements at the chosen size in
its Drawing preview and Draw readiness.

## Prompt Codex for a Stroke drawing

In **Drawing**, frame a photo and choose **Prompt Codex** in the top bar.
Check the grayscale **Current crop** preview. From an open population, Studio
uses that generation’s exact analyzed crop. No previous drawing is required.
Opening or cancelling the prompt leaves the saved drawings and photo variants
unchanged. **Save Drawing** retains the prepared crop together with its result.
With private retention enabled, an unsaved attempt can still include private
crop evidence. This does not add a variant to **Photos**.
Choose **Blank field** instead to draw without sending a photo.

For an existing variant, select it under **Photos → Photo variants**, open
**Prompt Codex** and select that variant as the input. A selected photo-backed
Drawing can also supply its exact variant. Studio uses the crop’s field. Blank
starts at 100 × 100 field units unless you choose a target from Prepare. The
original photo stays in the Library. Only the approved prepared raster is
attached to a photo request.

Enter the drawing instructions and, optionally, the intended height in
millimeters. When the exact selected Drawing has a returned device
preparation, **Use target from Prepare** offers that prior observation,
including field, physical size, and whether the resolution came from
simulation or controller readback. Studio offers this option only when
AdaptivePlotter can return the exact bounded local evidence from Prepare.
A placement-only response carries no device context. Prepare the new drawing
independently in AdaptivePlotter.

Before **Generate**, read the remote processing disclosure and allow that
submission. Private corpus retention is independent. **Cancel** stops
waiting for the response and prevents a late result from replacing the
current selection. A parsing or compiler refusal shows its diagnostics.
**Correct Once** sends the exact refusal and diagnostics along with the
original submitted context after separate approval. Studio offers one
correction per draft when the exact refused text and diagnostics fit the
submission limit. If they exceed the limit, the draft shows the diagnostics
and the size limit. Private retention can preserve the exact refused response
when it was enabled for the attempt.

A compiled result uses the Studio renderer. **Save Drawing** opens it in
the same editing, source overlay, and export workflow as other retained
Drawings. **Retry Save** uses the same compiled drawing and retention intent.
Enabled private corpus capture can hold the attempt, exact output, and
compiler observations. If you select a target from Prepare, private retention
also pins the prior authored geometry, options, placement and Drawing
identity so the verified plan from Prepare can be reproduced. This evidence
stays local. Remote submission includes only the disclosed drawing
constraints. The corpus groups the prior artwork with the new attempt,
including when the new input is blank. If the prior artwork has no verified
retained occurrence, the connected group is available for inspection only.
Closing an unsaved compiled draft records the private
attempt as cancelled, with the compiled program preserved when retention
permits. The portable producer receipt records model and profile identity.
The ordinary photo-backed Drawing Exchange still includes its verified
source dependencies.

For the just-saved selected photo-backed result, while its exact crop is
still loaded in the Studio session, **Save matched Flow and compare**
creates a second retained Drawing from the same prepared crop, field, requested
size, historical target when selected, and shared stroke and point ceilings.
Studio shows A and B in randomized order with the same appearance and
renderer. You may recognize artwork that you saw before the comparison.
Your selection or **Skip** is recorded separately from any model judgment.
Choose or skip to reveal the model outcome and reopen the private corpus.
If you close first, the private corpus can preserve a completed assessment with
the human judgment still unanswered. A pair missing an exact native or Codex attempt stays available
for inspection only in the private corpus.
After choosing or skipping, open either side for editing or preparation.
**Ask Codex to judge** requires its own authorization to send the ordered
reference images. A failed request, explicit abstention, and unanswered
presentation are distinct evidence.

Studio uses the OpenAI-signed Codex CLI bundled with the ChatGPT app and the
`gpt-6.2-astra` high-reasoning profile. It verifies the running executable and
the restricted configuration before sending artwork. Saved Drawings record
the CLI version reported by that process. Build 0.178.0-alpha.5 is verified for
read-only login reuse. A new build needs review because the CLI does not
report whether it can disable automatic token refresh. Studio verifies the
bundled signature before launch and the running code before submission. This
uses the standard macOS installation in `/Applications`. Studio checks
ownership and POSIX mode bits and relies on that path's effective write
permissions being limited to the current user, root and macOS administrators.
Studio does not evaluate additional ACL grants.

Studio reuses the existing ChatGPT sign-in from the CLI's standard file-backed
store in your macOS home directory. A private temporary Codex home gives the
signed CLI a read-only reference to its existing login file. Studio never opens
the file. The CLI runs with Studio's settings in a temporary directory, with
tools, project context and persistent session history disabled. A login that
needs renewal must be refreshed in Codex. API-key accounts, Keychain-only
sign-ins and custom CLI homes are outside this route.

The CLI may contact its hosted service for account routing before the drawing
turn. The drawing request may have reached the service by the time you cancel.
To start a new sample, close the draft and explicitly approve the new
submission. **Retry Save** is local and sends no model request. See
[current evidence](CURRENT_EVIDENCE.md#studio-codex-authoring-and-matched-comparison-2026-12-15).

## Edit a retained Drawing

In Portrait Studio, open **Photos** and choose **Drawings**, or select a photo
and follow its prepared inputs to their drawings. A photo can have zero or more
drawings. Photo rows show their images and drawing rows preview their strokes.
Titles are optional. Titles and training annotations belong to the catalog. The original pixels,
date facts and photo identity are immutable.
Studio restores the selected revision by its exact reference.

Select a retained drawing and choose **Edit**. **Click to Delete** removes a
whole stroke. **Select / Lasso** selects strokes for **Delete Selected**,
**Move Selected**, or **Reshape Selected**. Select one stroke to draw its
replacement. **Add Stroke** records a new path drawn inside the page. **Restore**
opens stroke membership from the current revision's restorable geometry.
**Undo**, **Redo** and **Restore All** remain local until **Done**.

**Original** shows the opening drawing. **Source Photo** aligns the artwork to
its verified retained photo and crop when that evidence is available. Both
comparison views preserve the current edit draft. **Stretch Artwork** changes
the field dimensions and remaps its points in a separate child revision. Apply
stretch to a clean draft. Save or undo it before further path editing.

**Done** saves an immutable child with its exact parent reference. Moved,
reshaped and stretched strokes keep their IDs. Added strokes receive new IDs
and unchanged strokes preserve their paths. An unchanged draft reuses the
opening revision. A saved drawing needs at least one stroke. **Parent Drawing**
and **Child Drawings** open retained related revisions. The editor accepts
missing nominal pen width.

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
plotter's Drawing panel. Use **Size** in AdaptivePlotter to change the physical
placement and prepare the same authored paths again. **Redraw at Size**
generates a new Flow Edge drawing from the selected drawing's exact retained
photo, analysis crop and recipe at the requested physical dimensions. Enter the
height. Studio derives the width from the retained crop and starts with the
drawing's recorded height, or 100 mm when it has no prior intended size. A
verified stroke edit can redraw from its original Flow recipe. Studio verifies
an exact retained recipe by reproducing the saved drawing when needed. It
checks the retained crop and every recipe ancestor on each redraw, including
when it reuses a prior geometric verification. A redraw requires the source
and lineage to remain accessible. A retry before durable Library admission
rechecks those exact dependencies. The Library reconciles a durably admitted
save to its original child, including when the commit response was interrupted.
The artist uses declared pen width to set spacing and minimum detail. Studio shows when that
width is unavailable. Regeneration can then produce the same stroke geometry.
A successful redraw becomes a new Library child of the selected drawing and uses
the same retained input. Cancel preserves the current selection. A Library
save already admitted can finish. AdaptivePlotter determines actual placement
and feasibility when preparing the child's requested dimensions. Window resizing repaints the
current drawing. Opening a Drawing Exchange document in Studio selects the
imported revision in Drawing.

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

1. Click a photo in **Drawing**. You can open an original with zero drawings.
   The image appears as soon as it decodes. Framing and generation become
   available when analysis finishes. If the original is unavailable, use
   **Retry photo** after restoring it, or choose another photo.
   Choose **Face**, **Whole photo** or **Custom**.
   Drag a new rectangle, move it from inside or resize a corner. **Previous** shows
   thumbnails of that exact photo's earlier crops, including older Flow sessions,
   with their background setting. The draft stays local until generation. Without a
   detected face, automatic framing uses the whole image. **Draw background** off
   uses the person mask when available. Check the warning if segmentation fails.
2. Open **Artists** and select a source to see its role, input, runtime and
   compatible studies. Click a study to return to the crop with that study
   selected. Opening Artists pauses playback. Starting another study leaves
   the previous session in **Evolution history**. You can also choose a study
   directly beside the crop.
   The app starts with **Style auditions**. This study varies line style and
   detail before the first birth. It uses native artists on a single crop.
   **Mark styles** compares native marks and coverage. **Flow variants** adds fine
   and broad tracing. **Line variations** changes the geometry of existing strokes.
   **Model studies** runs the installed SwiftSketch CPU worker. If the worker is
   unavailable, choose a native study. **Facial detail** and **Feature lines**
   need usable face regions. They start with matched pairs that change only
   strokes classified in one region. Whole strokes may cross its boundary.
3. **Generate population** saves the exact crop and shared line bank. The gallery
   shows up to six survivors. **Kill** removes a drawing from the gallery, future
   comparisons and breeding. During playback, **Kill** keeps the clock running.
   A replacement favors missing styles and strokes unlike the remaining cards
   and the rejected drawing. With no reserve, the next birth advances immediately
   within the run limit. In a paused gallery an empty slot waits for a birth.
   **Removed** lists the rejected drawings.
   **Undo kill** puts a drawing back in view and restores any earlier preference.
   A saved copy in the Library survives a kill. Killing the last survivor requests
   one new drawing from the same crop bank. If that fails, undo a kill or try **Step**.
   In Style auditions, **Keep & next** explicitly approves unjudged survivors
   in view and rotates the gallery. This preserves prior A/B choices. Repeat as
   often as useful before starting evolution. Use **Resample** to see more cards
   without voting.
4. **More drawings** shows the other survivors. **Resample** rotates them into
   the gallery without creating a generation or recording feedback. Both actions
   pause playback. **Evolve** adds one drawing immediately and then one per tick.
   The new drawing is marked **Updated**. Each birth fills a vacancy or rotates
   one card out of view. All survivors remain eligible to mate, including those
   outside the gallery. One survivor can mutate alone. **Pause** preserves progress.
   **Resume** continues the run. **Step** adds one drawing and stays paused.
   Choose **Manual** or an interval of 1, 3, 6 or 10 seconds. A run pauses at the
   displayed step limit. **Evolution history** lists sessions for this photo.
   Open a session to resume its latest generation or inspect an earlier step.
   Reopening uses the stored order with rejected drawings filtered out.
   Resampling is local to the current view.
   For a review-only archive, **Crop** starts a checked population from its frame.
5. **Train A/B** asks which drawing you prefer. Choose a drawing or press **A**
   or **B**. Both stay eligible. **Skip** or Space retires the question without
   training. With no response, a new question appears after 10, 20 or 30 seconds.
   An unanswered question can return. The last remaining unanswered pair stays
   available. Use **Hold** or **H** to stop the timer. **Previous** recalls the
   last question and holds it for inspection or correction. Answering restarts
   rotation. Skipping a recalled question leaves its earlier answer intact.
   **Evolve on timeout** also breeds one drawing per timeout up to the run limit.
   Entering review during playback enables this option. Answering or skipping
   the last distinct pair can request a birth to continue. In the initial
   audition this requires opting in to evolution. Reopening a fully reviewed
   generation alone never triggers a birth.
   **Compare source** lets you judge a scored drawing against its fixed original.
6. The training row shows eligible examples, informative comparisons, the
   smoothed preference for denser drawings when available, and the scoring policy
   for the next step. Studio learns separately for each exact Photo. Different
   crops of the same Photo share its votes. Excluded photos retain their judgments
   outside the fit. **Fitness** plots current scores against stroke count for
   the gallery. The line varies only the first card’s stroke count and holds its
   other features fixed. A drawing with different geometry can fall far from it.
   During A/B these dots continue to describe the gallery. The card detail view
   retains the historical score at creation.
   **Adaptive** starts unscored, then uses one round when a preference signal
   exists. It adds a round at 4, 12, 24 and 48 comparisons with different measured
   features. The playback limit is 12 replacements per round, with a minimum of
   12 and a maximum of 60. The limit is fixed at playback start so a correction
   that changes the fit cannot shorten a running session. These are effort settings. They do not estimate
   predictive accuracy. To set 0–5 rounds yourself, turn off **Adaptive**.
   **Learn** then chooses between learned and fixed scoring. With no usable
   signal, scored rounds use fixed scoring. Matched starting pairs stay unscored.
7. **Save** publishes the reviewed paths as a native Drawing and opens **Edit**,
   **Export Drawing** or **Send to Plotter**. Check the actual pen, placement and
   approved plan before running. Studio cannot certify physical ink from an image.

## Browse photos and saved drawings

**Group by date** starts on. Click a day to show or hide its photos. **Collapse all**
leaves a list of dates. **Expand all** opens the loaded dates and their drawings.
Use **More Photos** to page through the originals. Turn grouping off for a flat
photo list. Each photo has its own identity even when the pixels are identical.
The slider sets the preferred thumbnail size from 48 to 160 points. Narrow
sidebars reserve space for the title and disclosure.

The count and chevron next to a photo open its saved Drawing revisions. An
unsaved generation, a reserve candidate or an archived preview adds nothing
to that count. A photo with zero saved drawings can still have an extensive
evolution history. History preserves the stroke bank, membership, ancestry
and judgments needed to resume and to reproduce feedback. **Save** promotes
one chosen member. **Open** reuses its saved revision.

## Recover a drawing from the Flow archive

While framing or reviewing a population in **Drawing**, choose **File → Flow
archive** and a set. The menu is available for photos that have older Flow
results. **Crop & draw** returns to framing. **Open drawing** opens a retained
revision. **Save & open** promotes an archived preview using its latest recorded
stroke selection. A result without a verified photo mapping opens in the global
Drawings collection. Use the shared **Edit** action to make a child revision.

The former **Earlier sets** were rounds of Flow recipe exploration. **Prune**
recorded line membership, **Rank** collected preferences and **Flow training**
fit two historical prediction heads. Their records and checkpoints remain in
the catalog. These controls have been retired. Population scoring uses its
own votes. A Codex comparison or a private corpus export does not train
either model.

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

Use **Import Result** in **Photos**. The retained drawing browser can export an exact mounted result. The read-only inspector shows job/attempt identity, recorded frontiers,
missing reasons and separately attributed annotations. Open an original image
explicitly to preview it; unsupported or oversized previews keep the retained
original available for export. Unknown annotations do not invent a physical
interpretation. A returned result cannot authorize local retry, redraw or model
activation. Existing sealed snapshots are immutable.

## What the artist learns

Each genotype is a sorted set of whole path IDs in a shared immutable crop
bank. Its phenotype is the corresponding ordered centerlines, drawn with one
opaque pen. All population sources enter this same engine and native Drawing path.
Text and Codex author complete drawings outside this population.

Mating combines observed paths contributed by live sources. Mutation can remove,
restore or locally replace whole marks; it is not restricted to repeatedly
shrinking a parent's current set. Recovery uses stored founder marks, nearby
compatible observations from the same source family and anatomical region, and dormant
Flow endpoint-continuation alternatives. Continuations add new coordinates traced
from cached luminance before breeding. The existing vertices remain exact, and a
source and its alternative cannot coexist as duplicate ink. Birth does not rerun
a vectorizer, fabricate landmark geometry or recruit an arbitrary unrelated style.
Structural bounds stay attached to fixed founder references, rather than
ratcheting downward after each automatic selection. Repeated explicit human
choices for materially lighter drawings can establish a lighter baseline; merely
surviving, waiting or skipping cannot. These are geometric safeguards, not a
reliable detector of likeness, pupils or glasses.

Only explicit decisions train the local preference model. Excluding a photo
removes its examples from future fits without erasing history. A saved or
edited Drawing retains its own provenance. Edits never retroactively change
the population's training targets.

### Research basis

- [Sims, Artificial Evolution for Computer Graphics](https://karlsims.com/papers/siggraph91-backup.html)
  used perceptual selection to explore procedural images. Here the operator
  removes unwanted individuals while retained live drawings remain breeding sources.
- [Secretan et al., Picbreeder](https://pubmed.ncbi.nlm.nih.gov/20964537/)
  explored branching from existing images. Here previous generations stay
  available, even when a later branch loses the likeness. This implementation
  uses cached stroke sets rather than Picbreeder's NEAT-evolved CPPNs. The
  [authors' manuscript](https://www.campbellssite.com/papers/secretan_ecj11.pdf)
  describes the branching and representation.
- [Mouret and Clune, Illuminating search spaces by mapping elites](https://arxiv.org/abs/1504.04909)
  motivate diversity in the initial gallery. An earlier family quota could
  preserve unwanted styles. Initial founders now retain distinct style lineages;
  subsequent breeding uses the live roster and never restores a killed style by
  quota. This is not MAP-Elites' descriptor-indexed archive of elites.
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
- [Christiano et al., Deep reinforcement learning from human preferences](https://arxiv.org/abs/1706.03741)
  learns an objective from explicit human comparisons. Studio instead fits a small
  linear drawing utility, without their deep reward predictor or RL policy.
- [Vinker et al., CLIPasso](https://arxiv.org/abs/2202.05822) optimizes Bézier curves
  through a differentiable rasterizer and CLIP perceptual loss. Live population
  breeding does not optimize that loss or continuous curve parameters. Its optional
  SwiftSketch source is not CLIPasso.
- [Lin et al., Preference Exploration](https://proceedings.mlr.press/v151/jerry-lin22a.html)
  alternates pairwise preference elicitation with optimization of expensive outcomes.
  Studio's bounded question heuristic has no Bayesian outcome model or
  acquisition-function guarantee. Learned utility proximity is not posterior uncertainty.

### Author an artist

[PopulationArtist.swift](../Sources/PortraitArtists/PopulationArtist.swift) owns
the compiled registry. **Artists** in Studio and the Markdown guide use its live
entries. The bundler runs the newly built executable with `--artist-guide`
before signing and includes `Contents/Resources/Artists.md`. That command
exits before creating a window, library or camera. To inspect the same document
from a SwiftPM checkout, run `swift run PortraitStudio --artist-guide`.

1. Add an immutable registration next to its peers. Supply a permanent archive
   key, title, method, supported studies, input scope, requirements, stroke limit,
   initial regional fractions and renderer. Append its key to `allCases`.
   Preserve existing keys and order. Mark a discontinued entry `.archived`
   with no studies so its saved strokes still decode.
2. Pick the renderer that describes the work. A native kernel declares its
   shared preparation. A prediction adapter returns normalized paths
   asynchronously. A derived method names an earlier source and transforms
   that layer’s checked paths. Keep dependencies earlier in the catalog and
   available in each consuming study. All paths use top-left coordinates
   in the unit square and pass through the shared field-space geometry gate.
   A face-only adapter must declare `.face`, validate its own framing needs
   and be offered only in a suitable study. Studio does not ship the offline
   face-only experiments as general-purpose artists.
3. Standard registrations participate in Mark styles. Add an explicit
   [founder recipe](../Sources/PortraitArtists/PopulationFounders.swift) when a
   method needs a particular combination or comparison. Keep study copy and
   grouping in [PopulationStudy.swift](../Sources/PortraitArtists/PopulationStudy.swift).
   Include a real nonempty fixture, blank crop, archive round trip and tests
   for any required runtime. Run `swift test --filter PopulationMarkTests`
   and verify the generated guide. The registry is compiled into the product.
   It does not load third-party executables from a plug-in directory.

### Implementation and experiments

The renderer caches one oriented source and crop at a maximum analysis dimension
of 320 pixels. Matching studies share a bank and index. A new vocabulary can
reuse existing layers. Only the requested layers and dormant alternatives
enter the stored pool. The native structure and tone kernels share one
orientation field. Contour and Sketch share their smoothed raster. Inference
and shape transforms consume the same crop without a second detection pass.

[Line variations](../Sources/PortraitArtists/PopulationLineVariants.swift)
works on the original structural layer. Smooth and angular treatments move
interior vertices toward or away from a local chord. Alignment shifts toward a
stronger edge or ridge. Displacement is bounded by one pen width or 0.6 field
units, whichever is smaller, and halved in feature regions. Joins require
aligned endpoints in the same region and measured support throughout a gap of
at most five pen widths or three field units. Unchanged or unsupported variants
are omitted. Novel paths compete with original strokes during formation and
mutation. Later births select among frozen alternatives, so displacement cannot
accumulate across generations. None of these measurements establish likeness.

The [SwiftSketch adapter](../Sources/PortraitArtists/PopulationSwiftSketch.swift)
pads the analyzed crop to a square at its original aspect ratio. It restores
the model’s open cubic paths to crop coordinates and discards curves that
leave the crop. See the [local CPU protocol](../Tools/SwiftSketch/README.md).

A dormant **Flow extension** layer uses [endpoint tracing](../Sources/PortraitArtists/PopulationContinuations.swift)
to precompute at most 32 endpoint alternatives,
with at most one per source stroke. Each keeps the original vertices and extends
one end only where local signed-edge or dark-ridge evidence supports the trace.
Tracing is bounded to 16 steps and three field units, followed by the common
geometry validator. Uniform pixels do not authorize a straight extrapolation.
These alternatives are exclusive replacements within Flow ancestry, not new
founders or a general glasses detector. They cannot recover a disconnected rim
or invent a contour absent from the local image evidence.

The source preparation and crop bank are cached. Adding an optional source can
extend the matching bank without recomputing existing layers. Ordinary births,
scoring, A/B questions and history inspection reuse stored geometry rather than
running artists for every individual. Crop, source, width and study capabilities
must match before cached data is reused. Persisted layer names and pool order keep
historical indices stable; old IDs are not reinterpreted.

Model studies requires the existing proven runtime under
`~/Library/Application Support/PortraitStudio/SwiftSketchRuntime`, including its
Python environment, pinned assets, adapter, manifest and matching inference proof.
Inference uses the existing local worker client with a 600-second timeout, two CPU
threads and an observed 6 GiB worker RSS bound. No network fetch or automatic model
installation occurs. Attempts use a temporary directory removed on completion or
failure; this integration does not write model attempts to the user's library.
If the last reader cancels, Studio terminates and reaps the worker and
suppresses late results. The runtime check includes the pinned source revision and tracked checkout state. If
the worker refreshes the Git index during a clean checkout check, Studio reports
that the runtime changed. Retry the Model study once the checkout is stable.
A runtime, protocol or geometry failure stays explicit. Native studies remain
independent of this optional runtime. Each uncached inference reloads the model
weights. Warm calls reuse admitted results while the runtime evidence matches.

The [research artist contract](../Tools/PortraitCurves/ARTISTS.md) owns the
offline names and their count semantics. The live catalog maps to it as follows.
Similar source names do not establish identical preprocessing, parameters or output.

| Research family | Recorded behavior and source | Relationship to the live catalog |
| --- | --- | --- |
| Flow Edge | The native renderer traces structure and emits an ordered rich-program prefix. | Core Flow shares its kernel, with current crop, salience and geometry admission. It does not reproduce every historical recipe or count prefix. |
| Contour Coverage and conditional Flow hybrids | [Whole-crop conditional coverage](../Tools/PortraitCurves/continuity/README.md#whole-crop-conditional-coverage) scores oriented luminance/chroma targets, discounts repeated ink and can lock an exact Flow prefix. | Native coverage founders use simple sampled cells. They do not execute this offline objective, locked-prefix policy or exact-count sequence. |
| Frozen Stroke Fusion | The [local attention model](../Tools/PortraitCurves/fusion/README.md) reads native proposals, DINO embeddings, parser labels and photometric features to copy, redraw or add paths. | Not integrated into the live population. Combining native stroke memberships is not Fusion inference. |
| Flow and scene | The [whole-crop study](../Tools/PortraitCurves/continuity/README.md#whole-crop-review) uses registered lighting plates, semantic evidence and count-dependent composition. | Fine/Broad Flow and face/scene mixtures do not reproduce that full pipeline or its observed-feature eyewear repair. |
| DINO curve head | The [fixed-count head](../Tools/PortraitCurves/model/README.md) uses frozen image features with move, trim and new-trace proposals and a finite-bank solver. Its preset coefficients are fixed. | Not integrated into live breeding or utility. DINO patch features are not a trained portrait reward. |
| SwiftSketch | The local pretrained diffusion/refinement worker returns ordered open cubics under a pinned protocol. | Model studies uses the real worker, canonical converter and shared geometry bank. Its analyzed luminance input differs from the historical pilot's original color input. |

Stippling, wave, facet and generic engraving remain decodable historical layers,
not current core sources. Pools lacking a field-space width are review-only.
Existing native Drawings still open. No image-depth estimator currently supplies
geometry, utility, occlusion or surface normals. Model studies includes a neural
generator, while the live preference utility remains a linear model. There is no
neural reward model, Gaussian-process prior or joint Bayesian posterior over artist
parameters. The marginal Beta summaries described below are separate from such a model.

### From candidate geometry to the machine

Before indexing, Studio measures paths in the Drawing field, 100 units tall
with width set by the crop aspect ratio. The single nominal stroke width in
this field defaults to 0.4. The geometry pass trims repeated collinear ink,
splits without bridging, skips redundant samples below 1% of that width and
requires a whole stroke at least one width long. It suppresses overlapping
near-parallel runs within 15 degrees and 1.5 widths of centerline spacing.
Crossings and ordinary same-path joins are allowed. Retraces are visible to the
same geometry rule used by plotter Check Detail. A precomputed conflict graph
guides combinations of compatible marks. If the graph exceeds its work budget,
breeding can retain a prefix of completely checked whole paths. Save requires a
complete check and reports refusal without changing the reviewed artwork.

Reopening proves the retained visible and reserve members and ancestry against
current rules. If that check fails or reaches its work budget, the study opens
for review with its exact saved geometry and existing Drawing links. Step,
Play, judgments and new Save are unavailable in this state. **Regenerate from
this crop** uses the saved analyzed crop and creates a separate current-policy
generation. The retained study remains available in history.

At final placement AdaptivePlotter checks the complete ordinary drawing
against current X/Y controller settings, including any selected frame. Each
stroke must span a configured step on at least one axis after wire rounding and
coalescing. The check includes vertices of paths that return to their start.
Small features can remain in an otherwise representable stroke. Missing
controller readback blocks Draw while authoring and reference preview remain
available. Draw uses the admitted schedule and checks current configuration
and settled position before motion. Placement scale affects detail fidelity.
Physical width may remain unknown.

### Selection and scoring

Style auditions makes three passes over the available native artists, cycling
Light, Natural and Rich. Regional rank cutoffs vary around 21%, 50% and 91%
with additional protection for features. Swept ink draws curved tracks spaced
by tone. Cut planes simplifies brightness contours to angular chords. Per-photo
geometry checks, missing marks and deduplication can reduce the number of
available founders. The first pass is unscored even with prior votes.

The initial gallery contains up to six distinct specimens. Flow variants,
Line variations and Model studies keep additional founders from the available native studies outside
the grid, accessible through More drawings and eligible for mating and A/B review.
Controlled studies present up to three seeded pairs. Facial detail varies
face-classified marks. Feature lines substitutes observed Flow feature strokes. Whole strokes can cross
region boundaries. These are within-photo contrasts, not established quality gains.
Optional sources share the same bank, geometry admission and founder treatment.
Scored starting panels optimize each founder separately, preserving their distinct
roots instead of choosing every position from one winning family.

The live population includes current positions and displaced individuals not killed
by the operator. The viewport remains bounded while the roster grows. Birth chooses
live sources without replacement, with a preference for unlike mark vocabularies
when choosing a second source, and bounded retries when no valid variation is found.
With a fit, two positions out of six favor utility. Four favor a dominant
family missing from the visible cards and combine utility with minimum
Jaccard distance on stroke IDs. In Style auditions the sixth position ranks
potential sources by visual contrast within that family policy. Its proposals
still compete on fitness. Contrast also guides the replacement after a kill.
It combines weighted Jaccard distance on the 6 × 6 ink map (50%), relative
ink length difference (30%) and stroke ID distance (20%). The candidate
sample includes the strongest member of each family. The second parent can come from outside this shortlist.
An untrained audition uses family rotation and novelty. Other untrained studies
use random mating. A child records both parents only if each contributes
distinct observed geometry. One survivor can mutate. Zero survivors
triggers migration from the frozen crop bank. Migration omits founders with fewer
than three strokes when richer founders are available. A sparse bank can exhaust
admissible variation and produce an explicit refusal; the engine does not manufacture a new
artist or silently rebuild the crop.

Candidate geometry must retain a fixed contributing root's structure: approximately
80–125% of its stroke count and ink, at least 85% of its occupied cells and 90% of
its feature cells. Small-root integer bounds preserve a nonempty variation space.
Local compatible additions and root restoration can recover marks without allowing
unbounded density growth. A structural-reference reset requires three qualifying
human-reviewed turns. A pair winner must have at least 10% fewer strokes to count,
and an equal or denser winner resets the accumulated direction. An explicit kill
pattern can also qualify when at least two fresh kills leave only materially
lighter survivors. Waiting, Skip and automatic selection never qualify. These
bounds measure geometry, not anatomical correctness. A feature-classification
error can still lose a pupil.

A trained birth starts by comparing up to five admissible proposals. Each
optional scored round compares up to eight more for the changed slot. Other
positions stay untouched. The learned utility supplies ranking when informative.
The fixed score supplies the fallback and breaks exact learned-utility ties.
For mutation the closest contributing root supplies the structural bounds,
independent of archive order.

A 12 × 12 grid integrates sampled length along each polyline. The fixed score is

```text
  0.38 feature coverage + 0.30 overall coverage + 0.32 length-weighted salience
− 0.18 crowding − 0.08 face ink share − 0.06 min(1, stroke count / 4000)
```

Coverage uses occupied pool cells as denominator. Without feature evidence the
feature term uses overall coverage. Crowding counts ink above 0.7 normalized
length per tile. The weights have no calibration against judgment or plot time.

A/B questions sample the complete live roster, deduplicate identical geometry and
avoid already judged pairs. A bounded candidate sample balances feature contrast,
question coverage and exploration. In initial auditions the second question
in each group of three seeks a within-style contrast in detail. Every third
question seeks an unseen pair
with the same dominant artist and stroke counts within 10% of each other.
If none is found, sampling continues across styles. With a fitted model, nearby
utilities receive an ambiguity preference. This is a query heuristic, not a
calibrated uncertainty estimate or validated active-learning benefit. When all
distinct live pairs have been reviewed or skipped, Train A/B can request one birth
within its budget. Hold prevents that request.

The optional local ranker uses direct positive and negative votes and pairwise
feature differences under a regularized logistic loss. Features include ink
share by family and region, a 6 × 6 density map, straightness, vertical travel,
coverage, salience and lift burden. A relative win produces one difference row.
For a pair with counts a and b, a separate coefficient acts on
`2 × log((a + 1) / (b + 1))`. This gives doubling similar leverage across
drawing sizes. Direct labels supply no gradients on that coefficient. Older
records reconstruct the count from the capped lift feature up to 4,000.

A drawing that beats at least three distinct feature vectors can contribute
a similarity feature. Up to eight of the most repeated winners supply radial
basis functions `2 × exp(−2 × squared feature distance)`. These omit count
features so the count plot stays exact. The model fits their coefficients
on pairs. This lets a preference peak at a particular combination of style
and ink features instead of extrapolating toward an extreme.
Historical Both and Neither events remain interpretable as direct labels.
Current Train A/B exposes A, B and Skip, while Kill provides a direct rejection.
Skip, automatic steps and saves give none.
Correcting the same pair supersedes its earlier comparison. Comparisons against
different opponents remain separate. The fit takes 24 full-batch steps with
weight decay. An informative model supplies the ranking utility, with the
fixed score breaking ties. Weights and observation count are frozen with the
search. The earlier Flow model has a different feature space and remains
associated with its historical evidence. No generalization result is implied.

A separate marginal direction summary counts decisive pair wins for materially
higher versus lower stroke count, coverage, feature coverage, face ink and
continuity. Differences must exceed 5% of the larger feature value. Each direction
uses a Beta(2,2) smoothing prior. The displayed **Denser preference** percentage is the
smoothed marginal frequency of higher-count wins, not a causal effect or calibrated
prediction for the next pair. Correlated drawing differences can explain the vote.
With Learn enabled, these summaries bias the stochastic choice between migration
proposals. After at least three material comparisons, a smoothed denser win
rate of at least 70% or at most 30% can bias mutations in the corresponding
direction if the learned log-count coefficient agrees. One in five attempts
then tries larger additions or removals within the original geometric bounds.
No direction guarantees a monotonic count. Direct kills and automatic
selections supply no pair-direction observations.

### Durability and evaluation

The existing Drawing Library stores `adaptiveplotter.portrait-population/1`
navigation rows with exact Photo reference, crop, root and previous generation.
Content-addressed assets store the ordered pool with analysis evidence and the
search with its ordered viewport, additional founders, fixed founder references,
scores' component metrics, seed and actual contributing source IDs. Completed
32-member reserve blocks are separate assets, while the search retains the tail.
This avoids serializing the complete historical roster into every search asset.
Rejected drawings keep their IDs and geometry in the stored roster after
displacement or migration. This preserves Undo and lets the engine exclude their
stroke sets from future births. Only live IDs enter the parent sampler. Saved
Drawing links persist across births. Children reference the same pool. A branch
records which review event IDs existed when it was created. Only the selected
pool needs to be opened.
`adaptiveplotter.portrait-review/1` records the offered order, feature vectors,
dated actions, exact targets and saved Drawing references. Additional features for
older or offscreen specimens are retained only when a judgment needs them.
A save and its event commit atomically. The native producer binds the member,
pool digest, crop and generation. Edits produce immutable native children. No plotter operation is
part of generation, review, retention or fitting.

For a prospective evaluation, reserve unseen people and lighting conditions
before tuning. Sample crops with and without glasses. Randomize pair sides and
compare the fixed score, learned utility and unscored panels at equal review
budgets. Record time to first keeper, the fraction of panels with no keeper,
repeat-vote agreement, strokes and pen travel. Report per-person results and
separate ties, skips and rejections. Hold out all versions of the same original
and connected subject/session groups. Inspect physical output separately before
treating microstroke density as a reliable proxy for ink.

### Diagnose an evolution run

For a local trial, create a private directory and set
`PORTRAIT_TRACE_DIRECTORY` to its absolute path before starting Studio. Use a
disposable library for simulated votes. The example starts an empty one.

```sh
trial=$(mktemp -d)
PORTRAIT_TRACE_DIRECTORY="$trial" .build/release/PortraitStudio --library "$trial/Library"
python3 Scripts/summarize_population_trace.py "$trial"/population-*.jsonl
```

Each traced process writes a private JSON Lines file. Founders and births log
round, previous round, root, seed, stored slot IDs, parents, family, ink,
coverage, stroke counts, distinct stroke IDs, selected sources, scored rounds
and available scores. Positions are zero-based. The original generation metrics
describe the frozen slots. Separate **panel** events give the ordered live IDs,
distinct stroke count and whether the operator resampled. New traces include
each visible card’s metrics so the report can track mean and maximum stroke
count and the number of dominant families through kills and resamples. The summary records
these under each round’s **panels** and counts resamples separately from births
and judgments. Questions log ordered IDs. Timeouts
are separate from decisions. Decisions include the resulting fit when available.
An automated step cannot create a preference. The trace omits photo bytes, names
and path coordinates. It still contains judgments, identifiers and model weights.
Keep it private. A trace write failure disables tracing for that run and logs an
error without changing the library transaction.

Follow previous IDs to separate branches. Compare stroke diversity and coverage
as depth increases, then examine matched versus broad questions. Decision counts
include corrections. Use the fit’s informative comparison count for the current
effective evidence. A score increase alone is insufficient evidence of better
drawing. The summarizer reports unlinked rounds separately and returns a nonzero
status for malformed rows. Run `python3 -B Scripts/test_summarize_population_trace.py`
for its fixture checks.

### Replaying preference steering

Place three authorized crops named `p104.png`, `p106.png` and `p201.png` in a
private scratch directory. The opt-in experiment writes `steering.json` there,
including reconstructible vector paths. It does not read or change Library
judgments. Keep these outputs private.

```sh
PORTRAIT_STEERING_DIRECTORY="/absolute/path/to/trial" swift test --no-parallel --filter PopulationSteeringExperiment
```

Compare fixed scoring, more strokes, fewer strokes and repeated preference
for the first reserve founder on identical starting populations. Each arm
uses 12 births and one scoring round per birth. Set
`PORTRAIT_STEERING_EXTENDED=1` in a second directory to use 36 births and
three rounds per birth in every arm, matching the Adaptive budget after
16 informative pairs. Questions are frozen before training. The result isolates steering at a fixed budget. Studio can adjust
its next question and scoring budget after each choice. Mean Dice against
the reference uses occupied centerline cells on a 96-high grid. Pairwise
one minus Dice estimates spatial variety. Neither metric measures likeness.

### Local performance checks

Run a single-crop trial on a local image with

```sh
PORTRAIT_POPULATION_IMAGE="/absolute/path/to/photo.jpg" swift test -c release --no-parallel --filter PortraitPopulationBenchmark
# Also exercise the installed SwiftSketch worker and repeat the exact study from cache.
PORTRAIT_LOCAL_MODEL_REPLAY="/absolute/path/to/crop.png" swift test -c release --no-parallel --filter PopulationPreferenceExperiment/localModel
```

The first test creates a disposable Library. The first panel timer begins after
photo retention and includes analysis, mark construction, the Library commit
and vector preview preparation. The restore step reads the stored pool, verifies
the exact member order and geometry indices, then branches with learning and
three automatic rounds enabled. It records retention, switching the warm crop
to Line variations and a subsequent birth separately. The one-image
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

This section describes the retained Flow implementation and its evidence.
These operations are no longer exposed as Studio controls.

The Flow trainer freezes an exact feature-only task before fitting. It pins canonical human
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
gap. Establishing improvement would require more completed targets and a
comparison of correction burden on independent groups. The exact diagnostic and its
limits are recorded in [Current Evidence](CURRENT_EVIDENCE.md).

## Retain a private corpus

Open **Private corpus…** in Portrait Studio and enable **Retain new drawing
attempts and feedback**. Retention is off by default. Studio checks consent at
operation admission. Turning it off revokes the authority of operations already
in flight. Existing entries stay available in private review.

Studio records Author Stroke checks, authorized Codex attempts, Flow redraws, Population and Model study attempts and saves, explicit edits, comparisons and returned result evidence.
Available records distinguish a new execution, cached work, retained edits,
compiler diagnostics, human decisions and agent assessments. A comparison can
remain unanswered. Explicit Skip represents an abstention. Corrections and
replacements keep their earlier evidence. A Flow mask change can reuse the
original Drawing when it restores every stroke. Studio retains the actual
preceding prune revision as the correction basis, including a Drawing-only
projection if that revision was already present when corpus retention began.
A completed target can reuse its previous Drawing. The private proof follows
an exact unchanged-mask completion back to the revision that produced its
Drawing. A Flow decision to remove every stroke remains in the ordinary curation
history. The empty mask has no Drawing geometry. A correction and the next
restore require actual Drawing geometry at both ends, so neither of those
transitions produces a Drawing-backed corpus correction.
Known returned controller outcomes
and admitted ink observations have separate records and carry their reported
execution environment. An ink record requires a positive, validated ink frontier.

Review the retained record, its pinned preview when available, and the reason
for each missing component. Some Model replays have a verified bank receipt but
lack the original worker response. Native render replay uses the stored program
or comparison paths, their recorded appearance and a reference viewport.

Choose an **Include through** cutoff and mark any entries to exclude before
freezing. Studio groups known related inputs and drawings before applying those
exclusions. Source curation removes a connected group. An unresolved chain or
a group with opposing prior split reservations remains available for inspection.
Use the displayed SHA-256 from the freeze receipt as the expected pin for
**Verify directory…**. Take that pin from a trusted receipt independent of the
copy you are inspecting. **Export snapshot…** writes a verified directory to
an explicitly selected location.

Run the verifier from the repository checkout to inspect a copied directory offline.

```sh
swift run StrokeCorpusVerifier "$manifest_digest" "$snapshot_directory"
```

The verifier also accepts multiple digest and directory pairs for one registry.
Connected records must respect the same split across those snapshots. Stable
links come from exact source bytes, declared Photo, prepared input and Drawing
references, recorded candidate lineage and the Library's declared subject or
session scope. Cumulatively known split aliases survive private erasure. Pooling
independently assigned Library registries requires a new common assignment.

**Erase** removes selected private evidence, its retained private dependents and
managed snapshots. It also disables retention. **Erase managed snapshot**
removes that one export. Ordinary Drawings, Photos, native results and canonical
Studio decisions remain available from their usual authorities. Copies previously
exported to user-selected locations, backups of the whole Library and filesystem
snapshots are outside managed erasure. Treat every copied corpus directory as
private data. Studio can verify its contents without opening the source Library.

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
These decisions belong to the historical Flow trainer. They do not supply
population votes. The original fit
reports, checkpoints and their frozen training documents retain their original
bytes and provenance. The importer also freezes the recovered decisions, fits the
current trainer and verifies that the task reopens. The receipt identifies the new
fit. The Studio archive exposes no activation control. Open a recovered library with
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
remain historical evidence. Current population authoring does not restore their
separate Artists, Review or Save Drawing flows. The opt-in Model studies source
uses the pinned local SwiftSketch worker through the current shared population
and native Drawing path; it does not replay those historical experiments.

Native layout regression checks run with `make native-layout-test` (also included
in `make journey-test`). The bounded-workspace fixture covers crop setup,
population review and Flow archive recovery at both sizes. Production hosts
check minimum-size and larger-size geometry, photo navigation, workspace
identity and render counts.
These owned offscreen windows do not establish attended interaction or camera use.
Set `PORTRAIT_NATIVE_AX_CHECK=1` only on an AX-capable test host to include the
native accessibility interaction checks. `make quick-test` excludes these native
journeys; use both targets when changing Portrait layout.

Run `make drawing-architecture-test` after changing package dependencies. It
passes SwiftPM's evaluated manifest to the dependency contract test, retaining the
Drawing and artist transitive-closure assertions without a nested SwiftPM process
inside the normal unit suite. `SWIFT_FLAGS` applies to its Swift test invocation.
