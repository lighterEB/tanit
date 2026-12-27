# Desktop UI Design (Moonstone Minimal)

This guide defines Tanit's target desktop visual language and interaction model. Use the self-contained interactive reference prototype at [`docs/design/workbench-prototype.html`](design/workbench-prototype.html) (embeds light and dark 128px icons, no external dependencies, excluded from the Zig build) to inspect light/dark themes, full-workbench vs. M1-minimal modes, and desktop vs. narrow viewports.

> **Implementation status:** This document specifies the **target design**. The M1 workbench implements the light and dark palettes, responsive sidebar, centered launcher, quick prompts, model ID popover, docked conversation composer, and an in-window settings view. Settings support endpoint configuration, a cancellable connection test, theme selection, and auto-follow. Tool and workspace settings explain the current limits. Project threads support recent directories, local editing, explicit project instructions and skills, individually approved file operations and shell commands, expandable results and a responsive files/Git panel. Preset models, reasoning depth, work modes, slash commands, context controls and the full tabbed workspace remain future targets. Features are delivered incrementally per milestone (see [architecture](architecture.md#later-milestones-not-implemented) and [verification log](progress.md)).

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
- **Standalone settings workbench:** Replaces the main view in-window via **设置** or `⌘,`, returning losslessly with **← 返回对话** or `Esc`. Left `220px` sidebar with search and five focused categories: **偏好与外观**, **模型与端点**, **工具与安全**, **工作区与数据**, and **关于 Tanit**. Right paper renders flat horizontal rows centered at `720px` max width.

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
