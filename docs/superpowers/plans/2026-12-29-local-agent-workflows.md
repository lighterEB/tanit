# Local Agent Workflows Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Use a user-selected role, scoped project guidance and an explicitly connected local MCP tool in a bounded CLI workflow, with actionable timeout diagnostics.

**Architecture:** Keep transport, role resolution and request progress independent. The CLI owns local configuration and connections. The existing catalog, budgets and approval path remain the execution boundary.

**Tech Stack:** Zig 0.17.1, native macOS CLI, Python subprocess fixtures, MCP stdio 2025-06-18.

**Spec:** [Release WBS 2.2, 2.5, local part of 2.7](2026-12-28-release-wbs.md), [architecture](../../architecture.md).

## Global Constraints

- Preserve user changes and session binding. No frontend changes, new dependencies, release or Git publication.
- English engineering records and Simplified Chinese CLI. No project auto-start, implicit grants, credential inheritance or automatic replay.
- Defer remote MCP, service authentication, delegation and unavailable platform acceptance.

## Review Focus

- A role cannot enable disabled tools or redirect a conversation.
- Nested instructions must not follow links or include a sibling directory.
- Reading configuration must never spawn a server.
- A denied or unlisted call must not reach the service; protocol failures must close the child.
- A stalled inference must be distinguishable from a wait for a human or a tool, without logging content.

---

### A. Role and scope

- [x] Implemented user profiles, named session binding and root-to-leaf directory guidance. `/context` previews transient input locally.
- [x] `tests/cli_workflows.py` checked denied access, missing role on restart, mismatched model and sibling isolation. CLI Zig tests covered symlink refusal.

### B. Local MCP

- [x] Implemented `src/core/mcp.zig` and `src/cli/mcp.zig` for opt-in, confirmed stdio sessions, initialization, listing, tool calls and disconnect.
- [x] The combined fixture verified the `mcp_call` adapter, individual approval, denial, invalid IDs, service failures, timeout and child exit.

### C. Inference diagnostics

- [x] `tests/cli.py` distinguished silent headers and streaming before/after text. The CLI samples the phase before cancellation, without logging content or retrying.

### D. Integration

- [x] Native builds and the combined local workflow passed. See [evidence and limitations](../../progress.md#local-agent-workflows--2026-12-29) for the unresolved intermittent command hang and failed online TLS attempt. No migration, release or commit.
