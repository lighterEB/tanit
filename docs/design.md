# Desktop UI Design (Moonstone Minimal)

The [v4 interaction prototype](design/workbench-prototype.html) is the review baseline for the launcher, grouped sidebar, settings and provider management. New Chat returns to one draft; only sending adds a history row. Saving a provider does not activate it. Explicit activation selects its default model for the launcher without redirecting existing conversations. All data, credentials, discovery, approvals and replies are simulated in memory and reset on reload.

The [v3 concept](design/workbench-v3.html) retains the full workspace and M1 comparison, including the right rail, slash commands and tabbed panels described below. Neither prototype is part of the Zig build.

> **Implementation status:** The native workbench has a responsive sidebar, launcher, model picker, conversation timeline and project file/Git review. Settings include preferences, named connections, Chat Completions, Responses, Anthropic Messages, model lists, isolated probes and a separate network form. Native security, storage and about information remains accessible. The catalog sits beside the editor at 1080 px and above and collapses on smaller windows. The offline prototype reviews only the three first-release workflows. Reasoning controls, work modes and the full tabbed workspace remain design targets. See the [verification log](progress.md) for acceptance gaps.

The product interface uses Simplified Chinese. Labels and examples below are kept verbatim.

## Color System (Moonstone Minimal)

Palette pairs cold white moonstone paper with graphite actions in light mode, and obsidian surfaces with cool silver-white actions in dark mode, matching the brand icons in [`assets/icons/`](../assets/icons/README.md).

| Semantic Role | Light (Moonstone) | Dark (Obsidian) | NanoUI `ui.Theme` / Usage |
| --- | --- | --- | --- |
| Window shell / sidebars / rail | `#F2F3F5` | `#0E1014` | `background` (subtle backdrop material under `Backdrop.auto`) |
| Primary paper (center, inspector, settings) | `#FFFFFF` | `#15181E` | `surface` (`12px` radius, `1px` border) |
| Paper border | `#E3E5EA` | `#232731` | `border` |
| Elevated surface (composer, popovers) | `#FFFFFF` | `#1B1F27` | Opaque solid fill only; no translucent blur behind text. Border `#D8DCE3` / `#2D323E` |
| Inset fill (code, command blocks, editor) | `#F6F7F9` | `#111419` | Reduces glare on large code/log surfaces |
| User message bubble | `#EEF0F4` | `#212630` | Restrained neutral bubble |
| Text (primary / secondary / muted) | `#121418` / `#59606E` / `#8C93A1` | `#ECEFF4` / `#959DAE` / `#636A79` | `text` / `muted` / secondary hints |
| Primary accent | `#16181D` (hover `#262A33`) | `#EAECEF` (hover `#FFFFFF`) | `accent` / `accent_hover` |
| Accent foreground | `#F8F9FB` | `#111318` | `accent_text` |
| Focus ring / links | `#3B6EA5` | `#7AA7D9` | Low-saturation moonsteel blue |
| Success / warning / danger | `#1E8759` / `#B5761B` / `#C73E3A` | `#36B37E` / `#D99B38` / `#E25B58` | Runtime state, approval boundaries, diffs |
| Context ring track (`--ring-track`) | `#DCE0E7` | `#343B4A` | Keeps the `28%` micro-ring readable on dark elevated surfaces |
| Composer pointer-focus border | `#B6BCC8` | `#454D60` | Subtle border darkening on mouse focus; focus ring reserved for keyboard nav |

## Spatial Architecture

- **Left sidebar (`236px`):** Window controls, collapse toggle, brand header, **新建对话**, search filter, grouped conversation list, and bottom **设置** plus quick light/dark toggle. Becomes an overlay drawer below `800px`. When collapsed, macOS traffic lights remain visible at the top-left of the primary paper.
- **Center conversation paper:**
  - **`44px` clean header:** Displays only the thread title (plus traffic lights and expand toggle when the sidebar is collapsed) and a restrained workspace/branch pill. No `ⓘ` info button or horizontal panel switcher buttons.
  - **Timeline:** Centered content column (`max-width: 740px`) with collapsible vertical tool-execution timeline and non-blocking inline approval cards (**允许一次** / **本会话允许同类** / **拒绝**).
- **Right tabbed workspace panel (collapsed by default):** `470px` wide, resizable from `360px` to `720px`, with one-click wide toggle (`680px`). Top bar holds closable rounded pill tabs on the left and **`+`** (launcher), **`⤢`** (expand), and **`◧`** (collapse) on the right.
- **Rightmost vertical icon rail (`40px`, hidden in M1-minimal mode):** Five linear icon buttons for **审阅** (with change-count badge), **文件管理器**, **终端**, **Git**, and **浏览器**.

## Launcher and Composer

### Empty-state centered launcher

When a thread has no messages, the center paper switches into a vertically biased launcher (`~42%` height, `max-width: 680px`) grouping:

1. `52px` Tanit moonstone icon (no extra rounded-rect shadow wrapper) + **今天想做什么？**.
2. Floating composer shell (`18px` radius, opaque elevated fill, soft two-layer shadow).
3. **Empty-state environment row** (hidden in M1-minimal mode): Single `12px` borderless line immediately below the composer containing:
   - **工作区：tanit (main) ▾** — solid popover switching between `tanit · main` and `自由对话`.
   - **围栏审批 ▾** — solid popover offering **每次询问**, **围栏审批（推荐）**, and **自动放行**. Selecting **自动放行** turns only the shield icon and label amber (`#B5761B` / `#D99B38`) with a risk note inside the popover; the composer shell material never changes.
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
