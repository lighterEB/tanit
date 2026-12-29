# Tanit

Tanit is a native, local-first agent workbench for everyday conversations and project work on Windows and macOS. Local-first describes where the application runs and where users control sessions, data and tool execution, not where inference must run. A model on this computer, an intranet service and a remote API are peers. Each request goes to the configured endpoint; a local address alone does not guarantee offline inference.

The current build supports streaming conversations, persistent local sessions, approved project file operations and local Git review. See the [implementation roadmap](docs/progress.md#implementation-roadmap) for remaining milestones.

The interface uses Simplified Chinese.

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

Plain text streams to stdout. One-shot `--json` returns final text, protocol, model, request and read counts, first visible text and elapsed milliseconds, and per-request usage (null when not reported). A failed one-shot command exits nonzero. The interactive prompt remains available after a failed model turn. `--json`, `--jsonl` and `--allow-read` require single-turn mode. Selected project documents and skills are attached to the first turn only.

`--project` does not authorize tools. Select root files independently: `--instructions` sends `AGENTS.md`, and `--design` sends `DESIGN.md`. For example, `tanit --project ./demo --design '根据设计规范检查表单布局'` includes only the design document and the prompt in a fresh conversation. `--skill NAME` sends the selected `.agents/skills/NAME/SKILL.md` text, never its scripts. `--allow-read FILE` discloses the relative path to the model and authorizes at most one read of that exact UTF-8 file and transmission of its contents. Use only non-sensitive files and trusted services. For a noninteractive run this is the only tool grant.

For a terminal review, select a comma-separated subset of `read,search,edit,create,command` with `--ask-tools`. Do not combine it with `--allow-read`. Each call requires its own displayed code on terminal stdin; stderr must also be a terminal. Other answers deny the action. The per-turn 90-second default deadline includes approval time. **Commands are not sandboxed** and may access the network and files outside the project. Tool results can be sent to the model. Each stream has a 64 KiB hard limit; long command results retain up to 6 KiB per stream plus omission markers. Edits return bounded excerpts of the approved replacement only.

`--max-output-tokens N` requests a positive output limit **per model request**. `--turn-output-tokens N` requests usage and reduces the next limit by reported output across the turn. The smaller remaining limit wins. Missing output usage stops the turn; exhausted budgets prevent further tools. Neither option caps input costs or guarantees provider billing. A truncated tool call is not executed.

`--reasoning-effort low|medium|high` is opt-in for compatible Chat Completions and Responses endpoints. Chat uses `reasoning_effort` and, when capped, `max_completion_tokens` instead of `max_tokens`. Responses uses `reasoning.effort` and `max_output_tokens`. Messages rejects this effort flag and otherwise uses `max_tokens` (default 4,096). No retry or protocol switch is implied.

`--attach PATH` sends one named project text file in the first prompt. Repeat for up to four files. All must pass the project read checks; no tools are granted. `--batch-read` with `--ask-tools read` lets the model request `read_files` for two to four files. Each path costs one operation and needs a separate confirmation. No file is read before all approvals; no partial content is sent on failure. Both modes read concurrently and preserve argument order.

`--require-check 'COMMAND'` sends the exact command as part of the prompt and requires `--ask-tools` with `command`. It is not an approval. A missing, failed or stale check returns nonzero even if the model claims success. Later commands or writes invalidate a pass. Inspect `verification` and `tool_failures` in JSONL. Without a required check, `ok` describes execution, not task correctness. Use trusted checks without secrets; Tanit cannot establish that the check itself is sufficient.

`--max-tool-calls 0..16` limits operations per turn (default 4; zero disables tools). It never grants access. `--compact-results` allows marked head/tail excerpts when removing older turns cannot fit a new tool result. It never invokes a summarization model. The local history keeps the original tool result, which can be sent in a later turn if the budget allows. JSONL `request.compacted_results` counts excerpts in that request. If even an excerpt cannot fit, the turn stops.

```sh
tanit --project ./demo --ask-tools search,read,edit,command --timeout 180 --jsonl '定位问题，修改并运行检查'
tanit --project ./demo --ask-tools read,edit,command --batch-read --max-tool-calls 6 --turn-output-tokens 2048 --require-check 'python3 -B check.py' --jsonl '同步修改接口及调用方'
tanit --session "$HOME/tanit-review.json" --context-kib 32 '说明这个方案'
tanit --session "$HOME/tanit-review.json" '继续比较替代方案'
```

`--session FILE` opts into a separate **plaintext** transcript (32 MiB limit). Use a private location outside the project. Reusing it sends retained history, including previous tool results, to the same endpoint, protocol and model with the same resolved project. It does not grant permissions or rerun tools. The CLI checkpoints complete tool pairs before the next model request and writes a final outcome at turn end. For existing snapshots of at least 1 MiB, a private plaintext `FILE.pending` holds the unmerged suffix during a turn. Do not delete it, move either file or open with an older CLI while it exists. Resume from the original path with the same configuration and complete a turn before moving or backing up the single JSON file. If recovery reports a conflict, preserve both files for inspection. `/status` shows the last turn’s outcome, check state and tool failures. After a forced exit only the last published snapshot is available; a command or write can take effect before it is recorded. Inspect the project before retrying. A previous check never satisfies a new turn. `--context-kib 32|128|512` bounds encoded message bytes, not tokens or saved history.

If a multi-file edit stops partway through, reopen the session with the same project and use `/status`.
It lists successful file edits and creations recorded in the interrupted last turn, without file contents.
This is not a live diff or rollback: check the working tree, including possible changes made by commands.
Read affected files again before editing. Pass `--require-check` again to require a fresh check on the resumed turn.

In an interactive `--session`, use `/pin TEXT`, `/summary TEXT` (replace), and `/task TEXT` to save a local brief immediately, even before the first question. `/brief` shows current one-based numbers for `/done N`, `/reopen N` and `/forget N` (removal renumbers entries). `/status` shows counts. Task marks are yours, not evidence for `--require-check`. The limit is 24 single-line entries and 8,192 UTF-8 text bytes in total.

`/recap` previews the last eight turns; `/recap N` selects one. `/pin-turn N` saves the first line of the stored user message, up to 96 Unicode code points. This may include prepended guidance. No model generates a summary. Review `/brief` before using `/send MESSAGE` or `tanit --session "$HOME/tanit-review.json" --with-brief '继续'`. Only that turn and its tool continuations receive the brief, even when older turns no longer fit. It grants no permissions. Replies can repeat facts into retained history; forgetting an entry does not erase those replies.

Use `--jsonl` instead of `--json` for `start`, `request`, `text`, `tool_request`, `decision`, `tool_result`, optional `invalid_arguments` and one `end` event per started run with a writable pipe. Preflight failures use stderr and exit status. `request` contains the zero-based half-open range and body bytes. The trace omits raw tool arguments and results, but model text can repeat sensitive material. `--include-usage` requests optional Chat Completions accounting. Missing counts stay null. `total_derived: true` identifies a sum, and `input_includes_cache: true` marks combined cache counters.

## Connect a model

Open **设置 → 供应商与模型** or choose **供应商与模型** from the model popover. Search settings by keyword and press Return to open the first match.

1. Select a saved connection or start from **自定义**, **OpenAI**, **Anthropic** or **Ollama**. Templates are not changes. Give the connection an optional display name, select **API 协议** and review the displayed POST target. A host alone uses `/v1`; a base ending in `/v1` or `/` takes the selected suffix. Standard endpoint suffixes are replaced rather than duplicated. Other explicit paths are preserved.
2. Select **无认证** or **API 密钥**. Chat Completions (`/chat/completions`) and Responses (`/responses`) use Bearer authentication. Anthropic Messages (`/messages`) uses `x-api-key` and `anthropic-version`. Type a model ID or use **发现模型**. Discovery replaces the protocol suffix with `/models`, preserving gateway prefixes; use manual IDs for nonstandard paths.

   The native adapters support streaming text and sequential function calls. Responses reasoning items and Anthropic extended-thinking blocks are not replayed. Do not assume compatibility with models that require those blocks on tool continuation. Anthropic requests currently use `max_tokens: 4096`.

3. Use **添加模型** for additional IDs. Select a saved ID to make it the default; the workbench picker can override it for the current conversation. Tool support applies only to the declared default model.
4. **测试连接** sends a short, potentially billable streaming request without your history. **保存配置** stores a new provider without activating it. Select **设为当前** to use it for new conversations. Changing the active URL saves a separate entry. To resume an existing history, switch back to its original endpoint; otherwise choose **新建对话**.

Providers are saved in `~/Library/Application Support/Tanit/settings.json` on macOS or `%APPDATA%\Tanit\settings.json` on Windows. The first save of an older file preserves `settings.json.v1` beside it; to roll back, close Tanit and restore that copy before opening the older build. A conflicting backup prevents migration. Provider keys remain in memory for this run. After restart, re-enter the key before using a bearer profile. Changing the URL clears the key and discovery list. Leaving an edited form offers **继续编辑** or **放弃更改**.

**设置 → 网络与代理** controls discovery, connection checks and chat. The default is direct. Choose static system settings or a manual HTTP proxy with optional Basic authentication. Enter bypass hosts separated by commas. **测试草稿** requests the active provider's model directory without a provider key or conversation. **应用网络设置** changes the actual route. Re-enter the proxy password after restart. Unsupported automatic proxy settings and proxy failures do not trigger an automatic direct retry. Only use a trusted proxy: HTTP loopback traffic routed through a proxy, including its bearer header, is visible to it. Bypass `localhost, 127.0.0.1` to keep local model traffic on this device. HTTPS uses CONNECT with certificate verification. These preferences do not configure shell commands.

Alternatively set environment variables before launching. `TANIT_ENDPOINT` activates a temporary profile alongside saved profiles; `TANIT_MODEL` alone overrides the initial model. Only supply `TANIT_API_KEY` together with `TANIT_ENDPOINT`:

| Variable | Value |
| --- | --- |
| `TANIT_ENDPOINT` | Full inference URL including the protocol path. Use HTTPS for remote services. HTTP is allowed only for `127.0.0.1` and `localhost`. |
| `TANIT_PROTOCOL` | With `TANIT_ENDPOINT`, use `chat` (default), `responses` or `anthropic`. Older saved connections default to `chat`. |
| `TANIT_MODEL` | Optional initial model ID. Click **选择模型** or the current model name below the input, enter a model ID, then choose **应用**. |
| `TANIT_API_KEY` | Provider key, if required. Supply it through your local environment, not a tracked file or command-line argument. |

For example, with an existing local server on port 8080:

```sh
TANIT_ENDPOINT=http://127.0.0.1:8080/v1/chat/completions TANIT_MODEL=local zig build run
```

Quick prompts append to your draft without sending it. By default Return sends and Shift+Return inserts a line break. In **常规** choose Cmd+Return or Ctrl+Return to send and use Return for a line break. Choose **停止** to stop a response without discarding received text. Tanit never retries automatically. **新建对话** reuses an unsent draft. The sidebar filters by title. To remove an idle thread, choose **删除对话 → 确认删除** in its header.

Select rendered text to copy an excerpt. **复制回复** copies the original Markdown, including code fences.

For Chat Completions, **高级选项 → 请求 Token 用量** requests streamed usage (off by default). Responses and Messages read native usage events without the Chat option. **发送详情** shows counts per request, including individual tool continuations. Missing usage is not estimated. Switching endpoint or protocol invalidates discovery and prevents continuing an incompatible history.

Long conversations display 24 turns at a time. **更早消息**, **较新消息** and **回到最新** change the reading position, not the stored history or request context. Use **⌘⇧J** on macOS or **Ctrl+Shift+J** on Windows to jump to the latest message from any page. With auto-follow enabled, scrolling up pauses following until you return to the bottom. An explicit jump works even when auto-follow is off and does not change the preference.

Set **消息发送上限** per profile to 32, 128 (default) or 512 KiB of encoded messages. A temporary model ID change keeps the active profile’s budget. Before a send, the composer warns if older turns will be omitted or the draft exceeds the limit. Each continuation recalculates the window with its tool results included. Expand **发送详情** to inspect the model, destination, actual request size and included messages. Only complete turns are omitted; they remain local. If the current turn alone is too large, sending stops. This byte limit is not a token count or a guarantee that an endpoint accepts the request.

Messages and drafts are saved **in plaintext** in `sessions.json` beside the settings file, together with the active thread, theme, reading size, send gesture and auto-follow preference. The session file is limited to 32 MiB. Protect this directory like the conversations themselves. A damaged file or a lock held by another instance disables saving for this run and displays a warning. No request is resumed automatically.

## Working with a project

In a new conversation, click **选择项目** before the first send and select a trusted directory. **最近项目** offers up to six distinct directories from retained threads; it copies the directory, not chat history. Local browsing and editing do not require a model. To use agent tools, enable **高级选项 → 模型支持工具调用** for a model that supports function calls. Ask about a specific relative path, for example `请读取 README.md 并总结构建步骤`. Without a project or when using another model ID, no tools are advertised.

Choose **文件** to browse one directory at a time, filter filenames, preview UTF-8 text with line numbers or find lines in the current file. **引用路径** appends only a relative path to the draft. The panel does not send files to a model. With Git on PATH, **Git 状态**, **未暂存** and **已暂存** show local changes. Use **刷新** after an edit. Untracked files appear in status, not in a tracked diff.

Choose **编辑** on a text preview to edit the whole file locally. Return inserts a newline. **保存文件** or Cmd/Ctrl+S saves only if the file still matches the loaded version. If another editor changed the file, copy your unsaved changes before returning and refreshing. The editor is limited to 64 KiB UTF-8 files; unsaved edits are not session drafts.

**文件 → 指令与技能** lists the project root’s `AGENTS.md` (**项目指令**), `DESIGN.md` (**设计规范**) and `.agents/skills/<name>/SKILL.md`. Review a document, then choose **加入草稿** to append its current contents and source path. Nothing is sent until you send the draft. This is an editable user message, not an automatic policy, system prompt or permission grant. Scripts and linked references are not loaded automatically.

Type a literal substring in the directory filter and choose **搜文件名** or **搜内容** for project-wide search. Open a result to preview the file. Search skips dot-prefixed entries, links, `node_modules`, `zig-out` and `zig-pkg`; it does not interpret `.gitignore`. Text search skips non-UTF-8 and oversized files. Results are bounded and indicate skipped items and truncation. A model-initiated search requires **确认搜索** before paths or matching snippets are shared.

Check the directory, requested path and destination before choosing **允许一次**. Approved UTF-8 file contents (up to 64 KiB) go to the endpoint and remain in local history, including on subsequent sends. Do not approve sensitive files. **确认修改** replaces one unique match in a file read during this turn. Each path has its own baseline. Read the file again after editing; a command invalidates all baselines. **确认创建** creates a file in an existing directory without overwriting. Review the proposed text before approving; keep other editors from writing concurrently. **拒绝** ends this turn without performing the requested operation; **停止** cancels pending work, not changes already made. Expand **查看结果** for the tool response. Up to four sequential calls are allowed per send.

**确认运行** executes the displayed command in the project via `/bin/sh` on macOS or `cmd.exe` on Windows. **This is not a sandbox.** A command runs with your user permissions and can access files outside the project or the network. Approve only commands and projects you trust. Standard output and errors are sent to the endpoint and stored locally. Do not run commands that print credentials. Input is disabled; the limit is 60 seconds and 64 KiB per output stream. Non-UTF-8 streams are omitted. Stop requests termination, but cannot undo side effects or guarantee cleanup of detached processes.

## Local desktop packages

Run `zig build package` for a local development package. On macOS, open `zig-out/Tanit.app`. On Windows, keep the `zig-out/Tanit/` directory together and launch `Tanit.exe`. These are not release installers. macOS builds on a Mac use a local ad hoc signature, not a distribution certificate or notarization.

Quit Tanit before replacing a package. Copy the entire settings directory to a private backup before testing a new build. Replacing or removing the application does not remove the separate settings and sessions directory. To erase local history, quit all instances and remove that directory explicitly; project files and external backups are separate.

## Development commands

| Command | Purpose |
| --- | --- |
| `zig build` | Build the application in `zig-out/bin/`. |
| `zig build run` | Build and launch Tanit. |
| `zig build package` | Assemble the desktop package with its icon and license notices. |
| `zig build test` | Run the test suite. |
| `zig build test-core -Dheadless=true` | Run the agent tests without configuring the desktop. |
| `zig build cli` | Install the separate console executable. |
| `python3 tests/cli.py` | Run the headless loopback scenarios after building the CLI. |
| `zig fmt --check build.zig build.zig.zon src` | Check formatting without modifying files. |

See the [development guide](docs/development.md) for local setup and UI checks, the [architecture guide](docs/architecture.md) for the design of the agent and desktop app, the [design guide](docs/design.md) for the target Moonstone Minimal UI specification and interactive prototype, and the [icon guide](assets/icons/README.md) for platform assets.

## License

[MIT](LICENSE)
