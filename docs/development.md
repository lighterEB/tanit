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

### CLI runtime checks

Run `python3 tests/cli_runtime.py` on POSIX after building the CLI. It drives a pseudo-terminal with a loopback
model and real Git state. Check task and session grants, mixed-source batch decisions, exact check confirmation,
revocation, restart, restored task evidence, skill conflicts and one-turn disclosure. The process scenario uses a
loopback-only listener and a real descendant. Explicit stop, deadline expiry and normal CLI exit must remove
both processes. Stop and timeout are checked before closing the CLI so exit cleanup cannot mask a leak.
The three-module rename kills the CLI at the second edit prompt, modifies a previously read file externally,
then reopens with a 32 KiB context. Ordinary continuation must refuse before POST. Compact continuation must
retain the goal without copying the original large read, reject a stale edit and require new approvals. Compare
the Git diff, file contents and persisted outcomes, then rerun the unchanged checker independently.
Run `python3 tests/cli_agents.py` and `python3 tests/cli_policy.py` with the headless binary for profile writes,
role ceilings, isolated prompt overlays, serialized request limits and usage. `python3 tests/mcp_http.py` uses a
loopback peer to check HTTP approval, bearer isolation, session teardown, JSON, chunked SSE and failure paths.
Use an isolated HOME on macOS or APPDATA on Windows for credential checks.
On macOS, `zig test src/cli.zig -framework CFNetwork -framework CoreFoundation -lc` exercises the CLI-specific
skill and baseline modules. Local fixtures are not evidence of provider availability or Windows cleanup.

Run `python3 tests/read_ablation.py --report NEW_PATH` for a local three-arm CLI replay. Only with permission for up to 18 billable requests, add `--live --authorized` with an HTTPS Chat Completions endpoint and model. The relay checks the one-file grant, tool result and call ID, rotates ABC/BCA/CAB across three paths, fixes temperature at zero and checks the CLI's 1,024-token per-request limit. A keeps the original messages; B adds a short system instruction; C also sends successful reads as `OK: <text>`. The relay buffers SSE; timings include process startup, not streaming latency. The report records counts and outcome classes, not file contents or model text. Treat each run as a small paired experiment, not a model score.

On macOS, build matched CLI binaries with `zig build -Dheadless=true -Doptimize=ReleaseFast --prefix PREFIX` and run `python3 tests/session_bench.py BASE/bin/tanit CANDIDATE/bin/tanit`. For 10, 480, 512 and 2,048 prior turns the fixture alternates binaries, discards one warm-up, and reports five-sample medians. The middle cases bracket the 1 MiB incremental threshold. First POST includes launch, parsing and request construction. Total time includes the local server, four pseudo-terminal approvals and file syncs. RSS is from `/usr/bin/time -l`. Sample the current suffix or main file before each approval, on the next POST and at exit. Count changed file identities only; exclude the seed. Published bytes are logical file lengths, not physical disk traffic. No model credentials are needed.

For a CPU-only context benchmark run `zig run -O fast src/core/context_bench.zig`. Compare the same workload and compiler on an idle host. The selection and preview medians cover 11 measured batches of 100 scans after warm-up. The paired full-rescan and incremental cases measure 11 batches of 40 five-step turns, including the first selection and four tool continuations. The maximum is the slowest batch mean, not an individual-request percentile. Compare checksums before latency; these are CPU-only selection measurements, not inference speed.

## Streaming checks

`zig build test` runs the core and desktop targets with the required platform libraries. On macOS, run `zig test src/core/chat.zig -framework CFNetwork -framework CoreFoundation -lc` to exercise the core without NanoUI. The core checks use fixed SSE inputs, native proxy policy lookup and loopback HTTP, not a hosted model.

Use isolated profiles, disposable projects and a controlled loopback endpoint for desktop acceptance. Repeat on macOS and Windows. The CLI fixtures and core checks cover transport and tools separately. They do not exercise the native window.

- Stream text across split UTF-8 chunks. Stop during a pause, verify the connection closes and send a follow-up. Check that the partial response survives and that reopening the app sends no requests.
- Cancel a stalled model listing, reject redirects and retry. Check saved profiles, draft isolation, endpoint changes and credential storage after restart. Distinguish truncation from HTTP errors without persisting private error bodies. Check reported zero usage separately from missing usage.
- For Chat Completions, Responses and Messages, compare tool arguments, approvals, result IDs and request counts with the server log. Deny an edit and confirm no write, then approve a scoped change and inspect the file and Git diff. Check that stopping a command removes its child processes.
- Check file navigation, binary rejection, filtered search, staged and unstaged changes and path-only references. Preview project guidance and verify only selected text enters the draft. Edit the source externally before saving and confirm the conflict preserves both the draft and the external change.
- With an explicitly authorized endpoint, compare direct, system, manual and bypass routes for discovery, probes and chat. Verify the destination certificate, credential isolation and no direct retry after denial. Restore host network settings afterward.

For hands-on verification, repeat the silent-stream scenario with an interactive fixture on each target OS. Stop while the server is silent, confirm the partial reply remains visible, then send again. Also quit during a blocked read. Separately, use an explicitly authorized [model configuration](../README.md#connect-a-model) to verify real streaming, interruption, a follow-up turn, and endpoint errors. Never include credentials or private conversations in logs or screenshots.

## UI checks

Push and pull request CI runs `zig build test -Dui-playback=false`. It checks input and send behavior, authorization choices, model selection, language switching, search and session recovery alongside the core and CLI suites. Keep assertions about what users can do and what survives restart in this path. Prefer keyboard commands, accessibility actions and saved results. Use catalog keys for localized controls and pin the fixture locale. Keep exact strings for user content and protocol values.

Run `zig build test` or start CI manually to include `src/ui_playback.zig`. This also exercises specific navigation paths, pointer interaction, scrolling and geometry. Use it when changing those surfaces. A failed interaction needs investigation before changing a selector or expected result. Keep failures visible. `zig build compile-tests` builds the full suite without running it.

After `zig build` and `zig build package`, `tests/package.py` uses NanoUI shortcuts to create an unsent draft and continue editing it in the packaged app. It verifies that an unknown language preference falls back to automatic, the draft survives and nothing is sent. Language switching and preference persistence are covered by the Zig suite.

Capture screenshots on demand with NanoUI. Use a disposable profile without credentials. For example, on macOS from a clean shell:

```sh
profile=$(mktemp -d)
HOME="$profile" TANIT_UI_LANGUAGE=en zig-out/bin/tanit-desktop --nanoui-snapshot=zig-out/english.png
HOME="$profile" TANIT_UI_LANGUAGE=zh-CN zig-out/bin/tanit-desktop --nanoui-dark --nanoui-snapshot=zig-out/chinese-dark.png
```

On Windows, set `APPDATA` to the disposable directory and use `zig-out/bin/tanit-desktop.exe`. Inspect the changed surfaces in both themes and languages. Check system detection separately with `TANIT_UI_LANGUAGE` unset. Use `--nanoui-script` with a snapshot for offscreen input or `--nanoui-play` on macOS for real-window playback.

On each target platform, manually check Chinese text composition and candidate selection, window resizing, and shutdown. Verify the app icon in the macOS Dock or Windows taskbar and title bar when testing icon integration. Record native results separately in the [verification log](progress.md).

See the [icon guide](../assets/icons/README.md) for source assets and generation commands.
