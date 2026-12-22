# AdaptivePlotter

AdaptivePlotter is a native macOS Swift application for one local plotter and
one camera. Portrait Studio is its separate photo-to-drawing application.
[Drawing Exchange](docs/DRAWING_EXCHANGE.md) defines the immutable revisions
and physical-run records shared between them.

## Independent Portrait Studio

Import or capture a photo and choose a crop. In **Explore Artists**, pick one
local artist or **Draw All** at the same review height. SwiftSketch runs
separately. **Prompt Agent** opens a directed Codex request. Compare any
two eligible results for that crop. **History** keeps the choices for each
photo. **Save** keeps a drawing. Use **View saved** to edit, export or
**Send to Plotter**.

**File → New Drawing from Stroke Text…** accepts typed or imported Stroke text.
**File → Flow archive** opens older Flow results for the selected photo.
AdaptivePlotter keeps its own jobs and
physical-run evidence. Export a run result to link the job, plan and retained
evidence back to the exact Studio revision.
[Portrait Studio guide](docs/PORTRAIT_STUDIO.md)

```sh
make portrait-studio-app
```

Use the `Portrait Studio.app` Desktop shortcut to open the signed release
(`com.bullard.PortraitStudio`).
The default catalog is `~/Library/Application Support/PortraitStudio/DrawingLibrary/`.
Pass `--library` with an absolute path to use a different catalog.

## Operator journey

Select a controller and choose **Connect**. **Enable Motion & Raise Pen**
authorizes the current session and settles Pen Up using the current settings.
The **Learning Path** panel shows the selected exercise and its current actions.

1. **Plotter Calibration**
   - **1.1 Identify and Calibrate the Pen**
   - **1.2 Measure and Center the Drawing Boundary**
   - **1.3 Calibrate Camera from Pen Cap Positions**
   - **1.4 Calibrate Pen Tip from Corner Marks**
2. **Drawing Validation**
   - **2.1 Draw and Validate the Drawing Border**

Use **Capture Pen Cap** to retain the cap reference. The camera calibration uses
three exact frames per sample and reserves two machine positions as holdouts.
Cap spread is diagnostic. The tip calibration draws four supervised circles
and fits their centers from four clicks on one frozen frame. A successful fourth
click commits the pen-tip registration. **Draw and Validate Drawing Border**
then owns baseline capture, motion, reveal, observation and comparison. Review
the retained exact-frame comparison after the exercise.
[Exact sequence and recovery](docs/DISCOVERY_AND_OBSERVED_TRIAL_PROTOCOL.md)

**Use Saved Learning** applies a compatible retained package. **Re-establish
Position from Camera** revalidates position with the same camera and settled
Pen Up. **New Sheet — Same Contact Plane** requires fresh coverage confirmation.
**Contact Plane Changed** invalidates dependent tip authority.
[Learning checkpoint and applicability contract](docs/PRODUCT_CONTRACT.md#applicability-and-durable-checkpoints)

## Drawing on the plotter

Open **Drawing** to place a received revision or select a catalog drawing.
**Pen & Material** sets the applicable ink width. Inspect the placed plan over
the video and confirm that the current sheet covers the working extent.
**Position Drawing** moves or scales the artwork frame. **Draw frame**
adds planned ink along that frame. With current calibration, Drawing Border
validation, sheet coverage and motion authorization, choose **Draw**. The
run retains the plan, controller chronology and available observation evidence.
The separate **Active Learning** workflow retains training and held-out trials
for diagnostic model comparison.
[Drawing contract](docs/PRODUCT_CONTRACT.md#direct-drawing-studio-boundary)

An outside-applicability plan can execute but invokes no Vision and records
zero verified strokes as non-attributable. At `DOC-01`, extrapolated geometry
could incorrectly become attributable. `FIX-01` established the current boundary.
[Observation and comparison protocol](docs/DISCOVERY_AND_OBSERVED_TRIAL_PROTOCOL.md)

## Workbench and evidence

Stop and Voice stay in the toolbar when the Learning panel is hidden. Video
Settings owns camera selection, viewport and scene overlay controls. Fit,
zoom and pan change the visible camera rectangle. Controller acceptance,
Idle/final MPos, camera pixels, Vision inference and operator assertions are
separate facts. Only observed ink verifies a mark. Uncertain motion or
possible ink requires explicit recovery and never triggers an automatic redraw.
[Product contract](docs/PRODUCT_CONTRACT.md)

**Diagnostics** (⇧⌘D) exports owner revisions, transition and refusal history,
selected/run plans and the displayed raw pixels when available. To inspect an
existing native session:

```sh
python3 Scripts/inspect_running_app.py --output /tmp/plotter-inspection --export-diagnostics
```

Use a new output directory. Add `--pid` when multiple copies run or
`--samples 12 --interval 5` for timestamped samples. The inspector reads the
existing process and records partial evidence on failure. Native window and
Accessibility capture require an unlocked console with the relevant permissions.
Exit status is 0 for complete reports, 2 for no native sample and 3 for partial
inspection or export failure.
[Native diagnostic boundary](docs/SWIFT_ADAPTIVE_PLOTTER_ARCHITECTURE.md#runtime-owners)

## Portrait Studio development baseline

`portrait-studio-baseline-2026-10-11` pins the embedded Studio before separation.
Its production source matches `ffd0c6c5a46d24c8e557535fae750ab84c7bf0ef`.
The baseline tests freeze the input hash, ordered geometry and program content
hashes for Flow Edge, Contour and Sketch. Flow Edge was the renderer in that baseline.

```sh
make portrait-baseline-check
```

For before/after comparisons, set `PORTRAIT_BASELINE_OUTPUT` to distinct absolute
directories in the tagged and candidate worktrees. The command exports the PGM,
options, programs and reports. Use one test executor at a time and record commit,
Swift and macOS versions. The baseline used Apple Swift 6.1.2, macOS 15.8.1,
x86_64 and debug. The tagged results cover the fixed image and preset.
[Current package topology](docs/SWIFT_ADAPTIVE_PLOTTER_ARCHITECTURE.md#package-topology)

## Build, test, and launch

Requirements:

- macOS 14 or later;
- Swift 6.1.2 or later;
- Xcode Command Line Tools;
- a signed-bundle launch for camera or controller work.

Common commands:

```bash
make help
make build
make portrait-baseline-check
make drawing-app-test
make quick-test
make journey-test
make test
make check
make strict-check
make app
make validate-app
make run-app
make run-app-simulated
```

`make drawing-app-test` runs the current-format browser, editing, Library and
Plotter handoff suites on disposable data. Use it while changing Drawing workflows.
`make quick-test` and `make test` run test cases serially. Concurrent person
segmentation requests can stall in Apple Vision on the validation Mac. SwiftPM
still compiles in parallel. The quick target excludes retained end-to-end Learning
Path routes. `make journey-test` runs those routes
sequentially. `make test` runs the complete suite. `make check` adds signed app,
launcher, repository-contract, and diff validation; `make strict-check` repeats
that gate with complete Swift concurrency checking and warnings as errors.

`make app` and `make portrait-studio-app` deliver optimized, signed apps to
the Desktop. For a local debug build of one product use `make app APP_CONFIGURATION=debug`
or `make portrait-studio-app APP_CONFIGURATION=debug`. Developer `make run-app`,
`make build` and validation targets still default to debug. Debug builds can
run camera and Vision processing more slowly. Use
`make preview-performance-gate APP_CONFIGURATION=release` when measuring optimized
application performance. The bundle and preview-performance report record the
build configuration; performance claims must identify it.

See the [operating protocol](docs/DISCOVERY_AND_OBSERVED_TRIAL_PROTOCOL.md) for
cap capture, calibration compatibility, same-plane paper replacement and retained
four-mark evidence.

For an isolated, synthetic 1080p detector comparison, run
`ADAPTIVEPLOTTER_VISION_COST=1 swift test -c release --jobs 4 --filter FrameVisionTests/sceneKernelCost`
(and repeat with `-c debug` for comparison). It reports pen-only, pen-plus-armature,
and a restricted search region, with one warmup and eight timed scans per case.
Hashing and UI work are excluded; this is not a live-session benchmark.

`make run-app` constructs the signed bundle and uses the single-instance
launcher. Do not run the raw SwiftPM executable for camera or controller work.
The launcher activates the exact existing bundle when possible and refuses
wrong-path or competing raw processes without terminating them.

`make run-app-simulated` uses the same signed bundle, singleton launcher,
identity validation, and activation proof, but passes a nonpersistent startup
argument that enters causal **SIMULATED** mode without camera discovery,
selection, or startup. It refuses an already-running app because that process's
startup mode cannot be changed or proven. This is the reproducible nonphysical
visual-inspection command; it does not provide camera, controller, motion, pen,
calibration, operator-click, or observed-ink evidence.

The current sparse calibration implementation has automated and simulated
evidence only. No current physical camera/controller/pen/operator-click or
observed-ink validation is implied. See [Current Evidence](docs/CURRENT_EVIDENCE.md).

## Authoritative documents

Start at [Document Routing](docs/INDEX.md) for the product, operator, architecture
and evidence authorities. The [Roadmap](docs/ROADMAP.md) lists unfinished work.
[Current Evidence](docs/CURRENT_EVIDENCE.md) records verified outcomes.
[Attended Hardware Runbook](docs/ATTENDED_HARDWARE_RUNBOOK.md) defines human-attended
validation.

## Development contract

Follow `AGENTS.md`, `.codex/skills/adaptiveplotter/SKILL.md`, and
`blackdog.toml`. Normal implementation begins and lands through repo-local
Blackdog in its recorded task worktree and target branch. Never upgrade
automated or simulator results into attended physical evidence.

### Desktop release

Run `make app`, `make portrait-studio-app` or `make release` to build both
optimized, signed apps and refresh the two clickable Desktop items,
`AdaptivePlotter.app` and `Portrait Studio.app`. Either app target delivers
the pair so Studio and the plotter share the same Drawing implementation.
Quit both apps normally before refreshing. The command refuses to replace a
running bundle or an unrelated Desktop item. If publication was blocked by an
open Desktop app, quit it normally and retry with `make publish-desktop` from
the same checkout while the prepared release pair is still in place.
The shortcuts are symbolic links to
`~/Desktop/AdaptivePlotter/AdaptivePlotter.app` and
`~/Desktop/AdaptivePlotter/PortraitStudio.app`; existing verification files in
that directory are retained. Each bundle has its own signed icon resource.
Double-clicking either item starts its normal live app; simulation remains an
explicit launcher option.

`make release-build` builds and validates without publishing; `make publish-desktop`
refreshes from already prepared `.build` bundles. Publication stages and validates
both apps before replacing either. Before committing, it follows both Desktop
shortcuts and checks that the executables and Info.plist files match the signed
source bundles. A failure rolls back the pair. The next publication recovers an
interrupted transaction. For a disposable publication test, use
`python3 Scripts/publish_desktop_apps.py --home /absolute/temporary/home`.
Package-only targets, explicit debug builds, tests, validation and the local
launcher keep the existing Desktop release intact.

`make desktop-release-test` tests rollback and collisions, then signs disposable
Mach-O fixture apps and tests output overrides, icon tampering, and publication
in a temporary home without launching either app.
