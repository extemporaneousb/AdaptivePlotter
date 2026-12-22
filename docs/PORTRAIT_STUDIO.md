# Portrait Studio

Portrait Studio owns authoring and the photo library. Choose a crop, compare drawings
from different artists, then save and edit the ones you want to keep. Send the selected revision to AdaptivePlotter for placement and execution.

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
A new camera stream starts a new acquisition session.

The top row has **Photo Booth**, **Photos** and **Drawing**. Selecting a saved
drawing reveals **Send to Plotter**. **File → Import Photo…** imports one original;
**File → Import Photo Set…** imports several original images or an existing curated
photo-collection folder. Import and export commands belong to the active window.

**Drawing** opens the crop editor when you click a photo. In **Photos**, use
**Crop & draw…** on the selected original. Import takes you straight to Drawing.
**Photo Booth** shows the camera and the latest still. Frame it there and choose
**Draw this photo** to continue in Drawing. All three routes share a single
drawing workflow. Choosing a photo or editing the frame runs no drawing artist.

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
existing camera acquisition owner. Quit cancels pending generation,
stops capture and waits for durable work. The standalone app has no controller,
calibration, motion, paper-clearance or mechanical Learning controls.

## What can draw in Studio?

| Action | Input | Output |
| --- | --- | --- |
| [Explore Artists](#explore-artists) | Current crop and review height | One draft per selected local artist. Review and compare before saving. |
| **Prompt Agent** | Instructions and a blank field or prepared crop | Review a compiled drawing. Each remote request needs consent. |
| **File → New Drawing from Stroke Text…** | Text or a local .stroke file | Check and save a source-free Drawing. Diagnostics identify invalid input. |

Each route can produce a Drawing for the same editor, export and plotter
handoff. The separate **Redraw** command requires a supported saved Flow
recipe and its source. A manual edit creates a child revision. It never
changes the artist or teaches it to make similar edits.

### When Studio can show a drawing

Studio previews a drawing only after the Stroke compiler has produced the
ordered program and Studio has checked whether those paths can be drawn at
the review size. This applies to Stroke files, artist drafts and guides,
gallery cards, saved thumbnails, comparisons, edits and archive previews.

- Studio checks one pen style and drawing strokes only. A mixed-pen program
  or a calibration probe cannot supply a Studio drawing preview.
- Studio uses the target or requested physical dimensions, or the retained
  dimensions when reopening a Drawing. Explore Artists starts at **200 mm**.
  Without an assigned size, Studio checks a **100 mm
  reference height**. Studio derives width from height and the crop.
  A conflicting width declaration blocks review and Plotter handoff.
  Camera correction can produce unequal controller scales. In that case
  **Use placement height** copies the uniform height for a fresh request.
  Prepare again in Plotter to apply the camera correction to that revision.
- The target's applicable material width takes precedence over the recorded
  nominal pen width. Declared pen width must agree with the compiled style.
  A stored preview recipe must match the effective width and cannot set it.
  When neither is available, the stroke style supplies a
  reference width. That width is an assumption about the pen.
- A short path, insufficient span, overlapping ink or an incomplete clearance
  check can block the preview. Studio reports the problem without substituting
  the raw paths or a previous image. The original photo, retained Drawing and
  available diagnostics remain accessible.

The standard preview fits the field into a 640 × 640 image with an 8-pixel
inset. The editor and source overlay project the same checked centerlines
and pen width into their own viewports. Zooming changes the display size
only. AdaptivePlotter checks placement and the device schedule separately.

## Author a Stroke drawing

In **Drawing**, choose **File → New Drawing from Stroke Text…**. In **Photos**,
choose **Author Stroke**. Type in the scratch editor or choose **Open .stroke
File…** for an existing source. **Preview…** runs the same compiler and pen
checks as **Check and Save** without retaining a Drawing. Correct source
errors at the reported line and column. If a path fails the mark checks,
edit the coordinates and try again. **Check and Save** retains a new
source-free Drawing only after these checks succeed.

Malformed UTF-8 appears as replacement characters in the editor. The first
validation uses the exact file bytes so its diagnostic points to the original
source. A validation failure leaves the Library and current selection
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

**Send to Plotter** requests preparation of the exact retained revision in
AdaptivePlotter. A successful Studio check does not imply that a different
plot size, pen or controller can reproduce the drawing.

## Prompt Agent for a Stroke drawing

In **Drawing**, frame a photo and choose **Prompt Agent** beside the crop.
Check the grayscale **Current crop** preview. From the gallery, Studio
uses its exact analyzed crop and starts with the gallery height. No previous drawing is required.
Opening or cancelling the prompt leaves the saved drawings and photo variants
unchanged. **Save Drawing** retains the prepared crop together with its result.
With private retention enabled, an unsaved attempt can still include private
crop evidence. This does not add a variant to **Photos**.
Choose **Blank field** instead to draw without sending a photo.

For an existing variant, select it under **Photos → Photo variants**, open
**Prompt Agent** and check the selected crop. A selected photo-backed
Drawing also starts with its exact variant. Switching to **Blank field**
removes the photo and clears the guide. Each submission still needs approval.
Studio uses the crop’s field. Blank
starts at 100 × 100 field units unless you choose a target from Prepare. The
original photo stays in the Library. Studio sends the approved grayscale crop.

**Starting point** defaults to **Free drawing**, which uses only the prepared
photo as visual input. **Measure on field grid** adds a second view of the
same pixels with numbered rulers. The bottom left is the field origin.
Studio gives the artist the exact field dimensions and maps the photograph
to those coordinates, accounting for rounding in the prepared raster. The
grid is a reference and supplies no strokes. The agent has no pixel sampling
tools and cannot render a draft during a single request.

**Correct Flow Edge** runs
the local artist on the exact crop, then asks the agent to preserve the line
rhythm and omissions while fixing likeness and fragments. This requires a
Flow-compatible prepared variant. If an older variant is incompatible, start
from the current crop in Drawing. When a saved drawing has that exact input,
**Revise previous drawing** also lets you use it as the guide. Studio checks
a drawing guide before sending a full-field grayscale rendering with up to
16 KiB of coordinates. For dense guides the image is complete and the
coordinates are labeled samples. If a Flow guide fails the checks, choose
another starting point. Changing the input or guide clears approval.

**Prompt** starts on **Ink portrait**. Choose another direction to replace the
instructions. The artist’s separate system prompt asks it to check proportions,
asymmetry, apparent age, light and gaze against this sitter, consider alternative
mark choices and preserve the observed expression unless directed otherwise.
A neutral expression is valid. You can use any preset without typing.

| Direction | Choices |
| --- | --- |
| Portrait styles | Ink portrait, Lost edges, Movie star, Woodcut, One flowing line |
| Transformations | Robot, Fish, Owl, Constellation |
| Expressions | Sad, Melancholy, Laughing, Curious |

The text below the menu shows exactly what you are asking the artist to do.
For example, **Robot** follows the sitter’s cheek shape with curved metal
plates and fits lens rings around the eyes. **Blank field** asks for an
invented face. Changing the input updates preset text automatically.
Type in the box to switch to **Custom**. You can choose another preset and
return to **Custom** to recover your edits within the draft. Custom text
stays as written when you switch inputs. A new draft starts fresh.

Choose **Model** and **Reasoning**. The initial choice is GPT-6.2-Sol
with Medium reasoning when available. The model menu includes only visible
Codex models that accept both instructions and images. Reasoning shows the
levels the selected model supports. Switching models keeps the current level
when possible and otherwise selects the new model’s default.

Studio remembers the provider, model and reasoning level for the next draft.
If a saved choice is unavailable, Studio shows a notice and requires review.
Changing the prompt, model, reasoning or input clears approval. The menus use the signed CLI’s local
catalog, so the list can include models your account cannot use. If the first
request fails, **Edit Request** lets you change the selection and approve a
new attempt without retyping the prompt.

Optionally set the intended height in millimeters. When the exact selected Drawing has a returned device
preparation, **Use target from Prepare** offers that prior observation,
including field, physical size, and whether the resolution came from
simulation or controller readback. Studio offers this option only when
AdaptivePlotter can return the exact bounded local evidence from Prepare.
A placement-only response carries no device context. Prepare the new drawing
independently in AdaptivePlotter.

Before **Draw**, read the remote processing disclosure and allow that
submission. Private corpus retention is independent. Once submitted, the
request continues in the open Studio window. You can switch tabs, change
photos or try local artists. The status row shows the direction, model,
reasoning, stage and elapsed time. **Cancel** closes the draft and prevents
a late result from replacing the current selection.

Studio holds one request or result at a time. **Review** opens the result
or diagnostics. **Review later** leaves it available. **Discard** frees the
slot. A completed drawing waits for **Save Drawing** and keeps its submitted
input even if another photo is now selected. Quitting cancels pending work
and drops unsaved results.

A model list timeout is local. **Retry** reloads the list. A setup timeout
happens before Studio sends the drawing. A submission or response timeout
can mean the service has already received it. Studio never starts a second
drawing automatically. After a failed first attempt, choose **Edit Request**
to keep the prompt and crop, adjust settings and approve another attempt.
A lower reasoning level can reduce the wait.

Model discovery allows 60 seconds. Setup and request acknowledgement each
allow 90 seconds. Once Codex accepts the turn, Studio allows 15 minutes
without drawing output and at most 30 minutes for the response. Only
drawing text for the accepted turn renews the wait.

A parsing or compiler refusal shows its diagnostics.
**Correct Once** sends the exact refusal and diagnostics along with the
original context, model and reasoning level after separate approval. Studio offers one
correction per draft when the exact refused text and diagnostics fit the
submission limit. If they exceed the limit, the draft shows the diagnostics
and the size limit. Private retention can preserve the exact refused response
when it was enabled for the attempt.

Once a compiled result passes the mark checks, compare it with the crop and
any guide. **Revise…** replaces the unsaved candidate with an editable
request. Save the original first if it needs a permanent revision.

For a result that passes, revision uses the checked drawing as a guide with
its timing and mark checks. If a compiled drawing fails the mark checks,
Studio shows the refusal and withholds the drawing image. You can still
revise from Stroke coordinates or sampled path landmarks and the failure
notes. Studio sends no image of the refused drawing. The approved source
crop can still accompany the request. Revise the instructions and approve
a fresh submission. Each draft has its own compiler correction.

#### Plot time and mark checks

Review shows an estimate at the requested or target height. Without one,
Studio labels its 100 mm reference height. The estimate sums the ink and
pen-up travel distances in authored order, divides by the application feed
of 500 mm/min and adds settling for every lowering and lift. The default
is 0.3 s per transition. A Prepare target supplies its own settle time.
Setup, approach, final return, acceleration and controller overhead are
excluded. Timing is optimistic. **Timing assumptions and mark limits**
shows the calculation inputs. Saved drawings use their retained dimensions
or the reference scale. To inspect an external study without saving anything,
use **Author Stroke → Open .stroke File… → Preview…**.

By default a 0.4 mm reference pen requires a 0.4 mm path length and at
least 0.2 mm span on one axis. The half-width span is a Studio heuristic.
A nominal or reference width supplies a drawing assumption. A controller’s
axis increments describe commanded motion. Neither establishes actual ink
width or resolvable gaps on the paper. See
[optional pen calibration](ATTENDED_HARDWARE_RUNBOOK.md#optional-pen-calibration)
for separate physical measurements.
Width, minimum useful length, wire increments and per-axis steps from a
selected target can tighten the checks. They measure a whole pen-down path,
so closely sampled curves remain possible. Studio also checks for retraces,
crowded near-parallel runs and gaps between open ends that round caps could
close, including offset and angled ends.
A 0.4 mm pen requires 0.6 mm parallel centerline spacing. Ordinary crossings
and exact joins are allowed. A failed or incomplete check blocks the
drawing image and agent save until revision. Studio leaves the authored
points intact. The same [review rules](#when-studio-can-show-a-drawing)
apply to local files and retained drawings.

**Save Drawing** opens the result in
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

### Compare two drawings

Choose **Compare** on one gallery card and **Compare here** on another.
To compare a draft with a saved drawing, open the card’s saved-drawing
menu and choose a revision of the same photo. To compare two saved
revisions, open **History** for that photo. Choose **Saved drawing** and
then **Compare with…**. Both need a verified artist invocation. An approved photo-based Codex result can be
one of the two. **Save & Compare** on an eligible Codex result saves it
and opens a specific comparison against native Flow. **Save Flow** keeps
that reference separately.

The prepared crop sits between A and B. After all three images appear,
answer *Which drawing do you prefer for this crop?* with **Prefer A**,
**Prefer B**, **Tie** or **Reject both**. A tie means both are equally
preferable. Reject both means neither is acceptable. **Skip** leaves any
earlier choice in place. Comparing the same attempts again lets you change
your response or use **Clear** to retract it, even after saving the drafts
or reversing their order. Identical previews are for
inspection only. You may recognize drawings seen earlier. A guided response
or revision has seen different information from a first attempt.

**History** shows current choices for this photo, newest first. A choice
records the crop, artist and attempt identities, the displayed alternatives’
digests and the response locally even with private capture off. It never
saves the drawings, trains an artist or changes a later batch. After an
unsaved draft is discarded, its choice remains readable but the choice
alone cannot restore the image. Save a drawing to retain its exact paths.

Both sides need the same prepared photo, mask, transforms, field, requested
size, pen and reference renderer. Each needs a sampled attempt with the same
limits of 1,500 strokes, 20,000 points and zero artist feedback calls. Both
must pass the mark checks at the shared review size. A device-targeted
request, blank field or missing local proof prevents a comparison. An
imported producer receipt by itself cannot establish that proof. Eligible
saves commit prompt-free evidence with the Drawing. Reopening a saved pair
rechecks the retained programs and preparation locally without a new hosted
request. This question supplies no physical measurement.

### Local Codex client

Studio looks for the OpenAI-signed standalone CLI at `~/.local/bin/codex`,
then checks the ChatGPT bundle under `/Applications`. Launching from the Desktop
does not require a shell PATH. The standalone link must resolve to a versioned
executable under `~/.codex/packages/standalone/releases`. Studio checks the
installation path, ownership, POSIX modes, signature and running executable.
Studio calls [Codex App Server model/list](https://learn.chatgpt.com/docs/app-server#list-models-modellist)
in a separate process without credentials or network access. It caches those
choices for the lifetime of the client. Drawing requires the same signed build
and a restricted catalog with only the approved model and reasoning level.
Studio verifies the configuration and thread before sending artwork, disallows
model fallback and rejects reported changes to the model or level. New drawing
receipts record both settings and the CLI version. Earlier receipts can omit
the level. Verified Intel builds include standalone 0.179.0 and bundled
0.179.0-alpha.5.1 and 0.178.0-alpha.5. New builds need review because the CLI does not report whether
it can disable automatic token refresh. Studio does not evaluate additional ACL grants.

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
[model selection checks](CURRENT_EVIDENCE.md#prompt-agent-model-and-reasoning-selection-2026-12-19).

## Edit a retained Drawing

In Portrait Studio, open **Photos** and choose **Drawings**, or select a photo
and follow its prepared inputs to their drawings. A photo can have zero or more
drawings. Photo rows show their images. Drawing rows show a preview only
when the selected revision passes the current checks.
Titles are optional. Titles and training annotations belong to the catalog. The original pixels,
date facts and photo identity are immutable.
Studio restores the selected revision by its exact reference.

Select a retained drawing and choose **Edit**. **Click to Delete** removes a
whole stroke. **Select / Lasso** selects strokes for **Delete Selected**,
**Move Selected**, or **Reshape Selected**. Select one stroke to draw its
replacement. **Add Stroke** records a new path inside the page. Release
the pointer to complete a path. Studio compiles and checks the proposed
visible strokes before accepting an edit. If a proposal fails, Studio
explains why and leaves the previous draft and undo history intact.

**Restore** shows removed strokes in gray only if the complete restoration
would pass the checks. **Undo**, **Redo** and **Restore All** remain local
until **Done**. Each membership change checks the exact strokes that remain.

**Original** checks the opening revision separately. **Source Photo** aligns
only the current visible strokes with their verified retained photo and crop,
even when **Restore** is selected. Both comparisons preserve the draft.
The editor keeps the original field and proportions. Use placement in
AdaptivePlotter to choose the physical size for a job.

**Done** saves an immutable child with its exact parent reference. Moved and
reshaped strokes keep their IDs. Added strokes receive new IDs
and unchanged strokes preserve their paths. An unchanged draft reuses the
opening revision. A saved drawing needs at least one stroke. **Parent Drawing**
and **Child Drawings** open retained related revisions. If no nominal pen
width was recorded, the editor uses the stroke style’s reference width.

**Cancel** before saving discards the local draft without writing. During an admitted
save the button says **Close**: the save can finish, but a closed sheet or changed
selection cannot adopt its late result. After a save error, choose Done again to
retry the same intent; abandoning a draft releases local preparations without deleting committed
data or recovery journals. Editing alone never sends to the plotter or records a
preference. Use the handoff action to prepare a saved revision or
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
reports missing tip registration, Drawing Boundary or device information.
The Drawing panel and camera overlay show the paths only when a verified
device schedule matches the placement. A missing or refused preparation
leaves the camera feed and available diagnostics visible without the drawing.
Use **Size** in AdaptivePlotter to change the physical placement and prepare
the same authored paths again. **Redraw at Size**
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
Fresh Flow drawings, including matched comparisons and redraws, select marks after warping
and before Stroke compilation. This selection uses the requested size and
declared pen width to check spacing and minimum detail. If no width was
declared, the style supplies a reference width for this check. The saved
declaration remains unknown. Studio derives the exact width from the crop
when a supplied size rounds that dimension. A device target stays fixed.
Earlier Flow recipes replay their recorded selection rules. Merely opening
a drawing never removes, moves or shortens any marks.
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

## Explore Artists

1. Select a photo in **Drawing**. Under **Choose crop**, choose **Face**,
   **Whole photo** or **Custom**. Drag a rectangle or move and resize it.
   **Previous** restores a prior crop and background setting. Without a detected
   face, automatic framing uses the whole image. Switch off **Draw background**
   to use the person mask when available. If the original is missing, restore
   it and choose **Retry photo**.
2. Enter a positive **Height** in millimetres. The default is 200 mm.
   Width follows the crop. Review uses the displayed pen width. Changing
   height can change which details a local artist includes.
3. Click one artist or **Draw All**. The batch uses one prepared crop and
   one size. Each artist makes its own drawing. Failure on a card leaves
   the other results available. Click an image to enlarge it and inspect
   the estimated plot time. **Cancel** stops pending work.
4. [Compare two drawings](#compare-two-drawings) to record a choice, or
   choose **Save** on any ready card. **View saved** opens that exact
   revision for editing, export or handoff. Save each result you want to
   keep, including any preferred drawing.
5. **Edit crop** returns to setup. **Return to gallery** reopens the same
   batch and its photo, even after working elsewhere in the window. Each
   window holds one batch. If it has unsaved drafts, confirm **Replace**
   before starting another. Replacing the batch or closing the window loses
   unsaved paths. Saved revisions and committed choices survive.

### Choose an artist

For example, compare **Flow Edge** with **Lost edges** to see what happens
when quiet sections of the outline are omitted. **Right-angle Flow** fits
horizontal and vertical segments. **Fine Flow** emphasizes local contrast
and **Broad Flow** favors longer outlines. **Flow tone** combines local
shadow curves with structure. **Cut planes** simplifies brightness contours.
The sketch, contour and hatching artists offer other treatments of edges
and shading. **Swept ink** uses curved bands that tighten in dark areas.

**SwiftSketch** under **Run individually** runs separately. **Draw All** starts
neither the model nor a hosted request. The first inference can take several
minutes. It uses the [local CPU worker](../Tools/SwiftSketch/README.md) and
requires an installed, verified runtime. Studio maps predicted curves back
to the prepared crop and applies the same checks as for local tracing.
Missing runtime files, worker errors or an empty result appear on the card.
Save the result before replacing the batch to compare it later.

## Browse photos and saved drawings

**Group by date** starts on. Click a day to show or hide its photos. **Collapse all**
leaves a list of dates. **Expand all** opens the loaded dates and their drawings.
Use **More Photos** to page through the originals. Turn grouping off for a flat
photo list. Each photo has its own identity even when the pixels are identical.
The slider sets the preferred thumbnail size from 48 to 160 points. Narrow
sidebars reserve space for the title and disclosure.

The count and chevron next to a photo open its saved Drawing revisions.
Unsaved cards, choices and archived previews add nothing to that count.
A photo with zero saved drawings can still have comparison history.

## Recover a drawing from the Flow archive

Choose **File → Flow archive…** to browse the historical session in the open
Library. Use **Next page** or **First page** to find a candidate. Selecting it
checks the original source and artwork, then verifies the recorded stroke edits.
Studio compiles and checks the strokes left after those edits. Inspect the
preview and the original and removed stroke counts. Choose **Open saved
Drawing** to reuse the exact retained revision or **Recover Drawing** to keep
the verified result. Both routes open the ordinary Drawing editor. A result
without a prepared input mapping appears in the global collection. If no
strokes remain or the surviving paths fail review, the archive keeps the
record and counts but withholds the drawing image and recovery action.

The reader requires one unambiguous session. A missing referenced edit,
unverifiable mask or damaged original can block recovery. Studio never silently
substitutes an earlier edit or the unpruned root. Verification covers the
history present in this Library. Proving that no unreferenced final record was
lost would require an independent inventory. Recovery preserves the historical
records and reuses a prior successful recovery of the same selection. Opening a
photo, browsing saved Drawings and drawing a new gallery do not read this archive.

## Manage photo metadata and returned results

Studio persists originals and records submitted choices. Drawing retention
requires an explicit save. An interrupted publication may already be durable.
Studio checks the original operation on retry and blocks further changes
while recovery is required.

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

## Author an artist

```text
Artist.draw(request, context) → StrokeDocument
             ↓
ArtistHost enforces budget → StrokeCompiler
             ├─ refused → diagnostics, no artwork
             └─ DrawingProgram + input, units, parent and producer → Drawing
                       ↓
Studio checks visible paths at review size and pen width
             ├─ refused → reason, no image or vote
             └─ ArtistArtwork → preview, compare, explicitly save
                       ↓
Send the saved Drawing revision to Plotter
                       ↓
Place uniformly → plan → check material and quantized wire moves
             ├─ refused or stale → diagnostics, no drawing overlay or start
             └─ prepared schedule → overlay and start eligibility
                       ↓
Operator starts after live checks → job and separate physical observations
```

The compiled program owns the ordered strokes. A Drawing binds the program
to its input, parent, units and producer receipt. A saved revision adds an
immutable reference. The destination checks the placed program again. A valid
reference image cannot authorize machine motion.

Implement [Artist](../Sources/Drawing/Artist.swift) with typed, Codable settings.
Each invocation returns a StrokeDocument. The host enforces the request
budget and compiles it. [ArtistArtwork](../Sources/Drawing/ArtistArtwork.swift)
checks the program’s drawing role, single pen, dimensions, minimum detail
and clearance. Its geometry supplies projections and its reference image
supplies Studio previews. Saved revisions must pass the same checks on
reopen. The artist gets no canvas, preference data, storage writer or controller.

Add one [StudioFixedArtist](../Sources/PortraitArtists/StudioFixedArtist.swift)
registration to `StudioArtists.gallery`. A local photo artist joins **Draw All**
by default. Set `includeInDrawAll` to false for a model that requires an
individual request. Supply a unique name, revision, display metadata,
a settings factory using the shared pen style, and a factory for the artist
using the prepared photo. Use a new revision for a changed method. A local
artist can return its own Stroke document. The built-in tracers happen to
share a helper that resolves proposed paths before assigning stroke IDs.

The adapter creates a sampled `ArtistRequest` for the exact input with
`ArtistBudget.comparison` and no device target, then calls
`StudioArtists.draw(_:request:style:input:host:)`. Review accepts or refuses
the complete compiled output. Use `StudioArtistProof.retain` on explicit
Save to publish that same draft and its proof. No artist-specific preview,
comparison rubric, save path or Plotter adapter is needed.

[ArtistBoundaryTests](../Tests/PlotterAppTests/ArtistBoundaryTests.swift)
exercises an artist outside the registry. Run
`swift test --no-parallel --filter 'ArtistBoundaryTests|StudioComparison|StudioSavedComparison|StudioDecision'`
for boundary and ballot checks. Verify a new artist on varied approved crops
and a blank input. Check refusals, cancellation, stable stroke order and
reopening the exact saved revision. Passing these tests cannot establish
likeness, preference or physical ink quality.

## Retain a private corpus

Open **Portrait Studio → Data & Privacy…** and enable **Retain new drawing
attempts and feedback**. Retention is off by default. Studio checks consent at
operation admission. Turning it off revokes the authority of operations already
in flight. Existing entries stay available in private review.

Private records can include Author Stroke checks, authorized Codex attempts,
Flow redraws, explicit edits, comparisons and returned result evidence.
Check which records were captured before relying on an export.
Available records distinguish a new execution, cached work, retained edits,
compiler diagnostics, human decisions and agent assessments. A comparison can
remain unanswered. Explicit Skip represents an abstention. Corrections and
replacements keep their earlier evidence. Earlier corpus snapshots can
contain Flow pruning decisions. Opening the archive creates no new vote or
training target.
Known returned controller outcomes
and admitted ink observations have separate records and carry their reported
execution environment. An ink record requires a positive, validated ink frontier.

Review the retained record and the reasons for any missing components.
Some historical model records lack the original worker response. For a drawing or comparison image, Studio requires the exact
compiled program, a successful check at the recorded settings and a byte
match between the current rendering and the stored PNG. A historical
preview or set of comparison paths alone cannot supply an image. Unavailable
images do not erase the retained evidence or earlier judgments.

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

One writer owns publication and restart recovery. Studio verifies the selected
catalog before writes. Missing or corrupt historical geometry stays unavailable
without requiring every photo to pass a historical Flow check. Back up older
private files with the Library. A selected legacy candidate may still depend
on them.

A curated `.flowphotos` folder contains `photo-collection.json` and original bytes
at `images/<sha256>.asset`. Its schema-one entries retain names, image hashes and
sizes, original JSON provenance and optional acquisition-session keys. Loading
checks sizes, counts, paths, image decoding and hashes. Import commits the new
originals, metadata, occurrence receipts and manifest together. Two entries can
share bytes and remain distinct photos. Repeating a collection and entry ID
requires the same original and provenance. A matching retry preserves the
photo's current title and metadata. Independent single-file imports get separate
identities.

### Index earlier acquisitions

An older Library may require an acquisition index before retrying a collection
import or replaying a prior capture. New live captures and single-file imports
remain independent.

1. Open the original Library in Studio to establish its catalog identity,
   then quit Studio. Make a complete copy of the closed Library. Keep the
   original closed and unchanged through adoption.
2. Set `library` to the absolute path of the original, `copy` to the copy and
   `index` to a new file outside both directories. Keep the file private.
   Run from the repository checkout.

```sh
swift run HistoricalDrawingImport --export-acquisition-index "$copy" "$index"
swift run HistoricalDrawingImport --adopt-acquisition-index "$library" "$index"
```

3. Reopen the original in Studio and retry the import. Export can resume from
   its `.partial` file on the same copy. Adoption verifies the original catalog
   identity, revision and inventory before committing the receipts together.
   If the Library changed, start again with a fresh closed copy and index.

## Drawing exchange and physical evidence

**Export Drawing** writes the immutable revision and its required dependencies as
a Drawing Exchange ZIP. See [Drawing Exchange](DRAWING_EXCHANGE.md) for the
carrier, optional physical width and exact-reference rules. Use a full Library
backup to preserve authoring history and private evidence.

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

For catalogs created by the earlier apps, quit both apps and resolve any
pending publications before reconciling into a new directory. The command
checks compatibility of historical sessions. Keep the complete original
folders because reconciliation copies catalog rows and shared objects only.
Reconciliation refuses incompatible or incompletely indexed histories and
private evidence or study reservations that cannot travel with ordinary
rows. Even a reserved group with no answers can make a merge unsafe.
Keep both Libraries intact if refused. Removing a session header, a private
registry or a receipt can destroy the evidence needed to interpret a drawing.

```sh
recovery_dir="$HOME/Documents/Studio Catalog Recovery"
app_data="$HOME/Library/Application Support"
python3 Tools/DrawingExchange/reconcile_catalogs.py \
  --authoritative "$app_data/PortraitStudio/DrawingLibrary" \
  --received "$app_data/AdaptivePlotter/DrawingLibrary" \
  --output "$recovery_dir/DrawingLibrary"
```

Use `--library` to open the reconciled catalog. **File → Flow archive…**
can recover individual drawings from a session already in that Library.
For a standalone portfolio, use the [historical converter](#recover-historical-photos-and-plotted-drawings)
to recover photos and selected drawings. Conversion does not recreate a
writable session or turn earlier votes into current choices.

If an earlier recovery preserved the complete original portfolio in the
catalog, the offline exporter can reproduce its byte tree. Use the archive
ID from that recovery receipt, the closed Library and a new output directory
outside it with an existing parent.

```sh
swift run HistoricalDrawingImport --export-flow-history "$library" "$archive_id" "$new_directory"
```

The exporter verifies the archived inventory, file digests and history chain.
It recreates the administrative writer lock separately. Checkpoints remain
opaque. An ordinary session without a preserved original inventory cannot
supply this export.

## Historical research and baseline

The tag `portrait-studio-baseline-2026-10-11` remains a reproducible reference for
Flow Edge, Contour and Sketch renderer outputs. `make portrait-baseline-check`
checks those frozen kernels; it does not restore their old UI. Earlier SwiftSketch
feasibility, face-framing comparisons and sparse-surface exercises are recorded in
[Current Evidence](CURRENT_EVIDENCE.md). Their existing libraries and signed bundles
remain historical evidence. The optional SwiftSketch artist uses the pinned
local worker on the current crop.

To check a real crop locally, set STUDIO_GALLERY_SOURCE to the absolute
path of an approved photo and run `swift test --no-parallel --filter StudioGalleryTests.localPhotograph`.
The test uses a temporary library, runs the 13 local tracers, checks preview
replay, reports stroke counts or refusal reasons, and removes its library.
It never contacts a model provider or publishes drawings. Counts and distinct
previews measure software behavior. Assess likeness and expression in Studio.

Native layout regression checks run with `make native-layout-test` (also included
in `make journey-test`). The bounded-workspace fixture covers crop setup,
gallery review and the absence of archive controls at both sizes. Production hosts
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
