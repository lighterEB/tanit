# Tanit settings inventory

The native V6 navigation includes General, Shortcuts, Network & Proxy, Providers & Models, Agents, Skills, MCP Servers, Plugins, Permissions & Security, Data Management and About. Some sections expose read-only information or unavailable controls. The [native architecture](../architecture.md) describes the running app. No prototype action reads system proxy settings, contacts a provider, runs tools or writes configuration.

## Seven earlier pages → twelve long-term owners

Only the three **Review** rows appeared in the [earlier prototype](workbench-prototype.html). The following table records that historical scope, not the native navigation. It uses the [release WBS](../superpowers/plans/2026-12-28-release-wbs.md) names.

| Owner | Earlier page | Scope | Responsibility |
| --- | --- | --- | --- |
| 常规 | 常规 | **Review** | Theme, reading size, follow, send gesture and shortcut reference. Notifications and shortcut editing later. |
| 工作区 | 工作区 | Later | Project, editor, Git and environment defaults, not access policy. |
| 供应商与模型 | 供应商与模型 | **Review** | Display name, protocol, URL, provider authentication, models, default, tool declaration, usage and KiB budget. |
| 智能体 | New | Later | Roles and references to models and capabilities, never grants. |
| 指令与模板 | 工具与扩展 | Later | Persistent guidance versus explicitly inserted prompts. |
| 内置工具 | 工具与扩展 | Later | Native tool parameters, not provider-hosted search or MCP. |
| 技能 | 工具与扩展 | Later | Installable content, provenance, scope and updates. |
| MCP 服务 | 工具与扩展 | Later | Service lifecycle, authentication, tools and logs. |
| 网络与代理 | 供应商与模型 | **Review** | Shared route for discovery, connection checks and chat. Not subprocess environments. |
| 权限与安全 | 权限与安全 | Later | Trust, enforcement, revocation and credential storage. |
| 数据管理 | 数据管理 | Later | Local history, recovery, transfer and optional sync. |
| 关于与更新 | 关于 Tanit | Later | Version, licenses, diagnostics and upgrades. |

Project selection, browsing, Git review, explicit instructions and skills, one-time approvals and individual conversation actions stay in the workbench. A hidden settings owner does not remove a working action. Opening a project must not run extensions. Imported settings cannot grant trust. Exports omit credentials and grants; history deletion requires confirmation and never removes project files.

## Checkpoint walkthrough

- **常规:** change reversible preferences immediately. The shortcut reference reflects the send gesture. Enter while composing text must not submit. Repeated New Chat returns to the same unsent draft.
- **网络与代理:** compare the applied route with direct, simulated system HTTP or manual HTTP. Manual accepts a host, port, optional demo authentication and exact bypass hosts. Try `proxy.invalid` to simulate failure and `127.0.0.1` to bypass it for the local fixture. Testing the draft can be cancelled and never applies it. Only 应用 changes subsequent operations. No fallback, replay, PAC or SOCKS. Password and provider key are separate presence flags, not credential inputs.
- **供应商与模型:** choose Chat Completions, Responses or Anthropic Messages independently of the template. Show the actual request URL and authentication before model discovery and manual entry. Keep advanced options collapsed and show Chat-only usage settings only for Chat. Opening a template, expanding controls or reverting to the initial values is not an edit. Invalidate discovery when the address, protocol or authentication changes. Test without history, save, then explicitly activate. Never redirect existing conversations to another protocol or endpoint. Tool support grants no permission. The local byte limit is not a token window.
- **Navigation:** search by keyword and press Enter. At narrow widths open the drawer and move between provider list and editor. Esc or an outside click dismisses only the top overlay. Leaving a changed form offers 继续编辑 or 放弃更改. Back returns to the conversation draft. Browser behavior does not verify native persistence, routing, input methods or platform integration.
