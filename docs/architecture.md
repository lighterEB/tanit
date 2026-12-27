# Desktop and Agent Architecture

This document describes the first milestone (M1), not a list of implemented features. See the [verification log](progress.md) for tested behavior.

## Boundaries

The agent core is an independent Zig implementation. It does not use Pi Runtime, Bun, or NanoUI. It must build and run tests without a desktop window. The desktop app uses NanoUI for its interface and runs network I/O, streaming, and tools on a background worker.

The following paths describe possible responsibilities. Create files only when needed.

| Path | Responsibility |
| --- | --- |
| `src/main.zig` | Application startup, allocators, and shutdown |
| `src/core/types.zig` | Messages, tool calls, results, and agent events |
| `src/core/sse.zig` | Server-sent event parsing |
| `src/core/provider.zig` | HTTP requests and streaming responses |
| `src/core/tools.zig` | Tool execution |
| `src/core/session.zig` | Append-only session history and recovery |
| `src/core/loop.zig` | Model turns, tool results, cancellation, and failure handling |
| `src/ui/wake.zig` | Platform-specific wake-up of the UI thread |
| `src/ui/app_state.zig` | Session view state, event queue, and worker lifecycle |
| `src/ui/chat_view.zig` | Message list and multiline input |

## Agent loop

A user message moves the agent from `idle` to `streaming`. The worker collects text and tool-call fragments. If the model requests tools, the agent enters `running_tools`, executes the calls in order, and sends the results back in the next streaming request. A completed turn returns to `idle`. Cancellation and unrecoverable failures end the turn as `cancelled` or `failed`.

- **Cancellation:** The UI sets a shared `std.atomic.Value(bool)`. The worker checks it while reading the stream and waiting for child processes. On cancellation, it stops work, terminates active child processes, and releases buffers.
- **Errors:** Distinguish configuration, network, HTTP, and SSE parsing errors from tool failures and cancellation. Return tool failures to the model as structured results so it can decide how to proceed.
- **Shutdown:** Signal cancellation and join the worker before destroying UI state. Make ownership and allocator lifetimes explicit, using `defer` and `errdefer` for cleanup.

## Model endpoint

M1 targets one configurable OpenAI-compatible Chat Completions endpoint with SSE streaming. Read the endpoint URL, model name, and credentials from environment variables or untracked local configuration. Never hardcode credentials.

Handle `delta.content`, `delta.tool_calls`, `finish_reason`, error responses, and `[DONE]`. Introduce additional protocol abstractions only when another provider requires them.

## Tools

| Tool | Behavior |
| --- | --- |
| `read` | Read a range of lines. Limit bytes and lines and indicate truncation. |
| `write` | Create or overwrite a file, creating parent directories as needed. |
| `edit` | Replace a unique exact match. Report an error if there are zero or multiple matches. |
| `bash` | Capture stdout and stderr, limit output, and terminate the process on cancellation. |

Resolve file operations relative to the active workspace and define which paths are allowed. Permission prompts for sensitive operations remain a separate design task. Use `/bin/sh -c` on macOS. Evaluate `cmd.exe /c` and `pwsh -NoProfile -Command` on Windows hardware before choosing a Windows shell.

## Session storage

Store each session in an append-only `.jsonl` file under a local user data directory or an untracked `.tanit/` directory. The first line contains `id`, `created_at`, `cwd`, and `model`. Each subsequent line records one immutable event: a user message, assistant response, tool call, tool result, error, or cancellation.

Restore sessions by replaying records in order. Consider SQLite only if cross-session full-text search or complex queries become necessary.

## Worker and UI events

The worker posts `text_delta`, `tool_start`, `tool_end`, `turn_done`, and `err` events to a mutex-protected `ArrayList(AgentEvent)`. The UI thread drains the queue before building a frame. View functions do not perform network or disk I/O.

### Waking the UI thread in NanoUI 0.16.3

The pinned NanoUI sources expose different capabilities on the two platforms:

- **macOS:** `src/window.zig` and `src/ui/surface_thread_wake.zig` provide `Window.redrawFromAnyThread()`. It coalesces requests and dispatches redraws to the main queue.
- **Windows:** `src/windows/window.zig` and `src/windows/window_show.zig` expose only the main-thread `Window.redraw()`. `src/windows/fdwatch.zig` provides `reader` and `exited` callbacks through a message window.

Keep the platform difference in `src/ui/wake.zig`. On macOS, call `redrawFromAnyThread()` directly. On Windows, evaluate `nanoui.fdwatch` notifications or a timer active only during a task to request a main-thread redraw. Verify the behavior on Windows before proposing an upstream change.

## Desktop interface

Use Simplified Chinese for product copy. The visual design pairs dark obsidian surfaces with cool moonstone highlights.

- **Window:** Use `nanoui.App` and `app.newWindow` with the [light icon set](../assets/icons/README.md): `.icns` on macOS and `.ico` on Windows.
- **Messages:** Use `ui.scroll` or `ui.scrollBox` with `ui.scrollAtEnd` and `ui.scrollToEnd` to follow streaming output when the reader is at the bottom. Render content with `ui.markdown` or `ui.richText`.
- **Input:** Use `ui.textArea` for wrapping and automatic growth up to `max_lines`, then scroll. Return submits and Shift+Return inserts a newline.

Future file management, change review, Git, and editing views should use native NanoUI controls. Do not host the entire workbench in a WebView. Evaluate an embedded browser separately using `Window.dockPage`, `WKWebView` on macOS, and `WebView2` on Windows.
