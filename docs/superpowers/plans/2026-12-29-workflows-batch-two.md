# Agent Workflows Batch Two Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Extend local workflows to bounded remote tools, editable roles, explicit instructions and templates, model policies and opt-in native credential storage while investigating execution stalls.

**Architecture:** Keep the CLI responsible for selecting trusted user settings and approving actions. Reuse the MCP lifecycle, tool catalog, network policy and cumulative task budgets. Provider and tool credentials stay separate.

**Tech Stack:** Zig 0.17.1, macOS, MCP 2025-06-18, Python loopback fixtures.

**Spec:** [WBS 2.2, 2.3, 2.7, 3.2](2026-12-28-release-wbs.md), [architecture](../../architecture.md).

## Global Constraints

- No UI changes, release, commits, external service access without authorization or real keychain mutation in tests.
- No automatic retry, redirects, tool grants from configuration or disclosure of secrets. English engineering records; Simplified Chinese CLI.
- Separate Intel macOS evidence from deferred Windows and ARM Mac acceptance.

## Review Focus

- Do not send model keys to MCP or allow transport fallback.
- Limits must survive continuation without expanding existing budgets implicitly.
- Profile updates must not follow symlinks or overwrite an unrelated profile.
- Template substitution must not evaluate scripts, environment variables or nested placeholders.
- Timeout and command cleanup must remain bounded and observable.

---

### 1. Transport and execution

- [x] Add explicit HTTP/SSE connections, independent bearer references and session teardown. `tests/mcp_http.py` passed denial, JSON, chunked SSE, ID checks, redirects, malformed acknowledgments, size and time limits, token isolation and DELETE. The stdio workflow also passed.
- [x] Reproduce the post-approval stall with `tests/cli_tools.py` and a real sleeping child. Stack samples showed the joining host and a worker waiting in `Job.publish`. Stop now releases the checkpoint barrier without authorizing continuation. The unchanged two-second turn and five-second process deadlines passed with one POST and a persisted canceled pair, including the existing four-approval regression in the same suite.

### 2. Role and context policy

- [x] Implement role lifecycle, qualified skill ceilings and task caps. `tests/cli_agents.py` covered no-clobber writes, validation and symlink refusal. `tests/cli_policy.py` confirmed that increasing a role cap after a 429 did not raise the saved one-request budget on restart or trigger another POST.
- [x] Add user instructions, literal templates and model policy. The loopback fixture verified ordering, missing/unused variables, source-qualified skills, session isolation, usage details and rejection of tool declarations exceeding the measured request byte limit.

### 3. Credential storage and integration

- [x] Link the macOS CLI with Security.framework and select model credentials explicitly. CLI Zig tests covered exact identity, secret validation and delete confirmation. Invalid command forms failed without echoing arguments. No personal Keychain was accessed; native storage operations remain unverified.
- [x] Native Intel macOS headless and desktop builds, core (27), desktop target (39), CLI Zig tests (33, overlapping), nine CLI/transport scripts, local protocol and proxy automation, formatting and standard replay (11/11) passed. Windows x64 CLI cross-compilation passed; Windows and ARM64 Mac native execution, external HTTPS and hosted inference were not verified. See [progress](../../progress.md).
