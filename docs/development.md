# Development Guide

See the [README](../README.md#build-and-run) for prerequisites and build commands. Follow the [development guidelines](../AGENTS.md) when contributing.

## Module boundaries

Keep primitive execution and protocol logic in `src/core/` (with shared user-config paths in `src/core/paths.zig`).
Put host-agnostic session, workflow, skill, MCP, recovery, change-tracking, role and turn orchestration in
`src/runtime/` (`src/runtime.zig`). It must not depend on terminal stdio, CLI flags or NanoUI.
Keep host-specific code thin under `src/cli/` or `src/ui/`.
Split files when independent responsibilities change for different reasons. Keep a module's public entry stable
and put implementation details beside it. Prefer lines up to 120 characters in Zig; use named values, trailing
commas and multiline calls for long expressions. Review large files for cohesion, not a hard line-count quota.

## Local toolchain

Use the Zig version in [`.zigversion`](../.zigversion). If you installed Zig under `.local/`, put it first on your shell's search path:

```sh
export PATH="$PWD/.local:$PATH"
zig version
```

## Dependency downloads

[`build.zig.zon`](../build.zig.zon) pins NanoUI `0.16.3` by version and package hash. If Zig reports `TlsInitializationFailed`, you can use the system `curl` to download the same release and import it into Zig's cache:

```sh
mkdir -p .local
curl -fL https://codeload.github.com/justrach/nanoui/tar.gz/refs/tags/v0.16.3 -o .local/nui.tar.gz
tar xf .local/nui.tar.gz -C .local
zig fetch .local/nanoui-0.16.3
```

Compare the resulting hash with the manifest before running `zig build`. If they differ, stop and investigate the download. Do not replace the pinned hash or edit cached sources in `zig-pkg/`. Check APIs against the pinned source before using them.

## Local package checks

On macOS, run `zig build`, `zig build package`, then `python3 tests/package.py`. This verifies the ad hoc signature, icon and notices, and uses an isolated home to open a draft created by the development binary in the packaged executable. It does not test Finder launch, Gatekeeper distribution or an actual upgrade from a published version.

Use separate output prefixes for `zig build package -Dtarget=x86_64-macos --prefix zig-out/intel` and `zig build package -Dtarget=x86_64-windows --prefix zig-out/windows`. On macOS, verify the Intel bundle with `codesign --verify --strict zig-out/intel/Tanit.app` and pass `zig-out/windows/Tanit` as the optional argument to `tests/package.py` for static Windows resource checks. Inspect the actual deployment target with `otool -l` before moving a Mac build to an older system. Cross-built packages still require native testing.

## Authorized model check

Only with permission to send two potentially billable Chat Completions requests, set `TANIT_LIVE_ENDPOINT` to a full URL and `TANIT_LIVE_MODEL` to a tool-capable model ID in the local shell. Run `zig build` and `python3 tests/live_model.py --authorized --auth none` (or `--auth bearer`). Enter any required key only in the app’s masked settings field and save it for this run. Do not run a connection probe. The script uses a temporary home and disposable project, not the user's profiles. Review and send the prepared request, approve only `read_file` for `check.txt`, and quit after the final response. On reopening, review the saved history and quit without sending. The verifier checks the random file value, original endpoint fingerprint, call/result ID, response and recovered request ranges. The script does not approve tools or send messages for you. Keep live results separate from loopback tests; check interruption, native input methods and project editing independently.

## Headless checks

After the headless build, run `python3 tests/cli_brief.py` on POSIX. It drives a pseudo-terminal and captures loopback requests to check private edits, Unicode excerpts, model binding, pruning, explicit disclosure through a read, and rejection before POST. Pair it with `python3 tests/cli_turns.py` for two forced exits on a large history and a single copy of the brief after recovery. Neither exercises a live provider.

Run `zig build -Dheadless=true`, `zig build test-core -Dheadless=true` (runs core, runtime and CLI unit tests together;
use `zig build test-runtime -Dheadless=true` to run only the host-agnostic runtime tests, including non-blocking `Turn.Runner`, `Controller` and `Store` coverage) and `python3 tests/cli.py`. The CLI fixture checks stdin, plain and JSON output, overlapping Messages blocks, project guidance, one-shot tool declarations, wrong-path and write denial, missing files and cancellation of a silent connection. No desktop or external service is used. Also check JSONL event order, hidden payload exclusion, HTTP failure, interruption, session binding, invalid snapshots and concurrent writes in that fixture. On POSIX, `python3 tests/cli_tools.py` drives a pseudo-terminal with scripted model responses and real disposable project tools. It checks the four decisions, actual Git diff and POST sizes, malformed arguments, terminal timeout, disabled tools, command truncation and denial. This is not a human approval test or a Windows terminal test.

Only with authorization to make billable requests, set `TANIT_ENDPOINT`, `TANIT_PROTOCOL`, `TANIT_MODEL` and any required `TANIT_API_KEY` privately. Run `python3 tests/live_cli.py --authorized` once per protocol. The text case lists models and checks a short reply. The tool case sends a synthetic skill and a random marker from a disposable project; it requires one read and two inference requests. Use `--case text` or `--case tool` to isolate failures. Do not include service URLs, credentials or raw responses in reports.

Run `python3 tests/cli_turns.py` for short commands, context limits and local history preservation. The interactive recovery case needs a POSIX pseudo-terminal. `python3 tests/benchmark.py --suite smoke` runs five local scripted tasks; `--suite standard` runs eleven. Add `--report PATH` to create a new JSON report without prompts or replies. These are regression checks, not leaderboard scores. Only use `--live --authorized` with a deliberately configured endpoint, model and permission for billable calls. Live mode uses the same synthetic files and one-shot read grants, never shell or edit permissions. A missing usage value is not a zero.

Use `--case unicode_path` (or `read`, `nested`, `skill`) to isolate a file challenge. The transient session verifies the actual tool path, ID and content; the report contains only diagnostic flags and answer classification, not message text. The exact answer requirement is unchanged.

On macOS, `python3 tests/live_tasks.py --authorized --report NEW_PATH` is a separate billable Chat Completions check. Only run with explicit approval for the model calls and the fixed fixture operations. It uses isolated temporary projects, permits the exact search/read sequence, accepts only a replacement yielding the known age predicate, and invokes only `python3 -B check.py` after verifying both file contents. No generated programs are run. Unexpected requests are denied. The second task checks recovery from a missing file. These scripted decisions are not a human review. Use `--case multifile` separately to test an API rename across two interdependent modules. The fixture requires the two reads before the edits, checks both expected byte sequences, verifies the unchanged test file, and reruns the exact command independently. This case allows at most five approved operations, six requests, 512 output tokens per request and 2,048 output tokens across the turn. `--compare-reads` runs the same task twice in fresh projects, changing only `--batch-read` (up to twelve requests). Inspect `batch_used`, not just `batch_enabled`: a model may choose two serial reads. `--guided-batch` separately requests one exact `read_files` call, and requires both approvals to share its ID. The guided prompt differs and must not replace a failed comparison arm. Both modes require `--authorized` and a new report path.

`tests/cli_turns.py` and `tests/cli_tools.py` kill a disposable CLI during a blocked continuation after a read,
command or first edit of a two-module repair. Check the original tool pairs, no replay, local-only status,
fresh read baselines and a fresh required check. A conflicting first snapshot must stop the next POST.
For `/status --check-files`, cover matching, externally modified, deleted and symlinked paths, repeated writes,
creation and damaged batch evidence. Check that neither the snapshot nor the POST count changes.

Run `python3 tests/cli_workflows.py` on POSIX for a disposable user profile and a real stdio subprocess with a
loopback model. Check the ordered `/context` preview, absence of sibling guidance, denied startup and calls,
allowlist filtering, child credential isolation, correlated text and error results, disconnect, timeout and child exit.
`tests/cli.py` distinguishes waiting for response headers from a stalled stream before or after visible text.

Run `python3 tests/cli_runtime.py` on POSIX after building the CLI. It drives a pseudo-terminal with a loopback
model and real Git state. Check task and session grants, mixed-source batch decisions, exact check confirmation,
revocation, restart, restored task evidence, skill conflicts and one-turn disclosure. The process scenario uses a
loopback-only listener and a real descendant; both explicit stop and normal CLI exit must remove the processes.
Run `python3 tests/cli_agents.py` and `python3 tests/cli_policy.py` with the headless binary for profile writes,
role ceilings, isolated prompt overlays, serialized request limits and usage. `python3 tests/mcp_http.py` uses a
loopback peer to check HTTP approval, bearer isolation, session teardown, JSON, chunked SSE and failure paths.
Do not point credential tests at a personal Keychain. A temporary HOME does not isolate Security.framework.
On macOS, `zig test src/cli.zig -framework CFNetwork -framework CoreFoundation -framework Security -lc` exercises the CLI-specific
skill and baseline modules. Local fixtures are not evidence of provider availability or Windows cleanup.

Run `python3 tests/read_ablation.py --report NEW_PATH` for a local three-arm CLI replay. Only with permission for up to 18 billable requests, add `--live --authorized` with an HTTPS Chat Completions endpoint and model. The relay checks the one-file grant, tool result and call ID, rotates ABC/BCA/CAB across three paths, fixes temperature at zero and checks the CLI's 1,024-token per-request limit. A keeps the original messages; B adds a short system instruction; C also sends successful reads as `OK: <text>`. The relay buffers SSE; timings include process startup, not streaming latency. The report records counts and outcome classes, not file contents or model text. Treat each run as a small paired experiment, not a model score.

On macOS, build matched CLI binaries with `zig build -Dheadless=true -Doptimize=ReleaseFast --prefix PREFIX` and run `python3 tests/session_bench.py BASE/bin/tanit CANDIDATE/bin/tanit`. For 10 and 2,048 prior turns the fixture alternates binaries, discards one warm-up, and reports five-sample medians. First POST includes launch, parsing and request construction. Total time includes the local server, four pseudo-terminal approvals and file syncs. RSS is from `/usr/bin/time -l`. Published bytes sum four observed checkpoint file lengths and the final snapshot, not physical disk traffic. No model credentials are needed.

For a CPU-only context benchmark run `zig run -O fast src/core/context_bench.zig`. Compare the same workload and compiler on an idle host. The selection and preview medians cover 11 measured batches of 100 scans after warm-up. The paired full-rescan and incremental cases measure 11 batches of 40 five-step turns, including the first selection and four tool continuations. The maximum is the slowest batch mean, not an individual-request percentile. Compare checksums before latency; these are CPU-only selection measurements, not inference speed.

## Streaming checks

`zig build test` runs the core and desktop targets with the required platform libraries. On macOS, run `zig test src/core/chat.zig -framework CFNetwork -framework CoreFoundation -lc` to exercise the core without NanoUI. The core checks use fixed SSE inputs, native proxy policy lookup and loopback HTTP, not a hosted model.

On macOS, run `zig build` followed by `python3 tests/stream_chat.py` from the repository root. The Python standard-library fixture starts a server on an ephemeral loopback port, overrides all three Tanit variables for the child, and drives a running native window through NanoUI playback. It splits a Chinese character across HTTP chunks and keeps the connection open. The test checks the accessibility tree before and after Stop, server-side disconnect, model changes, history, and exactly two POSTs for two sends. The measured interval starts at the first accessibility dump, **before** the scripted tap; it includes playback delays.

Run `python3 tests/settings.py` after `zig build` on an unlocked macOS desktop. It uses temporary homes and loopback services to check narrow search, dirty forms, migration conflicts, multi-model persistence, separate save/activation, isolated probes, two keys, drafts and anonymous restart. Run `python3 tests/discovery.py` for cancellation, redirect refusal and retry. `python3 tests/proxy.py` compares direct and proxy request records, draft isolation, bypass, Basic authentication, restart, rejection, cancellation and a ten-second stalled CONNECT. The fixture never forwards externally. A CONNECT handshake test does not establish successful inference over TLS.

Run `python3 tests/protocols.py` on macOS for isolated Responses and Anthropic Messages fixtures. Check model discovery, probe and chat headers, SSE, tool approval and denial, result IDs, replay after restart, usage, truncation, errors and cancellation. The settings script also creates and reopens both protocol profiles from a narrow window and checks untouched templates. The live-model procedure above targets Chat Completions only; qualify the other protocols separately with explicit authorization.

For native route acceptance, use a controlled static system proxy and an explicitly authorized endpoint. Compare direct, system, manual and bypass logs for discovery, probe and chat. Confirm the destination certificate, no credentials in evidence, no replay after Stop, and no direct retry after denial. Restore host network settings after the test. Record each OS separately.

Run `python3 tests/agent.py` to test split Chat Completions calls against a scripted service. It seeds a temporary project path, exercises separately approved reads, exact edits and creates, checks conflicting changes and compares the resulting file with `git diff` in a disposable repository. Run `python3 tests/files.py` with an unlocked macOS desktop and Git on PATH to check directory navigation, filtered text, binary rejection, draft references and the distinction between staged and unstaged changes. The same scripted turn reads, edits and verifies a file through three independent approvals, then reopens the project to compare the native Git panel to the actual diff. The command cases also check refusal, exit status, output, environment isolation and disappearance of a stopped child PID on macOS. `zig test src/core/command.zig` checks the output cap and timeout after pipe closure on macOS. Check the native directory dialog separately, then repeat with an authorized model on a non-sensitive project. Verify both denial and approval, the actual file bytes in the result, and the final model response.

Run `python3 tests/instructions.py` to check explicit guidance selection, source snapshot isolation and recent projects. `python3 tests/editor.py` uses a disposable document and a macOS file notification to introduce a concurrent edit before Save. Separately exercise the native quit/close dialogs with unsaved text on each OS.

For usage accounting, the standalone core tests exercise a late trailer, an open connection after finish, cancellation and malformed data. The settings fixture compares exact POSTs with and without `stream_options`; the agent fixture checks three distinct tool-step totals and an absent final total. The sessions fixture checks that a reported zero survives restart. These are protocol fixtures, not measurements of a real model.

Run `python3 tests/outcomes.py` to verify that a truncated reply and an HTTP failure remain distinguishable after restart without storing provider error bodies. Run `python3 tests/sessions.py` on macOS to exercise restart, endpoint isolation, expanded send details, whole-turn context pruning, deletion, preference recovery, lock contention, partial replies on exit and corrupt-file protection with an isolated home. Keep the display unlocked and the app visible for time-sensitive native window playback: NanoUI can defer scheduled frames while occluded.

For hands-on verification, repeat the silent-stream scenario with an interactive fixture on each target OS. Stop while the server is silent, confirm the partial reply remains visible, then send again. Also quit during a blocked read. Separately, use an explicitly authorized [model configuration](../README.md#connect-a-model) to verify real streaming, interruption, a follow-up turn, and endpoint errors. Never include credentials or private conversations in logs or screenshots.

## UI checks

Run the [format, build, and test commands](../README.md#development-commands), then capture a scripted text input check:

```sh
zig build run -- --nanoui-snapshot=zig-out/input.png '--nanoui-script=click: 输入消息，点击 + 或键入 / @ 调用命令、技能、MCP 与文件…;type:你好;mods:shift;key:enter;mods:;type:Tanit'
```

Inspect `zig-out/input.png` for focus, layout, and rendering of both Chinese and Latin text. The script targets the actual Simplified Chinese placeholder. It does not exercise an input method's candidate list.

On each target platform, manually check Chinese text composition and candidate selection, window resizing, and shutdown. Verify the app icon in the macOS Dock or Windows taskbar and title bar when testing icon integration. Record native results separately in the [verification log](progress.md).

See the [icon guide](../assets/icons/README.md) for source assets and generation commands.
