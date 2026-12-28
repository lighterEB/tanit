# Tanit settings inventory

This is a product proposal, not a list of shipped features. The [offline prototype](workbench-prototype.html) shows placement and proposed defaults. It never writes native settings. The [native architecture](../architecture.md) describes current behavior.

## Navigation and ownership

Keep seven destinations in three groups. A setting has one owner. The composer selects a model and overrides a conversation; it does not maintain a second provider directory. File browsing, Git diffs, approvals and individual conversation actions stay in the workbench.

| Destination | Native baseline | Prototype only or proposed |
| --- | --- | --- |
| 常规 | Light/dark, auto-follow, fixed keyboard shortcuts, reusable unsent draft | System appearance, text size, density, code wrap, send gesture, shortcut editing, notification preferences |
| 供应商与模型 | Endpoint/model profiles, temporary credentials, discovery, probe, tool flag, usage request, KiB budget | Unified catalog, separate save and activation, per-model capability defaults, conversation overrides, protocol and account constraints |
| 工作区 | Project selection before first send, recent projects, local browsing, explicit guidance and Git review | Startup policy, recent-list controls, project exclusions, preview and editor preferences, Git defaults |
| 工具与扩展 | Individually approved tools, explicit instructions and skills | Default work mode, tool availability, guidance sources, prompt templates and optional MCP connections |
| 权限与安全 | One-time approvals, no automatic execution, history bound to exact endpoint, keys not serialized | Project restrictions, transmission previews, permission review and revocation, optional OS credential storage |
| 数据管理 | Local plaintext history, drafts, recovery, lock and corruption protection | Storage inspection, retention, scoped export, import preview, backup and cleanup |
| 关于 Tanit | Product and toolchain information | Version and update checks, runtime diagnostics, redacted support reports, licenses |

## Proposed delivery order

**First — daily use and safety.** Implement navigation, keyword search and back behavior; preserve drafts. Separate provider selection, testing, saving and activation. Show missing credentials, unsupported options and actual destinations before sending. Support theme, reading, send gesture and project restrictions. Show local data location and write health without exposing content.

**Next — project workflows.** Add per-project filtering and editor preferences, configurable shortcuts, notifications, reusable prompts, model capability overrides, backup/export and permission review. Offer preview and explicit confirmation for any change affecting files or history.

**Later — integrations.** Evaluate additional API protocols, image transport, hosted search, priority processing and reasoning controls per provider. Evaluate MCP, OS credential stores, updates and support exports separately. No account privilege, API compatibility or platform support is implied by a catalog entry.

## Rules for implementation

- Global preferences apply immediately if reversible. Provider forms use an explicit save; leaving with changes offers cancel or discard. Changing the endpoint clears credentials and invalidates stale discovery. Never run a test or send a message automatically.
- Scope model defaults by provider, endpoint, protocol and model ID. Session overrides apply only to their original scope. Keep the local byte limit separate from token budgets. Incompatible settings must not silently change the destination or increase cost.
- Tool availability is not permission. Project restrictions may narrow global policy, never grant additional access. Search exclusions are not a sandbox. New extensions start disabled. Imported settings cannot enable tools or restore trust.
- Keep history until explicit action by default. Explain what deletion affects, require confirmation and never remove project files. Exports omit credentials and permission grants; diagnostic reports exclude prompts, file contents and credentials by default.
- Planned settings are searchable read-only descriptions, not disabled switches presented as functional controls. Remove the planning label only when the actual behavior and persistence are verified on the target platform.
