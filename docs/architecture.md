# Desktop and Agent Architecture

## M1: streaming chat

The core is independent of NanoUI. It uses Zig's standard library for HTTP, TLS, JSON, and cancellable I/O. The desktop app supplies an allocator and `std.Io` and owns the environment configuration until all requests have stopped.

| Path | Responsibility |
| --- | --- |
| `src/main.zig` | Window and app lifetime, startup configuration, and initial conversation |
| `src/config.zig`, `src/config/storage.zig` | Runtime profiles and startup precedence; secret-free disk schema, migration backup and atomic publication |
| `src/ui/settings.zig` | Settings navigation, profile editing, isolated connection test, and background save |
| `src/ui/workbench.zig`, `src/ui/runtime_panel.zig` | Responsive sidebar, threads, centered launcher, quick prompts, Markdown timeline, recovery/continuation bar, status messages and right-hand workflow panel (Roles, Skills, MCP, Background Tasks, Workspace Changes). |
| `src/ui/composer.zig` | Shared model ID popover, multiline input, send and stop controls |
| `src/ui/theme.zig` | Moonstone and Obsidian palettes, NanoUI theme and focus colors |
| `src/core/network.zig`, `src/core/network/proxy.zig` | HTTP and TLS transport; independent route snapshots, bypass policy and platform proxy selection |
| `src/core/chat.zig`, `src/core/job.zig` | Host-facing conversation and history; per-turn worker ownership, updates, approval and cancellation |
| `src/core/calls.zig`, `src/core/agent.zig` | Bounded tool-call assembly, approval sequencing and correlated continuation |
| `src/core/tools/registry.zig`, `src/core/tools/catalog.zig` | Static wire names and capability groups, per-request tool eligibility, invocation checks and schemas for all three protocols |
| `src/core/context/builder.zig`, `src/core/context/evidence.zig` | Persisted input, transient brief overlays and overflow-only references to duplicate or superseded file evidence |
| `src/core/tools.zig`, `src/core/workspace.zig` | Request validation, per-turn read baselines, execution, bounded text I/O and atomic file replacement |
| `src/core/git.zig`, `src/ui/files.zig` | Background directory/preview loads, local filtering and fixed-argument Git review |
| `src/ui/project.zig` | Directory selection, one-time approval and expandable result records |
| `src/core/instructions.zig`, `src/ui/editor.zig` | Project guidance discovery, editable draft inclusion and local file editing |
| `src/core/provider.zig` | Protocol selection, endpoint validation, request dispatch and Chat Completions chunks |
| `src/core/native.zig`, `src/core/responses.zig`, `src/core/anthropic.zig`, `src/core/gemini.zig` | Responses, Messages and Gemini request encoding, SSE state machines, usage and sequential tool translation |
| `src/core/sse.zig` | SSE event framing independent of network read boundaries |
| `src/core/discovery.zig` | Cancellable same-service model listing; owns URL, credential copy and results until dismissed. Rejects redirects and limits the JSON body to 1 MiB. |

### Host-agnostic runtime (`src/runtime.zig`, `src/runtime/`)

`src/runtime/` sits between the primitive modules in `src/core/` and the thin hosts in `src/cli/` and `src/ui/`.
It contains no `File.stdin`/`File.stdout`/`File.stderr` access, no NanoUI imports, and no CLI argument parsing.
Shared user-configuration directory names relative to `HOME` live in `src/core/paths.zig`.

| Module | Responsibility |
| --- | --- |
| `src/runtime.zig` | Umbrella module re-exporting runtime APIs and core workflow primitives for hosts and tests. |
| `runtime/turn.zig` | Turn execution loop offering both non-blocking `Runner` (`start`/`poll`/`decide`/`cancel`/`checkpointSaved`) and blocking `run`, emitting structured `Event` values and delegating approvals through `Host`/`EventSink`. |
| `runtime/controller.zig` | Per-thread runtime facade owning permissions, skills, tracking, brief, optional background `Manager`, MCP connection jobs, async workspace baselines and `Turn.Runner`. |
| `runtime/store.zig` | Desktop multi-thread session store (`sessions.json`) sharing `core/session.zig` validation, persisting optional `role`/`brief`/`changes` without restoring grants, and flushing urgent tool-pair/turn-end checkpoints immediately. |
| `runtime/workflow.zig` | Load user instructions, role constraints, directory guidance, model policy and literal templates; map shared errors to stable translation keys. The CLI renders these in Simplified Chinese regardless of desktop preferences. |
| `runtime/session.zig` | Persistent snapshot locking, create-only/atomic publication and incremental `.pending` checkpoints. |
| `runtime/brief.zig`, `runtime/handoff.zig` | User-authored task brief entries/excerpts and bounded wire-only continuation handoffs. |
| `runtime/skills.zig`, `runtime/agents.zig`, `runtime/mcp.zig` | Session skill switches/queues, user role CRUD without symlink traversal, and MCP config/connection lifecycle. |
| `runtime/recovery.zig`, `runtime/changes.zig` | Structured paused-task write inspection, disk comparison and workspace baseline drift analysis. |

### Desktop language

`src/i18n.zig` derives keys from paired static entries in `src/i18n/strings.zig`. A missing or empty translation fails compilation. `fmt` selects a language branch with a compile-time format string for NanoUI. The workbench selects its resolved locale on the UI thread at frame entry. Cached notices and tool status labels retain keys, not rendered strings. Background jobs expose typed states and separate output streams; the UI does not parse translated text.

`runtime.Store` saves the preference (`auto`, `en`, `zh-CN`) alongside appearance in `sessions.json`. Missing or unknown values select `auto`. The host resolves the first macOS preferred language or Windows UI language at startup, then tries `LC_ALL`, `LC_MESSAGES`, `LANG` if the OS query is unavailable. Chinese maps to Simplified Chinese; other languages fall back to English. Explicit selection takes precedence. A language change does not save provider drafts or change model, tool or CLI payloads.

### Headless host

`src/cli.zig` is a thin console host over `src/runtime/`. A command argument or a pipe sends a single turn.
An interactive terminal retains the chat and session lock. Explicit project guidance is added once per invocation.

| Under `src/cli/` | Responsibility |
| --- | --- |
| `options.zig` | Parse CLI flags and reject incompatible permissions and budgets. |
| `terminal.zig`, `brief.zig`, `review.zig`, `jobs.zig` | Interactive input loop, slash commands, help text and escaped terminal rendering. |
| `turn.zig`, `approval.zig`, `grants.zig` | Bind `runtime.Turn` to terminal confirmation codes, grant commands and `Output`. |
| `output.zig` | Format `runtime.Turn.Event` streams as plain text, JSON or JSONL and print HTTP/timeout diagnostics. |
| `agents.zig`, `skills.zig`, `mcp.zig`, `workflow.zig`, `recovery.zig`, `changes.zig`, `credentials.zig` | Thin CLI argument/TTY/stderr adapters delegating state and logic to `src/runtime/` and `src/core/`. |

The one-shot read grant is not accepted in a multi-turn terminal. Tool declarations in all adapters and the
execution check use the same enabled set. The host checks each decision separately. A timeout cancels the
terminal read and joins the worker before snapshotting. The CLI does not persist grants.

- `core/permissions.zig` holds at most 64 session-local entries. The canonical root and original task message
  offset scope matches after catalog validation. Directory grants include the trailing separator; exact checks
  match only foreground commands. Per-path decisions remain chargeable. No project or skill can install grants.
- `core/command/manager.zig` owns job records, command copies, event-driven completion and bounded pipe captures
  outside the request arena. The CLI joins inference before manager teardown. Job IDs are session-local; model
  access additionally checks the originating task. Output is a separate operation. Background work does not
  satisfy a foreground check; concurrent work makes its result stale. Completion notices do not include output.
- `core/changes.zig` takes an opt-in metadata snapshot for each new goal. `runtime/changes.zig` (`Tracking`) swaps the new arena
  into the session only after a send starts. Both checkpoint formats carry the latest baseline. `/changes`
  compares recorded reads and writes with disk without granting access or inferring authorship from Git status.
  A baseline holds at most 256 entries and 32 KiB of path names. `/changes` inspects the newest 512 messages in
  the current task. Git tracking requires a real `.git` directory at the selected root and refuses unsafe local
  filters/includes and linked worktrees. Non-Git metadata sampling can miss changes that preserve size and mtime.
  Missing or truncated evidence is never proof of a clean tree.
- `core/skills.zig` resolves project and user skills, requiring qualified names on collisions. `runtime/skills.zig`
  holds session-only switches and explicit, one-turn resource snapshots (`cli/skills.zig` adapts terminal output and commands). The context overlay is never stored
  as part of the user prompt. Model replies and tools may independently reproduce or disclose selected content.

Optional CLI snapshots store the last connection and model alongside messages and outcomes. The role and canonical project stay fixed. A changed service requires explicit transfer consent. The first checkpoint after changing connections or models writes a full snapshot to keep the routing information current. They share `src/core/session.zig` with the desktop for turn outcomes, absolute boundaries and message-pair validation,
not the disk store. Desktop snapshots can contain legacy history or an active tail; CLI snapshots and incremental
suffixes require complete turn coverage. A sidecar lock excludes other
CLI writers. Initial publication is create-only; replacement checks identity, size and timestamps before
atomic rename. An external writer can still race the final rename. Keep session files in a trusted directory.

For persistent CLI runs, the agent publishes each complete tool pair, releases the mutex and waits for a
cancellable acknowledgement. The host saves a temporary `stopped` outcome before acknowledging; the final
save replaces it with the actual outcome. A conflict cancels the worker before continuation. Historical
verification and failed-tool counts remain local metadata, not current permissions or proof of a new check.
Legacy records may lack either field. There is no atomic transaction between a side effect and a checkpoint.
For a paused task, `/status` summarizes recorded writes among its most recent 64 tool pairs, not current disk state.
An optional `pause` distinguishes request and output exhaustion from interruption. A `continued` flag links explicit
`/continue` turns to their predecessor, including provisional checkpoints. The CLI checks the original turn boundary
before sending. The worker stops before another POST if window pruning would discard that task. A new turn creates
fresh per-turn budgets, approvals, file baselines and verification state. `core/task.zig` tracks cumulative caps
and counts from the pre-turn base plus recorded requests and individual approval decisions. Final outcomes and
provisional checkpoints share the same accounting. The blocking CLI also publishes a stopped checkpoint before
each manual tool prompt. This adds a write but preserves the completed request, reported usage and required-check
state without recording an undecided tool as executed. An incremental suffix ending in the initial user message
requires `awaiting_first_tool` and a nonzero task request count. Older tool-ending suffixes need no marker.
A checkpoint cannot count a later in-flight request or time spent waiting after publication.
`/continue --compact` uses the original goal and bounded operation metadata as wire-only context instead of replaying
previous messages. It preserves absolute message indices, local history and the new turn's complete tool pairs.
The report neither opens project files nor sends requests. Only `/status --check-files` reads the bound project through the workspace reader. For each path it compares the last saved creation or an exact replacement reconstructed from a prior single or batch read. An intervening command, missing baseline or malformed batch prevents reconstruction. These comparisons neither grant tools nor refresh edit baselines; use a fresh `--require-check` for resumed work.

At the start of a turn, a CLI snapshot of at least 256 KiB selects incremental checkpoints. The stable main file is not rewritten on each tool pair. Atomic 0600 POSIX `.pending` files contain messages and absolute outcomes since that baseline, including earlier interrupted turns. The checkpoint matches the main file's inode, size, change and modification times and message count. These are conflict checks, not authentication. A normal final save streams a complete snapshot through a 32 KiB buffer with the merged checkpoint ID, then removes the matching sidecar. Recovery skips already merged IDs. Each file is bounded, and a live suffix plus its base must fit 32 MiB. Chat owns the restored prefix in an arena until workers join; subsequent messages retain individual ownership. Short histories continue using single-file checkpoints.

The optional CLI brief lives on the main snapshot, never in a checkpoint suffix. A metadata-only snapshot requires a brief array and cannot have a merge ID or suffix. Restored entries are copied out of the history arena for independent mutation. Explicit disclosure copies message descriptors into the job arena and prefixes only the current wire message before context selection. The combined input must fit; local message content, grants and verification state are unchanged. JSONL `start.brief_bytes` measures the rendered prefix, not tokens.

The first request borrows the selected suffix. Only a tool continuation needs a mutable transcript. Its window adds the encoded length of each new pair and subtracts complete older turns until the fixed budget fits. The start remains an absolute history index. No cache spans turns.

`Chat.waitForUpdate` waits for streamed output, an approval request, a published tool pair or completion under one deadline; the desktop retains non-blocking `poll`. The CLI has no ambient project permission. A supplied read grant narrows the advertised tool schema to one exact path. The core validates the parsed request against the grant before asking the host and removes the tool on continuation. A failed read terminates the CLI turn rather than claiming a successful result. Explicit project instructions and skills contribute text only.

Messages adapters track overlapping thinking, text and tool blocks by index. Thinking and signature payloads are not emitted as assistant text. An unclosed block or a delta for the wrong block cannot enter the approval loop.

### Local workflow boundaries

`core/profiles.zig` and `core/guidance.zig` load explicitly selected user profiles and directory guidance. `runtime/workflow.zig`
checks role capabilities before constructing the transient context overlay. Role names, not instruction text, are
bound to saved CLI sessions. The runtime applies role limits to explicit task budgets or the prior continuation limits. The desktop does not expose a tool-count setting. Foreground work has no cumulative call cap. Role limits, approval decisions, cancellation and context budgets still apply.
Qualified skill names restrict selection, not discovery permissions. User guidance, role, directory guidance,
first-turn literal template and skill form an ordered overlay, not a saved user message.

`core/model_policy.zig` checks the exact endpoint, protocol and model without changing routing. The provider
checks serialized request bytes before I/O. Token capacity is declared, not measured. Cache and reasoning
counters are optional breakdowns and are not added to token totals. The CLI keeps per-model credentials in the user directory, keyed by the length-framed endpoint, model and protocol. Desktop credentials use a separate file keyed by endpoint and protocol. No session stores the key.

The executable or URL and tool allowlist come only from the user's selected MCP config. HTTP uses the shared
network policy with a dedicated bearer reference, never provider authentication. JSON and SSE responses are
bounded and correlated. A session ID stays in memory for subsequent requests and best-effort DELETE.
`runtime/mcp.zig` owns config loading and connection lifetime, `cli/mcp.zig` handles terminal confirmation, and `core/mcp.zig` owns the process group, pipe framing, request correlation
and deadline. Calls run serially on the worker. The CLI joins active work before releasing the client. MCP uses the
existing command-side invalidation and cost boundary, but its eligibility is independent of shell access. Check grants
never approve MCP. Only the intersection of configured and advertised names reaches the model via `mcp_call`.
The desktop retains the connection configuration until the client closes. A tools list change notification
during a call triggers a filtered refresh before the next operation. Refresh failure closes the connection
without replaying the completed operation.

For persistent CLI turns, a published tool pair blocks the next request until the host saves the checkpoint.
On shutdown the host sets the stop flag and wakes that barrier under the publication mutex. The worker still
publishes a canceled result for the final save, but cannot mistake shutdown for an acknowledgment and continue.

The worker publishes a single atomic phase code. The host samples it before timeout cancellation; no message,
credentials or tool arguments are required. A connection failure and a turn deadline are distinct outcomes.

### Request and response

Each worker snapshots the protocol and model. Chat Completions uses `messages`; Responses uses `input` with `store: false`; Anthropic Messages uses `messages` and a 4096-token output limit. Gemini discovers models at `/v1beta/models` and sends `contents` to `:streamGenerateContent?alt=sse` with optional `x-goog-api-key`. Discovery and inference share the configured proxy path and protocol-specific headers. The desktop retries a refused connection, unreachable network or failed proxy connection once after 500 ms before sending the POST. It keeps the same route and never replays a sent request. A 180-second wait without model events pauses desktop inference. Tool execution and approval waits are excluded. Responses and Chat use optional Bearer authorization; Messages uses an optional `x-api-key` and an API version. Existing Chat fingerprints are unchanged. Switching adapters on the same service preserves the canonical history. Error messages do not echo response bodies or credentials.

SSE data lines are assembled before decoding JSON, including when a UTF-8 character spans HTTP chunks. The parser accepts LF and CRLF, skips comments, and limits each line and event to 1 MiB. For Chat, only the first choice is displayed; `finish_reason: stop` or `[DONE]` ends a nonempty reply. Responses uses `response.completed`; Messages requires a supported stop reason followed by `message_stop`. Gemini requires a STOP finish, preserves thought signatures and regroups parallel calls and responses for replay. A length limit, unsupported finish reason, provider error, invalid event or premature EOF is not a normal completion.

### Stream accounting

Only Chat profiles with `include_usage` enabled send `stream_options.include_usage`. The Chat parser waits up to one second for a missing usage trailer. Gemini reads usageMetadata including thought tokens. Responses reads final response usage; Messages combines start and delta counters, including reported cache input. Totals may be summed from reported input and output counts. The worker attaches counts to each sequential POST; earlier snapshots default to unknown usage. No tokenizer or cost estimate is implied.

An optional turn output budget consumes each completed request's reported output, not input or local byte estimates. Messages start counts are provisional; only later output usage is used. A missing count or a count exceeding the requested limit stops continuation before another operation. A required verification command is an exact match against an independently approved shell request; only exit zero passes. Other shell calls or write attempts invalidate it. The final response is not itself evidence of success.

### Tool loop

Web search uses Bing (cn.bing.com) unless an explicit `TANIT_SEARCH_URL` is configured. Queries go to the selected destination only. Page reads pin a public address and verify the original TLS hostname. For direct connections only, if no public IP is available, the client accepts a synthetic 198.18.0.0/15 address only when the local resolver also returns distinct synthetic addresses for example.com and example.org. This heuristic depends on the local resolver and does not authenticate the network.

Desktop approval mode belongs to the current chat and project. Ask each time is the default. Auto-approve allows offline JavaScript, local time queries, reads and searches, including sending their results to the model. Full access requires confirmation and covers all enabled operations, including unsandboxed commands and MCP. The runner evaluates the mode when each validated operation arrives. A pending prompt still requires a decision. Switching modes clears scoped grants. Each desktop thread saves its approval mode and restores it after restart for the same tool root. Scoped grants and pending decisions are never restored. Project changes, new chats, forks and older snapshots without a saved mode default to Ask each time. Tool eligibility, role restrictions, budgets and CLI grants remain independent.

`src/core/context.zig` counts serialized message bytes and selects the latest contiguous suffix starting at a user message for each inference step. No tool pair is split. Each profile carries a configurable byte limit (512 KiB by default) on encoded messages, not the full request or token count. The composer reserves space for the draft and previews omissions. The worker takes a snapshot of the budget and applies it again after each tool result. An oversized current turn stops before the next network write. After a complete request body write, the worker publishes a half-open message range, byte count, model ID, host/port and tool flag. This records a local send, not server acceptance. The UI resolves the original URL only while the current profile matches the thread fingerprint. Session records refer to immutable messages rather than duplicating prompt text, credentials or URL paths.

The desktop uses the same tool catalog for project and ordinary chats. An ordinary chat stores a random directory ID in the session. The host resolves it under the local Tanit data directory. Workers create that directory for approved filesystem and command operations or a local MCP connection. The local clock and pure JavaScript tools need no directory. Binding a project changes the tool root and resets grants.

Chat Completions, Responses, Messages and Gemini share a tool call builder. Protocol adapters map their stream indices to slots and verify protocol-specific completion events. The builder orders the calls by index and validates arguments and unique call IDs before returning the batch. The worker checks IDs and the full operation cost of the batch, including each read path, then processes each call in order with its own approval and result. New adapters should return the same batch and keep execution and approvals in the worker. A single response may contain up to 16 calls. The CLI independently limits operations per turn to 0–16 (default 4). Zero disables tools.

The desktop compares the last 15 normalized requests and their results for cycles of one to three calls. Three identical cycles prompt the model to change approach. Five pause the turn after publishing the last result. Successful file writes and polling a running job reset detection. A repeated failed command or write stops before another approval. An unconfirmed outcome pauses immediately. Denial and cancellation stop the remaining batch. Text that starts with the DSML call marker is never executed.

`list_dir` uses the read capability and lists one directory, with `.` for the root. `run_program` passes a program and argument array directly to the OS. It shares the unsandboxed command permission, timeout, process cleanup and edit baseline invalidation with `run_command`. Reserve the latter for native shell syntax.

`run_js` requires the `js` capability. The CLI and desktop launch their own executable with `--js-worker` and an empty environment. The child runs synchronous QuickJS-NG without the libc bindings. The parent enforces a five-second deadline. The engine has a 64 MiB heap and 1 MiB stack budget. Logs and the final value share 64 KiB. This limits the JS API and isolates engine failures without providing an OS sandbox.

Optional `read_files` also requires the read capability. A single approval covers the code and all listed paths. The parent reads up to 32 regular files (8 MiB combined) through the workspace path checks and sends the code and snapshots over stdin. `tanit.readText` accepts UTF-8 and `tanit.readBytes` returns an independent byte array. Neither grants an edit baseline. Changes still require the normal file tools.

CLI `read_files` uses one correlated call with two to four individually
approved and charged paths. Explicit attachments use the same concurrent reader without granting edit authority.
Other tools stay serial. Incomplete calls and duplicate IDs within a turn never execute. With `--require-repro`,
only the approved check is eligible until it exits 1. A later successful check is still mandatory.

On desktop and with CLI `--compact-results`, new turns can excerpt successful historical tool results if doing so
retains more whole turns. Continuations preserve their required history. When older turns cannot free enough space, rebuild the outbound current turn from its original tool pairs. Reserve the user message, assistant calls and small results before sharing space among larger results. Mark omitted UTF-8 bytes and retain the full local transcript. `compacted_results` counts affected results per JSONL request. The budget applies to canonical encoded messages, not the protocol-specific HTTP body.

For tracked desktop turns, baseline capture starts after dispatch and gates approval while streaming
and cancellation remain active. Background reviews own a snapshot of the latest task evidence.

Edits require an approved read of that path in this turn, one nonempty unique match, a writable regular file with a single link and the same bytes immediately before replacement. A save consumes that path's baseline; commands invalidate all baselines. No multi-file transaction or rollback is promised. Creates use atomic no-clobber publication. Writes exclude `.git` components. Atomic replacement is not compare-and-swap: external writers can still race the final rename and extended attributes are not preserved. Use trusted projects only.
CLI multi-edits match all 2–8 original spans independently before one save. A line-range read of up to 64 KiB
from a file up to 4 MiB invalidates that path's baseline, even if the selected lines cover the entire file.

The file panel owns its load inputs and results independently of the conversation. A worker lists up to 2,048 entries, previews up to 64 KiB, or invokes Git with a minimal environment and bounded output. The view limits line rendering to 1,000 matches. Review is user-initiated and does not stage files or send Git output. Git can consult repository-local configuration; this is not a sandbox.

Recent projects are derived from retained conversations, ordered by last selection and deduplicated by exact path. Selecting one binds the current empty conversation, never another thread's history. Project instructions (`AGENTS.md`), design guidance (`DESIGN.md`) and skill documents use explicit local discovery and preview. Only the selected snapshot is appended to the user draft; it cannot change tool permissions or trigger execution. No implicit parent-directory discovery or script loading occurs.

The editor borrows the loaded baseline, owns its text buffer and passes an immutable copy to the save worker. The preview adopts this copy only after the worker completes successfully. Conflicts leave the buffer open. Window-close and app-quit guards ask before discarding unsaved text. Editor buffers are not written to the session file.

`src/core/search.zig` shares the no-follow directory and UTF-8 read routines. Searches use ASCII case-insensitive literal matching, up to 10,000 entries, a 32 MiB scan threshold for accepted text, 100 hits and an approximately 30 KB result threshold. A directory limit or traversal cutoff marks results incomplete. Name-only searches never open file bodies. See the [project guide](../README.md#working-with-a-project) for skipped entries. Local search keeps results on the device. Tool queries follow the active approval policy.

`src/core/command.zig` starts each approved shell in the project directory with a small environment allowlist, not a copy of the application environment. A separate task drains both pipes and waits for exit; the supervisor covers both phases with one deadline. Cancellation terminates the process group on macOS or a Job Object on Windows. The Windows shell starts suspended until attached to the job. Shell commands run with the user's rights and are not restricted by file-tool path checks. Do not approve untrusted scripts. Output becomes part of the conversation, including on later requests.

The job arena owns the transcript and approval paths. The UI drains complete assistant/tool pairs under the same mutex as streamed text. The worker copies message descriptors while borrowing immutable payloads. It grows request and pair storage under lock before sending or approving a batch. Restoring a session checks call/result correlation and does not replay operations. A project path is not a blanket grant. Only use trusted project directories: component checks and no-follow opens are not an OS sandbox.

Settings edit a separate draft. Provider tests use an isolated chat; route tests use an anonymous discovery request with a draft route. Workers snapshot network strings and wipe password copies before release. Direct is the default. Static system proxy selection uses CFNetwork on macOS and WinHTTP configuration on Windows. An HTTP proxy receives absolute-form HTTP requests or a CONNECT handshake before origin TLS. Proxy credentials never enter the tunneled request. No automatic direct fallback. A proxy connection/tunnel timeout is not a model-generation deadline.

Catalog updates require idle chats. A worker publishes a version 2 settings file atomically before the UI replaces borrowed configuration slices. The root record is active or empty, `others` holds independent saved providers, and `models` lists IDs alongside each default `model`. No URL-based merging. A legacy file is copied without overwrite to `settings.json.v1` on first save. A malformed original disables settings writes. Temporary environment profiles are not serialized by network changes. Provider keys and proxy passwords are excluded. New work uses the default provider. Existing threads resolve the last selected connection, preferring an exact match over a unique protocol change. Older session snapshots default to 15-point text and Return to send. See [configuration](../README.md#connect-a-model).

### Ownership and cancellation

The workbench owns a separate chat and draft for each in-memory thread. It shares the model field and polls running requests even when their thread is not selected. Each timeline and composer has a distinct stable widget key. The UI owns the history and the displayed reply. While a job is active, its request borrows immutable history and endpoint configuration and owns a copy of the model ID. The worker copies text out of the per-event JSON allocation into a mutex-protected buffer. The UI uses `tryLock` to drain it, scheduling another frame with NanoUI `frameIn` every 33 ms only while active. No network worker holds a window pointer.

The timeline renders at most 24 user turns per page, including associated assistant and tool records. Older pages do not follow the streaming tail. Page position is transient per thread and does not change request ranges or the durable transcript. The desktop stores local clock minutes separately from provider messages and looks up each reply’s model from the request ending at its history index. Missing metadata stays hidden. Branching from a reply copies history through that reply with the corresponding request and outcome records.

Stop signals a supervisor, which cancels the request task to interrupt blocked socket reads. The UI drains remaining bytes and retains partial assistant text. Shutdown signals all chats, waits for their supervisors, drains partial replies and flushes a final snapshot before freeing configuration.

### Local sessions

`src/core/sessions.zig` holds an exclusive, nonblocking lock on a separate file. It validates a versioned snapshot before restoring and disables writes on load failure. The workbench copies immutable snapshots on change, at most once per half second. A single background worker serializes, syncs and atomically replaces the file. This first implementation favors simple whole-file recovery and deletion over a journal; large histories still incur a full copy. Partial output between checkpoints can be lost on abnormal termination. Session storage is plaintext, not a credential store. Each completed turn records its ending message index, a bounded outcome category and any HTTP failure status separately from model messages. In-flight snapshots recover as stopped, not successful. Older snapshots without these records remain readable; recovery never reissues a request.

The shared transcript stores messages and correlated tool pairs. Each adapter encodes only the selected context at request time. Gemini signatures are replayed only with the original endpoint and model. Historical request details use the recorded destination.

The connection fingerprint keeps the legacy SHA-256 format for compatibility. An unchanged URL or replacement of a standard protocol suffix under the same gateway is eligible for direct continuation. Other changes require explicit consent before adopting the destination. A missing or ambiguous connection leaves the picker available without sending history. Switching connections clears scoped grants and closes the attached MCP client.

## Remaining integration work

- **M2:** Qualify model-specific budgets and tool use against authorized live services on the shared runtime. Explicit delegation in `runtime/delegation.zig` validates up to four roles before launching isolated single-request turns on the active model. Workers share no history, tools or service connections. Results retain input order and individual failures.
- **M3:** Windows CI exercises native command and background job cancellation. Verify interrupted multi-file changes, review and recovery across both hosts; retain hands-on process cleanup checks in the [platform matrix](progress.md#verification-by-platform).

Full editor integration and a separately embedded browser are future desktop features. The main interface remains native NanoUI. See the [design guide](design.md) for the target visual specification and interactive reference prototype.
