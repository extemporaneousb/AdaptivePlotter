# AdaptivePlotter Document Routing

Read `AGENTS.md` and this catalog first, then load only the authority relevant
to the task.

## Documentation inventory and authority

| Document | Status and exact responsibility |
| --- | --- |
| [README](../README.md) | Operator and contributor orientation: current product journey, mechanical/evidence summary, build/test/launch commands, and links to authority. It does not own detailed product or architecture semantics. |
| [Document Routing](INDEX.md) | This exhaustive inventory and routing table. It assigns each document one noncompeting responsibility and owns the single-plan documentation rule. |
| [Product Contract](PRODUCT_CONTRACT.md) | Current durable product authority: safety, evidence classes, accepted artifacts, operator semantics, simulation limits, and episode-migration/observability non-negotiables. |
| [Drawing Exchange](DRAWING_EXCHANGE.md) | Accepted DX-0001 decision and normative v1 wire, Swift ownership, retention, device handoff and performance specification. Delivery status belongs to the Drawing Exchange backlog in the Roadmap. |
| [Learning Path Operating Protocol](DISCOVERY_AND_OBSERVED_TRIAL_PROTOCOL.md) | Exact current operator/runtime sequence, dependencies, Stop, ambiguity, recovery, reset, and causal-simulator behavior. It is current behavior, not the target migration plan. |
| [Learning Path Button Transitions](LEARNING_PATH_BUTTON_TRANSITIONS.md) | Exhaustive current Learning Path controls and state destinations. Its Mermaid diagram is the current UI interaction contract, not a target architecture proposal. |
| [Swift Architecture](SWIFT_ADAPTIVE_PLOTTER_ARCHITECTURE.md) | Current as-built package topology, owners, data flow, and validation shape. It must not claim that planned episode packages already exist. |
| [Episode Architecture Vocabulary](EPISODE_ARCHITECTURE_VOCABULARY.md) | Sole authority for target type names, definitions, relationships, forbidden synonyms, and the current-name/target-name boundary. It does not own migration order. |
| [Episode Architecture Execution Plan](EPISODE_ARCHITECTURE_EXECUTION_PLAN.md) | Sole target architecture, migration order, non-negotiable observability, structural/deletion gates, and landed-work ledger. |
| [Current Evidence](CURRENT_EVIDENCE.md) | Canonical ledger of what was actually implemented and verified. Current package-gate evidence appears first; clearly dated historical sections preserve evidence history without claiming strict date order or current design authority. Software, simulator, controller, and attended physical claims remain separate. |
| [Attended Hardware Runbook](ATTENDED_HARDWARE_RUNBOOK.md) | Human-attended physical validation procedure and evidence-record requirements. |
| [Portrait Studio](PORTRAIT_STUDIO.md) | Portrait Studio operator guide, artist registry, fixed gallery and human comparisons, historical recovery and Drawing Exchange handoff to AdaptivePlotter. It owns no future implementation sequence or physical authority. |
| [Roadmap](ROADMAP.md) | Unfinished product and experimental work only. It points to the execution plan for architecture migration and cannot redefine its sequence. |
| [`AGENTS.md`](../AGENTS.md) | Repository/Blackdog lifecycle contract. It governs how work begins, lands, and is validated; it does not own product design. |
| [AdaptivePlotter skill](../.codex/skills/adaptiveplotter/SKILL.md) | Generated Blackdog lifecycle and selectively loaded engineering guidance; repository episode refinements are routed from `AGENTS.md`. |
| [AdaptivePlotter episode workflow](../.codex/guidance/adaptiveplotter-workflow.md) | Repository-owned episode refinement, preserved across Blackdog refreshes. It exposes separate audit, named-package prompt compilation, named-package execution, and delegation to the guarded wave selector without duplicating architecture or lifecycle contracts. |
| [Episode-migration execution protocol](../.codex/guidance/episode-migration.md) | Focused mechanics for read-only reconciliation, package validation, prompt compilation, replacement, validation, and landing. It accepts a package named by the caller or selected by the wave skill and owns no architecture or package status. |
| [Run Multi-Agent Wave skill](../.codex/skills/run-multi-agent-wave/SKILL.md) | Thin capsule-consuming selector/coordinator entry point. It resolves an existing Blackdog claim or selects the first eligible ordinary package, then delegates named-package execution to AdaptivePlotter with one coordinator, at most three workers or critics, and a two-cycle bounded acceptance critic. |
| [Wave-coordination protocol](../.codex/skills/run-multi-agent-wave/references/wave-coordination.md) | Exact hash-bound capsule, active-claim, eligibility, prompt-overlay, exclusive-lease, documentation-integration, worker-status, bounded same-critic recheck, stale-recovery, landing, and merge-preservation mechanics for one WorkPackage in one task worktree. It owns no package content or status. |

## Selection rules

- Read Product Contract for authority, safety, persistence, evidence, model
  semantics, or observability requirements.
- For drawing, photo, input, job or attempt adoption, read Drawing Exchange and its Roadmap backlog. Use the versioned schema and fixture linked by the spec. Current operator instructions describe the Drawing-first cutover; personal archive conversion is documented in Portrait Studio.
- Read the Learning Path Operating Protocol and Button Transitions for current
  actions, progression, recovery, or UI actionability.
- Read Swift Architecture for current owners and dependencies.
- Read Episode Architecture Execution Plan for any episode/runtime migration,
  centralized semantic ingress, replay, simulation, UI state-machine, or
  model/UI authority consolidation, Learning episode identity, or diagnostic export or future incident archive work.
- Read Episode Architecture Vocabulary whenever target names, type boundaries,
  observation/evidence semantics, or forbidden synonyms matter.
- Read Portrait Studio for standalone authoring, file exchange, Drawing Library storage, and bundle commands.
- Read Current Evidence before any status or validation claim.
- Read the Attended Hardware Runbook before explicitly authorized physical work.
- A focused task normally needs the directly owning document, not every file.
- A guarded wave consumes the verified package-specific capsule pointers; it
  does not load this complete catalog and every routed authority at startup.

## Single-plan rule

Do not check in temporary review reports, research comparisons, coordinator
prompts, rejected proposals, or competing architecture/execution plans.
Integrate an accepted change into the owning canonical document and delete the
source note. Git and Blackdog retain history.

The current Learning Path Mermaid and historical Current Evidence entries are
retained because their roles are explicit and noncompeting. Any new diagram
must live in its owning current or target document and must not offer another
architecture.
