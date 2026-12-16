# AdaptivePlotter Swift Architecture

Status: current as-built package and ownership architecture

This document owns package boundaries, runtime owners, data flow, and dependency
direction. Product invariants live in [Product Contract](PRODUCT_CONTRACT.md),
the exact operator sequence in
[Discovery and Observed-Trial Protocol](DISCOVERY_AND_OBSERVED_TRIAL_PROTOCOL.md),
the sole target migration in
[Episode Architecture Execution Plan](EPISODE_ARCHITECTURE_EXECUTION_PLAN.md),
and verified status in [Current Evidence](CURRENT_EVIDENCE.md). Planned episode
packages and ownership transfers do not become part of this as-built document
until their work package lands and its superseded path is removed.

The accepted [workbench and portrait completion correction](EPISODE_ARCHITECTURE_EXECUTION_PLAN.md#workbench-and-portrait-completion-correction-2026-09-08)
passed full strict run 31: 997 Swift functions passed, five opt-in skips, zero
failures, with release/signing/launcher/bundle and documentation checks passing.
Independent critic 9 found no remaining blocking software issue, and the exact
tested signed app was delivered without launching. The descriptions below reflect
the current workbench surfaces, exclusive camera ownership, accepted-completion restoration,
persistent target, canonical Draw readiness and retrospective analysis. Native
attempts reached no controls in the locked GUI; actual camera workload and physical
acceptance remain unverified. Current Evidence owns exact receipts and limits;
software acceptance and delivery do not assert Git landing or attended success.

## Independent axis calibration ownership

`ControllerAxisMetric` in PlotterRuntime owns validated immutable frame geometry,
ruler observations, independent axis factors and exact setting proposals. An exact
Stage Four checkpoint and matching registration bind the historical controller
context. `DrawingRunEvidenceArchive` schema 5 reads schemas 1–5 and retains review deletion
tombstones, metric
measurements, prepared calibration attempts and separate terminal receipts alongside
existing drawing records/attempts. Record revision still equals record count;
supplementary facts do not reinterpret historical revision semantics. All mutations
preserve these arrays, validate identity/lineage/proposal derivation and use the
existing checksummed atomic store. Source packages are historical evidence only.

`PlotterControllerSessionIntent.applyAxisCalibration` carries only a proposal UUID.
The existing application/session owner resolves its exact value, retains preparation
and terminal callbacks, and dispatches through `PersistentMachineSession` and
`RunInterpreter` to `MachineController`. The same finite exclusive operation spans
fresh passive context, pre-write persistence, the two individual commands and
readback. Actual transfer and acknowledgement receipts remain distinct. The
interpreter and controller join admitted calibration before disconnect; terminal
publication belongs to the retained session operation even during shutdown.

`PlotterArtifactResetPlan.axisCalibration` carries the exact dependent reset context
through the existing Boundary reservation, persistence and local invalidation
transaction. The existing application state port persists the machine-geometry
identity and canonical prefix. `AxisMetricLearningTransition` reconciles a pending
durable attempt from the existing asynchronous startup archive read before Saved
Learning becomes available; it has no controller port. Native construction never
loads Drawing history. Learning, reset, paper changes and Draw remain unavailable
until recovery settles; cancellation/shutdown prevents late authority publication. The measurement view owns only editable text and exposes explicit Save and
Apply callbacks. It uses a proportional controller-coordinate diagram, not a claim
of retained physical ink imagery. The drawing owner preserves old-geometry possible
ink until actual paper replacement. This adds no planner, runner, camera or journal.

Setting commands use three decimals to match standard GRBL setting-report precision;
fresh readback must still match the exact proposal and unchanged remaining context.
See upstream [GRBL reporting configuration](https://github.com/gnea/grbl/blob/master/grbl/config.h)
and [settings report](https://github.com/gnea/grbl/blob/master/grbl/report.c). These
protocol facts do not establish the identity or physical behavior of the live firmware.

## Package topology

The [Portrait Studio baseline](../README.md#portrait-studio-development-baseline)
records the pre-extraction `PlotterApp` implementation and frozen renderer outputs.
The two macOS applications have distinct owners. `PortraitStudio` opens the
authoring catalog and composes photo acquisition, population studies, direct
Stroke text and Codex authoring.
`AdaptivePlotter` receives a selected immutable revision and owns placement,
machine calibration, execution and physical evidence.

The standalone Studio executable owns the restricted signed Codex subprocess.
StudioUI supplies the typed transport request and manages explicit submission
consent, cancellation and the active Drawing selection. The Codex artist
parses returned Stroke through the same ArtistHost and compiler as other
artists. Photo-backed requests send a PNG derived from the verified crop.
`StudioCodexPhoto` verifies a retained ImageInput or a draft input made from
the active frame or displayed population raster. Only saving a photo-backed
result admits the draft input in the same transaction as its Drawing.
The original stays with its Library and DX custody. The transport
and correction preflight share the limit on the UTF-8 bytes of the composed
prompt, including JSON escaping. A matched Flow run uses the same prepared
raster, target and request budget. Local comparison evidence records exact
attempt IDs, anonymous side order and separate human and model outcomes.
Studio reveals the model outcome after the human has chosen or skipped.
Closing a comparison preserves any settled model outcome in the consented
corpus. Missing exact attempts leave the connected group inspection-only.

A local Prepare observation pins the prior Drawing and its exact ticket.
The Drawing model replays the bounded source geometry and prepared options
using the shared plan and frame composition. The original ticket pins the
resulting plan bytes. A target-bearing corpus attempt joins the prior
artwork's source and ancestry even when the new drawing starts blank.
The remote request carries only the approved drawing constraints.

`Drawing` owns immutable Drawing, Photo and ImageInput records, their reference
types and the Drawing Exchange codecs. It depends on `PlotterModel` for geometry
and value types. `Drawing.ArtistHost` invokes typed asynchronous artists, applies
request and available target budgets, and gives artists bounded feedback from
`PlotterModel.StrokeCompiler`. Native artists construct a `StrokeDocument`
directly. The host reuses identical compiler output across feedback and final
acceptance. It returns input, settings, model and seed provenance separately
from the compiled document and retains typed failure provenance if an artist
ends before returning a document. Image geometry identifies oriented crop
coordinates and the separate raw encoded pixel transform used by Drawing Exchange. `PortraitCore` re-exports Drawing and retains the
portrait-specific SwiftSketch worker protocol. Camera frame values and image
conversion live in `PlotterModel`, so artists can consume pixels without
importing a camera driver or a controller. Compiler
work is pure for an identical typed document. A live identical waiter can join
before the actor clears earlier canceled waiters. Only a live waiter can adopt
the completed result for reuse. SwiftSketch owns a separate process slot and
requires continuing demand plus a verified current runtime.

`PortraitArtists` owns the Flow Edge renderer, `FlowArtistRecipe`, `FlowArtistFeatures`,
`FlowArtistTraining` and immutable `FlowArtistCheckpoint` contracts. The model has
an image-conditioned drawing-preference head and contextual whole-stroke deletion
head. Fitting depends on model-owned observation DTOs, not on library or UI types,
so there is no reverse dependency from Artists into Library. Flow and the other
native portrait renderers pass a bound raster and its source geometry to the
host. Flow holds bounded source decode, crop evidence and mark workspaces
independently. The pinned local SwiftSketch adapter authors crop-space strokes
from raw model curves. Population and Evolution compose normalized marks
before their selected output passes the same compiler. Procedural catalog
entries build typed documents in `PlotterModel`; their Drawing producer also
uses the host.

`DrawingLibrary` owns the common concrete actor, strict schema-12 SQLite catalog,
writer lease, transactional metadata and immutable `objects/sha256` assets. It
retains and loads exact Drawing references, pages compact summaries and owns
current Drawing Exchange import/export. `PortraitLibrary` supplies the typed
`FlowPortfolioStore` authoring graph and training adapters over that common owner;
the catalog remains the single database. Population search records retain
the shared bank, candidate memberships, ancestry and decisions. The photo
sidebar counts ordinary retained revisions from `drawingCountsByPhoto` and
pages those same records. `retainPopulationMember` commits a chosen revision
and its Save event together. Earlier Flow previews and rankings remain separate
archive records unless an exact Drawing was retained.

The `Drawing` module supplies neutral destination request and response values. The
`PortraitLibrary` destination service serializes short metadata transitions through
the same DrawingLibrary writer/CAS. Exact namespace/request/digest mappings retain
the Drawing/input/parent closure, frozen plan/options and typed pending issuance.
It releases that transition boundary before Run admission or artifact export, so
Status and Cancel can proceed during those waits. PlotterApp captures the original
projection-bound request UUID and immutable `NativeDrawingIssuancePreparation`
before awaits. Its nominal per-call admission carries shared Submit back to the
same `PlotterDrawingRunRuntime`; Core/Library import no PlotterUI types. File and
automatic ingress remain Prepare-only and cannot create native Plot capability.

The Run owner publishes pending ownership and exact Stop before retention or
preparation awaits, and retains the task through settlement. Its existing raw
`DrawingRunEvidenceStore` atomically chooses or finds the canonical intent/RunID
for the full `DrawingJobIssuance` binding. The existing portrait adapter verifies
the exact staged manifest leaf before the Library accepted receipt and Run link
commit. Only the original live newly-staged continuation consumes dispatch
permission; duplicate, uncertain or recovered staging never recreates it. Terminal
publication verifies that existing canonical intent and replays only evidence
persistence. Retry/startup reconciliation repairs metadata without dispatch.
Root shutdown synchronously closes this same Run owner's admission/cancellation
latch before its first await, then joins lower handles, retained tasks and metadata
workers before Library teardown. Stop publishes a stopping revision while retaining
the prior physical phase for exact lower cancellation and late-handle joining.
Only a genuinely new admissible attempt resets volatile media/coverage buffers;
raw history, recovery cursors and no-redraw roots remain retained. An already
committed paper replacement finishes its exact metadata-only terminal handoff
through the same Run owner while dispatch admission remains closed. The existing
artifact/reset effect verifies its operation and persisted checkpoint; no new
persistence or execution authority is introduced. View-owned restoration/reveal
callbacks retain selection/layout ownership. `DrawingDestinationHarness` depends on DrawingLibrary, PortraitCore,
PortraitLibrary and PlotterModel; it is a disposable non-device protocol executable,
not another app or production executor. Its refusal-only process smoke does not
exercise accepted dispatch or establish physical behavior.

Accepted result export uses the same service job metadata and existing DX-12
artifact publisher. `DrawingRunEvidenceStore.exportAttempt` is read-only and
selected-run bounded; it rechecks committed component/media bytes without staging
an intent or changing raw visibility. `DrawingNativeResultCodec` validates exact
proposal/raw/terminal/coverage bindings. Original environment is an optional field
of the existing immutable preparation options; absent legacy facts stay unknown.
Result assembly and streamed media run outside short service metadata transitions.
The chosen pending/published result cursor owns lineage and acknowledgement replay;
client import uses the existing Library journal/CAS. Export does not mount another
engine archive or add a persistence/execution owner.

The shared Library releases its actor for result carrier admission, immutable CAS
copy/verification, selected inspection and re-export. Its existing catalog retains
SQL, the journal and the writer lease. Live result transaction IDs exclude only
their own in-flight journal from ordinary recovery. CAS installers always issue
the object-directory barrier, including concurrent all-existing installs. Before
cleanup, duplicate recovery verifies its abandoned journal/inventory/bag and the
canonical publication. Close closes admission and joins entered result work; a
pre-journal external admission cannot acquire a new writer after close begins.

Known failed result journals use an in-memory ID/digest record qualified by exact
durable stage, selected catalog and committed metadata. Rollback-safe SQLite
FULL/BUSY/LOCKED additionally requires positive autocommit. Routine metadata work
can proceed while explicit same-carrier remount resumes the original transaction;
cold/explicit recovery still verifies the complete bag. No SQL connection or
mutable catalog is sent to a worker. Storage is checked Sendable with immutable
properties and a Sendable fault callback; the lease's claim Bool is protected by
`OSAllocatedUnfairLock`. No second persistence authority is introduced.

`DrawingResultReviewView` is a shared read-only selected-result adapter, with
positive per-snapshot semantic proof and lazy bounded original-image decoding.
`DrawingEvidenceTraining` freezes task scope over preserved immutable carriers;
offline Python performs independent carried binding/media/eligibility checks.
Neither adapter interprets unknown annotations as physical evidence or grants
retry/activation authority. The removed portrait archive/history/ordinal DTOs had
no live caller; active Flow feature feedback and checkpoint ownership are retained.

The [Portrait Studio workflow](PORTRAIT_STUDIO.md#build-a-portfolio) uses
`PortraitAuthoringModel` for selection and durable operation presentation.
`PopulationWorkspace` owns the current cohort, training summary and playback
token. `PopulationPairSession` owns a single timed comparison, including
its question identity and correction history. Neither a clock tick nor a
question shown without judgment writes a training example.

`PortraitAuthoringRenderer` caches a single analyzed crop and indexes keyed
by registered source sets. `PortraitArtists` owns artist definitions, founder
recipes, geometry, mutation and scoring. `PortraitLibrary` persists the
ordered bank, roster and decisions and projects eligible observations into
a cached fit. The generated artist guide and study choices share the same
registry. See [artist registration](PORTRAIT_STUDIO.md#author-an-artist).
Archived Flow rounds use a preview grid. An explicit open resolves the recorded
mask and verifies that the same selection still owns the result. Retained work
then uses the shared Drawing editor. The historical Flow fitter and its evidence
readers remain in the codebase without an active training surface in Studio.

`FlowAuthoringTraining` connects exact source and declared subject/session groups before
fitting. It gives the model explicit ranking tiers, weaker refinement choices,
current remove/restore evidence and explicit completed masks. Ranked pruning
revisions retain their actual mask features and common-basis identity. Generated
masks remain unlabelled proposals. Model fitting cannot infer labels from saving,
raw image count or plotting. Fit configuration, data digests and evaluation groups
travel with the checkpoint; explicit activation and rollback alter future proposals.

Portrait Studio defaults to `~/Library/Application Support/PortraitStudio/DrawingLibrary/`
and accepts an absolute `--library` override. AdaptivePlotter uses a destination
store for received revisions, jobs and results. Studio sends a durable request
naming the selected DrawingRef. Plotter resolves the immutable revision into a
draft, checks readiness and retains the original reference with any execution.
Studio can keep editing the source while Plotter uses that revision. On reopen,
Plotter resolves its last received reference from its destination store. Showing
that preview is independent of the raw-history and saved-calibration recovery
required for motion. Execution History selects the original raw run by RunID
including when no authored reference was recorded.

Drawing values carry the exact program, producer receipt, optional image input
and parent reference. Equal geometry can belong to different authored revisions.
Nominal physical width is optional. For operating instructions and file formats
see the [Studio guide](PORTRAIT_STUDIO.md).

Historical SwiftSketch protocol/client/converter, review/export contracts and legacy
renderer/archive types remain interpretable for their retained evidence. The current
app no longer composes their Artists/Review surfaces or activates the old shared
four-coordinate preference policy. Frozen baseline tests retain historical kernel
comparisons without creating another authoring workflow.

```text
EpisodeCore
  Foundation-only domain-generic episode identities, goals, definitions, manifests
  capability facts and intent decisions, events, pure reducers, validated journals
  internal target consumed by the point-selection and manual-motion production compositions

EpisodeRuntime -> EpisodeCore
  EpisodeStore actor with one in-memory state and one durable event journal
  versioned integrity-checked persistence adapter, atomic append, reconstruction
  PlotterOperationRegistry bound by the point-selection and manual-motion production compositions
  typed lanes, move-only effect permits, original handles, exact Stop
  operation-bound completion, typed result/refusal, shared cancellation, terminal record
  internal target with no package product; PlotterApp directly depends on it

PlotterModel
  coordinate-space types, geometry, deterministic drawing-program catalog
  placements, drawable regions, content-addressed plans, readiness schema

PlotterEpisodeModel -> EpisodeCore + PlotterModel
  Plotter-bound definitions, manifests, intents, state, events, effects, and results
  observations, measurements, evidence, outcomes, assessments, and capability facts
  committed attributable progress, retained terminal projection, pure evaluators/reducer
  independent PlotterEpisodeCanonicalDigestV1 ownership for replay state verification
  internal target with production point-selection, manual-motion, and Pen Interaction bindings

PlotterUI -> PlotterEpisodeModel
  bounded candidate compiler plus sole bounded PlotterUILearningActionabilityCompiler
  copied-fact current owner, status, action/Stop, availability, Pen, direction, reset reachability
  immutable aggregate projection with exact action membership, bound intent,
  availability, UI revision, runtime revisions, and bounded diagnostics
  typed request values and sink contract; no runtime, device, persistence, Stop,
  camera, Vision, evidence, or effect authority

PlotterEpisodeRuntime -> EpisodeCore + EpisodeRuntime + PlotterEpisodeModel + PlotterRuntime
  PlotterIntentGateway, PlotterPointSelectionRuntime, PlotterManualMotionRuntime,
  PlotterPenInteractionRuntime, and PlotterCausalSimulatorEffectAdapter compositions
  one FIFO mutation/publication boundary, EpisodeStore owner, and exact-workflow continuation lane
  optional exact-frame recording with bounded retention and visible diagnostics
  one exact manual machine-lane owner with typed LIVE/SIMULATED effects and successor-isolated Stop
  one actor-isolated Pen Interaction owner with exact revision/operation/cancel identity,
  latest-only value-bearing Up/Down drain, immutable attempt evidence, and shutdown quiescence
  sole causal-simulator effect admission, exact raw operation identity, typed settlement/provenance,
  and separated controller-command, plant/Pen, paper/ink, camera, Vision, and evidence truth
  EpisodeRecordingStore with typed controller and camera recording channels
  descriptor-anchored versioned manifest persistence and content-addressed exact frames
  ordered completeness, integrity, bounded retention, close, and reopen contracts
  unbound PlotterEpisodeReplayService with sealed executable descriptor/private adapter
  manifest-pin and canonical-digest-literal checks, fail-closed every-prefix reduction
  recorded effect-revision identity only, inert effect and never-resume inspection
  exact operation-bound start provenance, channel-specific recording completeness
  source-prevalidated exact/perturbed typed transcripts with causal suffix retiming
  no MachineLink conformance or production adapter
  pure unbound PlotterIncidentPackageAssembler with deterministic canonical JSON export
  source-reported recording snapshot and diagnostics without recording revalidation
  fail-closed typed package/environment relationships and incident-only sensitive-frame linkage
  checked referenced-byte accounting without frame-store validation
  deterministic envelope integrity/canonical reassembly without truth promotion
  one nominal PlotterIncidentPackageUIService around that sole assembler
  exact-identity assembly or truthful no-source refusal through request-owned bounded streams
  values-only format/count/digest/remedy/integrity-scope/nonphysical result metadata
  internal target with no package product or physical device adapter;
  point selection, manual motion, Pen Interaction, causal simulator, and incident presentation are app-bound

PlotterRuntime
  MachineController, RunInterpreter, CameraCapture, VisionWorker
  sole MachineLink transport contract with typed open/discard/write/read receipts
  monotonic receive timing, observable close failure, and partial-transfer errors
  learning artifacts and dependency graph
  sparse contact evidence, affine-first tip construction, applicability, checkpoints
  owner-bound multi-stroke execution, generic planned-ink observation
  paper and append-only drawing-run evidence
  causal nonphysical simulator and workflow telemetry

PlotterApp -> EpisodeRuntime + PlotterEpisodeRuntime + PlotterUI + retained application/runtime dependencies
  PlotterApplicationRuntime root composition, projection/adaptation, and retained artifact commits
  one source-indexed PlotterApplicationState with PlotterApplicationEnvironmentState values
  one model-owned PlotterLearningEpisodeRecord plus transition-keyed retained Learning task join
  one production PlotterUIIntentSink with exact current membership, bound-intent,
  availability, UI-revision, and runtime-revision validation
  typed point-selection, Learning-mode, manual-motion, Pen Interaction, Drawing, Comparison,
  retained Learning/reset, and incident-presentation ingress
  LIVE manual and nominal Pen Interaction adapters plus the production causal-simulator adapter and neutral lower controller ports
  explicitly attributed retained simulator workflow commands for later semantic packages
  copied PlotterUICompilerInput facts and one immutable PlotterUIProjection
  pane/window/viewport and unsubmitted manual text retained as UI-local state
  SwiftUI Guided Learning, Video, Motion, Active Learning and Drawing docks with execution history
  production checkpoint/evidence stores and semantic identity composition

Drawing -> PlotterModel
  Drawing values/refs, producer receipts, edits and Drawing Exchange values/codecs
  exact program/record identity, closure verification, byte hashes and admission bounds

DrawingLibrary -> PortraitCore + PlotterModel + CSQLite
  common concrete library actor, strict SQLite catalog, CAS and writer lease
  exact revision retention, compact pages and current-format file exchange

PortraitArtists -> Drawing + PortraitCore + PlotterModel
  Flow Edge renderer, native artist recipes/features, two-head fitting and checkpoint inference
  frame values, historical renderer/candidate contracts and shared source preparation

PortraitLibrary -> DrawingLibrary + PortraitCore + PortraitArtists + PlotterModel + PlotterRuntime
  typed Flow authoring graph, training snapshots and activation history
  Drawing selection facade and exact staged-run association through the common library

PortraitStudioUI -> DrawingLibrary + PortraitCore + PortraitArtists + PortraitLibrary + PlotterModel + PlotterRuntime
  Flow Edge authoring, serial rendering, frozen training adapter and exact-mask preview
  existing acquisition adapter and scoped native line editor

PortraitStudio -> DrawingLibrary + PortraitCore + PortraitArtists + PortraitLibrary + PortraitStudioUI + PlotterModel + PlotterRuntime
  authoring window, library selection, file panels and joined shutdown
  camera discovery only at startup; no PlotterApplicationRuntime or controller composition

PlotterTestSupport
  deterministic machine links, clocks, transcripts, and paper scenes

EpisodeCoreTests -> EpisodeCore
  domain-generic value, evaluator, reducer, event, and journal contracts

EpisodeStoreTests -> EpisodeCore + EpisodeRuntime
  store/reducer validation, atomic publication, persistence and writer-exclusion contracts

EpisodeRuntimeTests -> EpisodeCore + EpisodeRuntime
  typed-lane, move-only permit, attribution, observability, Stop, and lifecycle contracts

PlotterEpisodeModelContractTests -> EpisodeCore + PlotterEpisodeModel + PlotterModel
  Plotter binding, exhaustive-family, purity, provenance, and topology contracts

PlotterEpisodeRuntimeTests -> EpisodeCore + PlotterEpisodeModel + PlotterEpisodeRuntime + PlotterRuntime + PlotterTestSupport
  lossless recording, durable ordering, frame integrity, retention, and concurrency contracts
  every-prefix replay, revision/digest binding, lifecycle publication, inert effects
  exact start provenance, source/schedule causality, and perturbation contracts
  bounded incident assembly/export, relationship closure, canonical integrity, and authority-boundary contracts
  request-owned bounded incident UI progress, exact terminal identity, truthful unavailable-source lifecycle
  fifteen causal-environment tests for shared grammar/provenance, separated truth, exact settlement,
  Stop/cancel/shutdown, stale-owner isolation, explicit retained attribution, atomic terminal publication,
  Boundary/drawing/travel/Pen, paper/ink/camera, and ambiguity

PlotterAppTests -> PlotterApp + episode packages + retained application/runtime dependencies
  eleven focused PlotterPointSelectionEpisodeTests for production ingress, identity, provenance,
  recording, FIFO re-evaluation, complete publication, fresh Learning fact reacquisition,
  exact-owner Learning-Off cancellation, checked journal synchronization, scoped Sendable safety,
  semantic deletion, sparse-tip selection, and LIVE/SIMULATED separation
  production PlotterUI projection/sink membership, binding, availability, revision, and boundedness contracts
  ten focused PlotterPenInteractionEpisodeTests for typed admission, exact values/evidence,
  latest-only coalescing, Stop, LIVE/SIM separation, refusal/ambiguity, terminal publication, and shutdown
```

Dependencies point inward. Runtime does not import SwiftUI. Views receive
projected immutable presentation values and typed closures; they do not own the
controller, camera, calibration, or learning graph.

`EpisodeCore` has no declared SwiftPM dependency and imports only Foundation. It
is not exposed as a package product. `EpisodeCoreTests` depends only on
`EpisodeCore`. EA-04 binds this foundation through the inward-only episode
package chain for point-selection state, intents, events, and projections; it
does not move controller, camera, calibration, device, or UI authority.

`EpisodeRuntime` depends only on `EpisodeCore`, is not exposed as a package
product, and has no direct application import. `PlotterPointSelectionRuntime`
is its only production consumer: it composes one `EpisodeStore` and one
`PlotterOperationRegistry` exact-workflow lane. `EpisodeStoreTests` and
`EpisodeRuntimeTests` retain the generic foundation contracts. The
`EpisodeStore` actor serializes one in-memory state and one durable
`EpisodeJournal`: it validates a candidate append and
typed reducer result, commits the journal through its sole persistence adapter,
and only then publishes state. The committed reduction's effects are returned
as typed data but are not executed, queued, or retained; reconstruction applies
historical events in order while ignoring their effects.

The file adapter writes a typed `Codable`, versioned,
schema-revision-bound, checksummed envelope; no `Any` or `JSONSerialization`
path remains. Adapters for one canonical URL share in-process writer exclusion,
and a kernel `fcntl` lock extends exclusion across processes. The durable
expected journal is compared inside that exclusive region, so one stale writer
cannot replace a newer append.

The destination parent must already exist and be a directory. Missing and
non-directory parents receive typed refusal without ancestry creation, so
storage-directory provisioning and its entry are outside this adapter's and
package's authority. The crash-durability guarantee is intentionally scoped to
an already provisioned destination directory.

For an admitted replacement there, the adapter creates a same-directory
mode-0600 temporary file with `O_EXCL`, completes partial writes while retrying
`EINTR`, performs macOS `F_FULLFSYNC`, closes the temporary file, atomically
renames it, and `fsync`s the destination parent directory. Success is returned
only after all barriers complete. A pre-rename failure removes the temporary
file and preserves the prior durable journal. A post-rename directory-open or
synchronization failure throws
`postRenameDirectorySynchronizationUncertain`; because the candidate may
already be installed, `EpisodeStore` publishes no candidate in-memory state or
journal and requires the caller to reopen and reconcile durable truth.

The generic `PlotterOperationRegistry` actor separately owns admission
for one full canonical `PlotterOperationIdentity`: episode ID, intent-request
ID, typed intent identity, effect ID, effect revision, and typed environment.
Those intent and environment values live only in the identity.
`PlotterOperationContext` supplies their associated types but stores only the
owning subsystem and the typed result currently awaited, so it cannot become a
second synchronized identity authority. Registration also retains the supplied
original typed operation handle and typed lane. Its fixed lane roles are
exclusive machine, exclusive exact-workflow capture/Vision, bounded background
analysis, and serialized durable append.

Successful registration mints an identity-bound, structurally noncopyable
`EffectPermit` inside a structurally noncopyable
`PlotterOperationRegistration`, an optional exact `StopCapability`, and an
operation-bound `CompletionCapability`. The permit initializer and registration
storage are private; consuming `takePermit()` moves it out exactly once, and
consuming start moves it into the registry. No copyable wrapper, remint surface,
or UI-state copy can retain or duplicate effect authority. Successful start,
cancellation, or retirement destroys that authority. The completion capability
is separately unforgeable and can directly settle only its exact started
operation; it cannot settle a foreign active operation.

Start and progress require a typed `PlotterOperationEventAttribution` containing
the exact operation identity, `EpisodeEventID`, event sequence, pre- and
post-state revisions, and recorded timestamp. Identity mismatch, duplicate
event ID, invalid state transition, regressing sequence/state, or regressing
timestamp is refused without mutating the snapshot. The registry validates
reference identity and local ordering only; it neither proves nor performs the
`EpisodeStore` commitment that a later composition must complete before
supplying the reference.

An identity or event-attribution refusal returns the same move-only permit in a
noncopyable outcome without changing lane occupancy or any snapshot field,
allowing one corrected retry without minting replacement authority.

Start checks admission closure before those recoverable identity and
attribution paths. A retained unstarted permit cannot authorize work after
shutdown closes admission: start returns typed `.admissionClosed`, retires the
permit, and changes no start, progress, or attribution fact. The operation
remains observably unstarted so a later correct shutdown result can terminalize
it without fabricating execution.

Direct settlement requires the operation-bound `CompletionCapability` and a
typed `PlotterOperationResult` that carries the exact canonical identity,
terminal disposition, and settlement time. The registry classifies identity
mismatch, duplicate identical result, and conflicting terminal result before
any terminal mutation. A typed refusal leaves the active operation, lane,
original handle, permit/capability state, and observability intact. An accepted
result alone removes the active record, retires its effect/Stop authority,
releases the lane, and appends the full terminal record.

An optional exact `StopCapability` latches one cancellation-attempt owner,
requests cancellation once on the original handle, and awaits that same
handle's typed result. Shutdown first closes admission, latches every otherwise
unowned active operation before suspension, and issues all new cancellation
requests before awaiting settlement. Concurrent or repeated Stop and shutdown
observers share the already latched cancellation attempt and its one original-
owner await; they do not issue duplicate cancellation. If the handle returns a
mismatched result, the registry publishes the same typed refusal to all attempt
observers, releases the attempt latch, and keeps the operation recoverably
active. Its active snapshot durably retains the refusal, cancellation reason,
and `.refused` phase for registry-lifetime observability; a later correct direct
settlement or a new cancellation attempt can recover without releasing
the lane prematurely.

Revisioned active snapshots expose admission, full identity, lane and role,
context, owning subsystem, awaited result, lifecycle phase, admission/start/
last-attributable-progress timing, deadline, last accepted event attribution,
cancellation availability/phase/reason, last cancellation-result refusal, and
exact Stop capability. Every terminal record retains the typed result and full
canonical identity, disposition and settlement time, lane and role, context and
its observable owner/awaited result, terminal phase, admission/start/progress
timing, deadline, last attribution, cancellation availability/phase/reason, and
the last cancellation-result refusal. The durable-append lane is coordination
only: the registry has no `EpisodeStore` or journal coupling, effect runner,
device adapter, application composition, or app caller.

EA-04 binds one registry lane to the pen-cap continuation only. Every other
runtime, controller, camera, Vision, persistence, simulator, Stop, and
cancellation owner remains unchanged; accepted point-selection evidence and
continuation cancellation now belong to the episode runtime rather than the
historical/deleted `OperatorWorkspace` task/closure path.

`PlotterEpisodeRuntime` depends inward only on `EpisodeCore`, `EpisodeRuntime`,
`PlotterEpisodeModel`, and `PlotterRuntime`, and is not exposed as a package
product. EA-04 gives it one application caller through
`PlotterPointSelectionRuntime`; replay and incident assembly remain unbound.
`PlotterIntentGateway` evaluates each typed point-selection or Learning-mode
intent against the current projection and returns the accepted/refused event
payload without owning mutable state. `PlotterLearningIntentRules.modeAvailability`
is the one pure Learning-mode availability rule used by both the evaluator and
the immutable workspace presentation. `submitLearningModeChange` has no local
guard or early return: every operator click reaches the runtime, which commits
the typed acceptance or refusal event. A refusal remains visible with its
remedy; there is no silent no-op or second semantic owner.
`PlotterPointSelectionRuntime` is the
single actor owner for the point-selection `EpisodeStore`, journal projection,
optional `EpisodeRecordingStore`, exact frozen-frame map, and active pen-cap
continuation. Its FIFO mutation/publication boundary covers mutations and
projection reads; a concurrent mutation re-evaluates the state serialized by
the one ahead of it. `PointSelectionJournalPersistence` uses a macOS-14-compatible `OSAllocatedUnfairLock` compare-and-swap commit, and the episode model/runtime contain no `@unchecked Sendable` escape hatch.
Staging cancels the superseded request, archives the exact frame
when recording is available, commits its observation, and stages the typed
request. `replace(currentRequest:with:presentationTransformRevision:)` is the
narrower empty-selection operation: it records the candidate observation while
the old request remains current, then one `.replace` reducer event atomically
supersedes the exact request only if its identity, collecting phase, zero-point
count, purpose, and strictly newer frame remain current. Production point ingress uses `ExactFramePointSubmissionBuilder.submission`:
it computes point geometry from the current viewport but carries authority
identity from the staged request's exact `request.presentationTransformRevision`,
and owns no admission authority. `ActionSurfacePointSubmissionPolicy` retains
that value only until `PlotterUIProjection` contains the matching available
request. The Action Surface then submits it once through the existing
`PlotterUIIntentSink`; there is no intermediate Learning-point button, second
intent ingress, or automatic retry.
The current request admits and a replaced request receives a typed runtime refusal.
Submission refuses stale identity, source, camera configuration,
frame hash/layout, presentation revision/bounds, or capacity before committing
anything. An accepted selection becomes publicly visible only after the select
event, point observation, and accepted operator-assertion evidence have all
committed; the FIFO projection boundary exposes no partial accepted state.
Runtime `PlotterPenCapPointSampler` owns exact-frame visual-reference sampling, and an
accepted pen-cap result carries that exact `DisplayedFrame` to the app adapter.

The runtime registers the accepted pen-cap continuation in the registry's
exclusive exact-workflow lane with its full operation identity, move-only
permit, Stop capability, and operation-bound completion. Learning Off is one
typed accepted intent only when the active work is the EA-04-owned exact
selection/pen-cap continuation: cancellation settles that owner, clears the
selection and commits Off only after the final exact-owner decision. Unrelated
calibration, exploration, motion, or exercise-attempt work receives the typed
refusal from `PlotterLearningIntentRules.modeAvailability`.
`PlotterPointSelectionRuntime.setLearningEnabled` accepts a typed `PlotterLearningActivityFactProviding` and obtains a fresh fact inside the FIFO boundary for initial evaluation.
It reacquires a fresh fact after exact continuation cancellation before reevaluation.
`PlotterApplicationRuntime` passes the provider through the Task hop rather than capturing a fact before it.
`PlotterPointSelectionActivityOwner(selectionID: PlotterPointSelectionID, exerciseAttemptID: UUID)` binds the exact selection and attempt identity across those initial and post-suspension evaluations.
The same item and selection with a successor attempt token typed-refuses, and `PlotterApplicationRuntime` rechecks the exact attempt identity before post-runtime attempt cancellation.
For a latched continuation, the FIFO remains held while `setLearningEnabled` latches that owner, awaits `registry.stop`, and privately clears the runtime continuation handle without publishing episode-state mutation.
It reacquires the fresh typed fact and reevaluates the bound exact owner against the still-private `.continuing` plus `continuationIsActive` state.
An admitted Off event clears selection; a successor or unrelated refusal publishes continuation inactive and then its final typed refusal behind the same boundary, preserving transaction-complete public state and nonrevival.
For that continuation path, `setLearningEnabled` returns only after registry settlement and final publication; no replacement settlement helper, poll, sleep, or state exists.
Tests use the immutable returned/current projection and observable continuation-port state.
The model exception independently requires `.collecting` or `.continuing` with `continuationIsActive`, and `PlotterApplicationRuntime` emits the owner only in those phases.
Retained `.accepted` Pen first-question/discovery and sparse batch/calibration attempts typed-refuse even with a matching supplied owner. Undo, clear, cancel, sparse four-point acceptance, and
runtime shutdown also stay inside this one owner. Recording failure remains a
visible nonblocking diagnostic and never promotes evidence or relaxes exact
provenance.

The `EpisodeRecordingStore` actor owns one recording document and retains a contiguous sequence and
nonregressing monotonic offsets. Controller invocation and completion are
separate typed records for open, close, input discard, raw write, and timed read;
parameters, exact read chunks, partial counts, typed failures, and completion
matching remain explicit. Camera start, reconfiguration, stop, and failure
lifecycle records remain separate from exact frame references, and a frame is
admitted only for its exact active source/configuration identity.
Open and close failures require zero partial bytes and no read chunks. Discard
failure accepts truthful nonnegative partial byte progress but no read chunks;
write failure is bounded by the invocation bytes and has no read chunks; timed
read failure binds its byte count to the exact partial chunks and invocation
maximum. These constraints validate transcript shape only and do not promote a
failure record to controller settlement or physical evidence.

The store opens only a pre-provisioned, owner-matching recording directory. Its
root file descriptor pins device and inode identity, so replacement of the path
after admission cannot redirect manifest, lock, or frame writes. A durable
initialization marker binds recording ID, schema revision, and the explicit
maximum unique-frame count and byte budget. The sorted-key `Codable` manifest
envelope separately binds format version and payload checksum. Reopen refuses
unsupported format, schema/identity/retention mismatch, corrupt envelope or
payload, sequence or time regression, unsafe files, and missing initialized
manifest state without silently creating or repairing diagnostic facts.

Manifest replacement uses one in-process lock per pinned directory identity and
a kernel `fcntl` lock across processes. Under that lock it compares the durable
document with the expected base, writes a mode-0600 same-directory temporary
file through partial-write/`EINTR` handling, performs `F_FULLFSYNC`, atomically
renames, and synchronizes the parent directory. A stale independent store cannot
overwrite an accepted successor. A post-rename synchronization uncertainty is
typed and leaves the actor unable to mutate until reopen; the snapshot says
whether the candidate was observed rather than inventing a durable outcome.
The cross-process CAS contract is tested with explicit child-ready and
immediately-before-kernel-lock commit-boundary handshakes, so the external
successor wins deterministically before the store compares its expected base.
Test-only process and commit-attempt wait helpers have bounded completion and
terminate or kill an overdue child. A separate non-cooperative attempt proves
that timeout reporting does not await cancellation cooperation from the loser.

Exact frame bytes are named by verified SHA-256 under the pinned recording
directory. Equal content is idempotent, while missing, truncated, byte-count-
mismatched, hash-mismatched, unreadable, symbolic-link, ownership, and external-
hard-link conditions remain distinct typed outcomes. The manifest publishes a
frame reference only after one locked transaction compares the durable manifest
with its expected base, accounts the complete artifact inventory, durably
installs and verifies the frame, and then atomically replaces and synchronizes
the manifest. A CAS loser therefore installs no artifact; a definite manifest
failure after frame installation may leave an unreferenced orphan, and
post-rename uncertainty retains its explicit durability state.

Retention charges every durable frames-directory entry by one count and its
nonnegative filesystem byte length, including valid unreferenced artifacts and
unrecognized, unreadable, unsafe, hash-mismatched, or otherwise orphaned files.
It performs no automatic artifact deletion. Count and byte arithmetic is checked
and fail-closed: aggregate or proposed overflow refuses mutation, including
duplicate-content admission, with typed `frameRetentionAccountingOverflow`
before any new artifact or manifest successor is published. Snapshot inspection
reports the same accounting overflow as typed incompleteness. Independently, a
checksum-valid manifest whose referenced-frame byte sum overflows is corrupt
recording state and cannot reopen. The pinned policy refuses admission beyond
either limit and never relabels deletion as completeness. Closing ends admission
but separately reports unmatched controller invocations, unfinished camera
lifetimes, incomplete `RunLedger` ranges or integrity, referenced-frame defects,
and valid or invalid unreferenced durable artifacts.

Optional typed episode, intent-request, effect, correlation, and environment
identities are diagnostic provenance only. A typed `RunLedger` reference records
its sequence range, integrity, and completeness; the new service never opens or
mutates that ledger. It is not an `EpisodeJournal`, replay engine, observation,
measurement, evidence owner, effect port, or Stop/cancellation owner.
`PlotterEpisodeRuntimeTests` is the sole current consumer; its focused recording
suite contains 36 adversarial tests, including deterministic cross-process CAS
handshakes and bounded/non-cooperative timeout proofs. The removed
`StartupFrameRecorder` and its sole high-level test had no production caller;
there is no compatibility recorder or current app camera-sample writer.

The same internal target now owns the unbound `PlotterEpisodeReplayService`.
Its sealed `PlotterEpisodeReplayExecutableDescriptor` is instantiated only by
the private `PlotterEpisodeReplayExecutableAdapter`; the replay API accepts no
caller-supplied descriptor or executable revision labels. That concrete adapter
owns the domain, evaluator, reducer, state/event/journal-schema, build,
and canonical-digest revision facts and declares that this executable does not
consume the deterministic seed. It compares the corresponding sealed executable
facts with manifest domain/evaluator/reducer/schema/build pins, and its
canonical-digest literal is additionally pinned to
`PlotterEpisodeCanonicalDigestV1.revision` before any prefix
reduction. Definition identity and revision are separately checked against the
supplied typed definition. Caller metadata therefore cannot manufacture
executable agreement.

`PlotterEpisodeRecordedEffectRevision` is a separate recording-side identity
fact with explicit `recordedIdentityOnlyNoExecutorValidation` authority. It
must cover emitted effects exactly once and is used to match full
episode/request/intent/effect-revision/correlation/environment identity across
progress, result, provenance, and first-terminal ordering. Because replay has
no executor, that value does not certify an effect-executor revision.

The service reduces every recorded journal prefix through the production
reducer and private adapter, independently verifies state with
`PlotterEpisodeCanonicalDigestV1`, and checks each committed decision against
caller-supplied recorded candidate intents and capability facts. Manifest,
revision, sequence, stored-digest, independent-digest, effect-identity, or
decision disagreement is a typed refusal. Effect-lifecycle-invalid prefixes
fail closed and are not published as accepted replay prefixes. Effects remain inert values: replay
executes none, restores no permit, and gives each prefix a never-resume
disposition. Started-unsettled progress, controller invocation, or camera
lifecycle evidence is conservatively reported as a possible physical effect
without claiming that one occurred.

Recording reconstruction keeps controller, camera, `RunLedger`, and global
completeness distinct and requires exact episode/request/intent/effect,
correlation, and environment provenance for recorded starts. Start attribution
requires exactly one complete available operation-bound provenance tuple;
absent, partial, foreign, or ambiguous tuples remain unattributed. Preserved source
entries keep controller transcript completeness, byte/order integrity, and
operation provenance independently inspectable. Missing or corrupt camera bytes
remain typed incompleteness. A `RunLedger` reference remains diagnostic-only
metadata; replay does not open, decode, mutate, or promote it.

Controller replay operates on typed transcript invocations, completions, and
results. It provides exact unperturbed transcript replay. The only admitted
perturbations are causality-preserving legal read fragmentation, completion
delay, timeout, and cancellation, with recorded source bytes, availability,
deadlines, ordering, writes, and operation provenance preserved. Exact replay
refuses nil or empty controller source. The service validates the complete
source schedule before applying any transform, refuses fragmentation when read
traffic is absent, and refuses completion delay for a non-read invocation.
Delay combined with timeout or
cancellation for one invocation is refused independent of declaration order.
Delay enforces the timed-read deadline for successful and failed completions;
completion delay retimes the completion and causal suffix, including embedded
read chunks, with checked overflow. Terminal replacement preserves its exact
boundary and retimes that causal suffix and chunks with checked underflow.
After every candidate transformation, `controllerReplayScheduleViolation`
validates the complete schedule across all outstanding invocations: source and
replay ordering, invocation-before-chunk/completion, unique completion,
operation/result shape, partial counts, maximum bytes, and each timed-read
deadline. A transform targeting invocation A therefore cannot push overlapping
invocation B beyond B's deadline or move B's traffic before B's invocation;
`invalidTransformedSchedule` refuses the complete scenario and returns the
unchanged source schedule. Invalid fragmentation, mismatched invocation or
completion, conflicting terminal perturbations, overflow/underflow, non-read or
unsuccessful-read terminal traffic, and all other causal violations are refused.
This service is not a `MachineLink`. The execution plan's `ReplayMachineLink`
remains a target seam; no current package has installed that conformance or a
production replay owner. No product or application caller depends on this
service, and no current effect, controller, camera, operation, Stop, recording,
or app authority moves to it. Installing the target seam would require separate
named-package authority rather than inference from this Foundation service.

The same internal target now also owns one pure, unbound
`PlotterIncidentPackageAssembler`. Its caller supplies a typed
`PlotterIncidentPackageSource`; the service does not discover or open current
state. That source binds one manifest, semantic journal, source-reported
recording snapshot, observations, measurements, evidence decisions, outcomes,
assessments, runtime state, UI projection, all declared current-owner domains,
exact artifact-status facts, sensitive-frame identities, and unresolved
ambiguities. The package embeds the snapshot as `sourceReportedRecording` and
always emits `sourceSnapshotNotRevalidated` in `recordingSourceFacts`. It also
records source-reported open state, durability uncertainty, completeness issues,
and missing optional episode or environment provenance as diagnostic facts.

Assembly validates cross-source episode/manifest/revision identity, exact
journal semantic values, independent runtime-state digest truth, package-level
evidence/outcome/assessment closure, artifact-reference/status closure, complete
current-owner domain coverage, and ambiguity identity. It refuses an explicit
foreign episode ID in any recording entry while retaining missing optional
provenance as diagnostic truth. Assessment evidence is restricted to evidence
accepted by its referenced outcome. Accepted observation evidence requires an
`inputEnvironment` equal to its referenced observation environment; accepted
measurement evidence requires that environment to equal every source
observation environment. This preserves LIVE/SIMULATED evidence truth without
moving evidence-acceptance authority. Every `possibleInk` or `unclear`
measurement requires one exact typed linked unresolved possible-ink ambiguity;
missing, duplicate, foreign, and spurious links are refused.

The assembler never certifies or revalidates recording format, controller,
camera, lifecycle, frame descriptors, frame layout, frame hashes, frame paths,
duplicate store records, `RunLedger`, or store completeness truth. Recording,
frame, artifact, runtime/UI, and possible-ink incompleteness stays typed and
visible. It cannot become proof of availability, physical effect, observed ink,
or store-owned recording integrity.

`PlotterIncidentPackageBudget` bounds each collection, total items, embedded
recording bytes, referenced-frame bytes, and encoded payload bytes with checked
arithmetic. `maximumReferencedFrameByteCount` independently bounds checked
referenced-frame bytes. Limit excess refuses instead of truncating. Frame bytes
are never embedded. The package checks only incident-package sensitive-ID
linkage, checked referenced-byte accounting, and the independent limit. Frame
references, descriptors, availability diagnostics, and byte/count facts remain
source-reported rather than frame-store validation; their disposition is
reference-only or sensitive-reference-only. A successful export is deterministic format-versioned
sorted-key canonical JSON with exact byte count and SHA-256. Canonical envelope
verification returns `envelopeIntegrityConfirmed` only after the envelope and
canonical encoding, bounds, digest, decoded package version, and exact
deterministic reassembly agree. The outcome proves only deterministic versioned
byte integrity and canonical reassembly, not recording or domain completeness.

The assembler returns bytes to its caller and owns no artifact store, export
destination, filesystem adapter, redaction workflow, UI, application ingress,
device port, effect execution, operation/permit/Stop owner, recording or replay
owner, semantic journal owner, evidence acceptance, or product authority.
The focused incident suite contains 23 tests of the lower assembler.

EA-09 adds one nominal actor `PlotterIncidentPackageUIService` around that sole
assembler; it does not add another/source assembler. A real assembly request
must carry the complete exact `PlotterIncidentPackageUISourceIdentity`, and its
provider must return a matching complete source. The request owns one
explicitly bounded newest-value stream; its terminal update binds the exact
request, source identity, and completed/refused result so held progress cannot
create an unbounded subscriber map or detach terminal identity. The values-only
result exposes format version, canonical encoding, exact byte count and SHA-256,
typed refusal/remedy, the deliberately limited `canonicalEnvelopeOnly`
integrity scope, and `physicalEvidenceClaimed == false`. It exposes no package
bytes and stores or exports nothing.

Production has no complete incident-source provider or source-identity owner.
The App therefore binds only the distinct ID-only `startUnavailable` lifecycle,
whose bounded request stream terminates with typed
`.noCompleteSourceProvider`/`.provideCompleteSource`. It never supplies a dummy
manifest/build/digest identity, invokes assembly, fabricates source
completeness, or claims physical evidence. The App reference is presentation
composition only; the lower assembler remains unbound and the service owns no
backend, device, recording, evidence, or domain authority. The compiled action
is disabled in this state and is no longer shown as a nonfunctional workbench
button. Diagnostics instead exports the existing Learning record and current
owner projections with explicit omissions. A complete canonical archive is not
a prerequisite for Learning or the revised diagnostic-export check in
`PHYSICAL-FINAL`.

`PlotterEpisodeModel` depends only on `EpisodeCore` and `PlotterModel` and is
not a package product. Its production bindings include the point-selection and
manual-motion runtimes plus the values-only `PlotterUI` compiler boundary; UI
dependency moves no runtime or effect authority. It binds concrete Plotter
definition/manifest revisions, seven exhaustive semantic intent families,
decision-relevant state, events, typed effects and results, observations,
measurements, evidence, outcomes, assessments, versioned capability facts,
immutable availability/projections, and pure scoped evaluator/reducer behavior.
Committed progress values carry episode/request/intent/effect identity, effect
revision, environment, typed lane and owning subsystem, phase, attributable
timestamps and deadline, awaited result, and cancellation state. Only their
committed event updates active progress; a committed result clears it and leaves
the typed terminal result and disposition available in state and projection.
Observation IDs carried by that result remain references: only a separately
committed `observationRecorded` event establishes observation membership and
semantic admission.

`PlotterEpisodeModel` also owns `PlotterEpisodeCanonicalDigestV1`. It computes
one sorted-key canonical digest over replay-relevant state while excluding the
stored `canonicalDigest` field itself, preventing a copied stored value from
self-validating. The digest is model truth for deterministic replay comparison;
it does not execute an effect or confer persistence, device, evidence, or
application authority.

It contains no runtime or device adapter/port, persistence, UI, application
composition, effect permit, runtime operation or lane owner, task, actor, or
asynchronous escape hatch. `PlotterModel` retains geometry and planning authority, while the
current `PlotterRuntime`, controller, camera, Vision, artifact persistence, and
simulator owners remain unchanged. EA-04 transfers only typed point-selection
state, intent decisions, accepted observations/evidence, and Learning-mode
cancellation into this model/runtime path.

## Runtime owners

`MachineController` is the only selected serial owner. It parses GRBL, admits
typed requests, serializes commands, proves settlement, and latches sticky
ambiguity. It also owns the explicit typed alarm-clear operation: admission
requires current typed Alarm status with no X/Y/Z `Pn` input asserted, then
rechecks realtime status immediately before any `$X` write. A physical limit or
unknown current input state refuses without unlock transmission. `$X`
acknowledgement is recorded separately from motion outcomes, and Motion
authorization remains inactive. `RunInterpreter` serializes alarm clearing with
every other logical operation. `PlotterApplicationRuntime` projects limit-input evidence
and alarm-unlock readiness separately, then follows an acknowledged clear with a
fresh full passive probe before projecting a responsive session; Connect never
clears an alarm implicitly.

The sole `MachineLink` transport contract now returns a
`MachineLinkOpenReceipt`, `MachineLinkDiscardReceipt`,
`MachineLinkWriteReceipt`, or `MachineLinkReadReceipt` from each successful
operation, while `close()` can report failure. Open facts use the
transport-discriminated `MachineLinkAppliedConfiguration`: a BSD link reports
the exact endpoint, input/output baud, data bits, stop bits, parity, flow
control, local-mode, and receiver settings read back after application through
`MachineLinkBSDSerialAppliedConfiguration`; a simulated link reports only its
simulated identity and never fabricates serial settings. Discard and write
receipts report exact byte counts. A read receipt owns the exact returned bytes
and the link-boundary `receivedAtMonotonicNanoseconds: UInt64` sampled from that
link's `RuntimeClock`.

`MachineLinkError.discardFailed`, `.writeFailed`, and `.readFailed` retain
operation-specific partial progress and a `MachineLinkTransferFailureReason`
instead of inferring zero transfer after failure. Existing specific write
timeout and cancellation errors retain their exact written/total counts.
The production-used `BSDPendingInputDiscarder` observes one pending-input byte
count and must drain that complete snapshot before success. Its read size and
`EINTR` retries are bounded; every zero-progress or partial failure retains the
exact discarded count and observed total, while only snapshot acquisition
failure has an unknown total. BSD applied-configuration and discard regression
tests exercise the production termios mapper and discard core directly.
`BSDSerialLink`, `SimulatedGRBLLink`, `BlockingMachineLink`, and controller/test
forwarders preserve these receipts and failures through the same protocol; no
sibling port or default protocol implementation exists. These transport facts
do not admit motion, prove settlement, create a controller transcript, or move
`MachineController`/`RunInterpreter` safety and operation authority. EA-06 now
installs one transparent `RecordingMachineLink` around the sole production BSD
link at `PersistentMachineSession` composition; the decorator reports exact
transport facts only to the currently attached operation-bound recorder and
returns the native receipts and failures unchanged.

`PlotterControllerSessionRuntime` is the one typed controller-session
admission, request-ordering, refusal, active-task, terminal-disposition, and
shutdown owner. `PlotterControllerSessionIntent` and its identity-bound request
enter through `PlotterControllerSessionIntentSink`; the runtime projects the
immutable controller-session reference, availability, connection, alarm, and
Motion status through `PlotterControllerSessionRules`. Its nominal lower port
is `PlotterMachineSession`, composed in production as
`PersistentMachineSession`; that lower session retains
`MachineController`/`RunInterpreter`, transport, serial-device, alarm-clear,
and effect authority. `PlotterApplicationRuntime` supplies copied external facts and
projects the runtime result, but it is not a parallel controller-session
admission or task owner. SwiftUI reads
`controllerSessionProjection` and submits a typed request only through
`submitControllerSessionRequest`; explicit connection, passive-probe,
alarm-clear, and Motion-authorisation actions therefore cannot become arbitrary
workspace closure calls. After a successful explicit disabled-to-enabled request,
the application composes one existing `PlotterManualMotionRuntime` `.setPen(.raised)`
request with the current learned profile and joins its terminal publication. An
already-raised pen skips the handoff. Session/environment/cancellation checks
prevent an obsolete successor; Connect, probe and disable results have no pen
side effect. Manual operation admission and finite noncancellable pen settlement
remain authoritative. Once a pen effect is admitted, its presentation observer
joins that exact effect through terminal publication even when the caller is
cancelled; cancellation suppresses a successor without abandoning settlement. Position-recovery controls reuse the exact manual Pen Up
request and availability; no additional runner or physical-pose authority is added.
Saved Learning calls the nominal session `reconcilePenActuationProfile` before
accepted-state publication. `PersistentMachineSession` forwards through
`RunInterpreter` to the existing `MachineController` profile/pen-state owner.
Changing the profile invalidates commanded Up/Down without a write or query; an
identical profile preserves it. A retained active operation refuses the change.
The restore refreshes the resulting lower snapshot and emits no pen command. `PlotterControllerConnectionAction` is the single
semantic Connect/Disconnect value consumed by toolbar title/color and by lower
effect dispatch; no presentation string or stricter session-established Boolean
selects the lower effect. Thus an open connecting/probing link is truthfully a
red Disconnect action even before passive-probe acceptance. Shutdown closes the
runtime before the lower session is retired, so no request can start after
cancellation.

`CameraCapture` owns device discovery, authorization, selection, capture
sessions, exact stamped frames, and scoped preview publication holds. A hold
does not stop raw capture. Exact workflow capture materializes the newest raw
frame with `.returnOnly`; that private value does not enter preview or automatic
analysis until its owning workflow explicitly publishes the validated selection.
Publication is active-generation checked and idempotent. The production
interactive policy requests a 10 FPS `AVCaptureDevice` delivery limit when the
active format supports it and independently retains the existing 100 ms
ordinary-preview materialization interval. `CameraCaptureDriverStartResult`
reports `.applied` or typed `.unapplied(requestedFramesPerSecond:reason:)` into
diagnostics. Unsupported formats and configuration-lock failures leave an
otherwise valid capture session running and never masquerade as an applied
cap. Ordinary preview materialization copies display pixels without computing
their full-frame evidence digest. `StampedFrame` exposes an already-materialized
digest only: `PlotterSceneAnalysisPipeline` explicitly promotes it at the
automatic-analysis boundary, and exact requests promote it at their evidence
boundary when analysis has not already done so. The frame's thread-safe
memoized digest and injected `FrameContentHashMetrics` make Vision, overlays,
serialization, and later exact requests reuse one computation while capture
diagnostics report the actual analysis, exact, and serialization SHA-256 paths. Exact requests remain
able to materialize the newest delivered frame immediately.
`PlotterDrawingDraftExternalFacts`, `ActionSurface`, point-selection matching,
and saved-Learning optical/reference projection consume only an already-sealed
digest. When ordinary preview is unsealed they publish nil/unavailable exact-
frame facts without hashing or trapping; only the analysis and exact-evidence
owners above may promote it.
`VisionWorker` owns bounded inference and returns
measurements; it never supplies motion or click authority.

`CameraSourceSession` owns automatic-analysis configuration, the sole
`automaticInspectionFrameTask` that ingests automatic-pipeline frames, and
exclusive Vision leases. Reapplying identical cadence/features, analysis region,
or cap color is a no-op; it does not restart the pipeline or its frame
subscription. Semantic
pipeline revisions are pushed to `PlotterApplicationRuntime`. Lifecycle counters
remain pull-only diagnostics, absent from Video Settings, and do not invalidate the
Learning presentation. One caller-supplied exact workflow batch owns one lease
from preview hold through automatic-analysis restoration, including failure or
cancellation settlement. `WorkbenchCanvasPresentation` keeps the retained camera
image independent of the one-second freshness admission: an exact workflow hold
is labeled with its owner, ordinary stale delivery is labeled as the last camera
frame, and neither becomes a simulation image or fresh observation authority.

`PlotterObservationConfigurationRuntime` is the one typed
observation-source/configuration admission, ordering, ambient-subscription,
recording, refusal, and shutdown owner. `PlotterObservationOperatorIntent` is
submitted with an immutable
`PlotterObservationConfigurationReference`; the runtime returns a typed
disposition and publishes camera/frame/analysis/diagnostic events. Its nominal
lower port is `PlotterObservationCameraSessionPort`, composed as
`CameraSourceSession`. `CameraCapture` retains device and exact-frame ownership,
`CameraSourceSession` retains source and exclusive-Vision-lease ownership,
`VisionWorker` retains inference, and `PlotterSceneAnalysisPipeline` retains
newest-only analysis state and progress. The runtime owns distinct
`frameSubscription` frame-event/recording observation and `analysisSubscription`
semantic-analysis-update observation, while `CameraSourceSession` alone owns
automatic frame ingestion. `PlotterApplicationRuntime` owns the presentation-only
`observationProjectionTask` that installs copied immutable snapshots. The one
residual workspace source-change refusal is a pre-submission conflict
projection, not a second source/configuration owner. SwiftUI reads
`observationConfigurationProjection` and submits only through
`submitObservationConfiguration`. Stop, source selection/restart, cadence,
region, overlay, and diagnostics remain explicit typed actions. Typed
`.selectCameraRole(WorkbenchCameraRole)` requests use this same owner: plotter
automatic analysis and capture settle before face capture starts, and face
capture settles before plotter capture resumes. Superseding requests coalesce
through the existing runtime. Returning to
the same physical plotter optics preserves accepted Learning despite a new
ephemeral capture configuration. Camera status describes the selected role,
so intentional plotter suspension is not reported as plotter-camera failure.

High-rate ordinary frames publish through the observation-ignored
`ActionSurfacePreviewModel`. Only the shared Video leaf's
`PreviewingActionSurface` observes that model; its alternative
`PortraitCameraPreview` observes the portrait preview owner. Video settings
receive camera choices, cadence, overlay preferences and viewport values with no
frame-bearing presentation or analysis-revision subscription. A region action
samples exact current frame identity at dispatch. The retained dock-content
closure carries the application reference and window bindings, not the complete
frame-bearing aggregate projection. The root workbench retains a
semantic Action Surface scaffold, but an ambient frame does not rebuild the
aggregate `PlotterAppUIProjection`, Learning projection, sibling panels, or
Drawing Draft. Frozen point selection and pinned comparison evidence bypass the
ambient resolver and retain their exact frame. Saved-Learning optical work is
keyed by a typed checkpoint/camera-configuration identity, serialized only at
the artifact-reset boundary, and invalidates semantic presentation only when
the saved state actually changes.

`CameraFrameLayerView` presents camera pixels through one Core Animation layer;
transparent SwiftUI Canvas draws only overlays, with the same
`CameraPixelToViewTransform` and unchanged exact frame/evidence bytes. This
removes Canvas/RenderBox's repeated full-frame alpha conversion. Preview and
voice-meter publication remain outside root semantic observation.

`ActionSurfaceOverlayCanvas` is an equatable child containing only admitted
geometry and the camera-to-view transform. Advancing video pixels, frame
identities, and diagnostic metadata reuse its paths and text when visible
geometry and styles are unchanged. `ActionSurfaceOverlayContentCache` applies
an 8-screen-point deadband to passive LIVE measured pen-cap and inferred
armature geometry. It compares every point/corner against the last displayed
scene, so gradual motion accumulates; crossing the threshold updates the entire
scene group. Retained geometry keeps its original frame provenance and the
caption identifies the displayed measurement. Fresh measurements and evidence
remain untouched. Frozen review, point selection, operator/planned geometry,
source/configuration, topology, visibility, and viewport changes bypass the
geometric deadband. The Canvas still uses exact, transitive visual equality.
The native image host also skips Core Animation transactions when image identity
and viewport are unchanged. The preview owner's observation-ignored counters
distinguish Canvas view builds from renderer invocations. The signed-app gate enforces the application
invalidation bound and reports raw draws, including framework repaints; neither
counter can invalidate the view it measures.

The aggregate root projection has one cached value keyed by exact typed
semantic/runtime revisions and window inputs. A native view reevaluation with
unchanged inputs reuses that value; input edits and model transitions compile a
fresh projection through the same request authority.

`PlotterApplicationRuntime` retains one `WorkbenchVoiceController`, created on
first use with a weak application submit closure. `WorkbenchVoiceView` observes
that controller rather than constructing window-local switch state. Recognition
and meter updates remain local. `NativeSpeechListener` owns Apple's microphone and
recognizer lifetime. Output starts disabled in the shared speech composition.
The Voice switch invalidates input synchronously and retains ordered output
transitions so every mute drains before a later unmute. Application shutdown stops
input before suspension and joins the controller before speech shutdown.

The controller observes the existing speech lane and submits the newest exact
rendered request. A Pen-only Stop context permits advisory playback with only its
typed Stop recognized during playback; ordinary choices remain half-duplex and
Boundary motion retains input-priority suppression. Context changes cancel only
the superseded prompt. Turning Voice off cancels all output through the shared
lane. The controller owns no Learning state or controller permission.

`WorkbenchDebugSnapshot` is an on-demand copy of `PlotterLearningEpisodeRecord`
and current projections for Copy/Save in Diagnostics. No new journal or event
stream is written. The snapshot declares raw controller traffic, camera pixels,
audio, and older/in-flight transitions omitted. It is not a complete canonical
incident archive and does not promote software evidence to physical evidence.

`NativeSpeechAnnouncer` owns lower AVFoundation speech synthesis,
identity-bound queueing, bounded timeout/completion, reversible bulk cancellation
and permanent shutdown. A cancellation generation is checked at actual native
queue admission, including work delayed across queue creation. The existing effect
task carries bounded cancellation state so an admitted task delayed before lower
entry cannot become a new post-mute request. No second synthesis queue is added.
`PlotterSpeechEffectRuntime` owns application-level advisory speech admission,
retained task ownership, identity-bound terminal tracking, ordering, and
shutdown; its lower port reaches the native announcer from the App/Boundary
composition rather than from a workspace announcement route. `start` returns a
typed admission before terminal synthesis, while `perform` retains the bounded
terminal-wait path needed by Boundary ordering. Pen discovery uses `start`, so
cue admission precedes the Pen command but speech completion cannot delay the
command or successor prompt. Advisory failure remains non-authorizing and does
not change button or controller authority.

`OverlayPreferenceState` contains only the persistent operator selections
`penCap` and `armatureEnvelope`. `SceneFeatureSet` expands the armature dependency
to pen-cap computation and requests no unrelated kernel. Typed
`OverlayLayerStatus` values keep run state, reason, cadence, region, frame, and
age out of preference. `OverlayResultChannels` owns independent scene, workflow,
and simulation results. `OverlayPresentationComposer` is pure and renders only
source/configuration/frame-exact geometry, so one producer cannot clear another.
If the displayed frame still matches the completed scene result, the composer
retains that geometry and its completed typed status while the next frame is
analyzing, and swaps only after a new completed exact-frame result is installed.

`PlotterApplicationRuntime` maps the selected scene features to one newest-only
automatic-analysis request and one selected `VisionAnalysisCadence`. Its exact
ordered values are `0.05`, `1`, `2`, `2.58`, `3`, `4`, and `5` FPS, with stable
display/action identifiers and nanosecond intervals rounded up so scheduling
does not exceed the selected rate. Video Settings may lock the
current zoomed/panned camera-pixel rectangle as the generic scene-analysis
region. `CameraSourceSession` passes that region into
`PlotterSceneAnalysisPipeline`; `VisionWorker` scans only requested pen-cap
pixels and derives the armature envelope from an accepted cap. Full-frame lock
is canonicalized to default analysis, and reference scale is evaluated in source
camera pixels independently of viewport zoom. Specialized calibration and observed-trial exact-frame
measurements retain independent typed regions.

`ActionSurfaceViewportState` owns the current exact presentation pixel
rectangle. `ActionSurfaceViewportContext.fittedRegion` is only a target for an
explicit Fit or zoom action. Compatible context reconciliation snapshots and
retains the effective rectangle even when Exercise 1.3 replaces the fitted target.
`VideoAnalysisRegionLock` is a separate policy copy owned by
`PlotterApplicationRuntime`; Exercise 1.3 does not rewrite it. Source or camera-
configuration incompatibility remains the viewport reset seam.

`PenCapAppearanceSelection` transports the accepted Learning package's LIVE
pen-cap appearance. **Capture Pen Cap** selects observed pixels on one frozen
frame and retains sampled appearance, component geometry, measured center, click
and optical/frame provenance. It is independent of mechanical Pen and Boundary
revisions. First-time capture precedes the Pen interaction sequence; later capture
uses the same single control beside Guided Learning, including Learning Off.
The pending control changes to **Cancel Pen Cap Capture**. New captures require
no rectangle or permanent holder feature. Historical template formats remain
readable without silently rewriting their original estimator or anchor provenance.

`PlotterPenCapPointSampler` retains exact-frame submission authority. A submitted
point owns its fitting/save continuation through terminal settlement: publishing
an accepted selection cannot cancel the command merely because a SwiftUI task ID
or canvas projection changes. Explicit operator cancellation remains source- and
attempt-bound. A retained four-mark batch is fitted from its frozen click frame
and mark evidence without another cap detection.

`OperatorPenCapObservation` binds compatible appearance recapture to a settled
pose, map revision, prior appearance and prediction domain. The eight-pixel
compatibility gate also applies outside the map domain; those observations are
labeled extrapolated and cannot extend the map. A changed anchor requires
dependent optical calibration after successful persistence, preserving Pen
actuation, Boundary, center and possible-ink history. Appearance recapture never
commands Pen Up or XY travel. Failed or cancelled capture retains the prior package.

`CameraSourceSession` supplies the selected appearance to ambient and exclusive
workflow Vision. A compatible machine-camera position or recent observed position
can bound candidate association, while image evidence remains mandatory and
ambiguous candidates in that neighborhood remain refused. Source/optical binding
retains acquisition provenance across compatible capture generations.
During exact workflow acquisition, missing/ambiguous observations clear the
three-frame stable sequence and wait for newer frames with a 100ms cancellable
backoff. The existing owner remains at its settled position, with Stop/Cancel
available. Source/configuration changes, camera stall/stop and analysis errors
remain terminal. No motion continues until stable observed evidence is available;
a prediction never substitutes for a lost cap.

The application derives current tracking optics from its admitted
`latestLiveCameraFrame`, guarded by the selected plotter camera and LIVE source.
It does not require an analyzed `displayedFrame` to bootstrap the first analysis.
A first frame or source, capture configuration or layout change refreshes optical
binding directly, without recreating the analysis subscription. Full configuration
reconciliation is needed only when the frame invalidates the ROI. Ordinary frame
arrival does not rebuild the configuration.
The pipeline retains its own latest submitted preview and configuration generation.
When optics become available it retries that frame only if no frame has been
admitted under the new generation, preventing an older session snapshot from
replacing newer pending work. Stop clears retained input; replay never privately
materializes a camera frame or bypasses exclusive-lease/cadence ownership.

`CameraSourceSession` configures both the newest-only pipeline and exclusive
workflow Vision with the reference. `PenCapTemplateMatcher` performs vectorized
global coarse correlation and bounded affine refinement. A motion prediction seeds
refinement without excluding a global competitor. The visual-reference branch
bypasses legacy HSV color support: spatial RGB contrast is required, not absolute
brightness or green hue. Normalized-correlation score and global competitor margin
remain separate acceptance gates. It rejects weak or competing
matches and maps the independent anchor. `VisionWorker` enforces short-interval continuity;
older exact-frame inspections cannot replace newer continuity state. Loss publishes
no cap geometry and never mutates the template. `PenCapMeasurement.referenceAnchor`
is separate from the reference center, and `ToolCapAnchorEstimate` carries it into
calibration with reference-specific estimator provenance. Simulator/legacy component
measurements retain their existing bottom-center semantics. No trained model or
hardware-specific template is required.

`ExactWorkflowVisionOwner` is the typed app-level identity for the one active
exact inspection: pen-cap appearance, camera calibration, sparse-tip
calibration, observed Drawing Trial, or the Drawing panel. It is projected
separately from automatic overlay analysis. Supervised Pen-Up travel does not
acquire an exact Vision lease and therefore never claims that Vision owns
processing or that preview is held merely because motion is active.

`PlotterApplicationRuntime` is the `@Observable` application composition and
presentation owner. It composes controller/camera actors through typed actions,
owns the retained Learning Path attempts,
commits the retained artifact dependency graph, routes view intent, and reads
current copied state into `PlotterUICompilerInput` and publishes one immutable
`PlotterUIProjection`. For EA-04 it owns a
reference to `PlotterPointSelectionRuntime`, copies its immutable
`PlotterEpisodeProjection` for presentation, and adapts an accepted pen-cap
sample plus its runtime-returned exact `DisplayedFrame` to the existing
`PenCapAppearanceSelection` and camera/Vision
reconfiguration owners. It does not own a second point-selection state machine,
accepted-evidence path, Learning-mode toggle closure, or continuation task. Its
Learning presentation is an immutable projection of copied facts, not a
decision or mutation boundary. SwiftUI semantic actions submit only through the
current aggregate projection and production `PlotterUIIntentSink`; there is no
remaining direct `UI.learningModePresentation` mutation route.
The Exercise detail is deliberately only the selected question, instruction,
effect-bearing inputs/actions, inline refusal, and required Stop/cancel/close
protection. Progress, feed, activity, subsystem-status, evidence, and logging
rows are not a second presentation surface; runtime evidence remains owned by
the runtimes and exact request projection.
The deleted `PointSelectionPresentationContext` cannot copy a request or
re-decide admission. `frozenPointSelectionFrame` holds pixels for UI
presentation only. `pendingToolContactClickFrame` binds the exact current
sparse-tip click request, while `pendingToolContactEvidence` remains adapter
data for the retained sparse-tip calibration fit and preserves the distinct
original mark and reveal evidence. Neither is a
second point-selection state machine. The app cancellation helper is async
and awaits the runtime owner; the old Task-returning helper is absent.
The deleted `submitCurrentPenCapPoint` and historical/deleted
`OperatorWorkspace.awaitPenCapAcceptedClickTransition` helpers cannot recreate
semantic ingress or test-only transition authority; focused tests use generic
submissions and bounded observable-state waits.
The deleted `awaitContinuationSettlement` task-owner/polling helper has no replacement helper, poll, sleep, or state.

For EA-06, `PlotterApplicationRuntime` holds one `PlotterManualMotionRuntime` reference
and one copied `PlotterManualMotionRuntimeSnapshot`; it does not own manual
semantic admission, an active manual operation, a cancellation task, a mode-
specific executor, or a second terminal result. `manualMotionEpisodePresentation`
derives active intent, exact Stop capability, actionable remedies, Pen/mode text,
and recording diagnostics from that snapshot plus current controller/simulator
facts. The editable `ManualMotionDraft` and
`manualMotionDraftUnavailableReason` validate only unsubmitted numeric UI input.
`submitManualJog`, `submitManualPen`, and `requestManualMotionStop` are typed app
adapters into the runtime; they do not re-decide controller or Learning policy.
`motionRequestStatusPresentation` reads the snapshot's exact active manual
operation, so an episode-owned effect cannot be omitted by retired workspace
request flags.

`PlotterManualMotionRuntime` is the single actor owner for its
`EpisodeStore<PlotterEpisodeReducer,
EpisodeJournalPersistenceAdapter<PlotterEpisodeEventPayload>>`,
`PlotterIntentGateway`, machine-lane `PlotterOperationRegistry`, active operation
identity, public `PlotterManualMotionStopCapabilityID`, and copied projection.
Production creates the journal directory as required authority and fails
closed before app composition if that durable journal cannot be initialized;
the optional controller-recording store may instead fail open with a visible
diagnostic. Runtime snapshots expose the exact loaded journal, its file URL and
digest-bearing `EpisodeArtifactReference`, the optional recording snapshot, and
one typed `PlotterIncidentSourceArtifactReferences` value carrying recording
durability/completeness separately from journal truth.

One FIFO mutation/publication boundary surrounds each admission or cancellation
journal commit, its pre-state read and failure snapshot, terminal
observation/result publication, and snapshot read. The boundary is deliberately
not held across controller cancellation or settlement suspension. While the
exact active owner remains, `submit` refuses a concurrent manual request as
transiently busy from the transaction-complete snapshot before
`PlotterIntentGateway` evaluation. It writes no successor refusal event, effect,
or revision that could terminalize or clear the active owner.

A Stop capability names only the active jog that issued it. The first caller
installs one exact public transaction. Before the first journal suspension,
`PlotterOperationRegistry.beginStop` latches the original nominal
`ManualMotionOperationHandle`; the runtime commits `requested`, and
`observeStop` atomically marks the same transaction `issuingCancellation`
before invoking cancellation exactly once. The runtime then commits `observed`,
calls `beginStopSettlement`, commits `settling`, and only then calls
`finishStop` to await that same handle. Duplicates join continuations and all
receive the same transaction result and post-terminal snapshot only after
`publishTerminalIfCurrent` completes.

If the requested append fails before `observeStop`, registry shutdown closes
admission and atomically takes over that same staged owner and retained handle.
It marks the transaction `issuingCancellation`, invokes cancellation exactly
once, advances the same owner through observed and settling, and awaits and
settles the original handle. An already issuing, observed, settling, or
awaiting transaction is joined rather than cancelled again. The takeover has no
journal prerequisite and creates no second cancellation, settlement, or
publication authority.

If shutdown closes admission after registry ownership exists but before native
start, `ManualMotionOperationHandle` records one identity-bound
`cancelledBeforeStart` result, retires that exact owner, and makes the later
`start()` inert. The LIVE and SIMULATED adapters therefore receive zero native
start or cancellation invocations. At the observed or settling Stop phases,
registry shutdown instead completes the same staged transaction as
`settledByShutdown`; the original public Stop transaction remains the only
journal/recovery publisher, duplicate callers stay joined, and cancellation and
settlement each happen exactly once.

Operator-authorized Option A closes the remaining post-progress/pre-activation
race inside `PlotterManualMotionRuntime`. `shutdown()` synchronously sets its
runtime-owned `shutdownIsLatched` before the sole `registry.shutdown()` await
and publishes completion to waiters only after retaining every registry
terminal. After `recordProgress` accepts the exact identity and before assigning
`active`, `submit` rechecks the latch, awaits that same shutdown completion,
consumes the retained exact terminal disposition, and calls
`publishPrestartTerminalSubmission`. Its early return precedes both runtime
active-owner installation and `ManualMotionOperationHandle.start()`, so the
result is one typed cancelled effect publication with no native start/cancel and
no residual registry or runtime owner.

`PendingManualMotionStop` retains the typed registry transaction, exact public
capability, publication-recovery capability, and current stage. A failed
Stop-stage append returns `publicationPending` without advancing that stage.
`PendingManualMotionTerminalPublication` similarly retains the normalized
owner result, exact observations, result payload, and
`nextObservationIndex`; append failure leaves the exact owner active and emits
a `PlotterManualMotionTerminalPublicationIssue` with typed stage and recovery
capability. `recoverTerminalPublication` resumes only that retained cursor. It
cannot choose an outcome, cancel, settle, publish twice, or grant authority.
When shutdown settles an owner while the journal is still unavailable, it
reuses the pending Stop recovery capability for that same owner and terminal
publication cursor; the capability remains actionable after shutdown.
The transaction-complete result is cached only after terminal publication and
only until successor admission clears it before launch, so the predecessor is
then stale and cannot stop the successor. A mismatched capability never joins.
Drawing Stop settles only with controller Idle and Pen Up; unresolved
settlement remains ambiguous with possible ink. Manual Pen effects have no Stop
capability.

`manualMotionPublicationRecoveryPresentation` projects the issue's exact
`PlotterManualMotionPublicationRecoveryCapabilityID` with a jog-, drawing-, Pen
Up-, or Pen Down-specific title and remedy. While it exists, every manual effect
control receives that remedy, `stopAction` is absent, and
`motionRequestStatusPresentation` reports needs-attention. Submission and Stop
adapters refuse to issue work; `recoverManualMotionPublication` rejects a stale
capability and passes only the matching value to `recoverTerminalPublication`.
Installing the returned snapshot clears `machineError` only when it still
equals the matching publication remedy. Recovery cannot re-admit, cancel,
settle, or reissue a native command, and availability returns only from the
recovered runtime projection.

`manualMotionEpisodePresentation` derives availability from the actual runtime
phase. When the terminal result is ambiguous,
`PlotterManualMotionEvidenceDispositionAction` binds the exact effect ID,
environment, observation ID, and possible-ink versus other-ambiguity
disposition. Every manual effect stays disabled until the exact current action
records explicit operator evidence; stale or mismatched actions are rejected.
That evidence mutation neither retries nor redraws, and it never reissues,
cancels, or settles controller work.

The package-only typed Stop-publication gate can pause deterministically after
registry settlement and before episode publication, and signals when a
duplicate joins. It cannot choose an outcome, cancel, publish, or grant
authority, and its tests require no sleeps or polling.

`PlotterManualMotionComposition` supplies the LIVE adapter and creates one
`PlotterManualMotionRuntimeComposition` containing the manual runtime, lower
simulator runtime, and shared `PlotterCausalSimulatorEffectAdapter` for
`.simulated`. `PlotterApplicationRuntime` receives that composition and retained
workflows use the exact same adapter authority as the manual runtime. LIVE converts typed manual requests to the existing native
`RelativeJogRequest`, `DrawingStrokeRequest`, Pen actuation, cancellation, and
fresh `RunInterpreterSnapshot` boundaries, so `MachineController` and
`RunInterpreter` retain connection, alarm, Motion, serialization, safety,
settlement, and ambiguity authority. The causal adapter uses
`SimulatedLearningRuntime` as nonphysical plant/truth storage and publishes only
`.simulated` observations; any episode-attributed typed effect result is also
`.simulated`, while retained work has nil `effectResult`. It cannot promote
simulator state to LIVE evidence. The composition's neutral
`beginNativeRelativeMotion` and `settleNativePenCommand` functions merely
centralize lower controller calls still used by retained Learning, Drawing, and
supervised-travel owners. They admit no manual episode intent and reserve no
EA-07, EA-08, EA-10, or controller-session authority.

`PlotterCausalSimulatorEffectAdapter` is the sole effect-capable simulator seam.
Its public effect APIs are `admitManualJog`,
`admitRetainedWorkflowBoundary`, `admitRetainedWorkflowDrawing`,
`admitRetainedWorkflowTravel`, and `executeRetainedWorkflowPen`. Manual jog
binds typed episode intent/effect attribution. Retained work requires an exact
`EpisodeAuthorityID`, carries `.retainedWorkflow(owner:)`, returns nil
`effectResult`, and creates no fabricated intent, effect, or plan revision. The
adapter retains the raw `SimulatedLearningOperationID` as the immutable
Stop/cancel/shutdown and settlement identity.

Manual and retained Pen ingress enters the same adapter actor and observes the
same `activeOperation` reservation. If a predecessor is reserved, Pen ingress
returns `.operationAlreadyActive(predecessor.id)` with the current lower causal
truth before calling the lower Pen mutator; retained attribution has nil
`effectResult`, and lower Pen/truth is unchanged. With no active adapter
operation, package-only `SimulatedLearningRuntime.setPenPoseWithCausalTruth`
performs the admitted Pen mutation and captures `SimulatedLearningCausalTruth`
in one lower-runtime actor turn. The adapter therefore cannot pair a Pen
response with a separately sampled later plant/Pen/ink/frame state.

The adapter keeps that active owner reserved after lower-runtime settlement
until one actor-isolated `publishTerminalOutcome` atomically caches the
operation identity, disposition, observation, typed result when applicable,
final plant position, completed Boundary count, and immutable separated truth
snapshot. A successor refuses until that publication completes; it cannot
contaminate the predecessor's MPos, Pen, ink, or frame snapshot. The package-only
`PlotterCausalSimulatorTerminalPublicationGate` can pause exactly after lower
settlement and before publication for deterministic regression tests, but
cannot choose or alter an operation or outcome. A settled predecessor is
idempotent for its own ID and cannot cancel a successor. Mutable execution
pacing is a lock-backed suspension policy snapshotted before execution, not
effect authority.

`SimulatedLearningRuntime` has no public `beginManualJog`, `beginBoundary`, or
`beginDrawing` effect API. Its one package-scoped `admitCausalOperation` is
called only by the adapter; runtime execution, fault injection, plant mutation,
frame rendering, and raw operation settlement remain below the typed
environment seam. The historical/deleted
`OperatorWorkspace.executeSimulatedBoundaryMotion` method and the former
App-local simulated adapter are absent. Retained Boundary, Drawing,
supervised-travel, sparse-tip, and Drawing Border owners invoke the production
adapter instead of an App-owned closure path until their later semantic
packages land.

The registry retains the nominal `ManualMotionOperationHandle`, which wraps the
adapter's typed operation and validates the exact owner-returned identity on
settlement; neither the registry nor the episode runtime stores an arbitrary
effect closure, replacement cancellation task, or `@unchecked Sendable`
escape. Native direct Pen admission returns an async nominal
`PenActuationOperation` from `RunInterpreter` with its owner-minted ID and
eventual `PenOutcome`. `LiveManualMotionOperation` retains and awaits that
handle, while its cancellation switch deliberately issues no Stop for Pen.

`PlotterIntentGateway` passes the selected environment into the evaluator.
Connection, Motion, pose, and `PlotterManualControllerFact` values are
environment-bound; missing or cross-environment facts fail closed. The manual
controller fact also binds current Pen/routing, active-operation, and
Pen-profile revision truth, while native owners still recheck fresh safety
immediately before I/O.

For LIVE recording, the runtime creates one
`PlotterManualMotionControllerRecorder` carrying the exact episode, intent,
effect, and environment provenance. `LiveManualMotionAdapter` attaches it to the
single `ManualMotionControllerRecordingRouter` before native launch, retains the
lease through natural or exact Stop/cancellation settlement, and detaches only
after terminal settlement. `PersistentMachineSession` creates the one canonical
BSD link through `MachineController.bsdSerialLink`, decorates it once with
`RecordingMachineLink`, and initializes the unchanged `MachineController` with
that link. There is no sibling controller, link, semantic ingress, retry owner,
or settlement path.

`RecordingMachineLink` maps successful open, discard, write, and read receipts,
receive-boundary timestamps, close failure, and exact partial discard/write/read
failure progress into the existing EA-05A controller transcript types. An
unsupported applied configuration or failed open without an applied receipt is
diagnostic-only, as are clock-origin and store-append failures; the adapter
never invents settings, counts, timestamps, or a completion. The decorator is
otherwise transparent. SIMULATED receives no controller recorder and therefore
cannot emit or claim LIVE controller traffic or physical behavior.
`controllerOpenParameters` also requires both applied BSD
`localModeEnabled` and `receiverEnabled` to be true. If either is false, the
decorator returns the native receipt unchanged, emits the lossless-mapping
diagnostic, and records neither a successful open invocation nor completion;
the true/true mapping remains unchanged.
`EpisodeRecordingStore` and `PlotterEpisodeReplayService` deliberately share
the same failure validator: discard accepts truthful nonnegative partial byte
progress but no read chunks, open/close require zero progress, writes remain
bounded by the invocation payload, and reads retain exact chunk/count rules.

`PlotterApplicationState.environmentStates` indexes one
`PlotterApplicationEnvironmentState` value for LIVE and one for SIMULATED.
`PlotterApplicationRuntime` batches related residual-fact updates into one
semantic publication instead of replacing a named feature runtime's mutable
snapshot. These residual values cannot replace controller settlement,
exact-frame provenance, or feature-runtime authority with UI state.
Restored-pose revalidation is admission policy for coordinate-dependent
Learning and Drawing actions only. Operator-authored manual jog and manual Pen
actions bypass Learning admission and use the Motion toggle plus the
controller's native connection, alarm, readiness, safety, and serialization
checks. The evaluator supplies an intent-specific Motion remedy: movement for a
jog and Pen actuation for a direct Pen request.

`PlotterUILearningFacts` and `PlotterUILearningActionabilityFacts` are
values-only. They contain copied milestones, retained Runtime state, current/
recovery inputs, availability facts, Stop identity, Pen/direction inputs, and
reset presence, not controller or camera actors, persistence capabilities, task
handles, mutating closures, or authority-changing methods.
`PlotterUILearningActionabilityCompiler` is the sole bounded owner of current
Learning owner, item status, action/Stop strips, availability, Pen adjustment,
direction selection, and reset reachability. Its immutable
`PlotterUILearningActionabilityProjection` is then consumed by
`PlotterUICompiler` with the complete bounded candidate set to form one
`PlotterUIProjection`. Identical copied inputs produce identical Learning
actionability, semantic actions, incident presentation, and diagnostics.

The compiler has explicit maxima for candidate visits, emitted actions,
Learning milestones, runtime revisions, diagnostics, and text. Reachability is
evaluated before emission; duplicate IDs and unsatisfied requirements become
bounded diagnostics or unavailable actions rather than an implicit dispatch
route. The aggregate projection enumerates every rendered semantic Learning,
point-selection, manual-motion, Stop/recovery/evidence, Drawing Draft/Run,
retained Learning/reset, Comparison review, and incident action. Each action
binds one `PlotterUIActionID`, exact `PlotterUIIntent`, current availability,
`PlotterUIRevision`, and relevant `PlotterUIRuntimeRevision` values.

SwiftUI can create a `PlotterUIRequest` only by selecting that exact available
member from the current projection. The production sink revalidates current
membership, bound intent equality, availability, UI revision, and all bound
runtime revisions before routing to the retained semantic owner. Arbitrary
action IDs, reconstructed action/intent pairs, unavailable actions, and stale
revisions receive typed refusal/remedy and perform no semantic mutation. This
presentation compiler cannot mutate a session, admit motion, persist, perform
I/O, accept an artifact, execute Stop, or replace controller/camera/Vision/
evidence authority.

The App's nominal `PlotterLearningActionabilityFactAdapter` only translates
retained Runtime facts and identities into copied PlotterUI facts and maps
canonical decisions to retained nominal action values. It does not choose
current owner, status, availability, action/Stop membership, Pen adjustment,
direction, or reset reachability. `PlotterLearningDetailedPresentationNormalizer`
receives the canonical actionability projection and renders summaries, labels,
and existing detailed presentation values cosmetically. `PlotterApplicationRuntime`
uses the canonical action decisions both when constructing the aggregate
projection and when resolving the exact action before retained-owner dispatch.
The deleted App-owned status/completion/action-strip/Stop/sparse compilers and
raw-fact-to-retained-candidate/reachability builders have no compatibility
shadow. The EA-09 cutover checker enforces both exact App-wide zero literals and
a behavior/topology rule that refuses renamed or split App decision mappers
while allowing fact translation and cosmetic rendering.

`WorkbenchLayoutState` owns four control slots and their opening order, persisted
through `AppStorage`. Controls fill right, left, lower-right, lower-left; a fifth
replaces the oldest visible control. `WorkbenchPanels` mounts the canvas outside
this membership model. `WorkbenchNativeSplit` wraps native `NSSplitView` instances only
for native dividers, minimum sizes, and autosaved dimensions; it retains hosting
views across sibling changes. SwiftUI remains the sole visibility owner.
Each split retains a separate NSObject delegate with a weak reference back to the
split for resize and divider constraints. The split is never its own delegate:
AppKit sidebar-selector forwarding would recurse through that self-delegation.
`WorkbenchCommands` binds native View-menu commands to the focused window's
layout. Video Settings replaces the old closable Video panel. Native toolbar
Stop dispatches existing Learning, manual motion and Drawing Run capabilities.

`WorkbenchDiagnosticCapture` copies bounded immutable existing facts on MainActor;
`WorkbenchDiagnosticFileWriter` formats transitions, encodes JSON and writes
atomically on a detached utility task. Its v2 snapshot binds process identity,
the exact displayed `DisplayedFrame` and viewport region, Draft program/plan and
Run identity/progress/retained plan. The worker seals the raw pixel hash and writes
pixels plus PNG before publishing the JSON manifest. No camera port or new stream
is involved. `Scripts/inspect_running_app.py` reads native window/Accessibility
state and existing archives; its optional action invokes only the existing Export
Diagnostics button, verifies a fresh process-matched export and its pixel hash,
and preserves independent timestamps rather than inventing synchronization.
`WorkbenchDiagnosticExporter` owns only
one export's UI progress/result. It creates no journal or operational authority.
`WorkbenchCameraCanvas` owns the local freshness read and camera, waiting, and
simulator-fallback presentation. A retained camera image stays visible regardless
of freshness. LIVE with no image shows the camera error or waiting status and
opens Video Settings; only explicitly selected SIMULATED mode uses the fallback.
Startup reports missing cameras or requires selection when multiple devices have
no preferred C920 match. `SimulatedLearningRuntime.previewSceneFrame()` uses the
existing renderer without consuming faults or changing causal frame state; its
returned image never enters live observation or execution state.

The LIVE and SIMULATED entries in
`PlotterApplicationState.environmentStates` retain copied residual Learning
facts such as the artifact graph, attempt chronology, paper identity, and error
presentation. Distinct named feature runtimes own their mutable workflow
snapshots, operation identity, effect/task execution, exact Stop, persistence,
settlement, and terminal truth. The episode projection owns staged point
requests, selected points, undo, clear, and accepted batches; retained Drawing
Trial facts carry the complete trial payload, history, rollback, and rewind
transitions without becoming another runtime owner. A
`PlotterDrawingDraftRuntime` now owns Plotter Drawing program selection,
placement, immutable plan, preview, and paper assertion outside that aggregate.
One `PlotterDrawingRunRuntime` owns the separate EA-08B run projection,
exclusive admission, exact Stop, terminal/no-redraw truth, evidence publication,
and retained exact-frame review. It receives one immutable EA-08A plan and uses
nominal adapters without absorbing draft, MachineController, RunInterpreter,
camera, Vision, or archive internals.
Supervised
Learning Path travel and settlement carry typed `LearningMotionAction` identity;
display text is derived only by the presentation boundary.

`RunLedger` and workflow telemetry record diagnostics only. They do not replay
commands, restore owners, or promote artifacts. The existing persistent machine-
session owner retains at most 10 complete SQLite session groups and 50 MiB;
unknown files are not deleted. Camera startup records no PNG samples. Production
point selection creates one UUID recording directory at Application Support
`AdaptivePlotter/EpisodeRecordings/<recording UUID>` and opens the optional
episode store with a 64-unique-frame, 512 MiB bound. Startup and per-stage
recording failures are visible nonblocking diagnostics. That writer does not
change camera lifecycle or evidence acceptance, and recording diagnostics
cannot substitute for a committed episode observation or accepted evidence.
For accepted LIVE manual jog/drawing effects, `PlotterApplicationRuntime` records
legacy-compatible accepted and terminal diagnostic telemetry under the typed
`EpisodeEffectID`. Its settlement observer reads the runtime projection and
does not admit, cancel, settle, or reinterpret the effect; typed runtime results
and native controller settlement remain authoritative.
Production manual motion instead opens EA-05A at the exact topology
`AdaptivePlotter/EpisodeArtifacts/<episode UUID>/controller-recording` with
schema `adaptive-plotter-manual-motion-v1`; opening failure and later recorder
failure remain visible in the manual projection without blocking safe manual
admission. The point-selection `EpisodeRecordings/<recording UUID>` path above
is a separate topology and is not reused for manual motion.
The runtime's episode journal records its typed effect lifecycle. The
operation-bound router forwards only exact MachineLink invocation/completion
pairs observed while that LIVE effect owns the lease; traffic before attachment
or after terminal detach remains unattributed, and a missing pair is never
reconstructed from a terminal observation. SIMULATED emits no LIVE controller
record. The resulting transcript is diagnostic provenance, not controller
authorization, independent settlement proof, or attended physical evidence.

Exercise 1.4 workflow telemetry schema v2 records one ordered semantic sequence:
batch admission, one completion event for each whole 16-chord circle, reveal,
and terminal disposition. Individual chords emit no workflow telemetry.
`RunInterpreter` forwards these non-authoritative facts to
`MachineController`'s existing ordered ledger-write tail. Enqueue is non-blocking
with respect to workflow progression; disconnect drains the tail, and encoding
or storage failure is reported diagnostically rather than becoming admission or
evidence authority.

`DrawingProgramCatalog` produces deterministic field-space geometry. A
`DrawingPlacement` is the only field-to-machine transform, and `DrawingPlanner`
is the only producer of content-addressed `ExecutionPlanRevision` values.
Ordinary artwork retains `DrawingCameraGeometry` from the accepted tip registration.
For command-to-image linear response A = Q S (polar decomposition), placement uses
K = sqrt(abs(det A)) S^-1 before the authored rotation and Size multiplier:
field-to-command linear geometry is K R scale. A K is a similarity, so the camera
sees authored proportions while nominal command area and orientation are retained.
The complete affine is retained for exact historical projection; new placement
hashes bind it. Absent camera geometry preserves legacy canonical bytes and JSON.
The planning adapter excludes explicit metric catalog targets and coverage
experiments; retained Learning/Border planning remains controller-relative.
Neither controller settings nor accepted calibration artifacts are mutated.
`DrawingRegionContainmentPolicy` owns axis-aligned closed-Boundary containment
under revision `acceptedBoundaryNumericalEpsilonV1`; its 1e-9 mm epsilon absorbs
floating-point residue without admitting physically meaningful geometry beyond
the accepted Boundary. `MachinePositionAcceptancePolicy` separately owns
revision `controllerQuantizedEuclideanV2`, the Euclidean residual metric, and
the 1 mm requested-pose settlement tolerance. Strict planning refuses geometry
outside its own epsilon. The ordinary Draft route uses
`DrawingBoundaryPolicy.rejectOutside` after complete-frame containment. The lower
planner retains its explicit clipping policy for callers that request it; metric
targets, Learning marks and coverage retain strict planning.
`RunInterpreter` owns a whole plan as one `RunOperation`, with
subordinate Pen-Up travel, pen actuation, finite drawing segments, Stop, and one
checkpoint per planned stroke. `DrawingWireSchedule` derives distinct rounded
cumulative positions from each immutable stroke using the shared
`MachineWirePrecision` policy. It retains source-segment ranges, refuses an
unrepresentable whole stroke before lower pen execution, and bounds component
rounding error to half a wire unit in the interior. Feasible cumulative integer
intervals constrain boundary rounding inward to less than one wire unit, without
extending the admitted region. Continuous execution retains one envelope per
stroke. Isolated execution retains the envelopes of each remaining suffix.
The controller translates the appropriate envelope using the Idle machine
position requested before Pen Down and again before dispatch. Isolated motion
checks again at every segment. Continuous motion checks the entire stroke
before refilling without intermediate Idle barriers. The travel policy checks
nominal preflight and actual dispatch against the movement bounds, arrival
tolerance, direction-specific feed limit and serialized Pen-Up delta.
Submitted and completed progress refer to controller requests and completion
evidence. The archive retains the original intended geometry.
`PlannedDrawingObservation` operates only after execution and returns exact-frame
observed/residual evidence or a typed rejection.
`DrawingPlanner.motionRecipe(for:policy:)` produces an independent immutable
`DrawingMotionRecipe` binding the existing exact plan revision/hash to versioned
motion intent. `DrawingProgram` and `ExecutionPlanRevision` canonical identities
remain unchanged. `DrawingDeviceCapabilities` binds the most recent completed
configuration to its controller session, using the same readback parser as the
motion controller. The passive probe requires status and configuration in the
same observed reset epoch. Ordinary motion and initial Pen Up fence status
reception at the host and inspect the complete receipt for invalidating
responses before dispatch. The realtime status protocol supplies no
per-request controller timestamp or sequence. `DrawingDevicePreparation`
binds the final schedule, capability, target, material context and motion recipe
before ordinary Start can issue a job. The Run projection exposes a
`PlotterDrawingPreparedPlot` tied to the exact placement and plan. Preparing
the program can precede paper coverage. The ordinary run owner reuses that
preparation, independently verifies current readiness and nominal travel,
retains the target, readback and recipe as attempt evidence, and supplies the
same `DrawingDevicePreparation` to the lower request. Position, paper or view
changes can advance their own checks without rebuilding an unchanged device
schedule. A configuration, placement, pen policy or material change invalidates
the preparation as applicable. Dispatch still checks fresh configuration and
settled positions. `DrawingTarget` exposes placed dimensions, geometry and
fidelity requirements without granting motion authority. Run state and view
snapshots share an immutable prepared object and reuse the existing staged
intent holder. An unchanged configuration and binding reuse the same device
schedule across fresh controller probes.

`DrawingRenderGeometry` carries ordered stroke IDs, appearance and points in
explicit field, machine or pixel space. `DrawingViewportTransform` applies the
same bounded aspect-fit and inverse for native paint and selection. Studio's
editor, thumbnails, Population and comparison views, and bitmap training
outputs consume these projections. The source-photo and camera surfaces map
through their captured input or registration transforms. Borders, hit regions
and selection decoration belong to the UI. Viewport changes repaint geometry,
while changes to placement and target inputs go through Draw preparation.

The Draw preview uses `DrawingRenderGeometry` for intended and nominally
scheduled paths. Each scheduled point is an accumulated serialized offset from
the nominal origin. Each command retains its exact inclusive source segment range.
The optional drawing frame is marked by the compositor's stroke membership.
A retained v1 device capture is checked against reconstructed wire and material
evidence and the nominal observation travel route. History can render the
retained execution plan without attempt metadata. A missing capture leaves
device preparation unknown. While Start revalidates the lower controller
snapshot, Preview retains the previously projected plot for the exact submitted
plan and placement. Effect admission still requires fresh matching inputs.
Scheduled display builds points directly from the verified wire moves. It cancels
and joins superseded work before starting a new projection, with cancellation
checks during point accumulation. Draft camera projections retain the optics
that produced the points through compatible frame updates. Draw binds camera
paint to those optics and to the retained attempt's plan and registration.
The attempt context validates its own fields on construction and decode. The
intent separately checks the bindings to the plan, recipe, device and
observation route. Requests without a recipe retain isolated execution.

For continuous recipes, `RunInterpreter` caches the existing wire schedule and
source ranges once per plan and delegates each admitted stroke as one
`DrawingPolylineRequest`. `MachineController` uses the firmware-supported
send-`$J`/wait-ACK/refill protocol, with one unacknowledged host command and finite
firmware-planner backpressure. There is no internal refill Idle barrier. Normal
completion fences ordinary replies through `$G` parser-state reporting before a
fresh terminal status query. Cancellation uses the same closed Jog Cancel writer
and a distinct `$$` configuration-response fence before terminal status, so a
late normal parser-state response cannot satisfy cancellation settlement.
Fatal lines anywhere in the returned status receipt prevent completion.
Accepted work and controller-completed work have distinct frontiers; only a
settled stroke followed by successful Pen Up advances its checkpoint. Required pen/stroke barriers remain.

The existing attempt evidence retains `DrawingPlanProgressSnapshot` with immutable
wire mappings and qualified `DrawingOperationSpan` values. Their boundaries cover
lower-plan travel, drawing and pen operations, including protocol waits, but not
upper baseline/post-observation or end-to-end latency. Decode/archive validation
rejects inconsistent counts, mappings, identities and span ordering; absent legacy
fields remain unknown. `DrawingMotionCost` owns pure isolated stop-to-stop and ideal
junction-deviation approximations, explicitly qualifying missing limits, omitted
firmware refinements, command/pen overhead and planner starvation. Runtime retains conservative timeout margins.
No estimate or ACK is physical speed or ink-quality evidence.

`PlotterMotionThroughput.applicationXYFeedMMPerMinute` is the single model value
for app-generated XY travel and Pen-Down drawing and is `500`; the existing
controller-reported applicable axis ceiling remains the lower refusal/selection
authority.

## Exercise 1.1 and manual controls

`PlotterApplicationRuntime` starts Exercise 1.1 with **Capture Pen Cap** by staging a
typed `PlotterPointSelectionRequest` in `PlotterPointSelectionRuntime`.
`ActionSurface` compiles its inverse-transformed click into the aggregate
projection and automatically submits the matching `PlotterUIRequest` through
the existing `PlotterUIIntentSink`; exact frame, source/configuration, pixel
layout, presentation revision, bounds, and capacity are rechecked by the
runtime gateway. Until the exact-frame cap-body click is accepted and its
observation plus operator-assertion evidence are committed, no pen-position
question is opened and no pen request is issued. Refusal leaves the typed
request pending with its remedy. Cap identification itself does not require a controller
session or Motion.

After acceptance, one `PlotterPenInteractionRuntime` owns the source-indexed
exercise attempt, mutable Up/Down profile, exact operation and cancellation
capability, lower actuation task, settlement, and immutable attempt history.
`PlotterPenInteractionSubmission` binds a fresh `PlotterPenInteractionRequestID`,
the exact `PlotterPenInteractionProjectionReference`, environment, operation ID,
current admission facts, and one typed `PlotterPenInteractionIntent`. The
runtime refuses stale revisions, foreign operations/capabilities, changed
environment, wrong phase, unavailable controller or Motion, lower ownership,
sticky ambiguity, invalid values, and closed admission with typed reason and
remedy before lower dispatch. `PlotterApplicationRuntime` retains only copied immutable
runtime snapshots and App composition/adaptation; it owns no Pen draft, profile,
history, pending command, setpoint task, sequence guard, or completion helper.
A runtime-owned weak projection sink publishes immutable admitted, draining,
settling, cancelling, and terminal snapshots without a workspace observer Task,
latch, retry, or effect authority. Workspace busy feedback represents only a
genuinely foreign lower-operation owner and never the Pen runtime's own accepted
work. Installing one of these snapshots invalidates canonical actionability and
binds the rendered intent to the exact runtime revision and cancellation
capability.

The first question remains active after cap selection; **Confirm Pen Up** and
the current servo slider are dependency-blocked until connection and Motion
exist, while the external controller toolbar remains operable. The exercise's
Up and Down sliders submit typed value-bearing `.setpoint` intents. One
runtime-owned latest-only drain coalesces an accepted pending command while an
earlier value settles: a newer exact-revision submission replaces the pending
value and the superseded intermediate value is never dispatched. The first
accepted value synchronously claims `setpointDrainInProgress` and enters
`.drainingSetpoint` before the projection sink, package gate, or lower port can
suspend. Confirmation synchronously validates the current prompt, advances the
runtime revision, and publishes `.confirming(command)` before waiting for that
drain or exact terminal publication. Canonical actionability therefore removes
the predecessor confirmation immediately; a repeated predecessor request is
stale and performs no duplicate actuation. `DiscoveryTransaction` remains a
retained lower value for the surrounding Learning sequence; it no longer owns
Pen command admission, settlement, evidence publication, or progression across
an unpublished result.

Canonical phase-aware actionability exposes setpoint replacement plus exact
capability-bound Stop, but no confirmation, during `.drainingSetpoint`. Lower
execution transitions to settling, where only exact Stop remains. At
awaitingConfirmation the current prompt and adjustment reappear alongside that
exact Stop; an active operation without its capability fails closed, and refusal
or possible physical change remains visible needs-attention truth. Normal
progression returns only after the operation clears.

The production typed Stop route settles any already-admitted EA-04 exact-frame
point-selection continuation before asking `PlotterPenInteractionRuntime` to
publish its terminal state. `startDiscoverySequence(.penInteraction)` requires
the still-current canonical Learning attempt and cannot recreate one after Stop.
This is cross-runtime quiescence, not a generic Cancel fallback or parallel Pen
effect, Stop, or evidence owner.

`PlotterPenInteractionRuntime` latches cancellation before awaiting an in-flight
lower operation and keeps a returned controller refusal distinct from ambiguous
possible physical change. Exact Stop, cancel, abort-and-raise, natural finish,
and shutdown converge on the same operation-bound settlement. Shutdown closes
both environments, clears only an undispatched pending value, drains the exact
accepted work, awaits the lower task and terminal publication, and then retires
the operation. A Confirm displaced after its `.confirming` publication returns
typed `.superseded`, records no accepted evidence, and cannot advance the App's
discovery transaction. No cancellation or ambiguity automatically resends a
command.

`PlotterPenInteractionComposition` is the nominal retained-owner boundary. LIVE
delegates each exact profile to the existing manual-motion composition's native
Pen settlement, preserving `MachineController` and `RunInterpreter` connection,
Motion, serialization, safety, and ambiguity authority. SIMULATED delegates to
the sole shared `PlotterCausalSimulatorEffectAdapter` as explicitly retained
nonphysical work and invokes no LIVE lower effect. Each environment has its own
revision, profile, operation, history, and settlement. The runtime never owns a
camera, Vision, checkpoint store, replay, incident assembler, or controller
transport.

Each admitted transition into a fresh SIMULATED Learning session resets only
the simulated Pen environment and preserves LIVE Pen state. The Learning
projection's replacing reset preserves the current Pen Interaction snapshot so
the actionability compiler cannot fall back to stale prompt facts.

Accepted `PenInteractionAttemptEvidence` is published atomically only after
operator confirmation and retains the actual values, available MPos, controller
outcomes, and timestamps. `physicalEvidenceClaimed` remains false: controller
settlement and simulator truth are not attended Pen observation, camera
evidence, or observed ink. Package-only setpoint-admission and
terminal-publication gates provide no-sleep/no-poll deterministic tests. They can delay
only the post-admission/pre-drain or post-lower/pre-publication boundary and
cannot admit, mutate, dispatch, choose, cancel, settle, or publish an effect.
There is no parallel servo-calibration owner, checkpoint, or artifact graph.

## Boundary episode authority

`PlotterBoundaryRuntime` is the single source-indexed actor owner for Drawing
Boundary acquisition and center arrival. `PlotterBoundarySubmission` binds an
exact `PlotterBoundaryRequestID`, immutable `PlotterBoundaryProjectionReference`,
environment, and one typed `PlotterBoundaryIntent`. The runtime owns independent
LIVE/SIMULATED revisions, attempt/operation/cancellation/recovery identities,
direction selection, immutable accepted aggregates, estimated center, center
arrival, refusal/remedy, terminal truth, and publication state.

Admission synchronously installs the operation, cancellation capability,
runtime-owned task, and one-shot reservation-publication latch before the first
suspension. The task awaits that latch before any admission gate, fact source,
or lower-effect preparation. `PlotterBoundaryProjectionSink` is genuinely async;
the runtime releases the latch only after `.reserving` publication returns. A
fact or admission refusal settles that same minted owner into one terminal
refusal with zero lower effect. One runtime-owned `operationTasks` lane per environment performs retained Pen Up
normalization before side acquisition and center travel, lower settlement, and
terminal publication. Exact Stop, cancel, and shutdown converge on the matching
owner; stale or foreign capabilities refuse. `PlotterBoundaryAdmissionGate` and
`PlotterBoundaryTerminalPublicationGate` can hold only the
post-reservation/pre-fact and post-lower/pre-publication scheduling boundaries for deterministic
tests. They cannot admit, choose, cancel, execute, settle, persist, or publish
work and require no sleep, polling, or `Task.yield`.

The nominal `PlotterBoundaryComposition` adapts LIVE side acquisition to the
retained `PlotterMachineSession`/`RunInterpreter` fixed 50 mm renewal and controller
Stop owner, and SIMULATED acquisition to the retained EA-07
`PlotterCausalSimulatorEffectAdapter`. Center travel retains its lower supervised
travel/Pen owner. LIVE revalidates exact effect facts before lower execution and
requires controller-settled Idle/final MPos for acceptance. SIMULATED invokes no
LIVE lower effect or persistence and publishes explicitly nonphysical truth.
The LIVE side adapter derives the retained advisory from
`DiscoverySequenceCatalog`, submits it through the typed
`PlotterSpeechEffectRuntime` before `PlotterMachineSession.beginBoundaryMotion`, and
proceeds when its advisory-only result settles. `NativeSpeechAnnouncer` remains
the lower synthesis/identity-queue/timeout owner; no workspace announcement
route remains. Historical EA-10B record only: the former composition-only
`UI.announceBoundaryAdvisory` adapter and existing `AnnouncementActions` owner
before lower Boundary motion were retired by EA-10G; neither is a current
consumer or authority. The UI adapter owned no announcement, effect, Stop,
settlement, or evidence authority. Historical EA-10B wording only, not a
current claim: The UI adapter owns no announcement, effect, Stop, settlement,
or evidence authority; the historical composition only then invokes
`MachineActions.beginBoundaryMotion`. Accepted-authority installation
preserves a selected direction only while it remains allowed, otherwise selects
the first remaining allowed direction, and leaves an empty allowed set as
completed progress. Center retry is derived only from retained failed, stopped,
or ambiguous `.centerArrival` terminal truth with center authority present and
arrival absent; a first center move therefore publishes `retry: false`.
`PlotterBoundaryRuntime` refuses `.centerRetryMismatch(expected:submitted:)`
when a request differs from that exact derived value and
`.centerArrivalAlreadyAccepted` after accepted arrival, with zero lower effect.

Canonical Boundary actionability orders reset and publication recovery first,
then the exact active Stop capability, then a recoverable center retry, and only
then generic needs-attention. The retry action is emitted only from retained
failed, stopped, or ambiguous `.centerArrival` terminal truth and never
auto-resends motion. Detailed Learning activity consumes that same terminal
instead of `explorationFailure`. `PlotterBoundaryRestoreError` is a typed
`LocalizedError`; the staging path publishes its actionable description so a
center residual includes the finite value and the current
`MachinePositionAcceptancePolicy` tolerance rather than an enum dump or
hard-coded threshold.

LIVE advisory preparation is a runtime-invoked pre-admission port step, not
part of lower `admitSide`. After the awaited advisory the runtime rechecks the
exact cancellation/shutdown owner, republishes the pre-motion phase, and
reacquires the complete external effect identity immediately before
`PlotterMachineSession.beginBoundaryMotion`. `beginShutdown()` closes admission and
records the first-winning cancellation without joining; App composition then
cancels retained speech before `shutdown()` joins the operation task. Stop or
shutdown during suspended speech therefore settles without lower admission.
SIMULATED skips the advisory step and is unchanged.

The runtime submits an exact staged LIVE candidate to its persistence port before
publication. The application relay constructs it through the same accepted-prefix
and retained-package policy as other Learning checkpoint writes. A changed Boundary
dependency excludes camera/tip/Stage Four descendants. An inactive complete package
is verified against disk and preserved until its replacement reaches the existing
completeness threshold; the partial replacement then remains session-only. Other
candidates are saved before publication. After an accepted terminal, the application
reconciles the saved-state projection only when the stored machine artifacts exactly
match the published owner snapshot. No new checkpoint store or publication latch is
introduced. Persistence failure retains an identity-bound recovery capability and staged
candidate; recovery retries publication only and never resends motion.
`PlotterBoundaryProjectionSink` is Sendable and the runtime-owned weak sink
publishes immutable snapshots without a workspace observer Task, latch, retry,
unchecked relay, or effect authority.
Canonical actionability exposes only exact `.recoverPublication(capability)`
while publication remains incomplete and suppresses new acquisition and center
travel. Learning vacate/reset blocks pending publication and settles an active
Boundary through its exact capability, then uses a typed two-phase reset. The
runtime non-destructively reserves an exact reset capability and closes new
Boundary admission without clearing projection, aggregates, graph/checkpoint,
session, or recovery truth. The workspace persists the Learning prefix before
the exact commit; only an applied commit permits local cleanup, while persistence
refusal exact-aborts the reservation unchanged. Stale or foreign commit/abort
capabilities refuse, and shutdown preserves an unresolved reservation for exact
resolution.
`PlotterApplicationRuntime` retains copied snapshots and fact/composition adaptation
only. `AcceptedMachineArtifactCheckpoint.boundarySideAggregates` remains the
retained durable checkpoint representation, while camera calibration, sparse-tip
calibration, Drawing Border, Saved Learning, replay, incident assembly, camera,
Vision, controller transport/safety, and physical-observation authority remain
outside EA-10B.

`PlotterUICompiler` derives current Learning progression from copied milestone
facts and the first unmet dependency. Recovery selection is presentation state
for the owning review row; it does not redirect progression. The persisted
`PenCapAppearanceSelection` is loaded by `PlotterApplicationRuntime`; its color is then
applied by `CameraSourceSession`. Before it exists, LIVE Pen cap and Armature
envelope statuses are Unavailable while their operator-owned overlay
preferences remain unchanged. An accepted replacement clears stale scene
geometry and admits only newly analyzed frames without becoming calibration
authority.

The workbench presents Learning mode as copied values from
`PlotterLearningIntentRules.modeAvailability`. The button stays invokable when
that rule predicts refusal, displays its remedy, and submits every click through
`PlotterLearningModeIntentSink`; there is no local guard or silent no-op. The
runtime commits the accepted or refused event. The FIFO-held runtime latches the
exact selection/attempt owner, awaits registry settlement, privately clears its
continuation handle, and reevaluates a fresh activity fact against the unchanged
continuing episode state. Accepted Off clears selection atomically; successor
or unrelated work publishes inactive continuation plus final refusal behind the
same boundary. `PlotterApplicationRuntime` captures no pre-Task activity fact and
rechecks the exact owner before post-runtime cancellation. Retained accepted Pen
discovery and sparse calibration states expose no cancellable owner. Camera capture,
`CameraSourceSession`, Vision configuration, persisted appearance artifacts,
controller/device operations, and calibration acceptance retain their existing
owners.

Manual X distance, Y distance, and feed fields initialize to 50 mm, 50 mm, and
500 mm/min while remaining editable as `ManualMotionDraft`. On submission the
app constructs `PlotterJogRequest` or `PlotterPenActuationRequest` and sends one
`PlotterManualMotionIntent` through the runtime gateway with current LIVE or
SIMULATED capability facts. Manual direction routing depends on the current
controller-commanded Pen state, not Learning Path completion or restored-pose
applicability. Known Down selects `.drawingStroke`, known Up selects
`.relativeTravel`, and unknown selects `.possibleInk`; unknown pose is therefore
preserved as possible-ink truth rather than treated as Pen Up. A restored
durable session may leave coordinate-dependent Learning and Drawing gated until
fresh cap revalidation, but it does not gate operator-authored manual motion or
manual Pen commands. Controller-native Motion, connection, alarm, safety,
serialization, and settlement remain mandatory at effect execution.

## Sparse calibration data flow

Camera Calibration reference capture first acquires a fresh settled LIVE probe
or corresponding SIMULATED snapshot, updates the retained probe/snapshot
presentation through existing helper semantics, and requires its exact MPos to
match the accepted Boundary center within
`MachinePositionAcceptancePolicy`. The fresh exact position becomes the camera
reference; the adapter does not copy the Boundary center or fabricate a context
baseline. Deterministic SIMULATED sparse-tip fixtures bind simulator Boundary
truth to the accepted checkpoint so the later exact-frame clicks and accepted
geometry share one source.

`PlotterCameraCalibrationRuntime.returnToAcceptedCenter` owns an explicit recovery
operation before a new calibration run. The app adapter snapshots current Boundary
checkpoint/center revision and controller/coordinate identity, obtains fresh
compatible Idle/Pen-Up evidence, validates the bounded segment, and uses the
existing supervised travel with its exact Stop capability. A post-normalization
callback rechecks cancellation and captured authority before XY admission; final
arrival requires another fresh compatible probe. This transport does not publish
a replacement Boundary artifact. A visually revalidated historical checkpoint
keeps its session provenance while new calibration samples name the current
session. A cap-only operation temporarily owns Pen selection, then restores the
interrupted failed/restartable Camera owner and mode without executing its next
action. Presentation review selection stays window-local.

The retained Pen admission route checks shutdown both at entry and after each
suspension before it creates a `DiscoveryTransaction`. This prevents an async
continuation from reviving an accepted click or publishing a zero-step
transaction after shutdown; no Boundary runtime, workspace guard, or relay owns
that Pen decision.

Exercise 1.3 builds `CurrentCameraCalibrationPlan` from current Drawing Boundary aggregates
and center arrival. `MachineCameraRegistration` retains five machine/cap
correspondences: `C`, `X−`, and `Y+` fit the initial affine map; `X+` and `Y−`
are independent holdouts; acceptance follows the all-five refit. Publishing the
accepted registration also publishes learned fitted presentation bounds, but
that target change does not change the current exact viewport rectangle, camera
evidence, or a compatible `VideoAnalysisRegionLock`.
The fresh controller-observed target is stored directly as `C`/sample zero; it
is never regenerated from normalized rectangle coordinates. Exact digital
reference equality therefore remains exact even for fractional controller
coordinates. Only physical arrival and settlement comparisons use
`MachinePositionAcceptancePolicy`.

For each LIVE correspondence, `PlotterApplicationRuntime.captureStableWorkflowCap`
acquires exactly three strictly newer exact `inspectWorkflowScene` results after
a preliminary frame boundary. `FixedCameraOpticalSettlingPolicy` requires one
source/configuration, exact measurement/frame identity, an accepted unambiguous
cap in every frame. Maximum pairwise component-centroid spread is retained as a
diagnostic. LIVE reference matching independently requires appearance quality,
uniqueness, bounded deformation and temporal continuity. The operator-selected
anchor is transformed separately from the matched rectangle center.
It returns the newest third inspection unchanged; no centroid, bounds, or
confidence is averaged. The preliminary frame is freshness control, not accepted
cap evidence. All three strictly newer samples are materialized `.returnOnly`
inside one exclusive `CameraSourceSession` lease. Only the selected newest
sample is explicitly published, once; failure or cancellation publishes none,
settles that same lease, and restores the requested automatic-analysis stream.
SIMULATED causal geometry is source-separated nonphysical evidence and cannot
establish live optical stability.

Exercise 1.4 is split across four owners:

- `PlotterTipCalibrationRuntime` owns the compact batch workflow, one
  attempt/operation identity, four canonical corner evidence slots, one shared
  final cap-bearing reveal, the explicit zero-click replacement-frame phase,
  proposal review, accepted-tip checkpoint retention,
  possible-ink terminal state, and atomic commit/revalidation installation.
- `SparseTipBatchMarkPlan` derives the four mark centers from a selected paper
  working extent contained by the accepted Drawing Boundary, with one canonical
  10 mm inset and no center mark. The existing tip owner admits the selected
  pre-mark geometry as one immutable batch used by both preview and execution.
  Its 16-chord circles request the canonical `500` mm/min app-owned XY
  feed, reduced only by the existing controller-reported applicable ceiling. Its
  2 mm-radius outlines therefore retain 8 mm of adjacent working-edge clearance. Its
  corner-center rectangle is the proposed tip-map
  applicability rectangle, and its final reveal pose is the rectangle center.
- `PlotterApplicationRuntime` is the runtime's lower effect/projection port for that
  typed batch. It performs the retained lower Pen-Up/Pen-Down/camera operations
  requested by the runtime but owns no batch admission, phase, task, proposal,
  terminal, or accepted-tip checkpoint. The existing camera presentation renders
  the accepted Drawing Boundary separately from the inset proposed/accepted
  Drawing Border; Exercise 2.1 later draws that physical connecting Border.
  Exercise 1.3 retains its center plus four ±24 mm positions.
- `TipCalibrationAuthority` owns validated evidence types, four-corner affine-first
  construction, constant construction fallback, diagnostic residual/covariance/
  uncertainty, applicability decisions, rebase derivations, and checkpoints.

`TipCalibrationWorkingRegionPolicy` centralizes the 10 mm center inset, 2 mm circle
radius and 1 mm minimum gap, giving a 25 mm minimum span for each selected axis.
`PlotterTipWorkingRegionContext` binds the machine Boundary, accepted cap-map
revision and complete map, camera configuration, controller session, paper, tool
and contact profile.
`PlotterTipCalibrationRuntime` owns edit admission, the applied selection and the
frozen batch region. `CalibrationWorkingRegionDrag` maps retained-frame gestures
through the inverse cap affine, preserving a machine-axis-aligned rectangle even
when the camera view is rotated or sheared. `ActionSurface` stages gestures only;
Apply validates the same edit identity and context at the existing owner. The
editor retains the displayed exact frame and releases it on Apply, Cancel or
context retirement. It grants no motion, paper-coverage or tip authority.

The sparse-tip flow stages one four-point `PlotterPointSelectionRequest` with
the shared frozen reveal `ExactTipCalibrationFrame` and presentation-transform
revision. At zero clicks, the sole projected **Capture New Click Frame** action
routes a typed tip-calibration intent. Its lower adapter reacquires current
connected Idle/Pen-Up/unambiguous controller truth plus unchanged attempt,
paper, source, and semantic optical identity before asking
`PlotterPointSelectionRuntime` to atomically replace the old request with one
strictly newer exact frame. It performs no motion, Pen command, redraw, or
automatic refresh; retained clicks must be explicitly cleared first. The
original reveal/cap evidence remains immutable, and accepted click evidence
cites the separate current exact click frame with a legacy reveal-frame
fallback. `ActionSurface` maps each view click back through the exact inverse
presentation transform, waits only for the aggregate projection to bind that
exact submission, and submits its matching request through `PlotterUIIntentSink`
without an **Apply Learning Point** button; the episode projection supplies
click count and all markers. Retained `PlotterApplicationRuntime` action adapters invoke the same
runtime/store authority for undo, clear, and cancel; those actions do not
originate in `ActionSurface` or its direct click-submission policy.
`PlotterPointSelectionRuntime` owns same-frame undo, clear, atomic empty-request
replacement, capacity enforcement, and accepted four-point batch evidence
without motion, ink, zoom, or pan. Before EA-10D, `SparseTipCalibrationCoordinator` retains the
machine-position association, fit, calibration acceptance, and artifact graph.
Tip-map acceptance installs the exact circle-center applicability rectangle without
changing viewport state. The selected-frame estimator revision preserves the
working extent through its known 10 mm expansion of that recorded rectangle.
Only that revision may make this derivation; historical v3–v7 registrations retain
their original geometry, provenance and prior Boundary-based planning region.
Coordinate rebasing translates the accepted geometry together rather than
rebuilding it from the present machine Boundary. The pre-mark cap-map projection
remains approximate, with unknown tip offset and extrapolation explicitly labeled.

After click four, the app projects all four corner machine positions through
current `MachineCameraRegistration`, centers projected and clicked sets to
remove their common cap-to-tip translation, evaluates all 4! assignments, and selects the
minimum total squared pixel distance with canonical-position exact-tie breaking.
There is no distance or ambiguity gate. The four associated observations feed
direct affine construction first; constant correction is constructed only when
affine construction throws. Residuals, RMS, covariance, and uncertainty are
diagnostic and never block progression.

The accepted graph shape is:

```text
current MachineCameraRegistration
  -> four corner ToolContactObservation revisions
  -> current TipCameraRegistration
```

A new paper instance on an explicitly unchanged contact plane consumes no new
contact observation and retains tip authority. A changed contact plane
invalidates the tip registration and requires the normal four-observation
Exercise 1.4 graph. Stage 2 Drawing Border plans and local baselines consume the exact current
tip revision; later frame/post-frame/ink/residual nodes retain that dependency
transitively.

### Paper replacement and ordinary artwork-frame ownership

`PlotterArtifactResetRuntime` preserves durable-before-memory paper publication.
`PlotterApplicationRuntime.applyInMemoryPaperReplacement` separates per-sheet
cleanup from contact-plane invalidation. `PlotterTipCalibrationRuntime` retains
accepted registration/checkpoint on same-plane replacement while retiring
paper-transient calibration work. Changed-plane replacement invalidates the tip
dependency and preserves unrelated accepted machine/camera data. The ordinary
Drawing Run owner synchronizes after coverage cleanup before performing its
exact terminal/new-plan handoff; committed paper publication remains joined
through shutdown. A partial checkpoint-write failure restores the exact prior
checkpoint and paper context. After the durable paper change, the existing
`PlotterDrawingRunRuntime.restoreNoRedrawTruth` rebuilds the blocked-plan index
from the retained archive for the new current paper. It neither removes old
records nor weakens the same-sheet rejection. Previous records are immutable. Compatible saved-package recovery reuses accepted-checkpoint
validation even when the startup decision is already applied.

At `.assertPaperCoverage` ingress, the application takes the frame actually
visible in `actionSurfacePreview`, materializes its evidence content hash once,
and synchronizes Draft with those exact click-time facts. The existing draft
revision and complete external-facts comparison still rejects concurrent
context changes. Passive frame publication does not materialize content hashes.
Late analysis results cannot replace a newer selected exact frame; the current
Drawing Run facts use the coherent frame chosen by Draft, preserving the same
frame through coverage admission and downstream readiness.

The ordinary artwork frame derives from the authored `DrawingProgram.fieldExtent`
and the existing `DrawingPlacement`. It does not own a second drawable region or
replace accepted machine-space geometry. The draft's `.setDrawBorder(Bool)`
choice is presented as **Draw frame** and participates in revision/derivation
identity. `PlotterDrawingPlanningAdapter` composes the authored field rectangle
before the original artwork in one `DrawingProgram`, then submits it through the
same placement to `DrawingPlanner`. Original artwork points/IDs remain available
for candidate identity. The no-redraw geometry comparison matches paths independent
of order, so changing frame order cannot authorize the same ink again. The
resulting single plan feeds preview, `PlotterDrawingRunRuntime`, checkpoints,
Stop, possible ink, and ordinary evidence. Original artwork remains the editable
source for Fit/Center. The Learning Border owner consumes the exact accepted
circle-center rectangle, 10 mm inside the selected working extent for new
calibrations. Every canonical `.beginNewPlan` handoff resets **Draw frame** off,
including a successful new-sheet handoff; other edits of the same draft preserve
its explicit choice.

`MachineController` retains each status report with receipt timestamp and sequence
in `MachineSnapshot.latestStatusSample`. `MotionReadoutModel` reads the existing
session snapshot every 200 ms only while its leaf view exists; it does not assign
`PlotterApplicationRuntime.machineSnapshot` or invalidate Learning/Drawing
projections. `MotionReadoutPresentation` formats coherent report fields, ages the
actual receipt against a two-second stale threshold, and separates commanded pen
and historical outcomes. Panel teardown cancels presentation work and rejects
late reads. The controller owner retains acquisition, operation arbitration,
monitoring, and faults independently of view visibility.

## Chronology and possible ink

Live Pen Down and Pen Up timestamps are taken only after the corresponding
settled controller outcomes. Reveal settlement is timestamped after final MPos
acceptance and before a newer exact frame is captured. The reveal cites the
refreshed controller-context baseline returned with that capture.

The no-redraw key is `BlacklistedToolContactLocation`: calibration role, circle
center/radius, and replaceable paper-instance revision. `PlotterApplicationRuntime` retains
that set across attempt cancel, restart, and Learning Path reset. The coordinator
re-enters a terminal possible-ink state on the same sheet. Explicit sheet
replacement rotates instance identity and clears that sheet-specific recovery;
it rotates contact-plane identity only when support, stock, or contact height
changed. Numerical model construction cannot request paper replacement or a
no-redraw recovery route.

## Durable data organization

`AdaptivePlotterStoragePaths` is the single production path authority. It resolves
`~/Library/Application Support/AdaptivePlotter` without creating a second store or
redirecting failed persistence into temporary files. Explicit test/investigation
stores inject private locations. Domain stores continue to own schema validation,
atomic publication, content addressing and retention; the path value admits no
hardware operation or Learning application. Existing safety-store paths remain unchanged. Current authoring uses the common
`DrawingLibrary` directory. Historical authoring files remain untouched and are not
startup importer inputs.

| Relative location under the application-data root | Writer and retained content | Lifecycle |
| --- | --- | --- |
| `AcceptedArtifacts/accepted-learning-path-v1.json` | `AcceptedLearningPathCheckpointStore`; the current accepted LIVE dependency prefix, semantic identities, cap appearance and one bounded optical reference | Each accepted prefix is durable; load presents Saved Learning for operator decision. |
| `AcceptedArtifacts/History/<envelope SHA-256>.json` | The same checkpoint store; exact previous envelope bytes, including rejected bytes retained for diagnosis | Verified and synchronized before replacement/clear; failure prevents canonical mutation. No automatic load, application or pruning. |
| `AcceptedArtifacts/accepted-machine-artifacts-v1.json` and `accepted-tip-calibration-v1.json` | Existing legacy migration adapter inputs | Converted only through validated canonical publication; the adapter removes legacy inputs only after successful migration. |
| `DrawingLibrary/drawing-library.sqlite` | Concrete `DrawingLibrary` actor; schema 10/profile `adaptiveplotter.drawing-library/1`, drawing summaries, retention, authoring/training metadata and exact run associations | Exclusive writer lease, foreign keys, DELETE journal and FULL synchronization; unsupported or changed selected catalogs fail rather than fall back. |
| `DrawingLibrary/objects/sha256/<digest>` | Same common owner; immutable records, retained programs, sources/inputs, previews, feature capsules and model assets | Verified objects precede transactional selection; exact Drawing references bind record bytes and required closure. Unselected generated geometry remains temporary. |
| `DrawingLibrary/private-corpus` | Same Library writer lease; consent-gated Studio observations, exact evidence and private versioned snapshots | A separate durable inventory and erasure recovery keep erasable corpus payloads outside generic catalog transactions and immutable exchange objects. |
| `DrawingEvidence/drawing-run-evidence-v1.json` | `DrawingRunEvidenceStore`; checksummed envelope-3 manifest selecting exact attempt/terminal record hashes, logical schema-6 review notes/dismissal, and archive-wide assertions | Publication and possible-ink/no-redraw truth remain with the Drawing owner. Paper/Learning reset does not erase history. Legacy envelopes 1–2 remain readable; envelope 1 upgrades through asynchronous startup loading. Older writers reject envelope 3 before they can discard new review metadata; Saved Learning recovery reuses that verified asynchronous result. |
| `DrawingEvidence/drawing-run-evidence-v1.json.records/<SHA-256>.json` | Same Drawing store; immutable attempt snapshots and terminal evidence | Changed components are synchronized before manifest commit. Only the manifest selects truth; interrupted/unreferenced components never authorize replay or manufacture attempts. |
| `DrawingEvidence/drawing-run-evidence-v1.json.media/<frame SHA-256>.pixels` | Same Drawing store; exact stamped baseline/progress/result camera pixels | Media references retain source/configuration/time/hash provenance and never become portrait-input authority. |
| `DrawingMaterials` | `DrawingMaterialStore`; identified pen/paper/material library | Independent versioned library; no Learning application or archive deletion. |
| `EpisodeRecordings/<recording UUID>` | `EpisodeRecordingStore` selected by observation and point-selection compositions | Exact frames and typed episode records have their declared per-recording bounds; recording failure is not substitute evidence. |
| `EpisodeArtifacts/<episode UUID>/controller-recording` and its journal | Existing Manual Motion composition and journal/recording owners | Durable operation provenance and writer exclusion retain their existing authority. |
| `MachineSessions/session-<UUID>.sqlite` plus WAL/SHM | `RunLedger` / controller-session composition | Bounded diagnostic session groups; deleting old diagnostic groups cannot erase accepted Learning or original portrait sources. |

Logs use the same path authority at `~/Library/Logs/AdaptivePlotter/Diagnostics`
and `TrackingAcquisitions`. They are bounded diagnostic outputs rather than inputs
to operational admission. UserDefaults owns stable machine/tool/paper/camera
revision selectors and UI settings under the app's existing preference domain;
accepted artifact values, original photos and drawings belong to the stores above.
Portable backup/recovery must preserve both that semantic context and the artifact
root. A checkpoint cannot be applied merely because its filename exists.

The user's existing `CameraSamples`, `LearningAuthority`, `PassiveRuns`,
`PortraitTraining` and `SafetyHistory` directories have no current production
writer in the audited checkout. They remain historical data, not alternate
current Learning slots. This audit does not move, prune or reinterpret them.
Build/test receipts under repository `.build` and external recovery exports are
investigation outputs, never production persistence fallbacks.

Source-photo UUID/session/frame/selection metadata and source-byte hashes bind a
portrait source to generated program/recipe/label/lineage records. Drawing handoff
carries the immutable program identity into the Drawing owner's placed execution
and physical evidence; reviewed physical media retains its own record identity.
Guided Learning calibrations, portrait preference feedback and retrospective ink
analysis retain those distinct authorities while sharing this organized root.

## Learning Path checkpoint and semantic identity

`AcceptedLearningPathCheckpoint` is the single atomic production envelope for
the accepted LIVE prefix. It composes the accepted Exercise 1.1 record,
`AcceptedMachineArtifactCheckpoint`, Exercise 1.3 registration/revision,
`AcceptedTipCalibrationCheckpoint`, accepted pen-cap appearance, one bounded
reference frame, and the Exercise 2.1 drawing-evidence reference.
The inner types retain their domain validation and provenance; the envelope
owns cross-stage semantic identity and atomic storage.

Production semantic identities are composed from stable persisted revisions for
machine geometry, tool assembly, pen-contact profile, paper instance, paper
contact plane, camera mount, and camera reframing. Capture-session and camera-configuration IDs remain
ephemeral operational provenance; they are not substituted for mount/reframing
identity.

Loading produces one exhaustive saved-package candidate and mutates no
`LearningDependencyGraph` or registration owner. `PlotterApplicationRuntime` projects
compatible saved geometry and uses the package's one bounded reference frame to
produce an advisory integer-shift/background-MAD report. Saved Learning projects
calibrated Boundary/Border guides, never archived drawing strokes. Archive records
retain their own placement and evidence context without becoming live targets;
this also prevents stale numeric coordinates from being reinterpreted through a
different registration. Fresh programs still plan and preview
against the rebased registration. Drawing placement uses one compact action-kind
identity per pending projection; full exact-frame/point intent equality and current
revisions remain authoritative at submission. Embedding the frame's description
in the action ID would exceed the UI compiler's bounded identity length.
**Use Saved Learning**
calls the checkpoint-owned exact graph reconstruction once, stages all fallible
decoding locally, then assigns the complete accepted prefix atomically. **Start
New Learning** retains the package but applies no values. Neither action restores
Motion authorization, Pen state, controller pose trust, frames, operation
owners, or Stop capabilities, and neither issues motion.

Saved Learning restoration with a machine/cap map retains accepted geometry but marks current
physical pose unverified. Controller disconnection loses that continuity even
when a later MPos sample is identical: unpowered carriage movement is absent
from the controller's coordinate history. Drawing Run and Boundary external facts
carry this applicability independently of Learning completion. Boundary checks
it before Pen Up or derived Center travel and includes it in the admitted effect
identity, so continuity loss during preparation prevents travel. A Boundary-only
package without a retained cap map requires the existing Boundary reset/relearning
route; direct manual controls remain independent.
**Re-establish Position from Camera** uses the existing typed
`.tipCalibration(.revalidateCheckpoint)` request and tip-calibration owner,
without a second motion or recovery runner. The same path supports a cap-map
prefix before tip calibration, without inventing an accepted tip. Tip reset after
a contact-plane change rederives the existing recovery availability from the
retained machine/cap map when pose remains unverified; it does not restore the
invalidated tip or StageFour result. A fresh learned-cap observation,
bound to its exact frame/source/configuration and settled before/after controller
context, constructs `TipCalibrationRevalidationEvidence` and can rebase the machine checkpoint,
`MachineCameraRegistration`, and `TipCameraRegistration` under one new
coordinate revision when a pure translation is actually proven. Direct manual
controls remain independent. Replacing only the
paper instance retains that authority; changing the contact plane invalidates
it and requires the full four-mark calibration. The revalidation evidence is
durable. Reset clears the affected durable machine and/or tip checkpoint before
clearing in-memory authority.

Process restart does not rotate persisted semantic identities or erase accepted
Learning. It also cannot prove the carriage stayed physically still. A supported
pure translation is recovered from observed cap position rather than an MPos
difference. Rebased Boundary, machine-camera and tip authority must publish as
one durable transition; failure or cancellation retains the preceding authority
and unverified pose. Prior drawing records remain immutable and equivalent
possible-ink plans remain protected against redraw after translation. A camera
bump, remount, geometry or assembly change beyond this translation model still
uses the owning reset. Explicit semantic-revision controls remain a roadmap item.

## Stage 2 ownership

Stage 2 does not reuse a Stage 1 target, baseline, or reveal pose.
`DrawingBorderPlan` creates one closed polyline with four orthogonal edges and
right-angle turns. For selected-frame calibration, its source is the exact
accepted tip registration's circle-center rectangle; historical revisions retain
their existing versioned derivation. `PlotterApplicationRuntime` supplies the
selected working extent within the
machine Boundary as the plan's `DrawableMachineRegion` for a selected-frame
calibration; historical revisions retain their prior Boundary-based region.
The inset Drawing Border remains target geometry. Containment uses closed region
bounds and only its separately versioned 1e-9 mm numerical epsilon;
it never imports or equals controller-position settlement tolerance.
The visible 2.1 row owns one attempt from **Draw and Validate Drawing Border** through normal comparison; its
six typed phases update activity and subsystem presentation but do not create
six UI action owners. It stores:

- the exact tip registration revision;
- a trial-local pre-frame exact frame and reveal MPos;
- Drawing-Border-start settlement and one canonical drawing-plan owner;
- a Pen-Up return to the same reveal MPos;
- a strictly newer post-frame exact frame;
- bounded generic black/new-ink observation, residual, and assessment.

Before motion, `PlotterApplicationRuntime` projects the stored closed machine path through
the exact current `TipCameraRegistration`. `ActionSurfacePresentation` binds the
planned polyline to each currently displayed frame/configuration, so the cyan
prediction remains visible over live video without freezing preview or treating
planned geometry as measured pixels. The post-frame observer replaces that
preview with exact-frame intended, measured-ink, and residual overlays.

The typed `ExactWorkflowVisionOwner.borderValidation` is projected separately
from background scene-analysis state. While planned-drawing comparison is in
flight, Learning reports **Trial ink analysis · active** and names Vision as the
processing owner.
Normal observed-ink success commits the typed comparison in the same exercise
attempt. Only a failure, ambiguity, possible-ink recovery, rejected observation,
or atomic-commit error ends the automatic chain early.

Planned observation uses alignment revision
`bounded-subsampled-finalist-background-mad-v2`: it scores the complete bounded
integer-shift envelope on a deterministic two-pixel lattice, then evaluates at
most three finalists at full resolution. Coarse scores never become acceptance
evidence. The existing Vision worker prepares immutable component buffers once
per frame pair and scores bounded row spans with Accelerate, preserving the
global sampling lattice, exclusion region, format channels and exact arithmetic.
Borrowed buffer pointers do not survive an await. An unpadded 1920×1080 BGRA
pair requires approximately 63.3 MiB for these two Float arrays; their synchronous
allocation/conversion precedes row cancellation checks. Existing checkpoint
tests do not measure cancellation latency during that preparation. Alignment,
new-ink extraction, and path association expose bounded
cancellation checkpoints; cancellation returns typed `computationCancelled`,
publishes no partial observation, and settles the one exclusive Vision lease.
Successful evidence records exact work counters and algorithm revisions as
diagnostics. Intended overlays retain planned provenance, observed ink retains
measured provenance, and residuals retain diagnostic provenance on the exact
post-frame.

The same `VisionWorker` owns observer revision
`translated-reference-unique-support-v4`. A bounded common translation chooses
pixel/path correspondences within the observed ROI; it never translates or snaps
the retained measured coordinates. Background frame alignment remains separate.
The local spatial index prunes conservatively, then computes exact nearest-path
distances and ties. Translation search and final association share the unchanged
five-million bound, counting visited bounds and segment projections. Tied pixels
are excluded individually; every planned path still requires sufficient unique
support for its sampled centerline. Duplicates and genuinely unresolved geometry
remain rejected with diagnostic counts and no partial fitted result.

The full Swift suite in run 31 passes the required larger dense-contour accuracy through this owner.
Tied coarse translation seeds receive full-pixel verification, search bounds use
the shifted observation ROI, and cancellation propagates through rematching
before publication. Their regressions also pass in that full suite. Current
Evidence retains the exact scope; iteration-limit/rank-loss and competing-basin
coverage remain incomplete.

The intended Drawing Border, observed ink, and residual are contextual Stage 2 results,
not global overlay preferences. The implemented curriculum ends at this one
attributable validation. Its post frame and overlays remain explicitly
reviewable, and its typed comparison is adapted into an evaluation-holdout
`DrawingRunEvidenceRecord`. No Stage 2 result automatically changes accepted
calibration or establishes a generally trained adaptive model.

## Current Learning authority slices

`PlotterEpisodeModel` owns `PlotterLearningActionRequest` and the typed semantic
action it contains. `PlotterLearningActionabilityFactAdapter` creates exact
values-only action decisions at the projection boundary, including one exact
candidate for each supported slider value and Boundary direction. SwiftUI
submits the selected decision's request unchanged as
`PlotterUIIntent.learningAction` through the sole public `PlotterUIIntentSink`.
`PlotterApplicationRuntime` validates exact projection membership and revisions,
reserves one ordered Learning transition, then delegates to the named feature
runtime. There is no App semantic dictionary, opaque retained/application
intent, ID-to-action recovery, `ExerciseActionKind` retranslation, or view-side
request recompilation.

`PlotterSpeechEffectRuntime` owns advisory speech admission, identity-bound
terminal tracking, ordering, and shutdown; `NativeSpeechAnnouncer` remains the
lower synthesis owner. Exact camera-calibration requests route to
`PlotterCameraCalibrationRuntime`, which owns camera-calibration admission,
monotonic runtime revision, phase, evidence, proposal, accepted registration,
task, exact failure/recovery, terminal truth, and shutdown. Every admitted
camera action publishes `.preparing` plus a newer runtime/UI revision before its
first lower suspension. Its composition port returns one immutable typed fact;
`PlotterApplicationRuntime` no longer pre-mutates proposal/evidence/failure/phase state
or infers completion from a void call. Acceptance persists the candidate graph
checkpoint before the runtime installs its returned accepted fact.
Learning Reset calls the runtime's current-operation cancellation and settlement
lifecycle without closing admission; only application shutdown invokes its
permanent shutdown latch. The projection-bound reset-to-camera regression
proves the next green five-position action still reaches the same runtime.
Exact tip-calibration requests route to `PlotterTipCalibrationRuntime`, while
point-selection correction reaches the distinct sole click add/undo/clear/
four-point owner `PlotterPointSelectionRuntime`. The typed
tip-calibration replacement intent delegates its final zero-click atomic
supersession to that same point-selection owner rather than creating another UI
or app ingress.

`PlotterBorderValidationRuntime` is the sole source-indexed mutable Border owner
and receives exact `PlotterBorderValidationIntent` requests. It owns
state, operation identity, phase, active step/task, terminal history,
possible-ink disposition, explicit review/accept/reject, reset result, and
shutdown owner. `PlotterApplicationRuntime` supplies lower effects and copies
immutable projections only. Historical EA-12A deletion evidence names the former
duplicate environment snapshot, root forwarding/copy paths, `replaceSnapshot`,
and zero-caller retry intent; none is current authority. The runtime retains
every step, accept, and reject effect, admits late completion only while the
exact operation identity still owns the expected state, and asynchronously
cancels and joins the exact active task on close. Root shutdown closes and joins
both LIVE and SIMULATED Border runtimes before persistence/settlement.

Exact Saved Learning/reset requests route to `PlotterArtifactResetRuntime`,
which owns reset admission, task, terminal and
shutdown state, and durable-before-projection application. Its lower relay
persists the immutable admitted paper plan before in-memory projection.
`AcceptedLearningPathLegacyMigrationAdapter` saves canonical state before
reversible legacy cleanup and preserves legacy bytes if cleanup fails. The
deleted legacy stores are not compatibility owners.

Rendered actionability is projection-bound. The orphan camera-sample discard
control is deleted. Tip commit retry is absent while fitting, commit, save, or
revalidation is busy and exists only in the runtime's stable recoverable state.
Default Learning, Drawing Placement, completed-comparison, and Drawing
controls render enabled only with their exact current projected request; stale,
missing, or unavailable submission returns typed refusal/remedy through the
sole sink rather than silently terminating.

## Current device-environment authority slices

The landed `TRANCHE-DEVICE-ENVIRONMENT` has two typed authority slices. EA-11A
routes controller-session operator requests through
`PlotterControllerSessionRuntime` and the nominal `PlotterMachineSession` lower
port. EA-11B routes observation-source/configuration requests through
`PlotterObservationConfigurationRuntime` and the nominal
`PlotterObservationCameraSessionPort`. Neither transfer changes the retained
lower ownership of `MachineController`, `RunInterpreter`, `CameraCapture`,
`CameraSourceSession`, `VisionWorker`, `PlotterSceneAnalysisPipeline`, or the
exact-frame/evidence applicability owners. EA-11B leaves automatic pipeline
frame ingestion at `CameraSourceSession.automaticInspectionFrameTask`, keeps
runtime frame/analysis observation separate, and keeps newest-only pipeline
state/progress at `PlotterSceneAnalysisPipeline`. Both runtimes bind request
identity, refuse stale or closed admission, own their bounded task/subscription
work, and close admission before shutdown settlement. App and SwiftUI hold only immutable
projections plus typed request sinks; they do not recreate arbitrary closure
facades or a second semantic effect authority.

## Current root composition

The current root topology is explicit: `PlotterApplicationRuntime`
is the MainActor root, `PlotterApplicationState` owns the single source-indexed
map of residual `PlotterApplicationEnvironmentState` values, and the root is
the only production `PlotterUIIntentSink` conformer. The sink validates exact
projection membership plus UI/runtime revisions and delegates the accepted
request to the owning typed feature runtime. The root does not compose a
redundant `PlotterIntentGateway`; internal gateway evaluation remains within
the point-selection and manual-motion runtimes.

`PlotterApp` directly depends on `EpisodeRuntime`. The model-owned
`PlotterLearningEpisodeRecord` is not an effect owner: it reserves and publishes
bounded action/reset transition facts around delegation to retained feature
runtimes. Publication includes the typed owner outcome and one bounded immutable
post-transition projection captured after owner settlement. The
root retains a `PlotterApplicationLearningTask` only while an admitted residual
Learning action has asynchronous work to cancel and join; the task is keyed by
exact `PlotterLearningTransitionID`, so one transition cannot clear or cancel a
successor. It is neither a registry nor a second journal and does not subsume
the point-selection, manual-motion, Pen Interaction, Boundary, calibration,
Drawing, controller-session, observation, speech, or artifact runtime tasks and
Stop lanes. Root lower work uses nominal typed effect and persistence ports
rather than arbitrary closure bags.

The root's synchronous `admissionState` latch is set before shutdown performs
its first suspension. Shutdown cancels the exact transition-keyed retained
Learning task, then closes the Pen semantic runtime before joining that task,
so a suspended Confirm observes cancellation instead of committing evidence or
a successor. It then closes/cancels/joins every remaining named feature owner,
including both source-indexed Border runtimes before persistence/settlement.
Accepted root state persists before its matching
immutable projection or successful terminal is published. Deadline expiry,
waiter cancellation, append failure, or a remaining owner produces an exact
nonterminal owner/progress/recovery result; it cannot become a false
`terminated` or `quiescent` state. The discoverable
`PlotterEpisodeCompositionTests` suite contains eight focused tests after
EA-12C added stable episode/transition, action/reset post-transition projection,
and typed result coverage to the earlier
root lifecycle/projection suite. That software coverage does not
prove attended controller, camera, motion, Pen, paper, click, or ink behavior.

## Drawing handoff and execution

Studio retains a revision in the authoring catalog and sends its reference and
dependencies to AdaptivePlotter. The destination admits this revision to the
existing Drawing draft. Plotter owns placement, paper, material, physical
evidence and the explicit Draw action.

`PlotterModel.StrokeDocument` is the typed input for authored polylines.
`StrokeText` parses the bounded single-pen text form and carries source
locations into `StrokeCompiler`. The same compiler validates and materializes
`DrawingProgram` for direct native construction and v1 decoding. The compiled
value retains the existing schema, host identity and canonical content hash.
The [Stroke text contract](DRAWING_EXCHANGE.md#stroke-v1-authoring-text)
defines canonical export and the limits of its geometry projection.
Physical feasibility remains with the placement and execution owners.

The two metric holdout entries live in `DrawingProgramCatalog` and resolve to
ordinary line strokes. `OperatorWorkspace` projects their existing
`selectCatalogItem` intents; the Placement Test Target menu and 100% action submit
those capabilities. The menu's separate Show Target uses the existing overlay
intent. Catalog selection selects ordinary drawing evidence while preserving
overlay visibility and authored scale/rotation. It does not dispatch
the runner or change metric acceptance. Historical catalog source identifiers,
paths and hashes remain unchanged.

`PlotterDrawingDraftRuntime` is the single source-indexed draft owner. Each
`PlotterDrawingDraftSubmission` binds a `PlotterDrawingDraftRequestID`, one
immutable authored `PlotterDrawingDraftRevision`, environment, and typed
`PlotterDrawingDraftIntent`. Ordinary authoring re-derives against current facts;
fact publication after Apply Saved cannot itself make a fresh authored request
stale. Exact-frame placement/paper assertion and experimental selection also
bind their complete relevant projected external facts. The owner refuses stale
authored/environment identity or the applicable exact-fact mismatch and returns
the exact request, compared revisions, `EpisodeAuthorityID`,
`PlotterDrawingDraftRefusalReason`, and remedy. SwiftUI renders presentations
derived from immutable `PlotterDrawingDraftSnapshot` values and submits projected
`PlotterUIRequest` values through `PlotterUIIntentSink.submitPlotterUIRequest`.
App composition revalidates the exact projected request and dispatches a bound
`PlotterDrawingDraftSubmission` to the existing `PlotterDrawingDraftRuntime`.
The deleted combined action enum, direct open/close/paper-confirm methods, local
rebuild helper, and App-local mutable draft have no authority.

The draft's `.showTarget`/`.hideTarget` and `isTargetVisible` identify only the
retained authoring overlay. They do not change execution revision and are not
panel lifecycle commands. The cancelled-waiter path removes queued draft
mutations promptly and resumes each continuation once, including when an older
paper save remains suspended at its lower persistence boundary.
`ActionSurface` exposes **Hide Drawing** beside a visible target;
`WorkbenchVideoSettings` exposes the matching show/hide request independently
of the Studio panel. Both submit the existing Draft capability. Hiding retires
the canvas's staged drag, leaves execution/paper/evidence authority unchanged,
and cannot reveal an archive overlay behind the target. Startup retains the
Draft owner's hidden default.

Video Settings keeps **Machine Boundary** and **Drawing Region** visibility as
presentation state in the **Reference frames** group, initially visible. The v2
overlay preferences retain prior cap/armature choices; simulator diagnostics are
separate and initially off. Reference-frame toggles do not request Vision work.
One resolved region layer shows the admitted
paper working extent outside editing, the staged working region during Exercise
1.4 editing, or the artwork frame while ordinary placement owns an exact frame.
It does not stack another paper, artwork or persistent inset-Border rectangle.
Calibration target/evidence rendering remains scoped to the corresponding exercise.
A hidden region refuses a new sheet assertion without deleting accepted coverage.
**Fit Machine Boundary** and **Show Full Video** use the existing viewport authority,
respect frame/edit locks, and do not mutate calibration or execution geometry.

**Position Drawing** remains discoverable with its current refusal reason and
prepares a retained exact displayed frame through application composition before
staging an ordinary artwork placement. Begin/end callbacks only pin and release
displayed pixels; they do not author a draft, plan, Learning or calibration change,
acquire a new camera frame, or establish another runtime authority. Session identity,
lifetime and bound-context checks prevent a delayed start from restoring a cancelled
or invalid edit. The canvas renders the authored field rectangle through the current
`DrawingPlacement` and tip registration. Metric targets retain controller-relative
placement with no camera correction. Body drag retains its grab offset; corner
drag changes uniform scale about the fixed center with rotation preserved. The
same pure `DrawingFrameGeometry` four-corner calculation constrains staged previews
and runtime placement, including Size/Rotation edits. Only the existing projected
Apply request authors placement and creates the ordinary plan; cancellation
retires presentation staging. Apply/Cancel returns the region layer to the admitted
paper extent while preserving the independently authored artwork placement.
Paper assertion is excluded while the edit owns the temporary artwork frame. The retained exact reference permits an edit
begun on an unsealed live frame without weakening stale-context rejection or
materializing every passive frame. Existing application projection and ingress
exclude Draw while this presentation session is pending or staged, including a
previously cached start request. A bounded pending-start flag closes the await
window before the Run owner publishes active state and prevents a simultaneous
frame-edit start. A missing start result is a refusal, never accepted success;
Stop retains priority. Learning, Boundary, paper and execution authority remain
with their existing owners.

`PlotterDrawingPlanningAdapter` is the sole upper-layer route into the retained
lower pure `DrawingPlanner`. The draft route produces deterministic catalog,
program, placement, and content-addressed `ExecutionPlanRevision` identity.
Its package-only `planRetainedDrawingBorder` route lets the explicitly retained
EA-10E Border workflow reuse the same pure planner without granting draft
authority or moving Border sequencing, motion, evidence, or outcome semantics.
Ordinary artwork uses strict planning after the Draft owner constrains its entire
artwork frame. Out-of-region paths refuse planning. Retained Border, metric
targets, Learning marks and coverage experiments keep their strict containment.

The runtime derives the drawable region from the selected working extent within
the accepted Drawing Boundary for a selected-frame calibration, retaining the
prior Boundary region for historical revisions. It projects the region through a
typed diagnostic affine value, including the area between the inset applicability
rectangle and working-extent edge, alongside the predicted current
tip point. This does not enlarge recorded tip-calibration applicability.
`TipApplicabilityEvidencePolicy` is the sole constructor of observer-bound
intended geometry: it uses `TipCameraRegistration.tipPixel(at:)` for every plan
point and returns an unforgeable all-or-nothing projection token. One outside
point keeps the region-valid plan executable but prevents Vision invocation
and records a completed, non-attributable run with zero verified strokes. Only
a separately accepted registration revision whose recorded rectangle contains
the same plan can make it camera/ink evidence eligible.

Predicted preview binds compatible source, camera configuration, pixel layout,
program content hash and plan revision. It remains visible as frame identity
advances; measured overlays and operator clicks retain exact-frame requirements.
`.fitInDrawableRegion` retains the explicitly authored rotation, chooses one
Size multiplier within the full accepted drawable region, and centers the result;
it has no implicit 90% margin. Fit never chooses a different orientation. The
same camera-corrected, rotated field extent supplies the artwork frame and scale
slider's bounds. Draft placement containment checks the frame's four machine-space
corners against the current working region before the planner's strict per-stroke
containment check. The artwork frame is not a `DrawableMachineRegion` and
moving it does not invalidate unchanged working-region paper coverage or mutate
Learning artifacts. A changed accepted registration rebuilds the
placement through the existing derivation key; invalid response geometry refuses
planning rather than reverting ordinary artwork to equal controller travel.
Registration/configuration mismatch is unavailable. Ordinary preview uses the
exact admitted plan; unavailable planning has no planned preview. All Draft
targets refuse outside-region geometry; outside-applicability projection is diagnostic-only.
None is camera/ink or physical evidence.

`PaperCoverageObservation` is a separate paper-instance assertion.
`PlotterDrawingDraftPaperPersistence` is the sole draft persistence seam, and
production `PaperCoverageComposition` injects one nominal
`UserDefaultsDrawingDraftPaperPersistence`. A LIVE save completes before the
accepted snapshot is published; failure returns a typed refusal without
installing the assertion. The operator supplies paper-coverage authority; the
displayed diagnostic working-region polygon supplies no tip-map or camera/ink evidence
authority. Its polygon is shown only on its exact frame. Currentness is a
separate `PaperCoverageValidationContext` decision: newer same-context frames
and a restarted capture with matching recorded physical optics/region remain
current. Paper, source, physical optics, region or contact-plane changes
invalidate the assertion. Legacy assertions retain their stricter configuration
check when optical context is unavailable. It never expands the accepted Drawing
Boundary. SIMULATED assertions remain nonphysical.

`DrawingCoverageExperiment` is an immutable versioned program producer. Its
48-line geometry and split are carried in existing program source provenance.
`PlotterDrawingDraftRuntime` owns prepare/next/leave, seals editor mutation,
reconstructs an experiment from the existing drawing archive, and projects
`DrawingCoverageAssessment`. Only archive/provenance changes recompute that
assessment; ambient video does not enter it. Each proposed trial is planned by
`PlotterDrawingPlanningAdapter` and run by the unchanged drawing-run owner.
Terminal review and its exact Prepare Next Drawing handoff remain required between trials.

The assessment validates attributable record frontiers, exact program/placement/
plan geometry, paper, tip evidence hash and applicability, observation source,
frame dimensions, unique frame identities, roles, and training-before-holdout
order. It derives signed central-span line means in machine coordinates.
`CrossTrackResidualCandidate` uses rank-checked least squares for separate X/Y
spatial and signed-direction terms, with a rectangle-wide 2 mm prediction bound.
`CrossTrackHoldoutComparison` applies the fixed overall and group RMS policy.
The UI presents candidate coefficients, standard errors, applicability, progress,
and comparison results. These values have no model-application, controller,
readiness, or new persistence authority. Automatic batch execution and corrected
physical holdout evaluation remain unfinished product work.

### Studio drawing and learning integration

`PortraitStudioModel` provides acquisition and immutable Drawing selection.
Studio exposes three ways to start artwork. The protocol and the population
catalog count different things.

| Boundary | Implementations in the current tree | What is shared |
| --- | --- | --- |
| Six Swift `Artist` conformances | [TextArtist](../Sources/PortraitStudioUI/StrokeAuthoring.swift), [StudioCodexArtist](../Sources/PortraitStudioUI/StudioCodexArtist.swift), [PortraitVectorArtist](../Sources/PortraitArtists/PortraitVectorArtist.swift), [population Selection](../Sources/PortraitArtists/PopulationNativeProducer.swift), [PopulationSwiftSketch](../Sources/PortraitArtists/PopulationSwiftSketch.swift) and [CatalogArtist](../Sources/Drawing/CatalogDrawingProducer.swift) | [ArtistHost](../Sources/Drawing/Artist.swift) accepts typed requests. Text and Codex parse Stroke v1. Native paths can supply typed geometry directly. SwiftSketch prepares marks. The procedural catalog runs outside the Studio chooser. |
| Three `DrawingProducing` adapters | [Flow](../Sources/PortraitArtists/PortraitFlowDrawingProducer.swift), population selection and the procedural catalog | These assemble a Drawing and its dependencies. Text and Codex assemble theirs in the authoring workflow. Flow redraw follows a supported recipe and exact input. |
| [PopulationArtist](../Sources/PortraitArtists/PopulationArtist.swift) | Seven native sources, five derived layers, one local prediction and one evolution-only variant. Four additional keys are archive-only. | Seven studies select compatible mark banks. Evolution works on membership before a selected candidate reaches the compiler. The registry only describes this family of artists. |
| Two Swift portrait fitting paths | [PortraitPreference](../Sources/PortraitArtists/PortraitPreference.swift) and [FlowArtistTraining](../Sources/PortraitArtists/FlowArtistTraining.swift) | Eligible photo-local judgments guide current evolution. Historical Flow learns recipe preference and stroke deletion from a separate portfolio. Neither consumes Codex verdicts as operator votes. |
| Three offline fitting implementations | [Curve preferences](../Tools/PortraitCurves/fit_preferences.py), [workshop](../Tools/PortraitCurves/workshop/artist.py) and [Fusion](../Tools/PortraitCurves/fusion/run.py) | These have separate objectives and artifacts. The [research comparison](../Tools/PortraitCurves/ARTISTS.md) also includes unintegrated Contour Coverage and hybrid renderers. Private corpus collection and export provide evidence, without fitting a model. |

The compiler checks the field, stroke identities, coordinates, order and budgets.
It does not choose the input crop, infer which producers support training or
redraw, or determine controller feasibility. Studio still handles those authoring
decisions by workflow. In particular, `PortraitAuthoringModel.refresh` consults
historical Flow metadata, frozen fits and selected geometry during ordinary
photo navigation. The absence of the old controls does not remove that read path.

### Historical Flow authoring backend

`FlowArtistRecipe` preserves twelve bounded legacy coordinates and adds optional
wave/polygon/loop/scale marks. `FlowArtistProposals` supplies named geometry families,
source-conditioned bounded sampling and limited model-guided slots while keeping
exactly the requested number of full renders. The selected parent remains an unchanged
anchor. Mark-enabled tonal paths share the renderer's image/support/occupancy bounds;
missing marks dispatch the frozen legacy kernel. Version-two feature/checkpoint
contracts are separate from archive validation of version-one checkpoints. Current
inference refuses incompatible old heads without losing their retained reports or
rerendering old programs. Flow Edge plus exact line selection remains the representation.

`FlowArtistFeatures` extracts fixed image, recipe, output-mask and stroke-context
features. `FlowArtistTraining` fits regularized score-difference preference and
logistic deletion objectives with fixed group holdouts. Same-basis mask rankings
also constrain deletion utility, without treating all visible strokes as independent
approvals. Reports separate observation counts, source groups, losses and actual
threshold correction metrics. Small or partial fits remain experimental. Compatible
immutable checkpoints are installed in the portfolio; activation receipts preserve
rollback and do not mutate old artwork.

`FlowAuthoringSupervision` projects the current effective labels and comparison identities
once for `FlowAuthoringTraining` and `FlowAuthoringTrainingProgress`. It resolves transitive
photo/group connectivity before exclusions, removes only irrelevant feature rows,
and delays completed-mask label expansion until capacity admission. Progress is
metadata-only; the UI caches frozen documents for usable/active fit IDs and compares
exact supervision signatures. Naming, viewing and unrelated source imports are not
training changes; withdrawal, exclusion and grouping changes are.

`FlowPhotoCollection` validates a bounded self-contained source manifest and original
image hashes before `FlowPortfolioStore.importPhotoCollection` commits one idempotent
source-only change. The retained source import points to the manifest object; no
external library path is required. Renames and navigation-only candidate selection
are explicit operations that cannot append preference judgments. Ranking presentation
can freeze the current panel or sample distinct historical versions; pair sampling
prefers currently unjudged exact source/program/mask combinations.

`FlowPortfolioStore` owns the typed incremental authoring graph over the concrete
`DrawingLibrary` actor. The common owner atomically publishes retained Drawing
closure and domain records; no portfolio manifest/head/delta store remains.
Sources, previews, Rank features, edit ancestry, training snapshots, reports and
activation receipts are durable. The bounded in-memory cache can rehydrate
private Flow candidates from checked archive assets. Earlier pruning completions
identify intended whole-line targets independently of persistence. Failed mutations remain visible and
reconcile before retry. The offline historical importer replays archived choices,
prunes and rankings into the authoring catalog. Studio sends an exact DrawingRef
and its authored assets to AdaptivePlotter through the destination protocol.

The workspace caches the canonical `SparseTipBatchMarkPlan` for execution and
planned video guides. `CameraOverlayKind.calibrationGuide` distinguishes those
planned overlays from artwork `intendedPath`, with its own planned style/grammar.
Preview selection and exact-frame prediction remain isolated from calibration
guides; hiding artwork cannot erase the guide layer. The Draft owner retains
`PlotterDrawingDraftSheetPlacementAssertion` separately from calibrated
`PaperCoverageObservation`: the former is session-local, qualified cap-map placement
before tip acceptance and does not contribute to drawing readiness. Paper, plane,
tool, optics, map revision and guide geometry determine applicability; submission
still binds the exact displayed frame. Same-plane replacement clears sheet
assertions while preserving compatible geometry.

The shared Drawing panel uses `DrawingStudioView` for the same canonical Draft/Run
requests regardless of drawing producer. Its plan preview selects the sealed
`PlotterDrawingRunSnapshot.retainedExecutionPlan` during active/terminal review,
otherwise the admitted Draft plan. That value is derived from existing owner/record
geometry, never a second mutable plan. The global status retains terminal outcomes
and exact reason until the existing RunID-bound new-run handoff. Material setup and paper coverage remain
before Draw. `DrawingExecutionHistoryView` lists retained runs by RunID and
opens the selected run’s evidence, including runs that lack a DrawingRef.
The Studio Library loads authored artwork on demand. **Prepare in AdaptivePlotter**
is the explicit selection handoff.

`PortraitSketchCollection` is a selection facade over `DrawingLibrary`. Its
`bindDrawingAttempt` verifies the retained full DrawingRef and exact program,
uses `PortraitEvidenceSource.proveStagedAttempt` to verify the already-published raw
intent, then records `adaptiveplotter.drawing-run-binding/1` through the common
library. The payload includes full DrawingRef, run/request identity, exact intent,
archive identity and staged generation. Raw proof is checked around publication;
no historical archive or media load is needed for this bounded association. The
existing pre-motion adapter refuses failed binding before motion. The raw
DrawingEvidence owner retains execution, possible-ink and no-redraw authority;
this authoring relation cannot authorize hardware retry.

Review deletion still uses record/run tombstones in `DrawingRunEvidenceArchive`;
its immutable records and original media remain retained. `DrawingReviewNote`
stores drawing/run/media annotations through that owner. Those tombstones do not restore/reset runtime or change paper facts. Missing
result pixels affect availability, not raw run admission.

`DrawingReviewGeometry` only projects retained evidence: exact record execution plan
first, explicit source-program reference second, unavailable reason otherwise.
`PortraitPlanePreview.planned` renders retained machine paths without current Draft
or calibration. Missing photographs never become geometry or substitute media.
Selecting a run in Execution History exposes its retained geometry, stage photographs and annotations.
The run owner captures and installs a completion photograph before optional matched-pose
observation travel; unbound photo references assert no controller pose or ink result.
Their optional `completionCaptureAfterNanoseconds` distinguishes fresh completion
photos from available frames that may predate completion, and legacy absence stays unknown.
`DrawingPlanCheckpointObserver` carries a read-only callback along the existing
machine/session port. `RunInterpreter` retains its sole plan operation through the
callback after settled Pen Up, rejects competing motion, and checks Stop before
the next stroke. The Run owner chooses up to three quarter-stroke checkpoints,
acquires fresh pixels, and saves `DrawingRunProgressFrame` media/frontier pairs
through the same evidence store. This introduces no intermediate photo motion.
`DrawingRunAttemptState.progressFrames` retains each successful save before a
terminal record exists; `DrawingRunAttemptEvidence.progressFrames` seals the same
sequence. Legacy absence decodes to an empty sequence. Archive validation checks
plan/request identity, committed stroke/checkpoint prefix, pose, stream, freshness,
chronology, and the three-frame bound; original bytes are verified on reopen.
Execution History displays progress or terminal frames by labeled stage.
Unfinished attempts retain their verified progress after restart.
No stage photo is promoted into matched-pose coverage, a Vision result, or an
accepted Learning model.

Existing media
publication recovery retains the same original bytes. Draft paper applicability
uses preview source/configuration plus optical metadata without requiring a
materialized content hash; exact evidence requests still require sealed pixels.

The common `DrawingLibrary` remains the sole active authored persistence owner.
`PortraitStudioModel` supplies acquisition and immutable selection/projection;
`PortraitSketchCollection` pages, retains, loads and deletes exact common references.
The retired portrait database, legacy index reader, portfolio head/delta code and
package adapters are isolated from the live applications. The offline importer reads
the historical files in place and writes current records into the selected catalog.
Source preparation and renderer caches hold bounded computational results.

The observation runtime selects one active camera role. Studio capture uses a
0.8-second burst including 0.25 seconds of settling, then keeps one frame chosen
by sharpness/exposure evidence. It performs no registration or fusion. Cancellation
settles acquisition and dismisses `PortraitScreenIllumination`, which changes no
hardware brightness. Only the camera-preview leaf observes live Studio frames.

`PortraitSourcePreparation` retains one normalized decoded image, source-coordinate
Vision face landmarks, full-frame person-mask outcome and luminance pyramid. Its
key binds bytes, source metric and preparation revision. `PortraitImageAnalyzer`
reuses this evidence across crop and style changes; crop sampling integrates pixel
footprints before contrast normalization/mask whitening. `PortraitRaster` retains
source/decoded/crop/sample geometry, actual mask and face evidence. Missing analysis
is explicit. Older raster versions preserve their encoded identity.
Pyramid levels retain the CGContext grayscale bytes directly. Crop integration
precomputes separable pixel-overlap weights, retaining scalar accumulation order;
Accelerate numeric sorting supplies the same contrast percentile values.

`PortraitRenderCache` bounds prepared sources to eight/48 MiB and crop-specific Flow
workspaces to eight/64 MiB of retained payload, separately from raster/final-result
caches. Final results strip preparation references. These are not process-RSS
bounds. `PortraitPreparedRenderFailure` can preserve successfully prepared source
only for a still-applicable request; cancellation cannot publish it. The
`portrait-browser` logger reports queue, source, crop, Flow, vector, candidate/thumbnail
preparation and publication durations. Navigation timing excludes native painting.

`PortraitVectorizer` dispatches Flow Edge, tonal contours and DoG Sketch. Flow uses
320-pixel analysis; other renderers use 160. Flow keeps structural curves separate
from tonal streamlines, with fixed-width separation and permitted structural
junctions. `PortraitRegionalTreatment` uses retained landmarks for feature supports,
estimated skin and observed jaw; it does not infer hair, clothing or depth. It can
protect, simplify and construct strokes under material/point budgets. Unavailable
or incompatible analysis leaves base paths unchanged with an explicit outcome.
Flow gradient and box-filter kernels use scoped contiguous buffers without changing
their arithmetic order. Its clearance cells index chains in one entry buffer;
collision predicates, material floors and cancellation remain unchanged.

Optional eye and historical head transforms retain source-coordinate evidence,
compact support, bounded subdivision and manifests. Eye exaggeration is measured
2D deformation, not pose or anatomy reconstruction; deformation can compress
existing stroke spacing. Legacy semantic-head recipes retain pose requirements and
refuse unavailable measured yaw/pitch. Candidate integrity binds recipe, raster,
manifest and program provenance. Source pixel metric stays distinct from sample
resolution; absent optional fields preserve old hashes. Historical hatch/combined
renderers remain available for exact recipes.

`PortraitPlaneProgramPreview` is the production preview; it consumes the existing
Draft artwork plan without invoking another planner. Matching program, region and
placement are required for planned presentation. Camera placements project exact
planned points through the saved affine with a conservative width envelope. Missing
admission is explicitly reference presentation; its normalized field is not a
physical-size claim. Material adaptation uses field height times placement minimum
singular scale, and feasibility checks actual transformed segments. Retained
`PortraitDisplayEvidence` binds the displayed plan and width source; old encodings
and physical evidence remain interpretable.

The Plotter destination receives a Prepare request and resolves its exact DrawingRef
in `ReceivedDrawingStore`. It can present a reference preview before a motion plan
is available. The Draft owner admits placement, material and paper setup. The Run
owner controls execution and evidence for the selected revision.

The Active Learning panel exposes archived ordinary/training records through
`.selectResidualRecord` and `.analyzeSelectedResiduals`. The existing draft owner
reads immutable `DrawingRunEvidenceStore` records, derives uniform per-stroke
arc samples with exact record/plan/registration/frame references, and fits
`DrawingTranslationResidualCandidate` from stroke normals only when they span
two dimensions. The existing evaluator iteratively rematches path normals around
the current XY estimate while signed residuals retain original measured points.
The existing candidate owner keeps the 2 mm range, a 32-iteration limit and
1e-6 mm convergence condition; an unconverged result supplies no candidate.
This estimates constant X/Y translation and prior/fitted RMS;
along-track, spatial and signed-direction components remain unestimated.
Reserved/evaluation holdouts are excluded and never relabeled. The analysis
does not alter an active plan, apply a model, claim independent validation, or
create another archive or dataset owner.

The explicit `physical-portrait` scenario is a test-only extension of the
existing `RunningAppPreviewPerformanceGate`, using the existing
`RunningAppNativeInputProbe` and public projected UI requests. It composes an
inkless bounded jog/Stop and two separately reviewed ordinary portrait plans;
no new controller, run, admission, or persistence owner is introduced. Scoped
continuation markers stage the harness under existing operator authorization.
The extension copies existing immutable snapshot frames and archive records
before new-plan handoff and leaves the app/artifacts intact on every result.
Review position comes from the existing controller-session `.requestPassiveProbe`
result and its completed status exchange, including original probe timestamps
and command identity. Export time and retained machine snapshots are labeled
separately; copying a snapshot is never a fresh MPos observation.
Native handler receipts, eventual controller settlement, software attribution,
and independent physical/attendance observations remain distinct. The default
preview and learned-portrait workloads perform no motion.

The `native-workbench` v2 scenario uses the same signed SwiftUI application
and production root view with simulated startup. It checks native View-menu
opening and header closing for every control in all four slots at 1000 and 1600
points, body/header clipping, native body scrolling, resizing, Learning On/Off,
and eight bitmaps. It also checks that closing all controls leaves the canvas
visible across the window. Native wheel receipts identify the actual overflowing
clip and event-correlated before/after bounds; setup reveal remains diagnostic.
The resize gesture chooses a feasible direction from actual minimum and screen
geometry. Its layout binding uses gate-only window state and disables divider
autosaving, preserving user window preferences. Offscreen native geometry and
persistence tests are separate from this event-driven application gate. Executed
results and environment blockers belong to Current Evidence. The gate introduces
no test application, alternate runtime or controller port. The retained held-Draw Stop suite exercises typed software ingress only;
actual-controller native Stop remains a distinct physical-scenario requirement.

Plotter Drawing views consume immutable placement, target-preview, parameter,
and run-state presentations. The obsolete catalog chooser projection is removed;
the runtime catalog remains an internal program producer. A video click carries its exact frame
reference and is inverted through the current registration into a machine
anchor; scale or rotation creates a new placement and replans. Program,
placement, paper assertion, and experiment edits refuse while the immutable
`PlotterDrawingRunSnapshot` reports an active owner or a terminal still requires
its exact new-run handoff. Target visibility and retrospective record
selection/analysis remain available without changing execution identity or
immutable archived records. Once an exact RunID handoff clears that terminal,
`.beginNewPlan` changes only immutable draft identity. No draft action invokes
machine motion, Stop, camera, Vision, or run-archive writes. Retrospective
analysis consumes existing immutable evidence through the retained evaluator;
paper assertion retains its nominal persistence seam. No view or workspace loop
emits individual controller segments.

`PlotterDrawingRunRuntime` is the single source-indexed EA-08B run owner. A
`PlotterDrawingRunSubmission` binds one request ID, the immutable run revision,
environment, exact `PlotterDrawingRunPlanIdentity`, and one typed intent: start,
exact-capability Stop, exact-RunID review pin/unpin, new-run handoff, or exact
publication recovery. Stale projections and changed plan/fact identity return
typed owner/reason/remedy refusal. SwiftUI renders presentations derived from
immutable `PlotterDrawingRunSnapshot` values and submits projected
`PlotterUIRequest` values through `PlotterUIIntentSink.submitPlotterUIRequest`.
App composition revalidates the exact projected request and dispatches a bound
`PlotterDrawingRunSubmission` to the existing `PlotterDrawingRunRuntime`.
App composition awaits runtime submission directly and owns no stored submission
or shutdown-join Task.
`PlotterDrawingRunRuntime.beginShutdown` closes admission, requests the exact
`.shutdown` Stop when a run is active, and awaits that run's terminal
publication before returning. The runtime therefore owns both admitted-run
lifetime and shutdown quiescence without duplicating controller, interpreter,
camera, Vision, or evidence authority.

The runtime refreshes complete facts and revalidates the exact EA-08A plan,
paper, Learning, environment, and lower readiness around every effect boundary.
`PlotterDrawingRunSnapshot.readiness` supplies the same owner predicates and
human-readable remedy used by the UI and refusal path. A refusal after fresh
lower facts change publishes the refreshed readiness and run revision, so the
UI does not retain an obsolete Ready state. Accepted Pen calibration
completion does not depend on current Pen pose. Unknown or Down pose can enter
the existing idempotent normalization; actual settled Up is still required
before observation-position travel. Loading accepted Learning does not replay
Pen Interaction to manufacture a current pose.
Its admitted LIVE chain normalizes Pen Up, performs supervised observation-pose
travel when needed, captures the exact local baseline, delegates the immutable
plan to `RunInterpreter`, verifies exact final MPos, captures a strictly newer
same-source post frame, and requests Vision only when the intended projection is
inside tip applicability. Outside applicability is executable but published as
`.nonAttributable` with no Vision-derived ink claim. Baseline positioning,
plan travel, and Pen-Down plan segments request the shared 500 mm/min app-owned
XY feed; controller-reported feed ceilings remain authoritative.

`PlotterDrawingRunFactSource`, `PlotterDrawingRunInterpreterPort`,
`PlotterDrawingRunCameraPort`, `PlotterDrawingRunVisionPort`, and
`PlotterDrawingRunEvidencePort` are nominal bridges to retained owners. The
checksummed `DrawingRunEvidenceStore` uses one compact manifest selecting immutable
attempt/terminal components. Calibration payloads also live in referenced components. Warm intent, baseline and possible-ink commits validate
and encode the changed attempt, preserving already validated historical components.
Unchanged historical media/records reuse verification only under complete file stat
identity; changed files trigger a strict read. Cold recovery verifies all selected
component hashes, archive invariants, original media and derived-pixel provenance.
Each component and then the manifest is synchronized before returning success; an
unacknowledged commit retains possible-ink ambiguity. Orphan components are never
replayed, and startup upgrade preserves exact RunIDs, revisions and no-redraw truth.
The checksummed `DrawingRunEvidenceStore` must append the exact immutable record
before successful terminal publication. A failed append leaves
`publicationIncomplete` plus one exact recovery capability; it cannot look
successful. Possible-ink/no-redraw truth is independent of persistence and
blocks the exact plan until a new immutable plan is handed off. Refusal,
cancellation, ambiguity, Vision rejection, or storage failure never authorizes
redraw or resend. Review pinning is RunID-bound, and archive load/append cannot
restore runtime ownership or replay a plan.

SIMULATED start is a typed nonphysical refusal and invokes no LIVE interpreter,
camera, Vision, or evidence port. `OverlayResultChannels` retains Drawing
workflow results independently of scene overlays and Stage 2.
`DrawingReadinessAssessment` remains a Model presentation capability statement;
construction bypasses none of the complete typed requirements.

## Simulator boundary

`SimulatedLearningRuntime` owns a nonphysical controller session, Motion flag,
MPos, pen pose, Boundary motion, large nonzero cap-to-tip truth, paper instance,
16-segment circular marks, line ink, and causal frames. Its frame clock can advance
past an asserted settlement boundary so simulated exact-frame chronology stays
causal. It owns plant and rendered-scene truth, not public effect admission.

`PlotterCausalSimulatorEffectAdapter` owns causal-simulator command attribution,
admission, exact raw operation identity, natural execution, first-winning
Stop/cancel/shutdown disposition, original-owner waiting, and one atomic
terminal outcome/truth publication. Typed episode work receives
`PlotterEffectResult` settlement; explicitly attributed retained work receives
nil `effectResult` and no fabricated semantic revision.
`PlotterCausalSimulatorTruthSnapshot` keeps controller-command attribution
distinct from plant MPos/Pen, paper/ink, camera publication, Vision, and
evidence truth. The adapter declares
`PlotterCausalSimulatorVisionTruth.notComputedBySimulator`, names
`VisionWorker` as the measurement authority, reports `.simulatedCausal`, sets
`physicalEvidenceClaimed` false, and emits `.notPhysicalEvidence` on every
admission refusal and outcome.

The simulator uses the same public workspace actions and artifact graph but
never calls production machine actions. The removed
`SimulatedWorkspaceHarness`, `makeSimulatedHarness`, and `performPublicAction`
cannot bypass the workspace composition; App tests retain only a read-only
causal snapshot plus explicit fault-injection probe. Every simulator surface is labeled
`SIMULATED — NOT PHYSICAL EVIDENCE`. An annotation is presentation-only and
cannot alter canonical pixels or hashes.

The focused causal-environment suite contains fifteen tests, including a
package-gated no-sleep/no-poll successor-versus-terminal-publication regression
that holds the predecessor while proving both retained Pen refusal with no
lower mutation and retained drawing refusal, then releases it and proves
drawing successor isolation plus unchanged cached predecessor truth.
The focused workspace authority suite's 24/24 correction evidence includes the
regression proving manual runtime and retained workflows occupy one shared
production adapter authority.

The deleted generic `LearningSessionState` and `ActiveStoppableOperation` types
own no current state. `PlotterApplicationState.environmentStates` currently
indexes residual LIVE/SIMULATED Learning facts such as the artifact graph,
attempt chronology, paper identity, and error presentation, while the named
feature runtimes separately own operation state, task/effect execution, Stop,
possible-ink/no-redraw, persistence, and terminal truth. The active frame source
selects one environment value without restoring device ownership. Pen
Interaction state belongs to its environment-indexed runtime snapshot.

The remaining split is deliberate feature ownership, not duplicate Learning
identity. One `PlotterLearningEpisodeRecord` mints a stable model-owned
`PlotterLearningEpisodeID` for its lifetime. Each reservation receives the next
bounded `PlotterLearningTransitionID` and stores its exact typed
`PlotterLearningRecordRequest` action/reset union, environment, and pre-state
revision; publication appends the typed accepted/refused result and remedy plus
one bounded immutable post-transition projection after owner settlement. Every
entry shares the record's episode ID. This record
provides FIX-10 a canonical Learning identity boundary without merging or
replacing the distinct feature journals, state machines, effect tasks, Stop,
persistence, possible-ink/no-redraw, evidence, or terminal owners.

Workflow failures retain typed kind and recovery separately from actionable
presentation text. Boundary disposition, attempt disposition, sparse-mark
blacklisting, current-camera phases, and telemetry failure codes consume those
typed identities through exhaustive switches; rendered text is never parsed to
recover workflow meaning.

The durable Learning Path checkpoint port is a capability of the LIVE session
only. SIMULATED receives no active durable checkpoint capability, so its public
actions cannot load, save, clear, replace, or otherwise mutate physical durable
authority. Entering SIMULATED replaces only its previous nonphysical session;
the LIVE session remains stored independently and is selected unchanged on
return.

## Validation structure

Swift Testing suites cover evidence constructors, affine-first construction and
constant construction fallback, checkpoint quarantine and revalidation, graph
dependency shapes, shared-frame unordered clicks, physical-location blacklist
persistence, ActionSurface projection, four-mark batch acceptance, checkpoint
restart/paper recovery, and Stage 2 causal ink, plus drawing catalog/planning,
plan execution, planned-ink observation, paper evidence, and append-only run
evidence. `make quick-test` excludes the explicitly retained journeys;
`make journey-test` runs the current sparse/Stage 2 routes sequentially; and
`make strict-check` applies complete concurrency checking and warnings as
errors in addition to bundle, launcher, full-test, contract, and diff gates.

No automated architecture result is physical validation.

### Bounded tracking acquisition diagnostics

`TrackingAcquisitionEvidenceRecorder` is an App diagnostic file owner invoked at
stable workflow acquisition boundaries. It copies immutable analyzed pixels,
reference bank or sampled marker, numeric detector output and available request provenance without
adding a task/event journal or admission authority. Its twelve-folder/128 MiB
retention evicts only owned acquisition folders. Manifest publication follows
raw-sidecar persistence. At most two pending immutable copies are queued after
the camera lease releases, so storage cannot hold preview or Cancel settlement;
overflow and storage failure remain visible diagnostics. A caller context may
include cached reported controller position/pen state and its local snapshot
time, explicitly separate from image capture time and visually measured pose.
An optional monotonic `analysisElapsedNanoseconds` measures the exact analysis
await, including scheduling; missing timing stays absent. It is not total capture
latency or physical settling time. Ambient analysis does not continuously archive images.
`WorkbenchDiagnosticCapture` resolves the same frozen-or-ambient frame as the
camera canvas and adds a values-only selection snapshot from the existing owner.
These copies are independent of the incident-package assembly UI and cannot be
used as a fresh observation or replayed controller command.
