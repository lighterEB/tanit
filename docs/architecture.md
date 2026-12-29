# Desktop and Agent Architecture

## M1: streaming chat

The core is independent of NanoUI. It uses Zig's standard library for HTTP, TLS, JSON, and cancellable I/O. The desktop app supplies an allocator and `std.Io` and owns the environment configuration until all requests have stopped.

| Path | Responsibility |
| --- | --- |
| `src/main.zig` | Window and app lifetime, startup configuration, and initial conversation |
| `src/config.zig`, `src/config/storage.zig` | Runtime profiles and startup precedence; secret-free disk schema, migration backup and atomic publication |
| `src/ui/settings.zig` | Settings navigation, profile editing, isolated connection test, and background save |
| `src/ui/workbench.zig` | Responsive sidebar, threads, centered launcher, quick prompts, Markdown timeline, and status messages |
| `src/ui/composer.zig` | Shared model ID popover, multiline input, send and stop controls |
| `src/ui/theme.zig` | Moonstone and Obsidian palettes, NanoUI theme and focus colors |
| `src/core/network.zig`, `src/core/network/proxy.zig` | HTTP and TLS transport; independent route snapshots, bypass policy and platform proxy selection |
| `src/core/chat.zig`, `src/core/job.zig` | Host-facing conversation and history; per-turn worker ownership, updates, approval and cancellation |
| `src/core/calls.zig`, `src/core/agent.zig` | Bounded tool-call assembly, approval sequencing and correlated continuation |
| `src/core/tools/catalog.zig` | Shared model-facing schemas, enabled-tool selection and argument hints for all three protocols |
| `src/core/tools.zig`, `src/core/workspace.zig` | Request validation, per-turn read baselines, execution, bounded text I/O and atomic file replacement |
| `src/core/git.zig`, `src/ui/files.zig` | Background directory/preview loads, local filtering and fixed-argument Git review |
| `src/ui/project.zig` | Directory selection, one-time approval and expandable result records |
| `src/core/instructions.zig`, `src/ui/editor.zig` | Project guidance discovery, editable draft inclusion and local file editing |
| `src/core/provider.zig` | Protocol selection, endpoint validation, request dispatch and Chat Completions chunks |
| `src/core/native.zig`, `src/core/responses.zig`, `src/core/anthropic.zig` | Responses and Messages request encoding, SSE state machines, usage and sequential tool translation |
| `src/core/sse.zig` | SSE event framing independent of network read boundaries |
| `src/core/discovery.zig` | Cancellable same-service model listing; owns URL, credential copy and results until dismissed. Rejects redirects and limits the JSON body to 1 MiB. |

### Headless host

`src/cli.zig` assembles one chat independent of NanoUI. A command argument or a pipe sends a single turn.
An interactive terminal retains the chat and session lock. Explicit project guidance is added once per invocation.

| Under `src/cli/` | Responsibility |
| --- | --- |
| `options.zig` | Parse options and reject incompatible permissions and budgets. |
| `terminal.zig`, `brief.zig` | Handle interactive input, local commands, brief edits and explicit disclosure. |
| `turn.zig`, `approval.zig` | Give each turn a fresh deadline and budget; review operations and acknowledge durable checkpoints. |
| `output.zig` | Match each POST to the message boundary; stream only new text and reuse the JSONL buffer. |
| `session.zig`, `recovery.zig` | Restore and publish snapshots; report recorded writes without executing tools. |

The one-shot read grant is not accepted in a multi-turn terminal. Tool declarations in all adapters and the
execution check use the same enabled set. The host checks each decision separately. A timeout cancels the
terminal read and joins the worker before snapshotting. The CLI does not persist grants.

Optional CLI snapshots bind a protocol-aware endpoint fingerprint, model and canonical project to messages
and outcomes. They share the desktop message-pair validator, not its store. A sidecar lock excludes other
CLI writers. Initial publication is create-only; replacement checks identity, size and timestamps before
atomic rename. An external writer can still race the final rename. Keep session files in a trusted directory.

For persistent CLI runs, the agent publishes each complete tool pair, releases the mutex and waits for a
cancellable acknowledgement. The host saves a temporary `stopped` outcome before acknowledging; the final
save replaces it with the actual outcome. A conflict cancels the worker before continuation. Historical
verification and failed-tool counts remain local metadata, not current permissions or proof of a new check.
Legacy records may lack either field. There is no atomic transaction between a side effect and a checkpoint.
For a stopped last turn, `/status` summarizes successful create/edit pairs, not commands or current disk state.
The report neither opens project files nor sends requests; use a fresh `--require-check` for resumed work.

At the start of a turn, a CLI snapshot of at least 1 MiB selects incremental checkpoints. The stable main file is not rewritten on each tool pair. Atomic 0600 POSIX `.pending` files contain messages and absolute outcomes since that baseline, including earlier interrupted turns. The checkpoint matches the main file's inode, size, change and modification times and message count. These are conflict checks, not authentication. A normal final save streams a complete snapshot through a 32 KiB buffer with the merged checkpoint ID, then removes the matching sidecar. Recovery skips already merged IDs. Each file is bounded, and a live suffix plus its base must fit 32 MiB. Chat owns the restored prefix in an arena until workers join; subsequent messages retain individual ownership. Short histories continue using single-file checkpoints.

The optional CLI brief lives on the main snapshot, never in a checkpoint suffix. A metadata-only snapshot requires a brief array and cannot have a merge ID or suffix. Restored entries are copied out of the history arena for independent mutation. Explicit disclosure copies message descriptors into the job arena and prefixes only the current wire message before context selection. The combined input must fit; local message content, grants and verification state are unchanged. JSONL `start.brief_bytes` measures the rendered prefix, not tokens.

The first request borrows the selected suffix. Only a tool continuation needs a mutable transcript. Its window adds the encoded length of each new pair and subtracts complete older turns until the fixed budget fits. The start remains an absolute history index. No cache spans turns.

`Chat.waitForUpdate` waits for streamed output, an approval request, a published tool pair or completion under one deadline; the desktop retains non-blocking `poll`. The CLI has no ambient project permission. A supplied read grant narrows the advertised tool schema to one exact path. The core validates the parsed request against the grant before asking the host and removes the tool on continuation. A failed read terminates the CLI turn rather than claiming a successful result. Explicit project instructions and skills contribute text only.

Messages adapters track overlapping thinking, text and tool blocks by index. Thinking and signature payloads are not emitted as assistant text. A second tool call, an unclosed block or a delta for the wrong block cannot enter the approval loop.

### Request and response

Each worker snapshots the protocol and model. Chat Completions uses `messages`; Responses uses `input` with `store: false`; Anthropic Messages uses `messages` and a 4096-token output limit. Discovery and inference share the configured proxy path and protocol-specific headers. One connection per inference step, no redirects or automatic retries. Responses and Chat use optional Bearer authorization; Messages uses an optional `x-api-key` and an API version. Existing Chat fingerprints are unchanged. Other protocols bind the protocol as well as the endpoint, preventing cross-protocol history replay. Error messages do not echo response bodies or credentials.

SSE data lines are assembled before decoding JSON, including when a UTF-8 character spans HTTP chunks. The parser accepts LF and CRLF, skips comments, and limits each line and event to 1 MiB. For Chat, only the first choice is displayed; `finish_reason: stop` or `[DONE]` ends a nonempty reply. Responses uses `response.completed`; Messages requires a supported stop reason followed by `message_stop`. Native function calls and results use `call_id` or `tool_use_id` while sharing the single-call approval loop. A length limit, unsupported finish reason, provider error, invalid event or premature EOF is not a normal completion.

### Stream accounting

Only Chat profiles with `include_usage` enabled send `stream_options.include_usage`. The Chat parser waits up to one second for a missing usage trailer. Responses reads final response usage; Messages combines start and delta counters, including reported cache input. Totals may be summed from reported input and output counts. The worker attaches counts to each sequential POST; earlier snapshots default to unknown usage. No tokenizer or cost estimate is implied.

An optional turn output budget consumes each completed request's reported output, not input or local byte estimates. Messages start counts are provisional; only later output usage is used. A missing count or a count exceeding the requested limit stops continuation before another operation. A required verification command is an exact match against an independently approved shell request; only exit zero passes. Other shell calls or write attempts invalidate it. The final response is not itself evidence of success.

### Tool loop

`src/core/context.zig` counts serialized message bytes and selects the latest contiguous suffix starting at a user message for each inference step. No tool pair is split. Each profile carries a 32, 128 (default) or 512 KiB byte limit on encoded messages, not the full request or token count. The composer reserves space for the draft and previews omissions. The worker takes a snapshot of the budget and applies it again after each tool result. An oversized current turn stops before the next network write. After a complete request body write, the worker publishes a half-open message range, byte count, model ID, host/port and tool flag. This records a local send, not server acceptance. The UI resolves the original URL only while the current profile matches the thread fingerprint. Session records refer to immutable messages rather than duplicating prompt text, credentials or URL paths.

The worker accepts one function call at a time. Each send snapshots its operation budget (desktop four, CLI zero to sixteen). Zero disables declaration and execution. A consecutive identical failed request stops before another approval; successful operations reset the guard. A CLI batch is a single correlated `read_files` call with two to four individually approved and charged paths. The same bounded concurrent reader serves explicitly attached files without providing edit authority. Other tools stay serial. Incomplete calls and duplicate IDs within a turn never execute.

With CLI `--compact-results`, when older turns cannot free enough space, rebuild the outbound current turn from its original tool pairs. Reserve the user message, assistant calls and small results before sharing space among larger results. Mark omitted UTF-8 bytes and retain the full local transcript. `compacted_results` counts affected results per JSONL request. The budget applies to canonical encoded messages, not the protocol-specific HTTP body.

Edits require an approved read of that path in this turn, one nonempty unique match, a writable regular file with a single link and the same bytes immediately before replacement. A save consumes that path's baseline; commands invalidate all baselines. No multi-file transaction or rollback is promised. Creates use atomic no-clobber publication. Writes exclude `.git` components. Atomic replacement is not compare-and-swap: external writers can still race the final rename and extended attributes are not preserved. Use trusted projects only.

The file panel owns its load inputs and results independently of the conversation. A worker lists up to 2,048 entries, previews up to 64 KiB, or invokes Git with a minimal environment and bounded output. The view limits line rendering to 1,000 matches. Review is user-initiated and does not stage files or send Git output. Git can consult repository-local configuration; this is not a sandbox.

Recent projects are derived from retained conversations, ordered by last selection and deduplicated by exact path. Selecting one binds the current empty conversation, never another thread's history. Project instructions (`AGENTS.md`), design guidance (`DESIGN.md`) and skill documents use explicit local discovery and preview. Only the selected snapshot is appended to the user draft; it cannot change tool permissions or trigger execution. No implicit parent-directory discovery or script loading occurs.

The editor borrows the loaded baseline, owns its text buffer and passes an immutable copy to the save worker. The preview adopts this copy only after the worker completes successfully. Conflicts leave the buffer open. Window-close and app-quit guards ask before discarding unsaved text. Editor buffers are not written to the session file.

`src/core/search.zig` shares the no-follow directory and UTF-8 read routines. Searches use ASCII case-insensitive literal matching, up to 10,000 entries, a 32 MiB scan threshold for accepted text, 100 hits and an approximately 30 KB result threshold. A directory limit or traversal cutoff marks results incomplete. Name-only searches never open file bodies. See the [project guide](../README.md#working-with-a-project) for skipped entries. Local search never sends results; a tool query requires separate approval.

`src/core/command.zig` starts each approved shell in the project directory with a small environment allowlist, not a copy of the application environment. A separate task drains both pipes and waits for exit; the supervisor covers both phases with one deadline. Cancellation terminates the process group on macOS or a Job Object on Windows. The Windows shell starts suspended until attached to the job. Shell commands run with the user's rights and are not restricted by file-tool path checks. Do not approve untrusted scripts. Output becomes part of the conversation, including on later requests.

The job arena owns the transcript and approval paths. The UI drains complete assistant/tool pairs under the same mutex as streamed text. Chat reserves space for the maximum number of pairs before lending its initial history to the worker. Restoring a session checks call/result correlation and does not replay operations. A project path is not a blanket grant. Only use trusted project directories: component checks and no-follow opens are not an OS sandbox.

Settings edit a separate draft. Provider tests use an isolated chat; route tests use an anonymous discovery request with a draft route. Workers snapshot network strings and wipe password copies before release. Direct is the default. Static system proxy selection uses CFNetwork on macOS and WinHTTP configuration on Windows. An HTTP proxy receives absolute-form HTTP requests or a CONNECT handshake before origin TLS. Proxy credentials never enter the tunneled request. No automatic direct fallback. A proxy connection/tunnel timeout is not a model-generation deadline.

Catalog updates require idle chats. A worker publishes a version 2 settings file atomically before the UI replaces borrowed configuration slices. The root record is active or empty, `others` holds independent saved providers, and `models` lists IDs alongside each default `model`. No URL-based merging. A legacy file is copied without overwrite to `settings.json.v1` on first save. A malformed original disables settings writes. Temporary environment profiles are not serialized by network changes. Provider keys and proxy passwords are excluded. Explicit activation changes the default for new work; exact history fingerprints still block mismatched sends. Older session snapshots default to 15-point text and Return to send. See [configuration](../README.md#connect-a-model).

### Ownership and cancellation

The workbench owns a separate chat and draft for each in-memory thread. It shares the model field and polls running requests even when their thread is not selected. Each timeline and composer has a distinct stable widget key. The UI owns the history and the displayed reply. While a job is active, its request borrows immutable history and endpoint configuration and owns a copy of the model ID. The worker copies text out of the per-event JSON allocation into a mutex-protected buffer. The UI uses `tryLock` to drain it, scheduling another frame with NanoUI `frameIn` every 33 ms only while active. No network worker holds a window pointer.

The timeline renders at most 24 user turns per page, including associated assistant and tool records. Older pages do not follow the streaming tail. Page position is transient per thread and does not change request ranges or the durable transcript.

Stop signals a supervisor, which cancels the request task to interrupt blocked socket reads. The UI drains remaining bytes and retains partial assistant text. Shutdown signals all chats, waits for their supervisors, drains partial replies and flushes a final snapshot before freeing configuration.

### Local sessions

`src/core/sessions.zig` holds an exclusive, nonblocking lock on a separate file. It validates a versioned snapshot before restoring and disables writes on load failure. The workbench copies immutable snapshots on change, at most once per half second. A single background worker serializes, syncs and atomically replaces the file. This first implementation favors simple whole-file recovery and deletion over a journal; large histories still incur a full copy. Partial output between checkpoints can be lost on abnormal termination. Session storage is plaintext, not a credential store. Each completed turn records its ending message index, a bounded outcome category and any HTTP failure status separately from model messages. In-flight snapshots recover as stopped, not successful. Older snapshots without these records remain readable; recovery never reissues a request.

The first send binds history to a SHA-256 fingerprint of the exact URL. Chat checks the fingerprint before appending or sending another turn, including after restart. This avoids storing a second copy of the URL but does not authenticate the server. Model changes at the same URL still send history.

## Later milestones (not implemented)

- **M2 — Remaining harness work:** Validate model-specific token budgets and verify tools against a live provider. No multi-agent orchestration.
- **M3 — Remaining local work:** Verify native file changes and child-process cancellation on Windows and repeat hands-on checks on macOS.

Full editor integration and a separately embedded browser are future desktop features. The main interface remains native NanoUI. See the [design guide](design.md) for the target visual specification and interactive reference prototype.
