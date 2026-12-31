# Tanit Release and Feature WBS Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Track native deliverables from the `0.1.0-dev` baseline through four product stages, linking each feature to a proposed version, prerequisites and observable acceptance evidence.

**Architecture:** Route A (in-process unified Agent Runtime): primitive modules live in `src/core/`, host-agnostic orchestration lives in `src/runtime/` (`src/runtime.zig`), and both `tanit` CLI (`src/cli/`) and `tanit-desktop` (`src/ui/`) are thin hosts sharing that engine. An optional JSON-RPC adapter can wrap `src/runtime/` later if external clients need it. A stage contains candidate releases; each release contains independently reviewable work packages with acceptance leaves. This is the release-level plan, not permission to implement or a frozen API design.

**Tech Stack:** Zig `0.17.1`, NanoUI `0.16.3`, native macOS and Windows.

**Spec:** [Native architecture](../../architecture.md), [product design](../../design.md), [settings ownership and first-release prototype](../../design/settings.md), [M1–M6 baseline and evidence](../../progress.md), [verification procedures](../../development.md). The twelve destinations are long-term owners, not twelve first-release pages.

## Global Constraints

- English engineering records; Simplified Chinese UI, prompts and errors. Preserve Moonstone Minimal and native accessibility.
- No model, network or tool work on the UI event loop. Keep secrets out of ordinary settings, logs and exports.
- Never redirect history to a new endpoint, infer permission from tool availability, or allow project configuration to widen global policy.
- HTML demonstrations, fixture runs, cross-builds and native acceptance are distinct. No version edits, tags, publication or destructive migrations without approval.

## Review Focus

- Old profiles with the same model name but different URLs must not merge credentials or histories (1.3.a).
- An IME candidate confirmation must not submit a message (1.2.b).
- A proxy error must not silently fall back to direct traffic (1.4.b).
- Opening a project containing skills and MCP definitions must not start code (2.6.a, 2.7.a).
- Restoring a backup must not restore execution grants or replay actions (2.8.b).

---

## Release register

Current package: `0.1.0-dev` in [build.zig.zon](../../../build.zig.zon). All targets below are **proposals**, not tags, dates or delivery commitments. M1–M6 retain their existing engineering meanings; M6 applies to every candidate. P0/P1/P2 describe priority, not phases.

| Stage | Target | Scope IDs | User outcome / exit demonstration | Baseline link | Decision |
| --- | --- | --- | --- | --- | --- |
| 0 · M0 baseline | — | — | Extract `src/runtime/` (Route A), centralize `core/paths.zig`, add dual-OS CI and clean small UI/test drift | M0 | [Integrated; both CI jobs passed](../../progress.md#verification-by-platform) |
| 1 · Reliable desktop | 0.1.0 | 1.1–1.4 | Configure a provider over the selected network, chat, stop, restart and resume safely (CLI experimental preview) | M1a–c, M4 | In acceptance · not released |
| 1 · Reliable desktop | 0.2.0 | 1.5–1.8 | Desktop adopts `src/runtime/`; open a real project, approve a bounded edit, inspect the diff and recover the record | M2–M4 | Proposed |
| 2 · Agent workflows | 0.3.0 | 2.1–2.5, 3.2.a* | Reuse an agent, instructions, model policy and scoped grants with user-directory credential files | M2, M5 | Proposed |
| 2 · Agent workflows | 0.4.0 | 2.6–2.8 | Install a skill, connect a service, revoke access and restore a clean backup (CLI + Desktop parity) | M2–M4 extensions | Proposed |
| 3 · Professional use | 0.5.0 | 3.1–3.4 | Run a bounded delegated task with authenticated services and attributable usage | M2, M4 | Proposed |
| 3 · Professional use | 0.6.0 | 3.5–3.8 | Review isolated changes and upgrade a staged installation without losing work | M3, M5, M6 | Proposed |
| 4 · Ecosystem | 0.7.0 | 4.1–4.4 | Evaluate controlled extensions and unattended triggers with a reliable off switch | New scope | Discovery only |
| 4 · Ecosystem | 0.8.0 | 4.5–4.8 | Evaluate opt-in knowledge and remote workflows with explicit data boundaries | New scope | Discovery only |

**Sequencing:** Stage exit requires both release demonstrations and the common release gate. Engineering can proceed in parallel when listed dependencies are met. M0 extracts the CLI orchestration into `src/runtime/` so Desktop integrates mature capabilities directly instead of duplicating state machines. `*` Note: `3.2.a` (user-directory credential files) is surfaced early for `0.3.0` desktop UX while preserving its original stable ID. Discovery does not authorize implementation. For stage 4, the first leaf is a go/no-go decision; a no-go removes the second leaf from scope with rationale, never marks it passed. No automatic promotion to 1.0.

### How to track a change

1. Use stable IDs: `2` = stage, `2.7` = package, `2.7.b` = check. The package's release heading is its target. If moved, move the entire block, update the register/index and record the old target; never renumber linked IDs.
2. `Baseline` means some native behavior exists but the package is not accepted. `Planned` means new scope. `Discovery` means a product decision is required. When scheduled, update the package heading to `Active`, `Blocked`, `Verified` or `Deferred` and add a tracking row below. Do not infer progress from checkbox counts.
3. Before coding, attach a small execution plan per package with exact files, interfaces, tests and migration/backout steps. Reproduce the gap, implement, rerun the scenario and link the result in [progress](../../progress.md). Check a leaf only after its observable result is evidenced. A missing host or service is **unverified**, not passed.
4. The register records proposed scope; the log records actual builds. For a partial delivery, split the unshipped leaf into a linked follow-up before approval. A release decision requires human sign-off.

| ID | Target → actual | Owner | State / reason | Next action | Issue / evidence |
| --- | --- | --- | --- | --- | --- |
| 1.1–1.4 | 0.1.0 → 0.1.0-dev | Tanit | Native implementation under acceptance | Complete G3, G5 and G6; qualify system proxy routing | [Checkpoint](../../progress.md#010-acceptance-checkpoint--2026-12-28) |
| 1.3.b | 0.1.0 → 0.1.0-dev | Tanit | Live CLI discovery, text and tool smoke passed on three protocols | Verify desktop save, activation, history isolation and credential retention | [Live evidence](../../progress.md#live-integration-and-approval-recovery) |
| 1.5–1.8 | 0.2.0 → 0.1.0-dev | Tanit | CLI partial changes, external drift and fresh verification passed locally; checkpoints are not file transactions | Compare desktop recovery and review with the CLI sequence | [CLI evidence](../../progress.md#cli-reliability-acceptance) |
| 2.2, 2.3, 2.5 | 0.3.0 → 0.1.0-dev | Tanit | Roles, context policy and scoped decisions exist. The register moved 2.5 from 0.4.0 to 0.3.0. | Verify policy sources, revocation and cross-project isolation | [Host matrix](../../progress.md#capability-and-host-matrix) |
| 2.6, 2.7 | 0.4.0 → 0.1.0-dev | Tanit | Skill selection and local MCP peers exercised | Check library lifecycle, remote service and host parity | [Host matrix](../../progress.md#capability-and-host-matrix) |
| 3.2, 3.4, 3.7 | 0.5.0–0.6.0 → 0.1.0-dev | Tanit | file-based credentials, usage records and timeout diagnostics exist | Verify file permissions and isolation, real authentication, routing and usage reconciliation | [Live gaps](../../progress.md#release-gates-and-open-risks) |
| 3.5 | 0.6.0 → 0.1.0-dev | Tanit | Local diff review and change tracking only | Demonstrate isolated worktrees and action-to-diff navigation | [Host matrix](../../progress.md#capability-and-host-matrix) |

### Feature-to-version index

| Proposed owner | First candidate | Later packages | Ownership boundary |
| --- | --- | --- | --- |
| 常规 | 0.1.0 · 1.2 | 2.4 | Appearance, conversation, shortcuts and notifications; no connection forms |
| 工作区 | 0.2.0 · 1.5 | 2.1, 3.5, 4.8 | Project defaults, editor, Git and environments; not file access policy |
| 供应商与模型 | 0.1.0 · 1.3 | 2.3, 3.4 | Same-page connection and model defaults; composer overrides are temporary |
| 智能体 | 0.3.0 · 2.2 | 2.3, 3.1 | Roles, model and capability references; not grants |
| 指令与模板 | 0.2.0 · 1.6 | 2.2, 4.5, 4.6 | Persistent guidance vs explicit insertion; memory and retrieval need separate review |
| 内置工具 | 0.2.0 · 1.6 | 3.6, 4.3 | Native tool parameters; not provider-hosted search or MCP |
| 技能 | 0.4.0 · 2.6 | 3.3, 4.2 | Installable content, scope, updates and provenance |
| MCP 服务 | 0.4.0 · 2.7 | 3.2 | Service lifecycle, authentication, tools and logs |
| 网络与代理 | 0.1.0 · 1.4 | 3.7 | Shared network policy; local subprocess environments are separate |
| 权限与安全 | 0.2.0 · 1.7 | 2.5, 3.2, 4.1, 4.4 | Trust, enforcement, revocation and credential storage |
| 数据管理 | 0.2.0 · 1.8 | 2.8, 4.7 | Local retention, recovery, transfer and optional sync |
| 关于与更新 | 0.2.0 · 1.8 | 3.8 | Version, licenses, diagnostics and upgrade |

First candidate means the proposed dedicated workflow, not first existence of underlying code. Future capabilities listed under an owner are review responsibilities, not a decision to add more rows to that page.

### Engineering handoff map

| Existing starting points | Change boundary | Existing regression entry points |
| --- | --- | --- |
| `src/ui/settings.zig`, `src/ui/theme.zig`, `src/ui/workbench.zig`, `src/ui/composer.zig` | Navigation, preferences, drafts, input and session selection | `src/main.zig` desktop checks, `tests/package.py` |
| `src/config.zig`, `src/ui/providers.zig`, `src/core/discovery.zig`, `src/core/provider.zig` | Provider identity, migration, discovery and network consumers | `zig build test-core`, desktop acceptance in `docs/development.md` |
| `src/core/chat.zig`, `src/core/context.zig`, `src/core/command.zig` | Turn policy, budgets and execution; keep UI out of core | `tests/cli_tools.py`, `tests/cli_turns.py` |
| `src/runtime/`, `src/cli/`, `src/ui/runtime_panel.zig` | Shared policies, recovery and workflow controls | `tests/cli_runtime.py`, `tests/cli_workflows.py`, `tests/cli_policy.py`, `tests/mcp_http.py`, `zig build test` |
| `src/ui/project.zig`, `src/ui/files.zig`, `src/ui/editor.zig` | Project scope, file review and local edits | Desktop file and editor acceptance in `docs/development.md` |
| `build.zig`, `assets/packaging/` | Staged package and migration checks | `tests/package.py` |

## Stage 1 — Reliable desktop

### 0.1.0 — Conversation and connection baseline

#### 1.1 · Navigation contract · Active · Needs: none
- [x] 1.1.a Review the twelve destinations, reconcile the seven-page inventory and record one approved owner per feature before changing native navigation.
- [ ] 1.1.b Verify search, narrow navigation, back, Esc and outside clicks; cancel leaving a dirty form without losing input or activating underlying controls.

#### 1.2 · Everyday chat · Active · Needs: 1.1
- [x] 1.2.a Persist theme, reading size, follow and send preferences; repeated New Chat preserves the only unsent draft across restart.
- [ ] 1.2.b Confirm Chinese IME candidates without submission, send multiline text once, stop a silent stream and send again on both platforms.

#### 1.3 · Provider and model migration · Active · Needs: 1.1
- [x] 1.3.a Migrate endpoint/model pairs to provider-owned models reversibly; test identical model IDs on distinct URLs, anonymous access, stale discovery and a failed migration with the original still readable.
- [ ] 1.3.b Discover or add a model, probe without history, save without activation, explicitly activate and stream with an authorized provider; old history stays bound and no key persists in plain settings.

#### 1.4 · Network and proxy · Active · Needs: 1.1
- [ ] 1.4.a Test direct, system and manual routes with bypass and optional authentication; testing an unsaved route does not apply it or log credentials.
- [ ] 1.4.b Verify discovery, probe and live chat follow the applied route; a failed proxy reports the failure without direct fallback, replay or UI blocking.

### 0.2.0 — Controlled project loop

#### 1.5 · Project and review · Baseline · Needs: 1.2
- [ ] 1.5.a Pick and reopen a project, search and preview files, and reject unsupported binaries without changing the draft.
- [ ] 1.5.b Edit a disposable file, reject a conflicting save without losing text, cancel quit and inspect staged vs unstaged Git changes.

#### 1.6 · Guidance and built-in tools · Baseline · Needs: 1.3, 1.5
- [ ] 1.6.a Preview AGENTS.md and explicitly insert an editable copy; browsing a file alone sends nothing and grants nothing.
- [ ] 1.6.b Expose read, search, edit and command availability with bounded output and cancellation; a disabled tool cannot run even if requested by a model.
- [ ] 1.6.c Compare the current model-facing tool catalog with a shorter one generated from enabled tools. Replay missing, conflicting and unknown fields; name the expected arguments without executing malformed requests or weakening approval.
- [ ] 1.6.d Compare bounded head/tail command output with the baseline using early and late errors, carriage-return progress, a long UTF-8 line and separate stderr. Preserve exit status and mark omissions. Distinguish timeout, Stop and quit; verify child cleanup on both platforms.
- [ ] 1.6.e Compare a bounded changed-line receipt with the current edit result. Verify the exact approved change, reject stale or ambiguous edits without writes and exclude unrelated file content. Measure repeat reads before considering multi-edit.

**Research reference — Oppi, not a runtime dependency.** [README](https://github.com/huggingface/oppi/blob/7d7bc5109da6b84e429b53865659b7a4a81addbd/README.md) · [extension](https://github.com/huggingface/oppi/blob/7d7bc5109da6b84e429b53865659b7a4a81addbd/extension/oppi.ts) · [scripted scenarios](https://github.com/huggingface/oppi/blob/7d7bc5109da6b84e429b53865659b7a4a81addbd/tests/scenarios.py). Oppi replaces Pi's prompt and four tools; Pi still owns model interaction, sessions, reasoning replay and compaction. Keep Pi as the loop reference. Do not import unattended instructions, guess background intent from signal masks, retain full logs by default or transfer benchmark claims to Tanit.

**Experiment protocol (M2/M4 → 2.3, 3.4):** Start with `tests/cli_tools.py` and `tests/cli_turns.py`; compare the next request and actual file/process state, not the rendered card alone. Run one change at a time against the same task, project snapshot, authorized model, tool cap and byte budget. Record completion, repeat calls, encoded bytes, reported tokens if available, elapsed time and safety failures in the verification log. Scripted results establish formatting only; repeat live runs before claiming efficiency gains. Reject any approval, privacy or cleanup regression. These are research decisions, not committed feature changes.

#### 1.7 · Execution boundary · Baseline · Needs: 1.6
- [ ] 1.7.a Review destination, input and proposed action; exercise denial, path escape and cancellation with no unauthorized change or orphan process.
- [ ] 1.7.b Complete a real model read/edit/check turn with individual approvals, correlated results and a human-reviewed diff; restart never replays a call.

#### 1.8 · Local data and support baseline · Baseline · Needs: 1.2, 1.3
- [ ] 1.8.a Show storage path and health; recover independent histories, partial outcomes and destination records; preserve damaged data and report write failures.
- [ ] 1.8.b Compare running build identity and third-party notices with the staged package; copy diagnostics without prompt, file contents or credentials.

## Stage 2 — Agent workflows

### 0.3.0 — Reusable configuration

#### 2.1 · Project overrides · Planned · Needs: 1.5, 1.7
- [ ] 2.1.a Show effective value and source for project search, editor and Git preferences; reset to inheritance and verify an unrelated project is unchanged.
- [ ] 2.1.b Switch between trusted and unfamiliar projects; exclusions affect discovery, not access grants, and project files cannot replace global networking or relax policy.

#### 2.2 · Agents, instructions and templates · Baseline · Needs: 2.1, 1.6
- [ ] 2.2.a Create, duplicate and deactivate a role with model and tool references; report missing references instead of silently switching providers.
- [ ] 2.2.b Show applicable project and user instructions in order; insert a parameterized template only on request and verify the next project receives neither stale rules nor variables.

#### 2.3 · Model and context policy · Baseline · Needs: 1.3, 1.8
- [ ] 2.3.a Test capability defaults against provider, URL, protocol, account and model; switching model clears temporary overrides. Unknown capabilities remain off.
- [ ] 2.3.b Reject output at or above context capacity, distinguish byte limits from tokens and compact a long turn without splitting tool/result pairs or deleting local history.

#### 2.4 · Desktop productivity · Planned · Needs: 1.2, 1.8
- [ ] 2.4.a Find, rebind and reset shortcuts under General; detect collisions and retest text entry and IME on both platforms.
- [ ] 2.4.b Test completion, approval and error notifications in foreground/background and with OS permission denied; hidden content stays hidden.

#### 2.5 · Scoped grants · Baseline · Needs: 2.1, 2.2

- [ ] 2.5.a Show effective file, command, network and external tool decisions by project, agent and session; a restrictive parent rule wins.
- [ ] 2.5.b Revoke a remembered decision and verify the next invocation asks again; temporary decisions expire and imported configuration cannot create grants.

### 0.4.0 — Skills and external services

#### 2.6 · Skill library · Baseline · Needs: 2.5
- [ ] 2.6.a Discover built-in, user and project skills; preview SKILL.md, resources and scripts with no execution. Surface malformed, untrusted and colliding names.
- [ ] 2.6.b Create or import locally, edit, enable for one agent, invoke manually or by matching, then disable and unlink; external source files survive and scripts still require authorization.

#### 2.7 · MCP service manager · Baseline · Needs: 1.4, 2.5
- [ ] 2.7.a Add local stdio and remote HTTP services separately; validate command/arguments or URL, environment references, scope and timeouts. Opening a project starts neither.
- [ ] 2.7.b With real local and remote test services, connect, list and restrict tools, approve a call, deny another, disconnect and retry a failure; logs are redacted and children exit.

#### 2.8 · Backup and transfer · Planned · Needs: 1.8, 2.5
- [ ] 2.8.a Export selected conversations and settings, inspect a backup and preview import conflicts; no secret or active grant crosses the boundary.
- [ ] 2.8.b Restore to an isolated profile, reject a corrupt backup, test retention and cleanup; no actions replay, grants return or project files disappear.

## Stage 3 — Professional use

### 0.5.0 — Delegation and accountable integrations

#### 3.1 · Delegated execution · Planned · Needs: 2.2, 2.3, 2.5
- [ ] 3.1.a Delegate a bounded read-only task with explicit context, depth, concurrency and budget limits; the child cannot expand its parent's authority.
- [ ] 3.1.b Cancel a parent mid-task, verify children stop and results remain attributable after restart without duplicate work.

#### 3.2 · Credential storage and MCP authentication · Baseline · Needs: 2.7, 2.8
- [ ] 3.2.a Bind credentials to service identity. Document plaintext storage in the user directory and verify file permissions, unreadable files, endpoint changes and key removal.
- [ ] 3.2.b Authenticate a real supported remote service, handle expiry, reconnect and revoke; a disconnected account cannot keep calling tools.

#### 3.3 · Skill distribution · Planned · Needs: 2.6, 2.8
- [ ] 3.3.a Preview a pinned repository source, dependencies and file changes before installation; invalid sources leave the installed copy intact.
- [ ] 3.3.b Update a locally modified skill with conflict review and rollback; changed scripts require renewed review before execution.

#### 3.4 · Provider capabilities and usage · Baseline · Needs: 2.3, 1.4
- [ ] 3.4.a Qualify each added protocol and capability separately against authorized endpoints: image input, hosted search, reasoning and priority processing. Record supported combinations and reject unsupported requests.
- [ ] 3.4.b Reconcile real input/output/cache usage by turn and agent with provider records; missing pricing shows unknown, estimates stay labeled and budget warnings precede optional paid actions.

### 0.6.0 — Review, diagnostics and upgrade

#### 3.5 · Git isolation and review · Baseline · Needs: 2.1, 3.1
- [ ] 3.5.a Run two disposable worktrees against one repository; each agent sees only its assigned changes and cleanup preserves dirty trees.
- [ ] 3.5.b Navigate from an action to the exact diff and artifact, return to the turn and measure long-thread responsiveness against the recorded baseline.

#### 3.6 · Search routing · Planned · Needs: 2.7, 3.4
- [ ] 3.6.a Show the selected source for hosted, built-in and MCP search; each has independent policy, credentials and cost disclosure.
- [ ] 3.6.b Deny or interrupt one source during a live test; no other source receives the query without a new selection.

#### 3.7 · Network diagnostics · Baseline · Needs: 1.4, 3.2
- [ ] 3.7.a Diagnose resolution, proxy authentication, TLS and idle timeouts separately against controlled endpoints; preserve certificate validation.
- [ ] 3.7.b Verify route inheritance for services, downloads and updates, explicitly document subprocess exceptions and export a redacted diagnostic report.

#### 3.8 · Upgrade and support · Planned · Needs: 2.8, 3.7
- [ ] 3.8.a Check a staged update, reject invalid artifacts and recover from an interrupted installation without losing the previous usable build.
- [ ] 3.8.b Upgrade and uninstall on the native platform matrix; verify retention choices, version display, support bundle redaction and a documented recovery path.

## Stage 4 — Optional ecosystem

### 0.7.0 — Extensions and automation

#### 4.1 · Plugin boundary · Discovery · Needs: 2.5, 3.3
- [ ] 4.1.a Establish a use case not met by skills or MCP; approve a compatibility, isolation and disablement contract or decline the feature.
- [ ] 4.1.b Disable an incompatible sample extension and restart without loading it or losing unrelated configuration.

#### 4.2 · Skill catalog · Discovery · Needs: 3.3
- [ ] 4.2.a Decide source ownership, provenance requirements, removal policy and whether a catalog is preferable to repository import.
- [ ] 4.2.b Preview, install and withdraw a sample listing without silently changing installed code or local edits.

#### 4.3 · Hooks · Discovery · Needs: 2.5, 3.1
- [ ] 4.3.a Approve supported events, data exposure, timeouts and recursion limits; reject event types that bypass approval.
- [ ] 4.3.b Exercise an expired and a recursive hook; both terminate within policy and neither widens a tool grant.

#### 4.4 · Scheduled tasks · Discovery · Needs: 3.1, 3.2
- [ ] 4.4.a Decide app-closed, missed-run, time-zone and unattended approval semantics before offering schedules.
- [ ] 4.4.b Test sleep, restart and disablement across a scheduled instant; no duplicate run or unattended approval occurs.

### 0.8.0 — Knowledge and remote environments

#### 4.5 · Long-term memory · Discovery · Needs: 2.8
- [ ] 4.5.a Approve explicit opt-in, visibility, provenance, edit and deletion rules distinct from chat history.
- [ ] 4.5.b Inspect and delete a remembered fact; a fresh request omits it and unrelated projects never receive it.

#### 4.6 · Knowledge collections · Discovery · Needs: 2.1, 2.8
- [ ] 4.6.a Review local indexing, source consent, storage cost and whether any document can leave the device.
- [ ] 4.6.b Retrieve a cited passage, revoke its source, rebuild the index and confirm the passage is no longer returned.

#### 4.7 · Optional synchronization · Discovery · Needs: 2.8, 3.2
- [ ] 4.7.a Confirm demand and approve allowed data classes, account recovery, retention and conflict semantics; retain account-free local operation.
- [ ] 4.7.b Resolve conflicting offline changes on two profiles without transferring secrets, trust or execution permissions.

#### 4.8 · Remote workspaces · Discovery · Needs: 3.5, 3.7
- [ ] 4.8.a Select one justified remote target and define host identity, file boundaries, command location and disconnection behavior.
- [ ] 4.8.b Interrupt a remote edit and reconnect; show which host owns the action and never rerun it locally.

## Common release gate — repeat for each candidate (M6)

Copy this block into the verification log for the exact build; do not tick a shared gate for multiple versions. Record `target / actual build / revision / owner / date / scenario / expected / observed / evidence / outstanding risk / decision`.

| Gate | Evidence required |
| --- | --- |
| G1 Scope | Every included leaf evidenced; exceptions moved explicitly with reason, new target and affected dependencies. Re-run the release register demo. |
| G2 Automated | `zig fmt --check build.zig build.zig.zon src`, `zig build`, `zig build test`, applicable native scripts from the handoff map and `git diff --check`. Record failures separately. |
| G3 Live | Real authorized provider, corresponding tool/service and recovery scenario for affected paths; fixtures only support regression claims. No secrets in evidence. |
| G4 Cross-build | `zig build -Dtarget=x86_64-windows` from macOS; record separately from native runs. |
| G5 Native | Separate macOS ARM64, macOS Intel and Windows x64 records: launch, IME, clipboard, scaling, picker, changed workflow, stop, quit, process cleanup. Missing host stays open. |
| G6 Package | `zig build package`; staged install/upgrade, retained data, rollback and notices verified. Review migration and user-facing changes. No release without approval. |

**Next handoff:** use the [current baseline](../../progress.md#current-engineering-baseline) and [verification procedure](../../development.md). Keep earlier M1–M6 evidence intact. No release decision has been made.
