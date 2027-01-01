# Desktop UI Design (Moonstone Minimal)

The V6 workbench is the native layout target. Use Moonstone and Obsidian colors when the prototype differs. It has edge-to-edge panes, a 242 px sidebar with workspace groups and a brand footer, a 44 px header with the project selector, and a logo-free launcher with a 688 px composer. The sidebar becomes a drawer below 820 px. The 480 px workspace has a 5 px splitter, a 320–680 px range and a full-width view on small windows. Settings use a centered modal and switch to a full window below 820 px or 560 px high. Preserve real project and provider boundaries rather than copying simulated data. The detailed earlier concepts below remain references where V6 does not supersede them.

The [v4 interaction prototype](design/workbench-prototype.html) is the earlier baseline for the launcher, grouped sidebar, settings and provider management. New Chat returns to one draft; only sending adds a history row. Saving a provider does not activate it. Explicit activation selects its default model for the launcher without redirecting existing conversations. All data, credentials, discovery, approvals and replies are simulated in memory and reset on reload.

The [v3 concept](design/workbench-v3.html) retains the full workspace and M1 comparison, including the right rail, slash commands and tabbed panels described below. Neither prototype is part of the Zig build.

> **Implementation status:** The native workbench groups local folders without combining their grants. The composer queues file contents and skills per conversation. Plan and Goal insert editable prompts. The workspace exposes review, files, Git, background jobs, external browser links and workflow tools. Settings use an 880 × 640 surface with 206 px navigation at desktop sizes and a page selector in compact windows. Providers use a list, a separate detail view and a staged model editor. The [verification log](progress.md) distinguishes implemented controls, unavailable capabilities and remaining visual differences.

The native desktop supports English and Simplified Chinese. Labels and examples below use the Chinese wording. In General, keep the language selector identifiable in both languages, show each language in its own name, and apply changes without replacing drafts or resetting the current task. Search matches labels and keywords in either language.

## Design principles and guardrails

This is the shared design reference for the native workbench. The rules below are acceptance criteria, not claims of shipped behavior. Use the [settings ownership map](design/settings.md) for page boundaries and the [verification log](progress.md) for evidence. Prototypes illustrate flows; they do not establish native behavior.

- **Keep the task in view.** Give conversation text room to breathe, align form labels and actions for scanning, and keep file and diff rows compact. Use spacing and alignment before adding borders. Reserve elevated surfaces for controls above the working surface, not every message or setting. Avoid nested cards, decorative gradients and unrelated accent colors.
- **Keep critical information readable.** Use system UI text with Chinese fallback and monospace for code and output. In narrow windows or at larger reading sizes, wrap or stack before hiding actions. If two model names or paths differ only at the end, make both distinguishable before selection. Never truncate an approval scope or recovery step without a keyboard-accessible way to read it in full.
- **Preserve the user's place.** Keep drafts, selection and reading position through temporary overlays. Do not move focus when output arrives. Follow the end of a response only when the user is following it; let someone reading earlier output return to the latest content explicitly.
- **Respect native input.** Expose essential actions without hover. Keep keyboard focus visible. While an IME owns composition, Enter confirms text and Escape cancels composition before the app handles either key. Otherwise Escape dismisses only the top overlay. Consume outside dismissal clicks; do not activate the control behind them. Contain Tab in modal dialogs, not inline approvals. Restore focus to the opener or its nearest surviving logical successor.

## Agent UX

Describe what the host can confirm. Keep routine progress compact; make decisions and incomplete work easy to find. These are observable situations, not a required sequence or a list of new controls.

| Situation | What to show | Interaction boundary |
| --- | --- | --- |
| Sending or streaming | Distinguish waiting for a reply from receiving text. Keep partial text readable. | Prevent duplicate submission. Offer **停止** only for work the host can interrupt. |
| Approval requested | Show the proposed action, target and scope before the decision. Distinguish one-time from broader grants. | A declared tool is not permission. Offer only supported choices. Do not preselect a broader grant or let Enter in the composer approve a request. |
| Tool running or denied | Identify the action and target. Keep details available without flooding the conversation. | Distinguish a refusal from an execution failure. Do not imply the refused action ran. |
| Stop requested | Show **正在停止** until the host reports an outcome. | Suppress repeated stop requests. A request to stop is neither confirmation nor rollback. |
| Interrupted or failed | Retain known results and identify what did not finish or remains uncertain. | Offer a concrete next step. If effects are uncertain, guide the user to inspect them before retrying. Never replay work just because a conversation reopened. |
| Finished | Separate completed actions from checks that passed, failed or were not run. | Do not infer task success from the end of a stream or the success of one tool. |

For example, after a confirmed write and an interrupted build, show **文件已保存，构建已中断。** If the write outcome is unknown, use **连接已断开，请先检查文件是否已保存。** Do not claim that changes were undone.

## Color System (Moonstone Minimal)

Route desktop notifications through the window’s notification stack. Use `Workbench.notify` or `controls.notify` for events and `controls.report` for conditions that persist across redraws. Repainting a condition does not reset its timer or reopen a dismissed message. Session storage warnings stay visible until dismissed or resolved. Notifications appear at the top center of the window for three seconds by default. Each call can set `kind` (neutral, info, success, warning or danger), `position` (left, center or right along the top or bottom) and `duration` in seconds (zero for manual dismissal). Keep prompts that require a decision and errors tied to a field next to the affected control.

Check contrast on the actual surface in both themes: aim for at least 4.5:1 for ordinary readable text and 3:1 for essential control boundaries and focus indicators. Reserve amber for warning symbols and fills, not light-theme text. Pair status color with words or a distinct symbol. Use primary text on tinted banners and the accent foreground on solid danger buttons.

Palette pairs cold white moonstone paper with graphite actions in light mode, and obsidian surfaces with cool silver-white actions in dark mode, matching the brand icons in [`assets/icons/`](../assets/icons/README.md).

| Semantic Role | Light (Moonstone) | Dark (Obsidian) | NanoUI `ui.Theme` / Usage |
| --- | --- | --- | --- |
| Window shell / sidebars / rail | `#F2F3F5` | `#0E1014` | `background` (native `Backdrop.blur` with 84% theme tint; opaque fallback) |
| Primary paper (center, inspector, settings) | `#FFFFFF` | `#15181E` | `surface` (`12px` radius, `1px` border) |
| Paper border | `#E3E5EA` | `#232731` | `border` |
| Elevated surface (composer, popovers) | `#FFFFFF` | `#1B1F27` | Opaque solid fill only; no translucent blur behind text. Border `#D8DCE3` / `#2D323E` |
| Inset fill (code, command blocks, editor) | `#F6F7F9` | `#111419` | Reduces glare on large code/log surfaces |
| User message bubble | `#EEF0F4` | `#212630` | Restrained neutral bubble |
| Text (primary / secondary / hint) | `#121418` / `#59606E` / `#5F6674` | `#ECEFF4` / `#959DAE` / `#8994A6` | `text` / `muted` / `hint` |
| Primary accent | `#16181D` (hover `#262A33`) | `#EAECEF` (hover `#FFFFFF`) | `accent` / `accent_hover` |
| Accent foreground | `#F8F9FB` | `#111318` | `accent_text` |
| Focus ring / links | `#3B6EA5` | `#7AA7D9` | Low-saturation moonsteel blue |
| Success / warning / danger | `#186E4B` / `#B5761B` / `#B73733` | `#36B37E` / `#D99B38` / `#FF7772` | Runtime state, approval boundaries, diffs |
| Context ring track (`--ring-track`) | `#DCE0E7` | `#343B4A` | Keeps the `28%` micro-ring readable on dark elevated surfaces |
| Composer pointer-focus border | `#B6BCC8` | `#454D60` | Subtle border darkening on mouse focus; focus ring reserved for keyboard nav |

## Spatial Architecture

- **Left sidebar (`236px`):** Window controls, collapse toggle, brand header, **新建对话**, search filter, grouped conversation list, and bottom **设置** plus quick light/dark toggle. Becomes an overlay drawer below `800px`. When collapsed, macOS traffic lights remain visible at the top-left of the primary paper.
  - Search the full first nonempty line, not just its preview. Preserve both ends of long titles and model IDs when space is limited.
- **Center conversation paper:**
  - **`44px` clean header:** Displays only the thread title (plus traffic lights and expand toggle when the sidebar is collapsed) and a restrained workspace/branch pill. Conversation actions live in the sidebar menu. Keep the workspace toggle at the right edge.
  - **Timeline:** Centered content column (`max-width: 740px`) with collapsible vertical tool-execution timeline and a bottom dock. The turn navigator is vertically centered in the left gutter above the dock and shows one tick per user message across all pages. The highlighted tick tracks the current turn. Nearby ticks expand on hover. Click, drag or use the arrow keys to navigate. A gentle highlight sweeps across the pending status until the reply starts. Respect reduced motion. Keep tool actions and provider summaries folded under one live status row throughout execution and streaming. The elapsed time above a finished reply expands to show request and tool counts, the ordered tool actions and any provider summary. Within each action, show failures while collapsed, reveal results on the first click and keep raw arguments folded. Pending tool approvals temporarily replace the composer in the dock. Keep the draft and attachments intact, let users scroll the details independently and restore input focus after a decision.
- **Right tabbed workspace panel (collapsed by default):** `470px` wide, resizable from `360px` to `720px`, with one-click wide toggle (`680px`). Top bar holds closable rounded pill tabs on the left and **`+`** (launcher), **`⤢`** (expand), and **`◧`** (collapse) on the right.
- **Rightmost vertical icon rail (`40px`, hidden in M1-minimal mode):** Five linear icon buttons for **审阅** (with change-count badge), **文件管理器**, **终端**, **Git**, and **浏览器**.

## Launcher and Composer

The composer places the editor above the toolbar. The text-only permission picker next to the plus button works in chats with or without a project. Choosing an approval mode does not enable additional tools. Full access requires a separate confirmation that describes unsandboxed commands and external data sharing.

### Empty-state centered launcher

When a thread has no messages, the center paper switches into a vertically biased launcher (`~42%` height, `max-width: 680px`) grouping:

1. `52px` Tanit moonstone icon (no extra rounded-rect shadow wrapper) + **今天想做什么？**.
2. Floating composer shell (`18px` radius, opaque elevated fill, soft two-layer shadow).
3. **Empty-state environment row** (hidden in M1-minimal mode): Single `12px` borderless line immediately below the composer containing:
   - **工作区：tanit (main) ▾** — solid popover switching between `tanit · main` and `自由对话`.
   - **围栏审批 ▾** — solid popover offering **每次询问**, **围栏审批（推荐）**, and **自动放行**. Selecting **自动放行** turns the shield icon amber (`#B5761B` / `#D99B38`). Keep the label in primary text and explain the risk inside the popover; the composer shell material never changes.
4. **Four quick prompt pills:** **审查当前改动**, **排查构建报错**, **梳理架构方案**, and **整理开发文档**. Clicking **appends** the prompt to the end of the draft (without overwriting existing text), focuses the input, and lights up the send button.

Sending the first message smoothly transitions the composer to a bottom-docked conversation layout (`max-width: 740px`) and hides the environment row and quick prompt pills.

### Composer shell and bottom bar

- **Focus behavior:** Mouse clicks subtly darken the composer border (`--composer-focus-border`) without drawing a blue ring; keyboard navigation (`Tab` / `:focus-visible`) renders the focus ring.
- **Placeholder:** `输入消息，或键入 / 调用命令…`. Optional `@` file-reference chips appear above the textarea only when attached.
- **Borderless ghost controls** separated by `1px × 14px` subtle vertical dividers:
  - **Left:** `@` file reference button → unified work-mode selector (**执行 ▾** / **规划 ▾**) → model selector (**claude-sonnet-4 ▾**).
    - **Work-mode selector:** Consolidates modes behind one popover with brief descriptions (**执行**: read/write/commands under approval policy; **规划**: read-only exploration and plan discussion). Planning mode tints the mode icon moonsteel blue. Supports `Shift+Tab` cycling and `/plan` / `/act` commands, keeping the bottom bar compact for future modes. Low-level tool-calling mechanisms (such as programmatic tool calling / PTC) are intentionally excluded from user-facing work modes.
    - **Model selector:** Lists presets and a custom model ID field, plus a **思考深度** segmented control (**关闭** / **标准** / **深度**) tucked inside the popover so it never crowds the bottom bar.
  - **Right:** Context usage micro-ring (visible **only** when the thread has messages; hidden in the empty launcher) opening an estimate popover with **压缩当前上下文** and **从当前节点分叉新对话**, followed by a `32×32` circular high-contrast send button (`opacity: 0.32` when empty, solid `#16181D` / `#EAECEF` when populated, red **停止** pill while streaming).
- **Slash commands (`/`):** Typing `/` at the start of the input opens a solid completion popover listing `/plan`, `/act`, `/review`, `/terminal`, `/compact`, and `/new` with `↑`/`↓`, `Enter`/`Tab`, `Esc`, and click selection.
- **Popover direction:** In the centered empty launcher, `/` and bottom-bar popovers open **downward** so they never cover the Tanit icon, heading, or input text; environment-row popovers center symmetrically below their triggers. In bottom-docked conversation mode, composer popovers open **upward**.

## Workspace Panels and Standalone Settings

- **Board (看板)** opens from the workspace launcher or tab chooser. Keep the current approval request above the scrollable sections and route review back to the original conversation. Show the project folder, latest turn, background task output links and recorded writes only when available. Section folding belongs to the conversation. A recorded write describes an action in history, not the current Git diff.
- **Queued follow-ups** expand from the composer count. Removing a message preserves the order of the remaining messages, the draft and any pause. Resuming is a separate action.
- **Tool activity** shows a count of failed, denied, canceled, uncertain or unreadable results beside the elapsed time. Inspect the expanded steps for the individual outcomes.

- **Launcher (`+`):** Minimal centered stack of five cards (**审阅**, **文件管理器**, **终端**, **Git**, **浏览器**) without shortcut clutter.
- **Review (**审阅**):** Toggle between **本轮改动** and **全部未提交**, view line diffs, mark files reviewed, and click any diff line to open an inline comment box (`⌘Enter` or **发给 Tanit**) that feeds `@path:line` straight back into the conversation.
- **Files and lightweight editor (**文件管理器**):** Collapsible directory tree paired with a monospace line-numbered editor and save action in one panel.
- **Lightweight terminal / command output (**终端**):** Warp-style collapsible structured command blocks (exit-status dot, duration, expandable output, and **将报错发到对话** on failure) above a `$ ` input bar and status footer. Avoids embedding a heavy VT emulator prematurely.
- **Git:** Branch summary, staged/unstaged toggles, and local commit box.
- **Browser (**浏览器**):** Address bar and preview surface. Intended for a separately embedded native web view; the main workbench remains pure NanoUI.

### Standalone settings (v4 offline checkpoint)

The [ownership map](design/settings.md) reconciles the seven earlier pages with twelve long-term owners. Only **常规**, **供应商与模型** and **网络与代理** appear in navigation and keyword results for this review. The other owners are 工作区, 智能体, 指令与模板, 内置工具, 技能, MCP 服务, 权限与安全, 数据管理 and 关于与更新. Existing project and approval actions remain in the workbench. Do not add placeholder pages.

- Use a full-height 224–240 px sidebar with Back, search and a fixed brand footer. At 790 px and below it becomes a drawer. Keep the page title stationary and scroll the rows. Esc and outside clicks dismiss only the top overlay. Leaving either changed form requires explicit discard or a return to editing. Back restores the conversation draft and focus.
- **常规** owns appearance, reading size, follow, send gesture and shortcut reference. Apply reversible changes immediately.
- **网络与代理** shows the applied route above the draft. Offer direct, simulated system HTTP and manual HTTP with separate optional authentication and exact-host bypass. A cancellable draft test does not apply changes. Discovery, provider checks and chat use only the applied route. No direct retry on failure.
- **供应商与模型** separates saved connections from templates. Select the protocol, check the request destination and authentication, then manage models on the same page. Advanced options start collapsed. Compare edits to the selected template or saved profile, not an empty form. Probe, save and activation are distinct. Tool declarations never authorize actions.
  - Keep the possible cost of a connection test visible before submission, above the actions when space is tight.
  - Use a single dropdown for 请求协议, not tabs. The selected value takes the same space regardless of the number of adapters. Keep the scrollbar at the viewport edge, outside the form's interactive area, with at least 16 px of horizontal inset in compact layouts and 24 px on desktop.
- OpenAI and Ollama marks come from [Simple Icons](../src/ui/brands/README.md). Trademarks belong to their owners. Example addresses and models do not imply verified provider compatibility. Hosted tools and per-conversation capability controls are outside this checkpoint.

## Phased Delivery and NanoUI `0.16.3` Mapping

All APIs below should be verified against the pinned NanoUI `0.16.3` source before implementation.

| Area | NanoUI `0.16.3` Capability | Target Phase |
| --- | --- | --- |
| Window shell and backdrop | `app.newWindow(.{ .title_bar = .hidden, .backdrop = .auto, .icon = ... })` | M1 |
| Centralized theme tokens | Dedicated `src/ui/theme.zig` writing `c.theme` fields | M1 |
| Clean header, timeline, composer | `ui.div`, `ui.scrollBox`, `ui.markdown.view`, `ui.textArea`, `kit.popover` | M1–M2 |
| Tool timeline and inline approvals | `kit.timelineItem`, `kit.alert` / lightweight `ui.div` | M2–M3 |
| Standalone settings view | In-window navigation, `ui.textField`, `ui.toggle`, `ui.button` | M1; expand as features ship |
| Right `40px` rail and tabbed panels | Vertical icon rail, `ui.panes` / drag handle, closable pill tab bar | M3–M4 |
| Structured terminal command blocks | Collapsible `ui.div` blocks consuming background `bash` output pipes | M3–M4 |
| Embedded browser panel | macOS `Window.dockPage` exists in `src/window.zig` (`WKWebView`). Windows `WebView2` dock exposure and cross-thread wake (`redrawFromAnyThread` on Windows) must be verified separately in the pinned source before implementation. | Future |
