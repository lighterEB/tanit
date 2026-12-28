# Development Guide

See the [README](../README.md#build-and-run) for prerequisites and build commands. Follow the [development guidelines](../AGENTS.md) when contributing.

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

Run `zig build -Dheadless=true`, `zig build test-core -Dheadless=true` and `python3 tests/cli.py`. The CLI fixture checks stdin, plain and JSON output, overlapping Messages blocks, project guidance, one-shot tool declarations, wrong-path and write denial, missing files and cancellation of a silent connection. No desktop or external service is used.

Only with authorization to make billable requests, set `TANIT_ENDPOINT`, `TANIT_PROTOCOL`, `TANIT_MODEL` and any required `TANIT_API_KEY` privately. Run `python3 tests/live_cli.py --authorized` once per protocol. The text case lists models and checks a short reply. The tool case sends a synthetic skill and a random marker from a disposable project; it requires one read and two inference requests. Use `--case text` or `--case tool` to isolate failures. Do not include service URLs, credentials or raw responses in reports.

For a CPU-only context benchmark run `zig run -O fast src/core/context_bench.zig`. Compare the same workload and compiler on an idle host. Each median covers 11 measured batches of 100 scans after warm-up. Check the returned-index checksums before comparing latency. This does not measure inference speed.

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
zig build run -- --nanoui-snapshot=zig-out/input.png '--nanoui-script=click:输入消息;type:你好;mods:shift;key:enter;mods:;type:Tanit'
```

Inspect `zig-out/input.png` for focus, layout, and rendering of both Chinese and Latin text. The script targets the actual Simplified Chinese placeholder. It does not exercise an input method's candidate list.

On each target platform, manually check Chinese text composition and candidate selection, window resizing, and shutdown. Verify the app icon in the macOS Dock or Windows taskbar and title bar when testing icon integration. Record native results separately in the [verification log](progress.md).

See the [icon guide](../assets/icons/README.md) for source assets and generation commands.
