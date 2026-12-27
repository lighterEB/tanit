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

## Connect a model

Open **设置 → 模型与端点** or choose **模型与端点** from the model popover.

1. Select a saved profile, or add one with **自定义**, **OpenAI** or **Ollama**. Presets only fill the form. Use a full Chat Completions URL without a query and select **无认证** or **API 密钥**.
2. Type a model ID or choose **发现模型**. Discovery replaces the trailing `/chat/completions` with `/models` and sends a GET to that same service without history. **模型支持工具调用** records a capability, not permission to run tools.
3. **测试连接** sends a short, potentially billable streaming request without your conversation. **保存配置** activates the selected profile. A conversation with history can only continue at its original URL. Switch back or start a new conversation to use another endpoint.

Profiles (URL, model ID, authentication mode, tool capability and message budget) are saved in `~/Library/Application Support/Tanit/settings.json` on macOS or `%APPDATA%\Tanit\settings.json` on Windows. Keys are scoped to one profile for the current run. After restart, re-enter the key before using a bearer profile. Changing the URL clears the key field. Returning without saving discards edits.

Alternatively set environment variables before launching. `TANIT_ENDPOINT` activates a temporary profile alongside saved profiles; `TANIT_MODEL` alone overrides the initial model. Only supply `TANIT_API_KEY` together with `TANIT_ENDPOINT`:

| Variable | Value |
| --- | --- |
| `TANIT_ENDPOINT` | Full OpenAI-compatible Chat Completions URL, including the path. Use HTTPS for remote services. HTTP is allowed only for `127.0.0.1` and `localhost`. |
| `TANIT_MODEL` | Optional initial model ID. Click **选择模型** or the current model name below the input, enter a model ID, then choose **应用**. |
| `TANIT_API_KEY` | Bearer token, if required. Supply it through your local environment, not a tracked file or command-line argument. |

For example, with an existing local server on port 8080:

```sh
TANIT_ENDPOINT=http://127.0.0.1:8080/v1/chat/completions TANIT_MODEL=local zig build run
```

Quick prompts append to your draft without sending it. Press Return to send, or Shift+Return for a new line. Choose **停止** to stop a response without discarding the text already received. Tanit never retries automatically. Use **新建对话** for a separate thread. The sidebar filters by title. To remove an idle thread, choose **删除对话 → 确认删除** in its header.

Select rendered text to copy an excerpt. **复制回复** copies the original Markdown, including code fences.

For compatible endpoints, enable **请求 Token 用量** in the profile to request streamed usage. It is off by default. **发送详情** shows the provider’s input, output and total counts for that request, including individual tool continuations. Missing counts are not estimated. A provider may also include counts without being asked.

Long conversations display 24 turns at a time. **更早消息**, **较新消息** and **回到最新** change the reading position, not the stored history or request context. Use **⌘⇧J** on macOS or **Ctrl+Shift+J** on Windows to jump to the latest message from any page. With auto-follow enabled, scrolling up pauses following until you return to the bottom. An explicit jump works even when auto-follow is off and does not change the preference.

Set **消息发送上限** per profile to 32, 128 (default) or 512 KiB of encoded messages. A temporary model ID change keeps the active profile’s budget. Before a send, the composer warns if older turns will be omitted or the draft exceeds the limit. Each continuation recalculates the window with its tool results included. Expand **发送详情** to inspect the model, destination, actual request size and included messages. Only complete turns are omitted; they remain local. If the current turn alone is too large, sending stops. This byte limit is not a token count or a guarantee that an endpoint accepts the request.

Messages and drafts are saved **in plaintext** in `sessions.json` beside the settings file, together with the active thread, theme and auto-follow preference. The session file is limited to 32 MiB. Protect this directory like the conversations themselves. A damaged file or a lock held by another instance disables saving for this run and displays a warning. No request is resumed automatically.

## Working with a project

In a new conversation, click **选择项目** before the first send and select a trusted directory. **最近项目** offers up to six distinct directories from retained threads; it copies the directory, not chat history. Local browsing and editing do not require a model. To use agent tools, enable **模型支持工具调用** for a Chat Completions model that supports function calls. Ask about a specific relative path, for example `请读取 README.md 并总结构建步骤`. Without a project or when using another model ID, no tools are advertised.

Choose **文件** to browse one directory at a time, filter filenames, preview UTF-8 text with line numbers or find lines in the current file. **引用路径** appends only a relative path to the draft. The panel does not send files to a model. With Git on PATH, **Git 状态**, **未暂存** and **已暂存** show local changes. Use **刷新** after an edit. Untracked files appear in status, not in a tracked diff.

Choose **编辑** on a text preview to edit the whole file locally. Return inserts a newline. **保存文件** or Cmd/Ctrl+S saves only if the file still matches the loaded version. If another editor changed the file, copy your unsaved changes before returning and refreshing. The editor is limited to 64 KiB UTF-8 files; unsaved edits are not session drafts.

**文件 → 指令与技能** lists the project root’s `AGENTS.md` and `.agents/skills/<name>/SKILL.md`. Review a document, then choose **加入草稿** to append its current contents and source path. Nothing is sent until you send the draft. This is an editable user message, not an automatic policy, system prompt or permission grant. Skill scripts and references are not loaded automatically.

Type a literal substring in the directory filter and choose **搜文件名** or **搜内容** for project-wide search. Open a result to preview the file. Search skips dot-prefixed entries, links, `node_modules`, `zig-out` and `zig-pkg`; it does not interpret `.gitignore`. Text search skips non-UTF-8 and oversized files. Results are bounded and indicate skipped items and truncation. A model-initiated search requires **确认搜索** before paths or matching snippets are shared.

Check the directory, requested path and destination before choosing **允许一次**. Approved UTF-8 file contents (up to 64 KiB) go to the endpoint and remain in local history, including on subsequent sends. Do not approve sensitive files. **确认修改** replaces one unique match in the last file read during this turn. **确认创建** creates a file in an existing directory without overwriting. Review the proposed text before approving; keep other editors from writing concurrently. **拒绝** ends this turn without performing the requested operation; **停止** cancels pending work, not changes already made. Expand **查看结果** for the tool response. Up to four sequential calls are allowed per send.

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
| `zig fmt --check build.zig build.zig.zon src` | Check formatting without modifying files. |

See the [development guide](docs/development.md) for local setup and UI checks, the [architecture guide](docs/architecture.md) for the design of the agent and desktop app, the [design guide](docs/design.md) for the target Moonstone Minimal UI specification and interactive prototype, and the [icon guide](assets/icons/README.md) for platform assets.

## License

[MIT](LICENSE)
