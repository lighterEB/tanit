# Development and Verification Log

Use the [release and feature WBS](superpowers/plans/2026-12-28-release-wbs.md) for proposed version scope, dependencies and acceptance checklists. Keep observed results and remaining platform gaps in this log.

## Current engineering baseline

**2026-12-29 · `0.1.0-dev` · [862f796](https://github.com/lighterEB/tanit/commit/862f796c87a64e316a1e596d4ce2699a6145699f) · Zig 0.17.1 / NanoUI 0.16.3.** Both native CI jobs passed at this revision. Later local observations below cover different working trees. No release has been approved.

**Next P0 — remote MCP qualification (2.7 / 3.2).** With an independently authorized HTTPS MCP test service and service-specific credentials, verify TLS, allowlisting, call approval, denial and disconnect. Never forward the model key to a service. No such remote service was supplied for the runs below.

### V6 native workbench — 2026-12-30

The second native pass implements a grouped 242 px sidebar, 44 px header, launcher, conversation steps and recorded writes, composer queues and model picker, a resizable tabbed workspace, and eleven settings destinations. Local project names can group multiple folders; a chat and its grants still belong to a single root. Provider cards open a separate detail surface and staged model editor. Configured means local validation passed, not a successful network probe. The window requests native blur with an 84% theme tint; reading surfaces are opaque. No prototype sessions or model capabilities are seeded into the product.

**Visual comparison.** Captured independent V6 and native frames at 1440×900, 1160×760, 1040×760 and 600×480, in English and Simplified Chinese, light and dark. Each combination covered the launcher, action and model menus, project and model dialogs, workspace, General, Network, Providers and About. All 160 pairs, their 50% overlays and amplified differences decoded. Browser chrome was excluded; macOS offscreen frames were reduced from 2× to logical pixels. A ±12 px luminance search around one primary rectangle per scene estimated 562 matching edges, 70 within one pixel and eight within two pixels. This includes fixed viewport boundaries and is not a whole-screen similarity score. Cropped comparisons informed compact launcher placement, message line heights, file rows, modal backgrounds and icon sizes. The light launcher input's top/bottom border rows matched at every tested size and language, including 227/321 (Chinese) and 223/317 (English) at 600×480.

**Regressions and retests.** Switching chats discarded an unsent model choice, and a changed provider appeared as the accessible value of a previous chat's picker. Per-chat selection and a disabled picker for mismatched origins corrected both. An earlier modal underlay conflicted with controls when a chat was named after a proxy mode; the modal is now registered first, with background input, focus and accessibility isolated. With the Mac locked and display asleep, display-linked updates stalled partial replies, interrupted snapshots and workspace menu transitions. Window-owned wakeups during outstanding work fixed all three playback scenarios under those conditions. Older playback paths for settings, Git, file search, model selection and package return also failed and were updated to exercise the new controls.

**Local checks.** Zig 0.17.1 on Apple Silicon: `zig build test --summary all` succeeded (109 passed, four skipped across executed targets, including desktop 62 passed and two skipped; one cached target). Headless `test-core` succeeded with cached tests. Native build, package, strict signature verification, format and diff checks passed. One final sequential run passed package, desktop_languages, settings, discovery, sessions, proxy, protocols, agent, files, editor, instructions, outcomes and stream_chat. The last stream playback observed two sends, two requests and 0.659 s from the partial accessibility dump to socket close, not click latency. Model and proxy endpoints were local fixtures. Intel macOS and Windows x64 packages cross-built; Intel signature and Windows GUI subsystem, manifest, icon and notices were checked statically. No native Intel or Windows run, hosted CI, hands-on IME, screen-reader or OS material validation in this pass.

**Not pixel-identical or feature-equivalent.** Native fonts, inline code, focus outlines, title truncation, scrollbars, system button clearance, shadows and some labels differ. The timeline reports actual writes rather than invented descriptions, line counts or durations. The editor uses a dedicated view. Plan and Goal are editable prompts. Git and remote provisioning, inline review comments and rollback, direct commits, embedded browsing, an interactive shell, plugin management, and per-model token and custom thinking mappings are not implemented by the prototype comparison. Git inspection, background jobs and links to the default browser are available instead. The matrix does not establish every hover, transition, approval, error or provider capability.

### Desktop language — 2026-12-30

English and Simplified Chinese are selectable in General, with system detection and an English fallback. A static paired catalog covers desktop labels, prompts, approvals, recovery and shared error keys. The preference travels with local appearance settings; the CLI, model protocols, stored transcripts and raw tool output are unchanged. HTML design prototypes and brand assets are separate work.

- Apple Silicon, Zig 0.17.1: native build, package, strict signature check, Zig tests (133 passed, 6 skipped across targets including imported tests), headless checks, 11 desktop scripts, nine CLI/transport scripts and standard replay 11/11 passed. The expanded desktop test target passed 59 with two skips. Tests exercise language changes at 380 and 1160 px, bilingual search, approval scope, recovery text and provider layout at 380, 600 and 1160 px.
- The former packaged language playback passed both themes and languages, restart, draft retention, unknown-language fallback and provider-file isolation. On a Chinese macOS host, an English `LANG` did not override the system UI language. See [current UI checks](development.md#ui-checks) for the current procedure.
- Intel macOS and Windows x64 packages cross-built. No native Intel or Windows run of this change, hosted CI, or hands-on IME, keyboard and screen-reader review yet. Offscreen playback is not manual acceptance.

### Edit order and checkpoint costs

A local experiment on Apple Silicon ran 39/39 **scripted** cases (264 loopback POSTs): two and three modules, read-first, per-file and unspecified prompts, 32/128 KiB windows, three repetitions, plus three missing-file recoveries. A separate premature edit was denied at operation two. The unspecified replay alternated predefined sequences; it does not measure model preference. Git, approved file operations and independent checks were real. The live matrix was not run: the previous process did not retain credentials. The earlier two-file live failure remains open.

The 18 rename trials at each window sent 341,524 vs 4,760,974 JSON body bytes in total. The smaller window omitted one synthetic 35,000-byte reply; the larger one retained it on every request. At 32 KiB, read-first vs per-file used 15,220 vs 15,287 bytes for two modules and 22,976 vs 23,186 for three. Both orders took six or eight requests respectively. These are fixture bytes, not token, cost or live quality estimates. Keep the default policy unchanged.

`tests/session_bench.py`, Zig 0.17.1 ReleaseFast, `862f796` vs the approval-checkpoint working tree. Four manual reads, one warm-up then five alternating samples per binary. Publications increased from five to nine, counting pre-approval writes and excluding the seed.

| Prior turns | Seed bytes | Median total ms before → after | Median logical bytes before → after | Peak RSS median bytes before → after |
| --- | ---: | ---: | ---: | ---: |
| 10 | 21,675 | 632.55 → 642.25 | 113,593 → 203,171 | 5,079,040 → 5,079,040 |
| 480 | 1,028,376 | 642.61 → 651.16 | 5,184,705 → 9,331,175 | 6,455,296 → 6,422,528 |
| 512 | 1,096,933 | 637.39 → 643.57 | 1,110,470 → 1,113,592 | 6,569,984 → 6,537,216 |
| 2,048 | 4,388,581 | 648.24 → 644.51 | 4,426,693 → 4,429,816 | 10,780,672 → 10,797,056 |

The largest extra write volume was just below 1 MiB, where each prompt rewrites the main file. Above the threshold the extra suffixes totaled about 3 KiB. The small timing differences are not evidence of a speedup. Preserve the approval checkpoint when evaluating changes to the threshold.

### Live integration and approval recovery

Apple Silicon macOS, Zig 0.17.1, working tree based on `862f796`. One authorized Qwen deployment, isolated synthetic files and a local stdio peer. These are individual observations, not model rankings. Only aggregate results are recorded. These local probes are outside the standard verification suite.

| Scenario | Observed result |
| --- | --- |
| Protocol smoke before the fix | Chat Completions, Responses and Messages each passed discovery, one text request and a two-request skill + exact-path read. No TLS bypass. |
| Fixed role + stdio MCP | A random answer generated by the peer matched the final response. Two requests, one approved call. Before / after fix: 671 / 693 reported total tokens, 4,055 / 3,653 ms. |
| Three-module rename | Both trials passed three reads, three exact edits, the required check and an independent rerun. Eight requests each; 6,820 / 6,467 tokens, 13,370 / 10,969 ms. |
| Boundary and missing-file fixtures | Before the fix: boundary repair passed (5 requests, 4,228 tokens); recovery passed after one expected failed read (4 requests, 2,233 tokens). |
| Two-module control | **Failed** after the fix: edit requested instead of the second read. The harness denied it before writing; no check ran (2 requests, 1,185 tokens). Keep this result separate from the three-module trials. |
| Compact restart under a read-only role | The pre-fix run returned the correct marker but recorded 3 of 4 observed requests. After the fix both counts were 4, with two approved reads, no replay and the correct marker. Resumed turn: 3,478 ms. |

The CLI previously saved complete tool pairs but not the model response awaiting manual approval. A forced exit there lost a request from cumulative accounting. The blocking host now saves before prompting. The large-session first-prompt regression also exposed missing verification state: the checkpoint now retains a required check, one request and zero decisions. Reopening without the check or with an exhausted cap makes no POST. This does not cover crashes during an in-flight request.

Post-fix local checks: native and headless builds, `test-core` (73 passed, 4 skipped), desktop test target (56 passed, 2 skipped; other targets cached), nine CLI/transport suites, loopback MCP probe and standard replay 11/11. No post-fix Windows, Intel, desktop interaction or remote CI run.

### CLI reliability acceptance

Local Apple Silicon macOS, Zig 0.17.1, `862f796` plus the [extended POSIX fixture](../tests/cli_runtime.py). The headless build, nine CLI/transport scripts, standard replay (11/11), formatting and diff checks passed. `test-core` succeeded from cache. This is a scripted loopback model driving the real CLI, Git, files and processes. The CI run below predates these additions; no Windows, Intel, desktop or live-service rerun for this batch.

- **Interrupted three-module rename (1.5–1.8).** Killed the CLI at the second edit prompt. The checkpoint matched the last transmitted history and Git showed only the first edit. After an external change, `/changes` distinguished a matching write from a changed read without exposing file text. No temporary grant returned.
- **Context and verification.** Reducing the window from 128 to 32 KiB blocked ordinary continuation before POST without changing the snapshot. Compact continuation retained the goal without the large file body. The stale edit failed for lack of a fresh read; the checker reported `ImportError`. After fresh approvals, reads and repairs, each module had one confirmed write. The external note survived, the recorded check passed and the unchanged checker passed independently.
- **Stop and denial.** The service and child PIDs disappeared on stop, timeout and normal exit. Stop and timeout were checked while the CLI was still open. [Tool regressions](../tests/cli_tools.py) also verified no command execution or continuation POST after denial and no duplicate execution after repeated failure.

These checks establish CLI recovery for the tested sequence, not automatic rollback, model planning quality or desktop parity.

### Capability and host matrix

Shared logic does not imply identical controls. See [runtime ownership](architecture.md#host-agnostic-runtime-srcruntimezig-srcruntime) and the [CLI reference](../README.md#headless-cli).

| WBS / capability | Core and Runtime | CLI | Desktop | Remaining proof or scope |
| --- | --- | --- | --- | --- |
| M0 / execution | `Turn.Runner` drives events, approval, cancellation and checkpoint acknowledgments | Blocking adapter; text, JSON and JSONL | Per-thread `Controller` polls without blocking the UI | Compare the same interrupted task in both hosts |
| 1.2–1.4, 3.4, 3.7 / models | Chat Completions, Responses, Messages, streaming and per-request usage | Environment-selected endpoint and model; explicit budgets | Provider profiles, discovery, proxy settings and request review | Requalify live protocols, usage and routing on this runtime |
| 1.5–1.7, 2.5, 3.5 / project work | Scoped decisions, read snapshots, edits, command management and change analysis | Explicit grants, required checks, jobs and `/changes` | Approval cards, background tasks, workspace changes and Git review | Commands are not sandboxed. No claim of isolated worktrees or transactional undo |
| 1.8, 2.3 / continuity | Whole-turn context selection, compact handoff, briefs and paused-write checks | Named snapshots, incremental `.pending`, `/brief`, `/continue --compact` | `Store` persists threads in `sessions.json`; recovery bar and write inspection | Distinct stores, not interchangeable files. A task mark is not verification |
| 2.2, 2.6 / roles and skills | Role constraints, layered instructions, literal templates and skill selection | Profile management, preview and explicit invocation | Role selection, skill preview, enable/disable and next-turn queue | Selection is not full library management or delegated execution |
| 2.7, 3.2 / services | MCP tools over stdio and Streamable HTTP; separate connection and call approval | Named service selection; file-based credential commands | Service preview, connect/disconnect and tool approval | Local peers tested; hosted authentication, revocation and credential file lifecycle still open |

### Verification by platform

[Actions 52515002971](https://github.com/lighterEB/tanit/actions/runs/52515002971) passed for `862f796`. The two jobs covered different checks. The first macOS allocation was cancelled before any step ran due to hosted runner capacity; the retry passed. Windows cancellation fixtures now distinguish a peer reset from unrelated read failures.

| Platform | Evidence at this revision | Limit |
| --- | --- | --- |
| macOS ARM64 (`macos-15`) | Native build, Zig tests, package and signature check, snapshots, nine CLI/transport scripts and standard replay. Cross-built and inspected the Windows x64 package. | Offscreen snapshots are not manual interaction or distribution signing |
| Windows x64 (`windows-2025`) | Native headless, core/runtime/CLI and desktop tests, command/job cases, package launch and draft retention, snapshots, `cli.py`, `cli_turns.py`, `cli_agents.py` and standard replay | POSIX-only cases and the full macOS transport suite did not run here |
| Intel macOS | Cross-built package and signature check from ARM64 | Earlier Intel native playback below is separate, not a native rerun of this revision |

### Release gates and open risks

These observations against the [common gates](superpowers/plans/2026-12-28-release-wbs.md#common-release-gate--repeat-for-each-candidate-m6) are not candidate sign-off.

| Gate | Evidence and missing acceptance |
| --- | --- |
| G1 Scope | Open. Demonstrate the complete provider-to-resume and project-to-reviewed-diff flows; partial packages are not accepted leaves. |
| G2 Automated | Both CI jobs passed at `862f796`. Repeat applicable desktop interaction scripts on the candidate; platform-specific skips are not passes. |
| G3 Live | Partial. [Shared-runtime probes](#live-integration-and-approval-recovery) passed against one deployment with local tools and stdio MCP. The earlier TLS failure did not recur. Remote MCP, system proxy routing and the full release workflow remain open. |
| G4 Cross-build | Windows x64 package cross-build passed; keep it separate from native Windows evidence. |
| G5 Native | Partial. Check Chinese IME, clipboard, scaling, picker, focus, stop/quit and process cleanup hands-on on all three hosts. |
| G6 Package | Partial. Staged packages are not proof of signed distribution, upgrade, retained data, interrupted rollback or uninstall. |

## Desktop design and project guidance

- ARM64 macOS, Zig 0.17.1: reproduced missing probe cost information at 600 px and a failed search past the first 32 title characters. Both regressions passed after the fixes. The provider layout test checks notice and action bounds at 380, 600 and 1160 px. Sampled hint, status and enabled stop-button color pairs in both themes met 4.5:1 (minimum 4.88:1). This is a palette calculation, not a rendered accessibility audit.
- Native build, core and desktop tests, formatting and diff checks passed. Automated macOS runs passed for settings, discovery, streaming, outcomes, sessions, agent, files and instructions. CLI and terminal-turn loopback runs passed. Closing a design preview left the draft unchanged; after explicit insertion, later edits did not change the transmitted snapshot or grant tools.
- Windows x64 and Intel macOS cross-builds passed. The Intel CLI ran under Rosetta with a Linear design document and UI UX Pro Max skill text against a local recorder. No implicit references or tool grants were sent. A linked design file was not listed and explicit selection failed before any request. This checks text transport, not model quality or script support. Keep external scripts separate until the scoped grants and skill-library requirements in the release WBS are met.
- Hands-on checks remain open on ARM64 macOS, Intel macOS and Windows x64: compare both themes and scaling, check Chinese candidate selection and Escape, distinguish long identifiers, verify focus after dismissing overlays, and review approval and interruption feedback. No Intel or Windows native desktop run or hosted model evaluation in this pass.

## Apple Silicon sync — `18f843f`

On ARM64 macOS with Zig 0.17.1, the desktop and headless builds passed, as did `zig build test --summary all` (12 core, 23 desktop), formatting and diff checks. `tests/cli.py`, `tests/protocols.py` (Responses and Anthropic Messages) and `tests/stream_chat.py` passed with loopback services. Two sends produced two POSTs; the partial AX snapshot preceded disconnect by 0.667 s. This run did not contact a live provider or repeat the Intel deployment checks below.

## Headless core and CLI — 2026-12-28

- Intel macOS, Zig 0.17.1: headless install, 12 core tests, 23 desktop tests, CLI loopback, protocol, agent and session regressions passed. CLI binaries cross-built for ARM64 macOS and x64 Windows; neither cross-build was executed. No front-end changes in this pass.
- Authorized HTTPS deployment, one model through three protocols: model discovery, short text and a disposable skill plus one exact-path read passed. Final text / tool elapsed times in ms: Chat 2241 / 3258, Responses 2718 / 6816, Messages 1921 / 4515. Each tool case returned the random file value after two requests. These are individual smoke runs, not throughput or reliability estimates. No project source or deployment secrets are required in this log.
- Initial Messages inference rejected overlapping thinking and text blocks. Track indices independently and omit non-visible deltas. Early tool runs also encountered denied or parallel requests. Narrowing the schema to the permitted path and withdrawing it after use passed two subsequent tool runs per protocol. Parallel calls remain rejected. On a missing file the CLI now fails after one request instead of reporting a successful read.
- Context microbenchmark versus `6b2083e`, same optimized build mode, 2,048 synthetic messages and 11 measured batches: median first-turn selection 909,939 → 512,314 ns, preview 996,783 → 495,357 ns. Selected-index checksums remained 1,301,184 and 1,301,640, respectively. The speedup applies to local context scans only. See [headless checks](development.md#headless-checks).

## Provider editor and protocol follow-up

- Reproduced an untouched OpenAI template prompting on Back. After comparing against the selected preset, native Intel macOS AX playback showed Save disabled and direct return for OpenAI, Anthropic and Ollama. The settings script passed before the final narrow-layout adjustment. The 600 px scenarios for creating, activating and reopening Responses and Messages passed separately after it.
- Native build, Zig tests, Windows x64 cross-build, local packaging and static Windows package checks passed. `tests/protocols.py`, `tests/discovery.py` and `tests/proxy.py` passed locally. The protocol fixtures cover authentication, prefixed discovery, SSE, tool correlation, approval, denial, usage, recovery, cancellation and errors. No live credentials or production compatibility claims.
- Both earlier locked-desktop failures (`tests/settings.py`, `tests/outcomes.py`) passed on rerun. Native Windows and ARM Mac verification remains open.
- Provider layout: reproduced the scrollbar overlapping the editor before the fix. The desktop regression checks the right gutter at 1160 and 600 px with advanced settings expanded, dropdown dismissal without click-through, pointer and keyboard selection, and request URL changes. Intel macOS AX playback confirmed aligned control edges and three options in the expanded menu. The settings script, desktop tests, macOS package checks and Windows x64 cross-build passed.

## 0.1.0 acceptance checkpoint — 2026-12-28

Working tree based on `2e09e5f`, package `0.1.0-dev`, Zig 0.17.1 / NanoUI 0.16.3. **Not a release.** This checkpoint supersedes the earlier M1 settings behavior below. [Scope and open checks](superpowers/plans/2026-12-28-release-wbs.md#stage-1--reliable-desktop).

| Gate | Result | Evidence and remaining risk |
| --- | --- | --- |
| G1 Scope | Open | Twelve owners reconciled with three active prototype workflows. At 360 px the offline network draft survived Esc and the provider editor fit the viewport. Native automated checks covered search at 600 px, outside dismissal, save vs activation, old profiles with identical model IDs on different URLs, backup collision, URL changes, anonymous access, draft reuse and recovery. The full authorized live demonstration is still open. |
| G2 Automated | Passed on Intel macOS | Formatting, native build, `zig build test`, standalone core with system frameworks, JS syntax and `git diff --check` passed. Native scripts: settings, discovery, sessions, proxy, stream_chat, outcomes, files, editor, instructions and agent. Two user sends yielded two POSTs; the partial-reply AX capture to disconnect measured 0.666 s including playback delay. No automatic replay on restart. |
| G3 Live | Unverified | No authorized live provider supplied. Loopback route logs established draft isolation, discovery/probe/chat, Basic credential separation, bypass, 407 rejection, cancellation and stalled CONNECT timeout. Successful CONNECT reached TLS ClientHello; the test peer closed before certificate verification. Native static system policy lookup passed, not a controlled end-to-end system proxy deployment. |
| G4 Cross-build | Passed | Windows x64 binary and staged package cross-built; static GUI subsystem, icon, manifest and notice checks passed. |
| G5 Native | Partial | Intel macOS native automated playback only. Real IME, clipboard, scaling, picker, window close/quit, visible interaction and system proxy changes require hands-on review. No macOS ARM64 or Windows x64 native execution for this checkpoint. |
| G6 Package | Partial | `zig build package` and `tests/package.py` verified Intel Mac ad hoc signature, resources, packaged launch and draft transfer from the development executable. Production upgrade/rollback, uninstall and distribution signing not tested. |

Before the fix, saving a second provider changed the active URL. A separate regression exposed raw Esc not dismissing the confirmation while the shortcut path worked. The new settings fixture covers both migration and raw Esc; the desktop model-picker test checks that an outside press cannot also open settings. Never use a fixture result to close G3 or substitute cross-compilation for G5.
The offline prototype was also exercised at 320, 790, 900 and 1280 px for search, proxy drafts, guarded navigation and model selection. The integrated proxy fixture measured cancellation and expiry independently of the transport-only tests. No machine-wide proxy or certificate trust settings were changed.


## M1 — Streaming chat

Implemented configurable Chat Completions, model selection, streaming text, local session recovery, Stop and a native multiline composer. **Acceptance is open** pending real-model and hands-on platform checks. See the [verification procedure](development.md#streaming-checks).

### Automated checks on macOS (Apple Silicon)

- Zig `0.17.1`, NanoUI `0.16.3`: formatting, native build, standalone core tests, and build test targets passed.
- Loopback HTTP: cancellation while waiting for headers and a 401 with an incomplete body both released the connection. Fixed streams covered normal completion, truncation, provider errors, malformed data, and premature EOF.
- Native window playback against a local fixture: a Chinese character split across HTTP chunks rendered correctly. After the server fell silent, Stop closed the connection, retained `中文片段`, and restored Send. A second turn used the newly entered model, included the partial reply, and displayed `继续成功`. Two user sends produced exactly two POSTs. A separate quit during an active silent stream also closed the connection.
- Scripted snapshots: checked Chinese and Latin input, Shift+Return line breaks, and a missing-endpoint warning at a narrow window size. These checks did not exercise a real IME.

### Workbench UI pass

- Added a collapsible conversation sidebar, title filtering, quick prompts, a centered Markdown timeline, and a bottom composer. Narrow windows use an overlay drawer. No project files, Git statistics, or tool activity are simulated.
- On macOS, the loopback fixture confirmed independent request histories for two threads. A scripted switch through title search restored the first draft. Checked light and dark snapshots and the compact sidebar.
- Native playback initially exposed a duplicate widget key: accessibility reported an input field instead of the streamed reply. Separate timeline and composer keys fixed it. The original silent-stream regression passed unchanged, including Stop and the follow-up model switch.
- Fixed the target **Moonstone Minimal** UI specification in [`docs/design.md`](design.md) and an offline interactive reference prototype in [`docs/design/workbench-prototype.html`](design/workbench-prototype.html) (covers the centered empty launcher, unified work-mode selector, slash commands, right icon rail, tabbed workspace panels, and standalone settings). The M1 subset now includes both palettes, a centered launcher with four append-only prompt buttons, a docked composer after the first send, and a custom model ID popover. The remaining prototype features are design targets. M1 acceptance remains open.

### Settings and model configuration

- Settings support multiple endpoint/model pairs, per-run credentials, explicit anonymous access, OpenAI and Ollama presets, custom URLs, tool capability declaration, discovery and isolated connection tests. Theme and auto-follow persist with sessions. Tool and workspace pages are informational.
- macOS scripted UI checks with a loopback server and temporary home verified a history-free probe, a preserved draft, and profile reload after restart without the temporary key. Dark-mode validation feedback and narrow navigation were inspected in snapshots. This does not verify a real provider or Windows settings storage.

### Outstanding verification

- **Real model:** Not run. No explicitly authorized endpoint and credentials were supplied. Remote TLS, model behavior, and live provider cancellation remain unverified.
- **macOS:** Hands-on input method composition, resizing, Stop, follow-up, and shutdown remain unverified. Playback was automated.
- **Windows:** `zig build -Dtarget=x86_64-windows` passed on macOS. Native build, launch, input, frame scheduling, cancellation, and shutdown remain unverified on Windows.

## Baseline and scope

The eight [icon assets](../assets/icons/README.md) matched the original SHA-256 hashes. The build embeds the platform icon. Dock and taskbar appearance, native title-bar controls, window dragging and backdrop rendering still require hands-on verification. The baseline dependency setup used a local import rather than an empty-cache download.

## Implementation roadmap

Use the [current baseline](#current-engineering-baseline) for priority and platform status. This table maps engineering responsibilities; prototypes are not evidence of working controls.

| Priority / dependency | Problem and baseline | Scope and deliverable | Acceptance and remaining risk |
| --- | --- | --- | --- |
| P0 M1a / current HTTP worker | Provider catalog functional with fixtures | SVG presets, custom URLs, explicit anonymous or scoped bearer access, discovery, model capability and isolated connection test. | Verify authorized live chat separately. Nonstandard URLs may lack discovery; require TLS outside loopback. |
| P0 M1b / existing threads | Local snapshots and deletion implemented; manual validation open | Persist thread history, drafts, active selection and preferences. Preserve partial output, surface storage errors and guard history when changing provider. | Restart with two conversations, resume the right context, delete one and restart again. Check interrupted writes, malformed data, credential exclusion and shutdown races. |
| P0 M1c / existing composer | Selectable text and Markdown copy implemented; synthetic candidate confirmation fixed | Check long replies, keyboard, IME, resize and follow behavior. | Confirm Chinese candidates without sending, multiline send, stop silent response and send again on both OSes. Playback alone cannot verify IME. |
| P0 M2 / M1 protocols and history | Shared turn runner, scoped instructions, tool budgets and local MCP integration | Validate the combined workflow with authorized services. | Verify correlated output, cancellation and model-specific limits separately. |
| P0 M3 / M2 | Project browser, recents, local editor, approved tools and Git review implemented | Verify native picker, editor close/quit guard and project workflow. | Scripted project loop passed on macOS. Verify real model, human review and Windows process cleanup. Shell is not a sandbox. |
| P0 M4 / M1–3 | Request ranges, destination and tool results persisted | Trace per-turn actions without duplicating secrets. Document storage/network boundaries. | Verify live requests and their evidence after restart. Test intranet and offline claims separately; no inbound service. |
| P1 M5 / stable M3 | File and Git views, expandable records and a basic editor exist | Refine review links, usage, shortcuts and artifact previews. Research isolated native browser separately. | Navigate from action to real diff and back; measure long-thread responsiveness. Defer unsafe web content and full IDE features. |
| P0 M6 / continuous | Native macOS ARM64 and Windows x64 CI; Intel macOS cross-package and earlier native checks | Platform matrix, icons, clipboard, file pickers, scaling, fonts, window lifecycle and packaging/data retention notes. | Exercise startup through upgrade and uninstall on all three hosts. No release without approval. |

### Reference decisions

- [Pi](https://github.com/earendil-works/pi) separates model and agent state; retain those responsibilities without its runtime or extension ecosystem. [Goose](https://github.com/aaif-goose/goose) makes approval and compaction application policy; keep these explicit rather than adopting its Rust stack.
- [Graff](https://github.com/justrach/codegraff) demonstrates a small native binary; do not copy its implementation or adopt its terminal-first orchestration. [NanoHarness](https://github.com/justrach/nanoharness) pairs conversation with diff review; start with local Git, not hosted PR workflows. Use the pinned NanoUI widgets, not a web shell.

### Resume point

- `main` started dirty: eight modified tracked files plus untracked `.agents`, design, config, core, UI and tests. Preserve this work; no baseline commit. Zig via mise 0.17.1, NanoUI 0.16.3. `zig build` and `zig build test` succeeded (cached tests); native macOS `tests/stream_chat.py` passed (0.665 s AX-to-disconnect, two sends) and `tests/settings.py` passed (isolated probe, draft, restart, no unbound bearer). No live provider, manual IME or Windows host verified.
- M1a: implemented the catalog and SVG presets with cancellable, paged discovery. `zig fmt --check build.zig build.zig.zon src`, native build, `zig build test`, Windows x64 cross-build and `git diff --check` passed. macOS `python3 tests/settings.py` verified two paths and two distinct bearer tokens, switching back, secret-free JSON, missing-key rejection and explicit anonymous GET/POST after restart. `python3 tests/discovery.py` verified cancellation while silent, 302 refusal, prefix preservation and recovery. `tests/stream_chat.py` passed (0.666 s AX-to-disconnect). These are loopback fixtures, not live inference or manual interaction.
- M1b: before fixing, `/other/chat/completions` received the first endpoint's history and draft. After binding each history to its first URL, `python3 tests/sessions.py` observed only the original POST on that attempt. Repeated native macOS launches verified independent histories and drafts, active selection, theme/follow, confirmed deletion, mode 0600, lock contention, damaged-file preservation and cancel-on-exit with a partial response in the next request. Settings and discovery playback, `zig test src/core/chat.zig`, `zig build test`, format, native build, `git diff --check` and Windows x64 cross-build passed. Snapshot limit: 32 MiB, plaintext. No live provider or native Windows acceptance.
- M1c: `python3 tests/stream_chat.py` failed at the partial-text AX assertion while macOS was locked. With storage disabled it still failed. NanoUI defers invisible-window frames. The unchanged playback passed on an unlocked desktop (0.650 s AX-to-disconnect, two sends/two requests). Manual IME and Stop checks remain open.
- M2 / M3 read path: reproduced the parser accepting an unfinished call as a completed text reply. Fixed and verified with `zig test src/core/provider.zig`. Added bounded sequential tool turns, explicit one-time approval, project selection, result records and recovery without re-execution. `python3 tests/agent.py` passed against scripted loopback SSE with a real disposable file: split function and arguments, approved UTF-8 read, matching result ID, follow-up, restart after changing the file, denial, stop, missing file, symlink, traversal, repeated ID and four-call cap. The fixture seeds a project path; it does not exercise the directory picker or a real model. `zig build`, `zig build test`, `zig test src/core/chat.zig`, `zig fmt --check src`, `git diff --check`, Windows x64 cross-build and macOS session/settings/discovery fixtures passed.
- M3: `python3 tests/files.py` exercised directory navigation, UTF-8 preview, binary rejection, filename and line filtering, path-only draft reference and Git status (`AM src/说明.txt`) with distinct staged/unstaged lines in native macOS playback. `python3 tests/agent.py` verified approved edits against real `git diff`, refusal, ambiguous match, concurrent changes and no-clobber creation. The models are scripted. Native build, Zig tests, formatting, diff checks and Windows x64 cross-build passed. The pinned Windows `Permissions.readOnly()` references a missing constant; use the typed `toAttributes().READONLY` field instead. Windows execution remains unverified.
- M3 commands: `zig test src/core/command.zig` initially logged Darwin EPERM on a group already exiting after output overflow. Reproduced with an independent child and fixed by checking group existence after reaping. `zig test src/core/chat.zig`, native build, `zig build test`, formatting, `git diff --check` and Windows x64 cross-build passed. `python3 tests/agent.py` on macOS verified a single scripted turn with three separate approvals, actual read/edit/grep verification, matching call IDs, final response and native Git review after restart without repeating requests. Also verified rejection without file creation, separate stdout/stderr with exit 7, absent credential variables and child PID gone after Stop. This was not live inference or a native Windows test.
- Search: macOS `tests/files.py` passed with matching `src/说明.txt:2`, filtered preview, no hidden file and path-only draft. The longer playback took 25.85 s in diagnosis and passed with a 40 s process deadline. `tests/agent.py` verified refusal, path-only search, scoped snippets and the 100-hit limit against loopback SSE. Search does not parse `.gitignore`.
- Context/audit: `zig test src/core/context.zig`, `zig test src/core/chat.zig`, `zig build`, `zig build test`, format, diff checks and Windows x64 cross-build passed. `tests/agent.py` compared per-step request sizes, destinations and persisted message slices with actual loopback POSTs. `tests/sessions.py` verified restart, expanded historical send details after switching URLs and whole-turn omission of an oversized older reply without losing local messages. `tests/settings.py` verified credentials and probe messages were absent from sessions; discovery regression passed. The 128 KiB cap is encoded message bytes, not a model tokenizer.
- Project guidance and editor: on Apple Silicon macOS, `python3 tests/instructions.py` verified preview without a request, selected `AGENTS.md` and `SKILL.md` text as an editable user draft, send after source changes without re-reading or adding permissions, and an independent conversation via recent projects. `tests/editor.py` verified multiline input, repeated saves, discard, mode preservation, no editor text in session data and conflict rejection with input retained. `tests/files.py` and `tests/sessions.py` passed again. Native quit confirmation, picker and IME still need hands-on checks.
- Turn outcomes: `tests/outcomes.py` originally recovered only `partial` and request details after an SSE length finish and HTTP 429. After storing local per-turn outcomes, the same macOS test recovered truncation and HTTP status with two POSTs total and no provider error body or test key on disk. `tests/sessions.py`, `tests/agent.py`, standalone chat tests, native build, build tests, format and diff checks passed; Intel macOS and x64 Windows cross-builds passed again.
- Packaging: the original Windows target was a console PE; the first macOS bundle failed strict verification because only the Mach-O was signed. `zig build package` now assembles a staged local app and uses ad hoc signing on macOS. `codesign --verify --strict` passed for ARM64 and cross-built x86_64 bundles. `tests/package.py` verified notices, icon, startup and exact draft retention from development binary to packaged binary; Windows PE inspection confirmed x64 GUI, resource types 3/14/24, `asInvoker` and `PerMonitorV2`. No distribution signing, notarization, release or native Windows/Intel execution.
- Reading/input: reproduced an empty selection clipboard and synthetic marked-text commit plus newline triggering submission. `zig build test` passed after enabling selection, adding original Markdown copy and guarding the composition batch. A separate Return still submitted. The tester uses an in-memory clipboard, not a platform IME. File, editor, guidance, recovery, outcomes and agent playback passed after the UI changes. Real candidate selection and native clipboard remain unverified.
- `tests/live_model.py` refuses to run without authorization. Its verifier was exercised only with local scripted SSE and native playback: two requests, correlated random file contents and restart without replay. No real provider was contacted. See `development.md` for opt-in steps.
- Long histories: the native timeline now pages 24 complete turns at a time, independently of the stored transcript and the inference window. The desktop test traverses 53 turns and preserves a draft across resize. One isolated macOS 500-turn / 1,000-message snapshot comparison changed from 1.274 s and 199,868,416 bytes peak RSS to 0.887 s and 195,067,904 bytes. This is not a general benchmark or hands-on scrolling acceptance.
- Context: `tests/settings.py`, `tests/sessions.py` and `tests/agent.py` passed with per-profile 32/128/512 KiB encoded-message limits, draft warnings and oversize retention. For the same 36,000-byte tool result, 32 KiB stopped locally with `context_limit` and one POST; 512 KiB sent the continuation. These limits are not model token windows.
- Accounting: reproduced an invalid finish reason from reusing the SSE buffer while reading a trailer; classify the finish before advancing. `zig test src/core/chat.zig` passed including late usage after polling, missing or malformed accounting, cancellation and a silent post-finish connection. The cancellation fixture initially raced the response read; it now verifies the partial reply before cancellation and still requires EOF. The focused rerun and `zig build test --summary all` passed (15/15). Native macOS `settings`, `sessions`, `agent`, `outcomes` and `discovery` playback passed. Profile opt-in controls the exact POST extension; recovered details showed 13 input, 0 output and 13 total. Tool steps retained 101, 102, 103 and no final total. All usage figures are scripted, not real billing evidence.
- Current checks: Zig 0.17.1 native build, formatting, diff checks, ARM64 macOS package and Intel macOS / Windows x64 cross-packages passed. Both macOS bundles passed strict ad hoc signature verification. `tests/package.py` passed native ARM64 launch and draft recovery plus static Windows inspection. Existing dirty tree includes package resources, tests and the original uncommitted work; no commit or push.
- Reading: reproduced **回到最新** loading the latest page but leaving reply 53 outside the viewport with auto-follow off. Explicit jumps and sends now scroll the destination page. `zig build test --summary all` passed (11 desktop tests, standalone core cached): the NanoUI tester checked the final reply position after resize, scrolled 380 points through 80 paragraphs, appended 20 without moving the reading position, then used Cmd+Shift+J and verified continued following and draft retention. These are synthetic events. Native build, format, diff, all three packages, both Mac signatures, `tests/package.py` and `tests/sessions.py` passed. `tests/stream_chat.py` failed its partial AX assertion with `CGSSessionScreenIsLocked` set to Yes. No assertion was relaxed.
- Retest on `e7735bc`: `zig build` with Zig 0.17.1 and the unchanged `python3 tests/stream_chat.py` passed on macOS with no lock flag reported. The partial AX snapshot preceded socket closure by 0.672 s (not click latency). Two sends produced exactly two loopback POSTs; the follow-up included the partial reply and used the selected model. This was automated playback, not live inference or a manual Stop check.
- Harness / CLI on ARM64 macOS, based on `18f843f`: UI work paused. Independently applied ideas from [Oppi's tool experiments](https://github.com/huggingface/oppi/tree/75244224628a5881d79fd652ff1b0133a7308c80): shorter scoped declarations, exact argument hints, bounded edit receipts and head/tail command output. Kept Tanit's per-operation approval, no retained full logs, timeout and child cleanup. No external runtime or unattended policy.
- Verified Zig 0.17.1 headless and desktop builds, 12 core and 23 desktop tests, CLI and POSIX pseudo-terminal fixtures, plus native macOS `protocols`, `agent` and `sessions` playback against loopback. Four approved operations searched, read, edited and verified a disposable Git file. Five Chat POSTs totaled 11,034 bytes before shortening descriptions, 10,069 after and 10,107 with edit receipts. A 12,000-byte UTF-8 command payload kept early/late text, stderr and exit 7 under 6,400 bytes. No live model requests or claims about inference cost.
- CLI snapshots: reproduced a file created by another writer being overwritten on first save. Create-only publication and pre-replacement checks passed both conflict cases. Verified locking, recovery without permission replay, damaged tool ID protection, whole-turn pruning, timeout with partial text, HTTP 429 and truncation. Closing the JSONL reader during a scripted stream yielded exit 1 and a disconnected socket.
- `-O fast` on this ARM64 host: median of three alternating 2,048-message runs vs `18f843f` was 69,797 → 58,845 ns for selection and 69,987 → 58,202 ns for preview. Checksums 1,301,184 / 1,301,640 unchanged. In one paired five-step run, full rescan vs incremental median (slowest batch mean) ns: 8 messages 4,456 (4,676) → 1,265 (1,272); 2,048 messages 293,171 (295,918) → 57,922 (60,786); 2,048 plus 16 KiB per tool result 298,145 (300,405) → 117,707 (124,513). All paired checksums matched. Whole benchmark process peak RSS 1,933,312 bytes; not separate memory savings or model latency.
- CLI / harness integration on ARM64 macOS: `tanit` is the console executable, `tanit-desktop` the development GUI. Packaged desktop names are unchanged. `tests/cli_turns.py` passed direct prompts, piped input, local commands, three terminal turns including recovery after HTTP 429, repeated session saves, zero tool budget, and a 32 KiB continuation using an excerpt while preserving the full local result. `tests/cli_tools.py` verified default and raised caps, six request records for five approved reads, and exactly one side effect after a repeated failed command. The core tests also exercised the 16-call ceiling. No desktop UI edits.
- `tests/benchmark.py` offline replay: smoke 5/5, standard 11/11 (15 POSTs, four reads, missing tokens remained null). These are scripted regression checks, not model scores. An unapproved live invocation was rejected before networking. `zig build test-core -Dheadless=true` passed 15 tests; `zig build test` passed the desktop target's 26 tests including imported cases, with the core target cached. `cli`, `protocols`, `agent`, `sessions` and `package` playback passed. Windows x64 and Intel macOS binaries and packages cross-built after integration, with Windows PE inspection and both Mac signature checks passing. Windows and Intel were not run here. No live inference, commit or push.
- Live CLI follow-up on ARM64 macOS, `qwen4-35b-a3b` (Chat Completions): the original standard run was 10/11. Three fresh `--case unicode_path` trials matched the exact path, result ID, file contents and answer (1,201 tokens total). The prior mismatch did not recur; the original report cannot determine its cause. `tests/live_tasks.py` passed both constrained workflows. The age-boundary test failed before the edit, then the expected one-file diff and independent test passed. The recovery task observed failure, search and a successful read of a random marker. Nine requests, 5,477 tokens, 14.073 s. These fixture decisions were checked by script, not a human reviewer.
- Exploratory comparison: Pi 1.2.0, Oppi `7524422` with that Pi, and Tanit each passed exact output and two one-read tasks (ASCII and Chinese paths). One run each, same synthetic prompts/files, rotating order, 0 temperature and 1,024 output limit through a buffering relay. Native prompts and tool schemas differed. Pi input/output 3,550/103, 8.306 s; Oppi 2,518/344, 12.173 s; Tanit 626/431, 11.745 s. Durations include process startup. A preliminary relay 403 returned no usage. Not a leaderboard result or a comparison of editing ability.
- Read ablation on `qwen4-35b-a3b` via HTTPS Chat Completions, temperature 0, max_tokens 1,024, three matched synthetic file paths with rotating arm order. A (original) 3/3, 860 input + 464 output, 13.231 s; B (short system prompt) 2/3, 1,052 + 258, 9.678 s; C (B plus `OK: <text>` receipt) 0/3, 1,036 + 602, 15.977 s. All 18 POSTs completed and all nine tool pairs matched. Four answers failed strict equality. The initial report did not retain text or mismatch categories, so the specific formatting/content errors are unknown. Added classifications for subsequent runs. Retain A: neither variant preserved accuracy. These are single paired observations per path, not general performance estimates.
- Added opt-in `--max-output-tokens` per request, independent of tool count and message bytes. The live trial used the same limit via the relay before the CLI flag was implemented. The final CLI request fields, omitted defaults, continuation limits and refusal to execute a length-truncated call were tested locally. ARM64 macOS builds, 15 core and 26 desktop-target tests, CLI/turn/tool fixtures and nine offline ablation cases passed. No new live calls for the flag.

### Harness and CLI stage checklist

- [x] **P0 — dependent edits.** Before the fix, reading A then B lost A's baseline. The five-operation reproduction returned success, success, failure, success, failure and still ended with `ok: true`. Per-path snapshots now allow two approved reads followed by both edits; a stale file remains untouched and commands invalidate prior baselines. Individual writes are not a transaction.
- [x] **P0 — verification and recovery.** `tests/cli_tools.py` checked missing, failed, stale, denied and passed checks, including a failed check followed by repair and a successful rerun. `--require-check` is opt-in. A green command does not establish arbitrary task correctness.
- [x] **P0 — output budgeting.** With 70 output tokens per turn and 32 per request, the fixture observed caps 32, 32, 32, 25, 15, 5. Missing, exhausted and excessive usage stopped before a write. Reproduced an initial Messages output count being mistaken for a final count; the missing-delta regression now rejects that case.
- [x] **Live constrained CLI task.** `tests/live_tasks.py --authorized --case multifile` ran on Apple Silicon against `qwen4-35b-a3b` via Chat Completions. Two reads, two edits, one exact check, zero tool failures; the previous failing fixture passed and the independent diff and rerun succeeded. Six POSTs, 3,933 input + 252 output = 4,185 reported tokens, 9.326 s. Scripted approvals were restricted to known fixture operations. This was a single task, before adding the optional batch interface.
- [x] **P1 — bounded context and parallel reads.** Two 39 KB results originally stopped after two POSTs at 32 KiB. Now both retain head and tail, a third small result remains whole, and local originals and IDs survive. Explicit attachments and opt-in batches use bounded concurrent reads. A denied second path initially reported one read; the current regression verifies zero. CLI tests also covered Chat and Responses reasoning fields and rejected unsupported Messages effort locally.
- [x] **Local validation.** Zig 0.17.1 ARM64 macOS headless and desktop builds, core 15/15, desktop target 27/27 including imported cases, CLI, turns, tools, protocols, agent and standard 11/11 offline replay passed. Five-step context selection with 2,048 messages measured 288,509 ns rescan vs 59,526 ns incremental; with 16 KiB results 293,341 vs 116,371 ns. Checksums matched. Windows x64 and Intel macOS CLI cross-built only. Existing unrelated desktop and design edits were retained. No commit or push.
- [x] **Live read comparison (ARM64 macOS, `qwen4-35b-a3b`, Chat Completions).** Identical synthetic project, prompt, five operation approvals available, 512 output tokens per request and 2,048 per turn. Serial passed (6 POSTs, 4,046 tokens, 8.392 s). With batch enabled the model did not use it and the second operation was denied by the fixed policy (2 POSTs, 1,307 tokens, 3.695 s). The report did not capture the rejected arguments. A separate explicit `read_files` prompt passed with two path approvals, two edits, the required check and independent diff/test verification (5 POSTs, 4,012 tokens, 19.589 s). Not evidence for a speedup; keep batching opt-in. No additional live calls for recovery tests.
- [x] **CLI recovery.** Reproduced a missing session file after killing a CLI during the next request following a read. `--session` now checkpoints complete tool pairs before continuation. Local process-kill tests recovered original content after a source change, a command marker exactly once, and the last verification state without replay. Conflicts blocked the next POST. Fresh turns do not inherit a passed check. Old snapshots show unknown evidence rather than zero failures. A side effect may precede its checkpoint.
- [x] **Checks:** Zig 0.17.1 ARM64 builds, 15 standalone core tests, 27 desktop-target tests including imported tests, CLI, turns, tools, standard replay 11/11, Python syntax, changed Zig formatting and diff checks passed. Windows and Intel Mac work is deferred. Real provider reasoning-effort support remains unverified. MCP and subagents are later workstreams.
- [x] **P0 — long CLI sessions, Apple Silicon.** `tests/session_bench.py` compared ReleaseFast binaries from the same working tree before storage changes, after incremental publishing, and after arena-backed restore. Five alternating measured samples after warm-up, 2,048 prior turns (4,388,579 bytes), four approved local reads and one final save: median published bytes 22,110,673 → 4,426,205; peak RSS 33,701,888 → 14,303,232 → 9,830,400 bytes. First POST 23.59 → 22.73 ms and total 700.72 → 653.66 ms, including launch, pseudo-terminal and loopback overhead. Ten-turn published bytes stayed 113,093. These are logical snapshot sizes, not physical writes, and the small first-POST difference is not a latency guarantee.
- [x] **Recovery boundaries.** `tests/cli_turns.py` killed the CLI twice after checkpointed continuations, verified a stable main file, private suffix, intact tool IDs, one merge, stale post-merge cleanup and rejection of damaged or mismatched records before network activity. Separate 32 MiB overflow and orphaned suffix checks preserved original data. `tests/cli.py`, `tests/cli_tools.py`, standard replay 11/11, offline read ablation 9/9, native builds and Zig core 15/15 and desktop target 27/27 passed. No live inference, Windows or Intel builds for this optimization.
- [x] **P0 — CLI task continuity.** On Apple Silicon, a staged-only build passed the four CLI suites, standard replay (11/11) and offline read comparison (9/9). Loopback capture confirmed that a user-authored brief survives history pruning, reaches only the selected turn and its read continuation, and grants no tools. Two forced exits preserved one brief after merge. Local recap uses bounded user-message excerpts, not semantic inference. Task marks are not check results. No live provider was used for this feature.

- [x] **P0 — interrupted dependent edits, Intel macOS.** A disposable CLI was killed on the continuation
  after two reads and the first of two dependent renames. The old `/status` only reported interruption.
  It now reports the recorded `api.py` edit, not the unchanged consumer or replacement contents.
  Status produced no POST and left the snapshot intact. Failed, denied, malformed and oversized variants
  did not claim a successful edit. An edit without a fresh read failed; resuming with explicit approvals
  and `--require-check` repaired the consumer, passed the requested check and passed an independent rerun.
  This is a local scripted model with real file effects, not proof of atomic multi-file writes.
- [x] **Module split — 2026-12-29.** CLI options, terminal, turns, approvals, output, sessions, briefs and
  recovery now live under `src/cli/`. Worker jobs, proxy routing, tool declarations and configuration
  storage have separate modules. See [module responsibilities](architecture.md#headless-host).
  Zig 0.17.1 native build, 15 core and 27 desktop-target tests, standalone core, four CLI suites,
  settings, proxy and protocol fixtures passed. Standard replay 11/11 and offline read ablation 9/9 passed.
  Windows x64 and ARM64 macOS CLI cross-compiled only. No live inference or frontend changes in this pass.

- [x] **P0 — external changes after interruption, Intel macOS.** `/status --check-files` compares the last
  recorded write per path without disclosing contents. CLI fixtures covered deletion, symlinks, creation,
  repeated writes and malformed batch evidence. A mismatched trailing batch path initially produced a false
  match; checking every entry fixed it. All four CLI suites and standard replay (11/11) passed.
  Native builds, standalone core (15/15), protocol, session, settings and proxy fixtures passed. The desktop
  agent cancellation fixture missed `child.pid` once and passed unchanged on rerun; cause unresolved.
  ARM64 macOS and Windows x64 CLI cross-compiled only.
- [x] **Live Chat Completions, isolated fixtures.** Text and skill read passed. Missing-file recovery took
  four requests, boundary repair five and dependent edits six. A separate failed check, read, edit and
  successful recheck took five requests. In a forced exit before approving the second edit, local inspection
  detected an external change. Resumption used two fresh reads, one edit and a check (five requests),
  preserved the external note and passed an independent rerun. No transport retries or endurance claims.

### Parallel core and CLI work — 2026-12-29

- **E1 — bounded continuation.** `--max-requests` caps inference separately from tool operations. A loopback turn
  created a file on its only allowed request, persisted the pause and resumed via `/continue` after restart without
  re-granting tools. A second continuation after completion sent nothing. Next: cumulative task budgets and explicit
  progress across turns, not automatic replay of failed writes.
- **E2 — inspect large files.** Interactive read approvals can include a one-based line range. An 80 KB fixture
  returned only the final two lines; a partial read after a full read invalidated edit eligibility. Next: use search
  locations for targeted reads and design single-file multi-replacement against a full, current baseline.
- **E3 — preserve useful evidence.** With a 32 KiB window, two identical 20 KB reads left the latest result intact
  on the wire and both originals in the snapshot. Next: carry verified task facts into a bounded handoff when E1's
  original turn no longer fits. Do not promote generated summaries into permissions or verification results.
- **Integration.** Intel macOS builds and CLI fixtures passed; one earlier CLI tool fixture timed out and passed
  unchanged on rerun. Windows x64 and ARM64 macOS CLI builds were cross-compilation only. A live log lookup stopped
  before approval; authenticated discovery returned HTTP 530. Live continuation remains unverified.

### Task budgets, engineering tools and handoff — 2026-12-29

- Cumulative request, approval-decision and output limits follow explicit CLI continuations. A scoped search,
  full read and two-span save reached the three-request cap. Restart did not reset it. Raising the request cap
  allowed compact continuation with 22 of 40 output tokens left. Git inspection stayed local.
- Live Chat Completions (`gpt-4.1-mini`, disposable projects): the earlier log lookup returned the correct ticket
  mixed with commentary. After changing continuation instructions, the same request stopped after reading only
  line 6001 and resumed without tools, returning only the random ticket (2 requests, 9.22 s).
- A two-boundary repair initially passed the independent check but skipped the requested initial failure (7 requests).
  With optional `--require-repro`, the same task ran the check first, recovered from a failed edit through a fresh
  read and passed the final and independent checks (8 requests, 7 decisions, 33.59 s). The model chose a single edit.
- A separate guided live task paused after one read, restarted with `/continue --compact`, read again, used one
  `edit_file_many` for two separated changes and passed a check emitting 108,006 bytes. The final file and fresh
  rerun were checked independently. Two turns, 5 requests, 4 decisions, 4,522 input and 108 output tokens, 19.1 s.
  These examples do not establish general model reliability or speedups.
- Intel macOS: headless and native builds, core and desktop-target automated tests, four CLI suites and standard
  replay passed. Windows x64 and ARM64 macOS CLI cross-compiled only. No desktop interaction or endurance claims.
  CLI and desktop storage remain separate; background services, cross-file transactions, model-specific context
  tokenization and automatic network replay are not provided by this change.
- Verbose finite commands drain both pipes concurrently, retaining up to 6 KiB per stream with head, tail,
  selected early diagnostics and an omission marker. Native macOS shell checks covered continuous output and
  closed-pipe timeouts. External cancellation of descendants was not independently verified in this pass;
  Windows process cleanup still needs native verification.

### Shared turn records, deadlines and capability selection

- Both hosts now validate messages and turn boundaries through `core/session.zig` while retaining distinct disk
  envelopes. The CLI shares outcome capture between provisional checkpoints and final saves. `--task-timeout`
  tracks active milliseconds across continuations. A silent loopback request exhausted the cap; restarting did
  not send another request until the cap was raised. HTTP 429 and 503 allowed explicit continuation, not automatic
  replay; HTTP 403 did not allow continuation. These status cases were local fixtures, not provider outages.
- Before the context change, two 20 KB reads around a successful edit each received a 15,924-character excerpt
  and the changed middle disappeared. With compaction enabled, the earlier version became a reference and the
  current file was preserved in full. Local history retained the original. Input composition and transient brief
  overlays now use the core context builder.
- The static tool registry maps protocol names to capability groups. Schema generation and execution construct
  the same eligibility policy. Protocol metadata describes encoder support, not individual model capabilities.
- Live isolated Chat Completions handoff before final catalog wiring: the 100-second budget survived restart,
  increasing from 7,425 to 28,554 ms used. Five requests and four decisions completed two edits in one save and
  passed an independent 108,006-byte check. After wiring, native Intel macOS builds, CLI permission and tool
  regressions, core and desktop-target automation passed. One earlier multi-approval fixture timed out; a focused
  reproduction and subsequent runs did not reproduce it. Root cause remains open. No other platform verification
  or desktop interaction was attempted in this pass.

### CLI runtime: scoped grants, process ownership, change evidence and skills

- On Intel macOS with Zig 0.17.1, the headless CLI and native target built. Core, desktop-target automation,
  CLI-specific Zig cases, the five CLI scripts, native instruction/session fixtures and standard replay passed.
  One earlier `cli_tools.py` run timed out after the fourth approval. A diagnostic rerun and the final original
  script passed with the original deadline. No blocked stack was available; the intermittent issue is still open.
- Real terminal fixtures checked mixed task/session read decisions, directory boundaries, revocation, exact check
  confirmation, and the absence of restored grants. A disposable loopback service and its child disappeared after
  explicit stop and after normal CLI exit. Other tasks could not retrieve output. A concurrent check was stale;
  a file produced by the background shell was unattributed. Detached descendants are not covered.
- Git pre-existing changes survived a local two-file rename with independent verification. A forced exit retained
  the baseline; a later external change was identified without modifying the session or issuing another POST.
  A non-Git incremental checkpoint retained metadata without file bodies. Local skill selection covered duplicate
  names, scope switches, symlink refusal, resource selection and exclusion from subsequent turns.
- Live inference remained unverified: the isolated two-file skill task reached the external 120-second deadline
  without a confirmed end event. An independent no-tool resource challenge returned `TaskTimeout` after one
  request at 40 seconds. Authenticated discovery still listed the configured model. No automatic retries were
  issued. Windows and ARM64 macOS native acceptance remain deferred; no cross-build is claimed for these changes.

### Local agent workflows — 2026-12-29

- [Implementation plan](superpowers/plans/2026-12-29-local-agent-workflows.md). Intel macOS, Zig 0.17.1:
  native and headless builds, core and desktop-target automated tests, CLI Zig cases, CLI workflow, runtime,
  turns, brief and tool fixtures and standard offline replay passed on their final runs. No frontend changes.
- A restricted role with no built-in tools selected root, parent and leaf instructions but no sibling. A real
  disposable stdio peer and loopback model verified explicit startup, allowlisting, separate call approval,
  text and error results, wrong-ID rejection, timeout, disconnect and process exit. A role mismatch blocked
  session reuse before a POST. These are local integrations, not third-party service certification.
- A bounded live role + MCP attempt failed at TLS initialization before the CLI recorded a sent POST or the
  peer received a call. An isolated model-list request succeeded. No inference retry or TLS bypass was attempted.
  Loopback checks separately distinguished waiting for headers, streaming before text and streaming after text.
- The intermittent CLI tool hang recurred after an approved foreground command. Captured events ended with
  decision 4 and four POSTs; the host denied stack sampling. A diagnostic rerun and final unchanged-deadline
  run passed. This does not establish a root cause. Windows and ARM64 Mac native acceptance remain deferred.
- Isolated macOS transport checks also covered pagination, notifications, malformed and oversized frames,
  cancellation and descendant cleanup. A Windows x64 transport test executable cross-compiled in scratch;
  this does not establish Windows CLI integration or native execution. Separate CLI timeout probes distinguished
  waiting for approval from running a command. Root-only and nested guidance passed in the combined fixture.

### Agent workflows batch two — 2026-12-29

- [Implementation and checks](superpowers/plans/2026-12-29-workflows-batch-two.md). Intel macOS, Zig 0.17.1:
  native and headless builds passed, as did core, desktop-target and CLI Zig tests, nine CLI/transport scripts,
  native Responses, Messages and proxy loopback automation, and standard offline replay (11/11).
- Reproduced the post-approval hang with a timed-out command and a session. The host joined the worker while
  the worker waited for a checkpoint acknowledgment. Cancellation now releases that wait. The same deadlines
  produced a correlated canceled result on disk and no second POST. The four-approval repair also passed.
- User-managed roles constrain skills and cumulative budgets. After a 429 and a role limit increase, reopening
  still enforced the lower saved request ceiling. Policy checks covered literal template isolation, declared
  capacity, output limits, serialized tool schemas and optional usage details. No tokenizer is implied.
- Streamable HTTP passed local JSON and chunked SSE scenarios with isolated bearer credentials, explicit
  connection and call approval, session DELETE and failure handling. No standalone GET stream or replay.
  MCP certificate errors have separate diagnostics; live HTTPS and hosted inference remain unverified.
- macOS Keychain linkage, destination binding and invalid input checks passed without using personal entries.
  Native credential CRUD remains unverified. Windows x64 headless cross-build passed after moving stderr lookup
  to runtime. Windows and ARM64 macOS native checks remain deferred; no desktop interaction changes.

### M0 — Host-agnostic runtime extraction (Route A) and dual-OS CI — 2026-12-29

- Extracted `src/core/paths.zig` for shared user-config directory names relative to `HOME` and moved
  terminal-free orchestration out of `src/cli/` into `src/runtime.zig` and `src/runtime/` (`agents`, `brief`,
  `changes`, `handoff`, `mcp`, `recovery`, `session`, `skills`, `turn`, `workflow`). Removed moved
  `src/cli/handoff.zig`, `src/cli/session.zig` and `src/cli/tracking.zig`. Kept `src/cli/` as a thin adapter
  preserving exact Chinese CLI messages, JSON/JSONL event formats and snapshot schemas.
- Runtime purity check confirmed zero `File.stdin`/`File.stdout`/`File.stderr`, `nanoui` or `cli/` references
  in `src/runtime.zig` and `src/runtime/`. Added an in-process mock-`Host` `runtime.Turn` test in
  `src/runtime/turn.zig` exercising one approved `read_file` call and checking the exact event order.
- Wired `runtime` and `cli` tests into `build.zig` (`test`, `test-core`, new `test-runtime`), linking
  `Security` for `runtime` and `cli` on macOS.
- Fixed two UI copy drifts in `src/ui/settings.zig` (Windows follow shortcut `Ctrl+Shift+J`, command output
  cap `64 KiB` → `6 KiB`), made `child.pid` publication atomic with a slightly longer settle wait before
  Stop in `tests/agent.py`, fixed `.exe` lookup in `tests/cli_agents.py`, and added `.github/workflows/ci.yml`
  for `macos-15` and `windows-2025`.
- **Intel macOS verified (Zig 0.17.1):** `zig fmt --check build.zig build.zig.zon src`, `git diff --check`,
  `zig build -Dheadless=true`, `zig build test-core -Dheadless=true` (43/43: core 27 cached, runtime 38, CLI 5),
  `zig build test-runtime -Dheadless=true`, standalone `zig test src/core/chat.zig` (27/27), `zig build`,
  `zig build test` (desktop target 39/39), `zig build package` with `codesign --verify --strict zig-out/Tanit.app`.
  All CLI/transport suites passed (`cli`, `cli_turns`, `cli_tools`, `cli_brief`, `cli_runtime`, `cli_workflows`,
  `cli_agents`, `cli_policy`, `mcp_http`) and `benchmark.py --suite standard` passed (11/11). Note: an initial
  `tests/cli_tools.py` run timed out during `tool_execution` while competing for CPU with desktop playback;
  it passed unchanged on rerun with no competing load. Desktop playback `tests/settings.py` and `tests/agent.py`
  passed on an unlocked screen.
- **Cross-builds only:** `zig build -Dheadless=true -Dtarget=x86_64-windows`,
  `zig build -Dheadless=true -Dtarget=aarch64-macos` and
  `zig build package -Dtarget=x86_64-windows --prefix zig-out/windows` succeeded.
- **At extraction, before the [CI run](#verification-by-platform):** unverified items included hosted CI,
  native Windows x64 and ARM64 macOS runs, live hosted model/MCP/system-proxy checks, and hands-on IME/UI review.

### Unified non-blocking Runtime & Desktop integration — 2026-12-29

- Added non-blocking `Turn.Runner` (`start`/`poll`/`decide`/`cancel`/`checkpointSaved`/`flushEnd`,
  optional `Policy.timeout` and `sync_baseline`) in `src/runtime/turn.zig`, preserving exact CLI `Event.end`
  timing after final session saves (`defer_end` + `flushEnd`), plus non-blocking `Manager.snapshot` and
  `Manager.requestStop` in `src/core/command/manager.zig`.
- Added `src/runtime/controller.zig` as the per-thread runtime facade owning permissions, skills, tracking,
  brief, optional background `Manager`, async MCP connection jobs, async workspace baseline capture,
  `Turn.Runner` and urgent checkpoint signaling. Replaced `src/core/sessions.zig` with `src/runtime/store.zig`,
  keeping backward compatibility with existing `sessions.json` while persisting optional `role`/`brief`/`changes`
  without restoring grants or MCP connections and flushing urgent tool-pair/turn-end checkpoints immediately.
- Converged shared runtime error descriptions in `src/runtime/workflow.zig` (`describeError`), delegating from
  both `src/cli/terminal.zig` and `src/ui/workbench.zig`.
- Wired Desktop (`src/main.zig`, `src/ui/workbench.zig`, `src/ui/composer.zig`, `src/ui/project.zig`,
  `src/ui/settings.zig`) through `runtime.Controller` and `runtime.Store`, keeping default tool declarations and
  `include_usage` behavior unchanged. Added compact recovery/continuation bar (`核对文件`, `继续任务`, `紧凑续做`),
  extended approval cards (batch/range reads, multi-edit, scoped search filters, MCP calls, background jobs, and
  explicit non-preselected `本任务允许` for single non-range reads), and right-hand off-UI-thread workflow panel
  `src/ui/runtime_panel.zig` (`角色` / `技能` / `MCP` / `后台任务` / `工作区变更`). Linked `Security` on macOS
  for `desktop` in `build.zig`.
- **Intel macOS verified (Zig 0.17.1):** runtime purity check (`PURITY_OK`), `zig fmt --check`,
  `git diff --check`, `zig build -Dheadless=true`, `zig build test-core -Dheadless=true` (46/46: core 27 cached,
  runtime 41 including new `Turn.Runner`/`Controller`/`Store` tests, CLI 5), `zig build`, `zig build test`
  (desktop target 56/56 including 3 new `ui.Tester` tests for workflow panel, recovery bar and approval cards),
  `zig build package` with `codesign --verify --strict zig-out/Tanit.app`.
  All 9 CLI/transport Python suites passed (`cli`, `cli_turns`, `cli_tools`, `cli_brief`, `cli_runtime`,
  `cli_workflows`, `cli_agents`, `cli_policy`, `mcp_http`) and `benchmark.py --suite standard` passed (11/11).
  Desktop playback (9/9 passed on Intel macOS): `sessions.py`, `agent.py`, `protocols.py` (responses &
  anthropic), `instructions.py`, `files.py`, `editor.py` passed earlier; after unlocking the screen,
  `settings.py`, `outcomes.py` and `stream_chat.py` (0.669 s partial AX dump to socket close, two sends /
  two POSTs) all passed unchanged.
- **Cross-builds only:** `zig build -Dheadless=true -Dtarget=x86_64-windows`,
  `zig build -Dheadless=true -Dtarget=aarch64-macos` and
  `zig build package -Dtarget=x86_64-windows --prefix zig-out/windows` succeeded.
- **At integration, before the [CI run](#verification-by-platform):** hosted CI, Windows x64 / ARM64 macOS native runs, live hosted model/MCP/proxy
  checks and hands-on IME/UI review were still open.
- Strengthened dual-OS CI coverage: added Windows native `cmd.exe`/Job Object unit tests in
  `src/core/command.zig` and `src/core/command/manager.zig` (cross-compiled locally only), added native
  Windows offscreen launch/draft verification in `tests/package.py`, and updated `.github/workflows/ci.yml`
  to run Windows desktop/package tests, capture offscreen light/dark snapshots, verify packages and upload
  artifacts. See [platform results](#verification-by-platform) for the subsequent run.
