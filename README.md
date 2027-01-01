# Tanit

Tanit is a native, local-first agent workbench for everyday conversations and project work on Windows and macOS. Local-first describes where the application runs and where users control sessions, data and tool execution, not where inference must run. A model on this computer, an intranet service and a remote API are peers. Each request goes to the configured endpoint; a local address alone does not guarantee offline inference.

The current build supports streaming conversations, persistent local sessions, approved project file operations and local Git review. See the [current engineering baseline](docs/progress.md#current-engineering-baseline) for CLI and desktop capabilities, platform evidence and open release checks.

The desktop follows the system UI language at startup (Chinese → Simplified Chinese, otherwise English). Choose **Settings → General → Language** or **设置 → 常规 → 界面语言** to switch immediately. The preference is saved with local sessions, independently of provider settings. Search settings in either language. Chat history, model replies, command output and CLI text are not translated.

## Build and run

Install [Zig](https://ziglang.org/download/) `0.17.1`, the version specified in [`.zigversion`](.zigversion), and add it to your `PATH`. On macOS, also install Xcode or the Command Line Tools.

From the repository root, run:

```sh
zig version
zig build run
```

The first build downloads NanoUI. If the download fails with `TlsInitializationFailed`, follow the [dependency setup instructions](docs/development.md#dependency-downloads).

## Headless CLI

Build with `zig build -Dheadless=true` and run `zig-out/bin/tanit --help`. The development GUI is `tanit-desktop`; packaged desktop names are unchanged. The CLI uses the environment variables below, **not** the desktop profile, proxy or session store. Set a full endpoint and model, choose a protocol and inject the key through the environment. The CLI connects directly. Do not put credentials in arguments.

```sh
export PATH="$PWD/zig-out/bin:$PATH"
tanit
tanit '只回复 OK'
tanit models --json
printf '只回复 OK' | tanit --timeout 30
tanit skills --project ./demo
tanit --project ./demo --skill verify --allow-read check.txt --json '请按技能校验文件'
```

`tanit` starts a line-oriented chat on a terminal. `/status`, `/help` and `/exit` are local; type `//` for a leading slash. `tanit 'message'`, `tanit chat 'message'` and piped stdin each send one turn. Use `tanit -- 'models'` for a literal subcommand. Optional shell shortcut: `alias tt='tanit'` or `Set-Alias tt tanit` in PowerShell.

Plain text streams to stdout. One-shot `--json` returns final text, protocol, model, request and read counts, first visible text and elapsed milliseconds, and per-request usage (null when not reported). A failed one-shot command exits nonzero. The interactive prompt remains available after a failed model turn. `--json` and `--allow-read` require single-turn mode. Interactive `--jsonl` keeps local controls on stderr and emits one event sequence per submitted turn. Decision `source` is `manual`, `once`, `task` or `session`.

`--project` alone grants no tools. `--instructions` and `--design` select project documents. `--allow-read FILE` grants one exact project file read only, not a directory or range. Tool results and model responses can remain in plaintext history. Use trusted projects and endpoints.

### Local roles, project guidance and MCP

`tanit agents [--json]` lists user profiles without contacting a model. Create `~/.config/tanit/agents/review.json`:

```json
{"instructions":"只检查变更并说明风险。","tools":["read","search"],"enabled":true,"mcp":true}
```

`tanit agents create review < review.json` creates the profile. `update NAME` replaces the entire definition
from stdin. `copy FROM TO`, `show NAME`, `enable NAME` and `disable NAME` also run offline. Optional `skills`
lists qualified names such as `user:review` and `project:lint`; an empty list denies all, omission preserves
normal selection. `limits` caps cumulative `requests`, `operations`, `output` (tokens) and `seconds` per task.

Use `tanit delegate review "Check this proposal" editor "Polish this paragraph"` with one to four
existing roles. Each role makes one independent request to the active model with its instructions and
the supplied text. Each request may incur charges. Workers have no tools, MCP access or chat history.
The JSON array follows input order and includes successful answers even when a sibling fails (exit 1).
In the desktop Roles panel, select roles to send each the same draft text. Add individual answers back
to the draft for review.

`tools` is a ceiling, not a grant. Requesting a disallowed tool fails before sending. The optional `model` must
match the active model exactly. Set `enabled` to false to deactivate a profile. A saved CLI session must reopen
with the same role name; the current profile is reloaded and no grants or service connections are restored.

```sh
tanit --project ./demo --agent review --instructions-for src/lib --ask-tools read,search --mcp lookup
```

`--instructions-for` selects an existing project-relative directory (`.` for root only). The CLI loads applicable `AGENTS.md` files
from root to leaf, not siblings or parents outside the project. Use `/context` to preview the selected role and
directory text locally. Both are transient snapshots for each turn in this invocation. `--instructions` remains
the separate root-only first-message option. Instructions cannot change permissions or the model destination.

`--user-instructions` prepends `~/.config/tanit/AGENTS.md`. `--template review --var file=src/lib.zig`
expands `{{file}}` in `~/.config/tanit/templates/review.md` for the first request turn of this invocation.
Substitution is literal and single-pass. `/context` previews pending text. Overlays are not saved as user
messages, but the model can repeat their contents in responses. Never put secrets in arguments or templates.

`--model-policy local` reads `~/.config/tanit/models/local.json`. Set `endpoint`, `protocol` and `model` to
the exact active values, plus positive `context_tokens` and a smaller `max_output_tokens`. Optional `tools`
and `reasoning` default to false. `max_request_bytes` caps the serialized body including tool declarations.
Context capacity is a declaration, not an input token estimate. Missing usage details remain unknown.

Use `tanit credentials set` to save a key from a pipe, `tanit credentials status` to check it, or
`tanit credentials delete --confirm` to remove it. The CLI stores plaintext keys in `cli-credentials/`
under the user's Tanit directory. Each entry matches the exact `TANIT_ENDPOINT`, `TANIT_MODEL` and
`TANIT_PROTOCOL` (default `chat`). `TANIT_API_KEY` takes precedence. Desktop keys are stored separately.

For a trusted local stdio server, create `~/.config/tanit/mcp/lookup.json`, replacing the example executable:

```json
{"argv":["/absolute/path/to/your-server","--stdio"],"tools":["lookup"],"timeout":10}
```

Do not put secrets in arguments. `--mcp` selects one service without starting it. `/mcp connect` displays the
project, argv, timeout and allowed names and asks before running the program **with your user privileges**.
`/mcp tools` lists allowed advertised names. `/mcp disconnect` ends the connection. A profile must explicitly allow
MCP. No shell grant is needed or implied. Each `mcp_call` requires separate approval of the tool and JSON arguments;
results can go to the model and plaintext history. Calls invalidate read baselines and previous checks. This version
supports MCP 2025-06-18 tools with text results over stdio or Streamable HTTP, not resources or prompts.
For HTTP, replace `argv` with `"url":"https://example.org/mcp"` and optionally add
`"token_env":"TANIT_MCP_LOOKUP"`. Only HTTPS or loopback HTTP is allowed. Use a separate bearer token,
never the model key. The CLI displays the destination and variable name before connecting, accepts JSON or SSE
responses, refuses redirects and attempts DELETE on disconnect when the server assigned a session ID.
The CLI accepts up to 64 argv entries and 64 allowed names. Discovery and each call have a separate 1–120 second
deadline (default 10). Discovery stops at 64 pages. Each outgoing frame and the combined incoming frames per
exchange are limited to 1 MiB; model-supplied call arguments are limited to 16 KiB. Timeout or protocol failure
disconnects the service. Inspect any possible side effects before explicitly reconnecting.

On a turn deadline, JSONL `end.timeout_phase` reports the last observed phase, not a diagnosis or permission to retry.
`connecting` includes route selection, TLS setup and sending the request. `awaiting_headers` precedes the response
stream. `streaming_before_text` and `streaming_after_text` distinguish the first visible text from later chunks.
`tool_approval`, `tool_execution` and `tool_result` distinguish approval, execution and result processing.

### Session controls

- `/grant task read src/` covers descendants of `src/`, not `src2/`. Without the trailing slash, a grant matches one file. Replace `task` with `session` to keep it across new goals in this CLI process. The enabled `--ask-tools` set is always the upper bound. A task grant issued while paused targets its continuation; otherwise it targets the next goal. Each path in a batch is checked and charged separately.
- `/grant task check` and `/grant session check` require a second confirmation and match only the exact foreground `--require-check` command. **This can run changed project code without another prompt.** Never grant checks in untrusted projects. `/permissions` lists grants; `/revoke ID` or `/revoke all` removes them. Grants do not survive exit. Writes, searches and background operations still require separate approval.
- `--background --ask-tools command` enables `start_process` and `manage_process` in an interactive session. Use `/jobs`, `/jobs status ID`, `/jobs output ID`, `/jobs wait ID` or `/jobs stop ID` locally. IDs are not PIDs. The model can only request its own task's jobs; output requires approval. Up to four jobs run at once, 64 per session. Jobs have a separate `--command-timeout` deadline and may outlive a turn. Normal CLI exit stops managed groups, not detached descendants. Finish background work before a required verification. Completion notices appear at safe prompt boundaries.
- `--track-changes` records the latest task's starting metadata. `/changes` compares the current project with that baseline and successful tool records. Pre-existing changes and later task writes can overlap. Git status is not authorship; other changes remain unattributed. Non-Git tracking uses bounded size and modification-time evidence only. Neither `/changes` nor `/status` sends a request. Only `/changes` and `/status --check-files` inspect current files for this purpose.
- Import a user skill with `tanit skills install NAME < SKILL.md`. Use `tanit skills update NAME < SKILL.md` to replace an existing document. `tanit skills remove NAME --confirm` deletes only the user-level SKILL.md and preserves sibling resources. These offline operations accept a single UTF-8 document up to 64 KiB. Installation never runs scripts.
- `tanit skills [--project DIR] [--json]` and `/skills` list project `.agents/skills` and user `~/.config/tanit/skills` entries. Use `/skill preview NAME`, `/skill disable NAME`, `/skill enable NAME` or `/skill use NAME [RESOURCE]`. Qualify collisions as `project:NAME` or `user:NAME`. Up to four selections are queued for the next turn only; `/skill clear` discards pending selections without disabling them. `--skill NAME [--skill-resource PATH]` selects a skill at launch. Only the selected text and optional relative resource enter the transient context; they are not appended to the stored user message. The model can still quote them in its reply. Skills cannot grant tools or execute scripts on discovery.

For a terminal review, select a comma-separated subset of `read,search,edit,create,command` with `--ask-tools`.
Do not combine it with `--allow-read`. By default each call requires a code on terminal stdin; stderr must also
be a terminal. Other answers deny the action. The per-turn 90-second default deadline includes approval time.
**Commands are not sandboxed** and may access the network and files outside the project. The CLI drains both streams
until exit, cancellation or timeout (`--command-timeout 1..3600`, default 60 seconds, bounded by the turn deadline).
Up to 6 KiB per stream, including omission markers and selected diagnostics, can reach the model.

`/git`, `/git staged` and `/git unstaged` explicitly inspect the selected project locally. No Git output is sent to
the model or added to history. Use only with trusted repositories; Git can consult project-local configuration.

`--max-output-tokens N` requests a positive output limit **per model request**. `--turn-output-tokens N` requests usage and reduces the next limit by reported output across the turn. The smaller remaining limit wins. Missing output usage stops the turn; exhausted budgets prevent further tools. Neither option caps input costs or guarantees provider billing. A truncated tool call is not executed.

`--reasoning-effort low|medium|high` is opt-in for compatible Chat Completions, Responses and Gemini endpoints. Gemini uses `thinkingLevel`. Chat uses `reasoning_effort` and, when capped, `max_completion_tokens` instead of `max_tokens`. Responses uses `reasoning.effort` and `max_output_tokens`. Messages rejects this effort flag and otherwise uses `max_tokens` (default 4,096). No retry or protocol switch is implied.

`--attach PATH` sends one named project text file in the first prompt. Repeat for up to four files. All must pass the project read checks; no tools are granted. `--batch-read` with `--ask-tools read` lets the model request `read_files` for two to four files. Each path costs one operation and needs a separate confirmation. No file is read before all approvals; no partial content is sent on failure. Both modes read concurrently and preserve argument order.

With `--ask-tools read`, `read_file` accepts paired `start_line` and `end_line` bounds (one-based, inclusive).
The CLI shows the range for approval. It can inspect UTF-8 files up to 4 MiB and return up to 64 KiB of selected text
with the actual range and line count. A range invalidates any earlier edit baseline for that path. Editing still needs
a fresh full read of a file up to 64 KiB. `--allow-read` and batch reads remain full-file only.

`search_project` supports optional `directory` and `extension` filters (without a leading dot). An empty filename
query with a directory lists files in that subtree. `--multi-edit` with `--ask-tools read,edit` enables `edit_file_many`:
review 2–8 non-overlapping replacements against one full read and publish one file once. Any ambiguous, missing,
overlapping or stale match prevents the entire save. This does not provide a multi-file transaction.

`--require-check 'COMMAND'` sends the exact command as part of the prompt and requires `--ask-tools` with `command`. It is not an approval. A missing, failed or stale check returns nonzero even if the model claims success. Later commands or writes invalidate a pass. Inspect `verification` and `tool_failures` in JSONL. Without a required check, `ok` describes execution, not task correctness. Use trusted checks without secrets; Tanit cannot establish that the check itself is sufficient.
Add `--require-repro` only for a check expected to exit 1 before the fix. The first tool must run that exact command
with approval. A pass, timeout, signal or any other exit code stops the turn. Exit 1 alone cannot prove the cause.
The same command must still pass after the fix. Do not enable this mode for an already-repaired continuation.

`--max-tool-calls 0..16` limits operations per turn (default 4; zero disables tools). It never grants access.
`--max-requests 1..17` independently caps model requests per turn. A tool approved on the last allowed request can
still run and be checkpointed before `RequestLimit` stops further requests. A batch costs one request but multiple operations.

`--task-requests`, `--task-operations`, `--task-output-tokens` and `--task-timeout SECONDS` accept positive cumulative caps for a task and its
explicit continuations. Each path decision in a batch counts. Restarting a session retains recorded caps unless
explicitly overridden. Normal new messages start new tasks. `/status` and JSON `task` show recorded totals;
missing usage is not guessed. Checkpoints cannot account for unrecorded in-flight work and are not a billing limit.

The shorter of `--timeout` and the remaining task time applies, including tool approval waits but excluding idle
time between turns. `/status` reports active time and the remaining allowance. After a task timeout, reopen with
a larger cumulative limit to continue. Older snapshots without elapsed time cannot enforce a retroactive time cap.

On desktop or with CLI `--compact-results`, a new turn can shorten older successful
tool results when this retains more complete turns. If the current turn alone would overflow, Tanit also
compacts its outgoing evidence. Older identical successful
full reads of the same path become short references. After a successful edit and a fresh full read, the older
version can also be replaced by a marker before larger results share space as head/tail excerpts.
No extra inference runs. The local history keeps both originals. JSONL `request.compacted_results` counts references and
excerpts in that request. If even an excerpt cannot fit, the turn stops.

```sh
tanit --project ./demo --ask-tools search,read,edit,command --timeout 180 --jsonl '定位问题，修改并运行检查'
tanit --project ./demo --ask-tools read,edit,command --batch-read --max-tool-calls 6 --turn-output-tokens 2048 --require-check 'python3 -B check.py' --jsonl '同步修改接口及调用方'
tanit --session "$HOME/tanit-review.json" --context-kib 32 '说明这个方案'
tanit --session "$HOME/tanit-review.json" '继续比较替代方案'
```

`--session FILE` opts into a separate **plaintext** transcript (32 MiB limit). Use a private location outside the project. Reusing it sends retained history, including previous tool results, to the selected model. Keep the same project and role. Model and protocol changes on the same service require no migration. Changing the service address requires explicit consent with `--allow-session-transfer`. It does not grant permissions or rerun tools. The CLI saves completed request counts before prompting for manual tool approval, checkpoints complete tool pairs before the next model request and writes a final outcome at turn end. Restarting at an approval prompt does not grant or replay the pending operation. For existing snapshots of at least 1 MiB, a private plaintext `FILE.pending` holds the unmerged suffix during a turn. Do not delete it, move either file or open with an older CLI while it exists. Resume from the original path with the same configuration and complete a turn before moving or backing up the single JSON file. If recovery reports a conflict, preserve both files for inspection. `/status` shows the last turn’s outcome, check state and tool failures. After a forced exit only the last published snapshot is available; a command or write can take effect before it is recorded. Inspect the project before retrying. A previous check never satisfies a new turn. `--context-kib 32..16384` bounds encoded message bytes, not tokens or saved history.

If a multi-file edit stops partway through, reopen the session with the same project and use `/status`.
It lists successful edits and creations among the last 64 tool results in the paused task, without file contents.
Use `/status --check-files` to compare each path’s last recorded write with the project on disk. It reports matching, changed, missing or unverifiable files without sending their contents to the model. Neither command replays or rolls back changes. Inspect possible command effects separately.
Read affected files again before editing. Pass `--require-check` again to require a fresh check on the resumed turn.

After interruption or a tool, request, output or context limit, interactive `/continue` sends a new turn to the model.
After HTTP 429 or 5xx, `/continue` explicitly starts a new turn; no failed request is automatically retried.
Authentication errors require a configuration check rather than continuation. JSONL exposes `http_failure` without
recording the remote error body.
It uses fresh per-turn limits under any retained task caps and never restores approvals or replays operations automatically.
Use `--session` to continue across restarts. If the last turn required a check, supply `--require-check` again.
If the original task and its continuation history cannot fit, increase `--context-kib` or restate the task explicitly.
Alternatively `/continue --compact` sends the original user message (including any original attachments) and up to
32 recent tool receipts (8 KiB of entries), not earlier tool bodies or private brief entries. It may require fresh reads.
The history on disk is unchanged apart from the new turn. Normal future sends can still include older history.

In an interactive `--session`, use `/pin TEXT`, `/summary TEXT` (replace), and `/task TEXT` to save a local brief immediately, even before the first question. `/brief` shows current one-based numbers for `/done N`, `/reopen N` and `/forget N` (removal renumbers entries). `/status` shows counts. Task marks are yours, not evidence for `--require-check`. The limit is 24 single-line entries and 8,192 UTF-8 text bytes in total.

`/recap` previews the last eight turns; `/recap N` selects one. `/pin-turn N` saves the first line of the stored user message, up to 96 Unicode code points. This may include prepended guidance. No model generates a summary. Review `/brief` before using `/send MESSAGE` or `tanit --session "$HOME/tanit-review.json" --with-brief '继续'`. Only that turn and its tool continuations receive the brief, even when older turns no longer fit. It grants no permissions. Replies can repeat facts into retained history; forgetting an entry does not erase those replies.

Use `--jsonl` instead of `--json` for `start`, `request`, `text`, `tool_request`, `decision`, `tool_result`, optional `invalid_arguments` and one `end` event per started run with a writable pipe. Preflight failures use stderr and exit status. `request` contains the zero-based half-open range and body bytes. The trace omits raw tool arguments and results, but model text can repeat sensitive material. `--include-usage` requests optional Chat Completions accounting. Missing counts stay null. `total_derived: true` identifies a sum, and `input_includes_cache: true` marks combined cache counters.

## Connect a model

Open **设置 → 供应商与模型** or choose **管理供应商与模型** from the model popover. Search settings by keyword and press Return to open the first match.

1. Select a saved connection or use **添加供应商** to choose **自定义** or a provider template. Give the connection an optional display name. Open **高级连接设置** to review the protocol and authentication. A host alone uses `/v1` (Gemini uses `/v1beta/models`); a base ending in `/v1` or `/` takes the selected suffix. Standard endpoint suffixes are replaced rather than duplicated. Other explicit paths are preserved.
2. Enable **需要密钥** if the provider requires authentication. Chat Completions (`/chat/completions`) and Responses (`/responses`) use Bearer authentication. Anthropic Messages (`/messages`) uses `x-api-key` and `anthropic-version`. Native Gemini uses `x-goog-api-key` at `/v1beta/models`. Enter a bare model ID without `models/`. Use **添加模型** for a manual ID or **获取模型** for discovery. Discovery replaces the protocol suffix with `/models`, preserving gateway prefixes; use manual IDs for nonstandard paths.

   The native adapters support streaming text and batches of function calls processed in order. Gemini retains function call signatures on replay. Responses reasoning items and Anthropic extended-thinking blocks are not replayed. Do not assume compatibility with models that require those blocks on tool continuation. Anthropic requests currently use `max_tokens: 4096`.

3. Use **添加模型** for additional IDs. Select a saved ID to make it the default; the workbench picker can override it for the current conversation. Each model has its own tool and reasoning settings.
4. **测试连接** sends a short, potentially billable streaming request without your history. **保存配置** stores the provider. Use the model picker between turns to continue a chat with another model or protocol. Changing only the standard protocol suffix on the same service is automatic. For a different service address, review the destination before confirming. Canceling keeps the previous selection and draft. If a saved connection is unavailable, choose a model again.

Enable **原生联网** on a model to prefer provider-hosted search and fall back to the search tool. Otherwise only the search tool is used. Both paths follow chat permissions. Enable **快速模式** to make the lightning toggle available in chat.

Providers are saved in `~/Library/Application Support/Tanit/settings.json` on macOS or `%APPDATA%\Tanit\settings.json` on Windows. The first save of an older file preserves `settings.json.v1` beside it; to roll back, close Tanit and restore that copy before opening the older build. A conflicting backup prevents migration. Tanit saves desktop API keys in a separate plaintext `credentials.json` in the same directory. macOS restricts this file to the current user (0600). Windows inherits folder permissions. Profiles missing a required key link directly to provider settings. Changing the URL clears the key and discovery list. Leaving an edited form offers **继续编辑** or **放弃更改**.

**设置 → 网络与代理** controls discovery, connection checks and chat. The default is direct. Choose static system settings or a manual HTTP proxy with optional Basic authentication. Enter bypass hosts separated by commas. On this page, **测试连接** requests the active provider's model directory without a provider key or conversation. **应用** changes the actual route. Re-enter the proxy password after restart. Unsupported automatic proxy settings and proxy failures do not trigger an automatic direct retry. Only use a trusted proxy: HTTP loopback traffic routed through a proxy, including its bearer header, is visible to it. Bypass `localhost, 127.0.0.1` to keep local model traffic on this device. HTTPS uses CONNECT with certificate verification. These preferences do not configure shell commands.

Alternatively set environment variables before launching. `TANIT_ENDPOINT` activates a temporary profile alongside saved profiles; `TANIT_MODEL` alone overrides the initial model. Only supply `TANIT_API_KEY` together with `TANIT_ENDPOINT`:

| Variable | Value |
| --- | --- |
| `TANIT_ENDPOINT` | Full inference URL including the protocol path. Use HTTPS for remote services. HTTP is allowed only for `127.0.0.1` and `localhost`. |
| `TANIT_PROTOCOL` | With `TANIT_ENDPOINT`, use `chat` (default), `responses`, `anthropic` or `gemini`. For native Gemini set the endpoint to `https://generativelanguage.googleapis.com/v1beta/models` and supply the model ID without the `models/` prefix. Older saved connections default to `chat`. |
| `TANIT_MODEL` | Optional initial model ID. Click **选择模型** or the current model name below the input, enter a model ID, then choose **应用**. |
| `TANIT_API_KEY` | Provider key, if required. Supply it through your local environment, not a tracked file or command-line argument. |

For example, with an existing local server on port 8080:

```sh
TANIT_ENDPOINT=http://127.0.0.1:8080/v1/chat/completions TANIT_MODEL=local zig build run
```

Quick prompts append to your draft without sending it. By default Return sends and Shift+Return inserts a line break. In **常规** choose Cmd+Return or Ctrl+Return to send and use Return for a line break. Choose **停止** to stop a response without discarding received text. The desktop retries selected connection failures once before the request is sent. It never automatically resends a submitted request. **新建对话** reuses an unsent draft. Search opens from the sidebar and searches chat titles and message content in a centered overlay. To remove an idle thread, choose **删除对话 → 确认删除** in its header.

Select rendered text to copy an excerpt. **复制回复** copies the original Markdown, including code fences.

For Chat Completions, **高级选项 → 请求 Token 用量** requests streamed usage (off by default). Responses, Messages and Gemini read native usage events without the Chat option. **发送详情** shows counts per request, including individual tool continuations. Missing usage is not estimated. Each request uses the selected protocol and preserves the original transcript. Choose a vision-capable model if the retained history includes images.

Long conversations display 24 turns at a time. **更早消息**, **较新消息** and **回到最新** change the reading position, not the stored history or request context. Use **⌘⇧J** on macOS or **Ctrl+Shift+J** on Windows to jump to the latest message from any page. With auto-follow enabled, scrolling up pauses following until you return to the bottom. An explicit jump works even when auto-follow is off and does not change the preference.

Desktop conversations continue without a fixed total tool count. Repeated identical results can pause a turn. Choose **继续执行** to resume. If the history no longer fits, Tanit uses the goal and recent operation records. When the current turn exceeds the context limit even after shortening tool results, **在新对话中继续** prepares an editable draft in a separate conversation. Review it before sending. The original chat stays intact.

Set **消息发送上限** per profile to 128 KiB, 512 KiB (default), 2 MiB or 8 MiB of encoded messages. A temporary model ID change keeps the active profile’s budget. Before a send, the composer warns if older turns will be omitted or the draft exceeds the limit. Each continuation recalculates the window with its tool results included. Expand **发送详情** to inspect the model, destination, actual request size and included messages. Only complete turns are omitted; they remain local. If the current turn alone is too large, sending stops. This byte limit is not a token count or a guarantee that an endpoint accepts the request.

Messages and drafts are saved **in plaintext** in `sessions.json` beside the settings file, together with the active thread, theme, reading size, send gesture and auto-follow preference. The session file is limited to 32 MiB. Protect this directory like the conversations themselves. A damaged file or a lock held by another instance disables saving for this run and displays a warning. No request is resumed automatically.

## Working with a project

Open **无工作区 · 绑定项目 → 新建项目** or use the **+** beside the workspace heading. Name the project and add trusted local folders. A group is for navigation only: each chat uses one folder. Select another root in the header to switch to its own draft and grants. The **+** beside a project opens a draft in its first folder. Local browsing and editing do not require a model. To use agent tools, enable **工具调用** for the selected model. Ask about a specific relative path, for example `请读取 README.md 并总结构建步骤`. Ordinary chats and project chats share the same tool and approval options. A project chat uses its selected folder. Each ordinary chat uses a separate folder under `Chats` beside `settings.json`, created on demand. Deleting a chat leaves files in place. Commands run with your account permissions and can access other directories.

Choose the permission level beside **+**. **每次询问** asks before each action. **自动审批** permits local date and time queries, file reads and searches without asking. **完全访问** allows every enabled tool without prompting after confirmation. The model decides when to request tools. A role can restrict the available tools.

Open the right panel with the header icon or Cmd/Ctrl+Shift+E. Drag its divider to resize it. Use **+** on the tab strip for more tools. **终端** shows background jobs, not an interactive shell; **浏览器** opens URLs in the system browser. Type `/` or `@` alone to search the composer menu. Plan and Goal insert editable prompts without sending them. Selecting a file there queues its contents for the next send, unlike a path reference. On Chat Completions and Responses, the model picker can request low, medium or high reasoning effort. It is off by default and support depends on the provider.

Choose **文件** to browse a directory tree, search filenames or contents, and preview UTF-8 text with line numbers. **引用路径** appends only a relative path to the draft. The panel does not send files to a model. With Git on PATH, open the **Git** tab for **Git 状态**, **未暂存** and **已暂存**. Use **刷新** after an edit. Untracked files appear in status, not in a tracked diff.

Choose **编辑** on a text preview to edit the whole file locally. Return inserts a newline. **保存文件** or Cmd/Ctrl+S saves only if the file still matches the loaded version. If another editor changed the file, copy your unsaved changes before returning and refreshing. The editor is limited to 64 KiB UTF-8 files; unsaved edits are not session drafts.

**文件 → 指令与技能** lists the project root’s `AGENTS.md` (**项目指令**), `DESIGN.md` (**设计规范**) and `.agents/skills/<name>/SKILL.md`. Review a document, then choose **加入草稿** to append its current contents and source path. Nothing is sent until you send the draft. This is an editable user message, not an automatic policy, system prompt or permission grant. Scripts and linked references are not loaded automatically.

Type a literal substring in the directory filter and choose **搜文件名** or **搜内容** for project-wide search. Open a result to preview the file. Search skips dot-prefixed entries, links, `node_modules`, `zig-out` and `zig-pkg`; it does not interpret `.gitignore`. Text search skips non-UTF-8 and oversized files. Results are bounded and indicate skipped items and truncation. In **每次询问** mode, a model-initiated search requires **确认搜索** before paths or matching snippets are shared.

Check the directory, requested path and destination before choosing **允许一次**. Approved UTF-8 file contents (up to 64 KiB) go to the endpoint and remain in local history, including on subsequent sends. Do not approve sensitive files. **确认修改** replaces one unique match in a file read during this turn. Each path has its own baseline. Read the file again after editing; a command invalidates all baselines. **确认创建** creates a file in an existing directory without overwriting. Review the proposed text before approving; keep other editors from writing concurrently. **拒绝** ends this turn without performing the requested operation; **停止** cancels pending work, not changes already made. Expand **查看结果** for the tool response. Up to four sequential calls are allowed per send.

**确认运行** executes the displayed command in the project via `/bin/sh` on macOS or `cmd.exe` on Windows.
**This is not a sandbox.** A command runs with your user permissions and can access files outside the project or
the network. Approve only trusted commands and projects. Output excerpts are sent to the endpoint and stored locally.
Do not run commands that print credentials. Input is disabled; the desktop deadline is 60 seconds. Each stream's
excerpt is limited to 6 KiB. Stop cannot undo side effects or guarantee cleanup of detached processes.

## Local desktop packages

Run `zig build package` for a local development package. On macOS, open `zig-out/Tanit.app`. On Windows, keep the `zig-out/Tanit/` directory together and launch `Tanit.exe`. These are not release installers. macOS builds on a Mac use a local ad hoc signature, not a distribution certificate or notarization.

Quit Tanit before replacing a package. Copy the entire settings directory to a private backup before testing a new build. Replacing or removing the application does not remove the separate settings and sessions directory. To erase local history, quit all instances and remove that directory explicitly; project files and external backups are separate.

## Development commands

| Command | Purpose |
| --- | --- |
| `zig build` | Build the application in `zig-out/bin/`. |
| `zig build run` | Build and launch Tanit. |
| `zig build package` | Assemble the desktop package with its icon and license notices. |
| `zig build test` | Run the full Zig suite including desktop interaction playback. |
| `zig build test -Dui-playback=false` | Run the Zig suite used for pushes and pull requests. |
| `zig build compile-tests` | Compile test binaries without executing them. |
| `zig build test-core -Dheadless=true` | Run the agent tests without configuring the desktop. |
| `zig build cli` | Install the separate console executable. |
| `python3 tests/cli.py` | Run the headless loopback scenarios after building the CLI. |
| `zig fmt --check build.zig build.zig.zon src` | Check formatting without modifying files. |

See the [development guide](docs/development.md) for local setup and UI checks, the [architecture guide](docs/architecture.md) for the design of the agent and desktop app, the [design guide](docs/design.md) for the target Moonstone Minimal UI specification and interactive prototype, and the [icon guide](assets/icons/README.md) for platform assets.

## License

[MIT](LICENSE)
