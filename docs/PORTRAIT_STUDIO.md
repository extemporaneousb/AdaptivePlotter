# Portrait Studio

Portrait Studio owns authoring and the photo library. Choose a crop, explore different styles,
then pick a drawing to refine, save and edit. Send the selected revision to AdaptivePlotter for placement and execution.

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

There are four starting points in **Drawing**. Each can produce an ordinary
Drawing for the same editor, export and plotter handoff.

| Action | Input | Output and feedback |
| --- | --- | --- |
| **Draw 6 drawings** | Current crop and count | Explore local styles. Choose a drawing for close variations or save it directly. |
| **Explore Artists** | Current crop | Compare up to five drawings by one artist, pick one and refine it. |
| **Prompt Agent** | Instructions and a blank field or prepared crop | Review the compiled result before saving. A compatible saved photo result can be compared with native Flow. Each remote request needs consent. |
| **File → New Drawing from Stroke Text…** | Text or a local .stroke file | Check and save a source-free Drawing. Diagnostics identify invalid input. |

**Explore Artists** lists nineteen live entries. Ten trace pixels and seven
transform another source's strokes. SwiftSketch predicts curves locally after
you click **Run local SwiftSketch**. Flow extension substitutes longer ends
where the pixels support them. Flow tone and Swept ink use Flow outlines to
support their shadow strokes. Four older IDs
remain readable in existing records. The separate **Redraw** command requires a
supported saved Flow recipe and its source. Editing a drawing does not imply
that its producer supports regeneration or learns from the edit.

### When Studio can show a drawing

Studio previews a drawing only after the Stroke compiler has produced the
ordered program and Studio has checked whether those paths can be drawn at
the review size. This applies to Stroke files, artist drafts and guides,
gallery cards, saved thumbnails, comparisons, edits and archive previews.

- Studio checks one pen style and drawing strokes only. A mixed-pen program
  or a calibration probe cannot supply a Studio drawing preview.
- Studio uses the target or requested physical dimensions, or the retained
  dimensions when reopening a Drawing. Without a size, it checks a **100 mm
  reference height**. The field and the requested size must have the same
  aspect ratio.
- The target's applicable material width takes precedence over the recorded
  nominal pen width. When neither is available, the stroke style supplies a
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
Check the grayscale **Current crop** preview. From a set of drawings, Studio
uses the exact analyzed crop for that set. No previous drawing is required.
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
Width, minimum useful length, wire increments and per-axis steps from a
selected target can tighten the checks. They measure a whole pen-down path,
so closely sampled curves remain possible. Studio also checks for retraces,
crowded near-parallel runs and collinear breaks that round caps could close.
A 0.4 mm pen requires 0.6 mm parallel centerline spacing. Ordinary crossings
and same-path joins are allowed. A failed or incomplete check blocks the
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

Choose **Save & Compare** on an eligible photo result to retain the drawing
and open the local comparison against matched Flow. The saved approval
records whether a guide was used. A Flow-guided result has already seen
that baseline and a revision has had another pass. Keep those conditions
separate from independent first attempts when interpreting choices.

You can also choose **Compare** in **Review tools** for a population member
or a saved drawing with verified photo context. The reference sits between drawings A and B. The
order varies. You may recognize work you saw before opening the pair.
Comparing alone creates no Drawing or image variant. **Save Flow** is a
separate local action. Close the comparison to save the original member.

Once both drawings and the photo appear, **Prefer A**, **Prefer B**,
**Reject both** and **Skip** record local responses even with private capture
off. Reject both records that neither drawing was acceptable. Opening the
same comparison again recalls your current choice and its exact alternatives.
Choose again to correct it or **Clear** to retract it. Skip leaves the prior
answer intact. Identical previews are for inspection only. Changing a
preference leaves saved drawings and the breeding roster untouched.

The pair shares the prepared pixels, mask, transforms, field, requested size,
display width and reference renderer. Both sides must fit 1,500 strokes and
20,000 points with zero artist feedback calls. Both programs must pass the
mark checks at the shared requested size, or at 100 mm reference height if
no size was requested. Replay rechecks the exact program, crop, pen and
size before a decision can count. The comparison assumes no device target
and supplies no physical pen measurement. Results with
a target, blank-field drafts and earlier Codex drawings lacking a verified
context stay available for inspection outside this comparison.

An eligible save commits its prompt-free comparison evidence with the Drawing.
Hosted work retains its original consent requirement. Reopening and comparing
a saved work needs no private collection or new model request. An imported
producer receipt alone does not establish a local comparison attempt.
The older private assessment format retains its own rubric and verification.
The comparison view no longer offers remote judging.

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
the pointer to complete a path. Studio compiles and checks the new set of
visible strokes before displaying it. A failed edit clears its preview and
disables **Done**. Use **Undo** to return to the preceding draft.

**Restore** shows removed strokes in gray only if the complete restoration
would pass the checks. **Undo**, **Redo** and **Restore All** remain local
until **Done**. Each membership change checks the exact strokes that remain.

**Original** checks the opening revision separately. **Source Photo** aligns
only the current visible strokes with their verified retained photo and crop,
even when **Restore** is selected. Both comparisons preserve the draft.
**Stretch Artwork** changes the field dimensions and remaps its points in a
separate child revision. A retained physical size still has to match the new
field proportions. Apply stretch to a clean draft. Save or undo it before
further path editing.

**Done** saves an immutable child with its exact parent reference. Moved,
reshaped and stretched strokes keep their IDs. Added strokes receive new IDs
and unchanged strokes preserve their paths. An unchanged draft reuses the
opening revision. A saved drawing needs at least one stroke. **Parent Drawing**
and **Child Drawings** open retained related revisions. If no nominal pen
width was recorded, the editor uses the stroke style’s reference width.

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

## Build a portfolio

1. Select a photo in **Drawing**. Under **Choose crop**, choose **Face**,
   **Whole photo** or **Custom**. Drag a rectangle or move and resize it.
   **Previous** restores a prior crop and background setting. Without a detected
   face, automatic framing uses the whole image. Switch off **Draw background**
   to use the person mask when available. If the original is missing, restore
   it and choose **Retry photo**.
2. Set **Drawings** from two to six. The button updates with the count.
   **Draw 6 drawings** starts with a range of line styles and densities made on
   this Mac. **Prompt Agent** opens a separate draft for one directed drawing.
3. Click a drawing to select it. **Enlarge** and **Show all** switch between
   the selected drawing and the grid. **Explore styles** tries a fresh mix on
   the same crop. **More like this** makes close variations using only your
   selection as the source. Both actions use the count beside the drawings.
   Studio may show fewer drawings when too few distinct options pass the
   stroke checks. Pick a variation to refine it again or use **Previous set**.
   None of those actions votes or saves a Drawing.
4. Click the crop thumbnail to reframe. **Back to drawings** discards draft
   crop changes and restores the set and selection. Drawing from a changed
   crop starts a separate set. **History** reopens the earlier sets for this
   photo. **Load earlier drawings** fetches another page. Use **Index earlier
   drawings** if an older Library needs an index.
5. **Save drawing** keeps the selected paths and opens the shared editor for
   **Edit**, **Export Drawing** or **Send to Plotter**. **Open drawing** reuses
   the same saved revision.

### Choose an artist

Click **Explore Artists** from the crop or the drawing grid. Select a name on
the left to see what that method does to this crop. **Balanced** uses the
artist’s regional settings or the middle audition setting for a layer without
tuned fractions. The other examples admit fewer or more of the ranked marks
in the features, face and surrounding area. The Flow outline supporting a
shadow treatment varies with the amount of detail. These are samples of the
available strokes. A crop with few marks can give fewer distinct choices.

**Contour** follows brightness boundaries. **Sketch** traces fine centerlines.
**Hatch** draws horizontal bands of shade and **Crosshatch** adds vertical
marks in deeper shadows. **Sketch + Hatch** combines centerlines and shading.
The new Hatch entry has its own key, separate from archived Engraving drawings.

**Right-angle Flow** fits horizontal and vertical runs to each observed
contour. **Lost Edges** looks for a weak stretch between stronger sections
or an end fading into light. It can also drop a faint secondary mark.
These two artists keep their own strokes when making variations. The
original Flow layer would reintroduce diagonals or fill the gaps.

To judge the effect of omission, choose **Lost Edges → Set up comparison with
Flow**, then **Draw**. Under **Review tools → Compare A/B**, choose the
drawing that better captures the sitter or skip. This view hides the names
and counts. You may recognize drawings from the gallery. The pair uses
both complete layers so a split contour cannot change which other marks
qualify through ranking. Studio declines the comparison if neither side loses
ink or if either exceeds 1,500 strokes or 20,000 points.
A choice records a preference. The current rule for placing gaps is fixed.
The separate **Lost edges** prompt asks the agent to make its own decisions.

**Run local SwiftSketch** starts one local preview for the current crop.
You can switch artists, close the panel or work on a different photo.
**Show** in the SwiftSketch status row returns to that exact crop and opens
the pending or finished preview. A completed run leaves the current view
alone. **Cancel** stops a run, **Discard** clears a result and **Retry
SwiftSketch** retries a failed preview. Use or discard the result before
starting another crop. The preview lasts until you quit Studio.

Browsing or cancelling leaves history alone. Select a card and click **Use
drawing** to open the exact set in History with that card selected. **More
like this** uses the selected drawing as the sole parent and recruits new
marks only from that artist. Repeat with any new favorite. **Explore styles**
returns to a mix of artists. Explicit **Save drawing** retains a revision.

### Optional methods and review tools

**Explore Artists → Other studies** offers individual studies. The default combines
different line styles. **Mark styles** compares mark sources, **Flow variants**
changes tracing and **Line variations** changes stroke geometry. **Model studies**
uses the installed SwiftSketch CPU worker. **Facial detail** and **Feature lines**
need usable face regions. **Implied contours** compares Flow and Lost Edges
on any crop that supports an omission. Choose **Use mixed styles** to return to the default.

**Review tools** opens comparisons and playback. **Back to drawings** pauses playback.

1. **Remove** hides a drawing and excludes it from future comparisons and
   playback. **Removed → Restore** reverses that decision. A saved copy
   remains in the Library. Removing the last drawing requests a replacement.
   **Keep panel** or **Keep & next** approves previously unjudged drawings
   in the initial style set. **Shuffle** rotates available drawings without
   voting. **More drawings** shows the rest.
2. **Play** adds one drawing immediately and then one per interval. Playback
   can combine multiple available drawings. **Pause** and **Resume** control
   the clock. **Add one** makes one drawing and stays paused. Choose **Manual**
   or an interval of 1, 3, 6 or 10 seconds. Playback pauses after 12 steps.
3. **Compare A/B** asks which drawing better captures the prepared photo. Press **A**
   or **B**. Both stay eligible. **Skip** or Space retires the question without
   a preference. With no response, a new question appears after 10, 20 or 30 seconds.
   An unanswered question can return. The last remaining unanswered pair stays
   available. Use **Hold** or **H** to stop the timer. **Previous** recalls the
   last question and holds it for inspection or correction. Answering restarts
   rotation. Skipping a recalled question leaves its earlier answer intact.
   **Draw on timeout** adds one drawing per timeout up to the run limit.
   Entering review during playback enables this option. Answering or skipping
   the last distinct pair can request a birth to continue. In the initial
   style set and Implied contours this requires enabling timed drawing. Reopening a fully reviewed
   generation alone never triggers a birth.
   **Compare source** lets you judge a scored drawing against its fixed original.
4. **Rounds** runs zero to five optional optimization passes. Zero starts
   unscored. Positive values use fixed geometry scores by default. In a paused
   generation, **Try local ranking** fits verified choices for this photo and
   crop. The status shows the informative pair count. **Use fixed** discards
   the active experiment. Resuming a saved session leaves learned scoring off.
   An invalid fit, excluded photo or changed decision returns to fixed scoring
   with a reason. Only future births can change. Playback pauses after 12 steps.
5. **Save** publishes the reviewed paths as a native Drawing and opens **Edit**,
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
drawing history. History preserves the stroke bank, membership, ancestry
and judgments needed to resume and to reproduce feedback. **Save** promotes
one chosen member. **Open** reuses its saved revision.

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
photo, browsing saved Drawings and generating populations do not read this archive.

## Manage photo metadata and returned results

Originals, generations and judgments are autosaved. An interrupted publication
may already be durable. Studio checks the original operation on retry, including
the exact generation or saved Drawing. It blocks further changes while recovery
is required.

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

## How evolution uses choices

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
Structural bounds stay attached to fixed founder references. They limit
changes in stroke count, ink and coverage. They cannot establish likeness or
detect a lost pupil or eyeglass rim.

Studio stores explicit choices, skips and saves with the generation. It uses
the current roster to select parents and recorded pairs to avoid repeating
questions. Edits produce new Drawing revisions. Old preference fits and scores
remain historical evidence. The archive never contributes training labels.
Only an explicitly requested local fit can influence the population.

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
- [Vinker et al., CLIPasso](https://arxiv.org/abs/2202.05822) optimizes Bézier curves
  through a differentiable rasterizer and CLIP perceptual loss. Live population
  breeding does not optimize that loss or continuous curve parameters. Its optional
  SwiftSketch source is not CLIPasso.
- [Lin et al., Preference Exploration](https://proceedings.mlr.press/v151/jerry-lin22a.html)
  alternates pairwise preference elicitation with optimization of expensive outcomes.
  Studio's bounded question heuristic has no Bayesian outcome model or
  acquisition-function guarantee.

### Author an artist

```text
Artist.draw(request, context) returns a StrokeDocument
    ↓
ArtistHost checks the budget and calls StrokeCompiler
    ↓
DrawingProgram
├─ ArtistArtwork → Studio preview and ranking
├─ Drawing revision → Library → ArtistArtwork → comparison
└─ Plotter placement → plan → device checks → wire schedule
                                               └─ panel and camera overlay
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
reopen. The artist gets no canvas, ranking callback, storage writer or controller.

A new local implementation can call `StudioArtists.draw(_:request:input:host:)`
with its own namespaced identity and revision, optional verified crop, and
matching field. Use `StudioArtistProof.retain` only on explicit Save. A sampled
photo invocation with `ArtistBudget.comparison` and no device target is eligible
for the matched question. The Library verifies its invocation, preparation and
program on replay. The ordinary **Compare** action pairs it with Flow. The
comparison API can also pair two eligible saved revisions. Adding a menu
entry or a technique to Explore is a separate discovery choice.

[ArtistBoundaryTests](../Tests/PlotterAppTests/ArtistBoundaryTests.swift)
defines an artist outside every production registry. Run
`swift test --no-parallel --filter ArtistBoundaryTests` to exercise rendering,
ranking, Library reopen, comparison, simulated camera and device preparation.

### Add a mark source to Explore

[StudioArtists.swift](../Sources/PortraitArtists/StudioArtists.swift) registers
built-in Studio actions. [PopulationMarkSource.swift](../Sources/PortraitArtists/PopulationMarkSource.swift)
defines mark proposals used by the population artist. **Explore Artists** shows
live components. The linked guide covers both levels. The bundler runs the newly built executable with `--artist-guide`
before signing and includes `Contents/Resources/Artists.md`. That command
exits before creating a window, library or camera. To inspect the same document
from a SwiftPM checkout, run `swift run PortraitStudio --artist-guide`.

1. For a new mark source, add an immutable registration next to its peers. Supply a permanent archive
   key, title, method, supported studies, input scope, requirements, stroke limit,
   initial regional fractions and proposal. Append its key to `StudioArtists.components`.
   Preserve existing keys and order. Mark a discontinued entry `.archived`
   with no studies so its saved strokes still decode.
2. Choose the proposal that describes the work. A native kernel declares its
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

### Source preparation and local inference

The renderer caches one oriented source and crop at a maximum analysis dimension
of 320 pixels. Matching studies share a bank and index. A new vocabulary can
reuse existing layers. Only the requested layers and dormant alternatives
enter the stored pool. The native structure and tone kernels share one
orientation field. Contour, Sketch and the hatching artists share their smoothed raster. Inference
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

Stippling, wave, facet and generic engraving remain decodable historical
layers. Pools lacking a field-space width are review-only. Existing native
Drawings still open. No image-depth estimator supplies geometry, occlusion or
surface normals. The optional SwiftSketch worker generates paths from the
prepared crop. It does not train on the operator's choices.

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

The bank contains proposed marks. Studio assembles their ordered field
vertices into a Stroke document and calls the shared Stroke compiler before
ranking or presentation. Learned features use the compiled paths. The fixed
score reuses crop coverage only after comparing every compiled vertex to
its indexed line. A score supplied in the member record has no authority.
The gallery and Save use the same receipt, style and stroke IDs. A new save
must match the displayed program exactly. Ranking before a round exists
uses the same geometry without a retention receipt.

Population cards use the [standard preview](#when-studio-can-show-a-drawing)
at 100 mm reference height. Comparisons with an intended size use that
size for pen width, detail and clearance. Earlier PNG recipes remain
available for verification of historical evidence.

Reopening checks the visible and reserve members and ancestry against
current rules. If the check fails or reaches its work budget, the study
retains its source data and existing Drawing links. Only individually
admitted members can display artwork. A missing field width or a rejected
member never falls back to raw paths. Step, Play, judgments and new Save
are unavailable in this state. **Regenerate from
this crop** uses the saved analyzed crop and creates a separate current-policy
generation. The retained study remains available in history.

At final placement AdaptivePlotter checks the complete ordinary drawing
against current X/Y controller settings, including any selected frame. Each
stroke must span a configured step on at least one axis after wire rounding and
coalescing. The check includes vertices of paths that return to their start.
Small features can remain in an otherwise representable stroke. On live
hardware, missing controller readback blocks device preparation and Draw.
Studio can still check a drawing at its review size. Draw uses the admitted
schedule and checks current configuration and settled position before
motion. It checks pen-relative length and
clearance on both placed paths and nominal wire moves. Without a selected
material, the compiled reference pen supplies the limits. Physical width
remains unknown. Changing size or material can invalidate a Studio preview
for execution. A smaller rendering on the monitor never changes plot size.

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
face-classified marks. Feature lines substitutes observed Flow feature strokes.
Implied contours randomizes the order of one unscored pair. Whole strokes can
cross region boundaries. These are within-photo contrasts, not established quality gains.
Optional sources share the same bank, geometry admission and founder treatment.
Scored starting panels optimize each founder separately, preserving their distinct
roots instead of choosing every position from one winning family.

The live population includes current positions and displaced individuals not killed
by the operator. The viewport remains bounded while the roster grows. Birth chooses
live sources without replacement, with a preference for unlike mark vocabularies
when choosing a second source, and bounded retries when no valid variation is found.
Style auditions uses family rotation and novelty. Other studies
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
unbounded density growth. A feature-classification error can still lose a
pupil. The current policy keeps those structural references fixed across
votes and kills.

A birth proposes a bounded set of compatible candidates before ranking.
Unscored selection takes the first admissible proposal. Fixed or experimental
ranking takes the highest score, breaking ties by proposal order. Optional
refinement rounds apply to the changed slot. Other positions stay untouched.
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
If none is found, sampling continues across styles. When all distinct live
pairs have been reviewed or skipped, Compare A/B can request one birth within
its budget. Hold prevents that request. Correcting a pair preserves the
earlier event and records the new answer. Skipping a recalled pair leaves
its earlier preference intact.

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
`adaptiveplotter.portrait-review/1` freezes the starting roster and any earlier
actions. New choices append to `studio.decision/1` in Library commit order.
Each comparison records the question, ordered presentation, exact targets and
the receipt for the displayed images. A correction identifies its predecessor.
Private copies share the original event ID and contribute no additional votes.
Deleting a private capture leaves the independent local decisions in place.
Earlier reviews, skips, timeouts, direct roster changes, saves, agent responses
and incomplete evidence contribute no ranking labels.
A save and its event commit atomically. The native producer binds the member,
pool digest, crop and generation. Edits produce immutable native children. No plotter operation is
part of generation, review or retention.

For a prospective evaluation, reserve unseen people and lighting conditions
before tuning. Sample crops with and without glasses. Randomize pair sides and
compare fixed scoring and unscored panels at equal review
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
are separate from decisions. Decisions record the action and its targets.
An automated step cannot create a preference. The trace omits photo bytes,
names and path coordinates. It still contains judgments and identifiers.
Keep it private. A trace write failure disables tracing for that run and logs
an error without changing the Library transaction.

Follow previous IDs to separate branches. Compare stroke diversity and coverage
as depth increases, then examine matched versus broad questions. Decision counts
include corrections. A score increase alone is insufficient evidence of better
drawing. The summarizer reports unlinked rounds separately and returns a nonzero
status for malformed rows. Run `python3 -B Scripts/test_summarize_population_trace.py`
for its fixture checks.

### Experimental local ranking

A fit freezes one exact crop, question and rendering policy. The training
rows are effective operator choices backed by replayed displays. The split
registry connects source bytes, occurrences, ancestry, capture and declared
sessions, declared subjects, pools and comparisons before curation. An
excluded bridge or conflicting reservation blocks the affected component.
Ordinary fits work with private retention off. They cannot use study
responses, historical ratings or private-only assessments.

The ranker fits a regularized logistic model on differences in log stroke
count, length normalized by the field diagonal, crowding, contour coverage
and orientation agreement. The last two compare rendered geometry with a
32 × 32 grid of the prepared image. The experimental eye, rim and face
contour features are an ablation only. No feature identifies an artist.
Population proposals share the same ancestry, geometry and diversity checks
in every mode. A birth using the ranker records the task and policy hashes.

For an engineering rehearsal only, run

```sh
scratch="$(mktemp -d)"
STUDIO_SYNTHETIC_STUDY_OUTPUT="$scratch/output" swift test --no-parallel --filter StudioStudyTests/rehearsal
```

This uses twenty generated inputs and simulated responses. It reserves
groups inside a disposable Library. It measures implementation behavior.
The [earlier steering pilot](CURRENT_EVIDENCE.md) and simulated responses
supply no evidence of benefit to the operator.

The separate study entry point requires a dedicated study Library, a pinned
version 1 manifest and a fresh output path. It remains dormant in ordinary
Studio. A study manifest records a UUID, seed and twenty entries, each with
a Photo reference, initial generation ID and exact stroke style. Each subject
and session must be declared. Use previously unseen disconnected groups,
one bank per group, at least 24 distinct candidates and two same-family
pairs within 10% of one another in stroke count. Starting the study reserves
these groups. A failed run cannot silently replace an assigned group.

The study locks eight support questions, two broad queries, two matched
queries and a reversed repeat per group. Only the support prefix fits a
temporary policy. The fixed proxy substitutes when fewer than four pairs
are informative or fitting fails. Each arm gets twelve births with five
attempts each. The local output contains the schedule and its digest, the
frozen support tasks, per-group results and a report. Treat it as private.
The study never activates a policy. The comparison with fixed requires
separate human evaluation and review.

### Local performance checks

Run a single-crop trial on a local image with

```sh
PORTRAIT_POPULATION_IMAGE="/absolute/path/to/photo.jpg" swift test -c release --no-parallel --filter PortraitPopulationBenchmark
# Also exercise the installed SwiftSketch worker and repeat the exact study from cache.
PORTRAIT_LOCAL_MODEL_REPLAY=synthetic swift test -c release --no-parallel --filter StudioLocalModelTests/localModel
```

The first test creates a disposable Library. The first panel timer begins after
photo retention and includes analysis, mark construction, the Library commit
and vector preview preparation. The restore step reads the stored pool, verifies
the exact member order and geometry indices, then branches with three fixed
scoring rounds. It records retention, switching the warm crop
to Line variations and a subsequent birth separately. The one-image
trial supplies synthetic votes only within its temporary Library. The second
test uses a generated image in a disposable Library and checks the pinned
worker, warm reuse, deterministic offspring, saved model and native members
and corpus evidence.

Measure release builds on the target machine. Debug geometry validation has
a substantially different cost. These measurements exclude display compositing
and physical plotting.

Run the focused suites with `swift test --no-parallel --filter 'Population|SidebarCollapseTests|StudioHistoryNavigationTests'`.
The separate `StudioArchiveRecoveryTests` suite requires `STUDIO_BASELINE_ROOT`
pointing to a frozen synthetic fixture directory and `STUDIO_ARCHIVE_PIN`
containing the independently recorded SHA-256 of `archive/manifest.json`.
Run that filter separately. The tests verify and copy the fixture before opening it.
Opt-in offscreen shell checks use `PORTRAIT_NATIVE_AX_CHECK=1` and
`--filter PortraitStudioShellTests`. They use a disposable catalog, fake driver
and fake destination.

## Retain a private corpus

Open **Portrait Studio → Data & Privacy…** and enable **Retain new drawing
attempts and feedback**. Retention is off by default. Studio checks consent at
operation admission. Turning it off revokes the authority of operations already
in flight. Existing entries stay available in private review.

Studio records Author Stroke checks, authorized Codex attempts, Flow redraws, Population and Model study attempts and saves, explicit edits, comparisons and returned result evidence.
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
Some Model replays have a verified bank receipt but lack the original worker
response. For a drawing or comparison image, Studio requires the exact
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
remain independent. This index is separate from **Index earlier generations**.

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
writable session, import votes for population scoring or fit a model.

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
remain historical evidence. Current population authoring does not restore their
separate Artists, Review or Save Drawing flows. The opt-in Model studies source
uses the pinned local SwiftSketch worker through the current shared population
and native Drawing path; it does not replay those historical experiments.

Native layout regression checks run with `make native-layout-test` (also included
in `make journey-test`). The bounded-workspace fixture covers crop setup,
population review and the absence of archive controls at both sizes. Production hosts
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
