# CLI recovery and module boundaries Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make interrupted dependent edits reviewable and require a new check on a resumed verified repair.

**Architecture:** Keep the CLI entry thin; separate argument parsing, terminal orchestration and turn execution from storage. Separate the worker from Chat's host-facing API. Preserve shared core behavior and existing snapshot compatibility.

**Tech Stack:** Zig 0.17.1, std.Io, Python loopback and pseudo-terminal checks.

**Spec:** [Next harness scenario](../../progress.md#harness-and-cli-stage-checklist), [architecture](../../architecture.md).

## Global Constraints

- Preserve the desktop, file format, tool approval scope and checkpoint ordering. Do not replay effects.
- Chinese user messages, English engineering records. No version or dependency changes.

## Review Focus

- Kill after the first edit: only the recorded file should be reported as changed.
- Read-only status must issue no POST or execute an operation.
- A resumed turn cannot reuse an old read baseline or verification result.
- Failed or denied writes must not count as completed edits.
- Large or malformed arguments must not expose file contents in status.

---

### Task 1: Interrupted repair

- [x] Extend `tests/cli_tools.py` with a two-module rename interrupted before the second edit. Inspect disk and `/status` before continuing.
- [x] Add a bounded, local record summary in `src/cli/recovery.zig`. Exercise failed edits, fresh approval, fresh checks and independent execution of the repaired fixture.

### Task 2: Responsibility boundaries

- [x] Split `src/cli.zig` into `src/cli/` modules, retaining the build root. Move CLI-specific siblings together. Separate `src/core/chat.zig` host and worker concerns and shorten long configuration literals.
- [x] Run `zig build`, `zig build test`, the CLI suites and standard replay; check Windows and ARM Mac headless cross-builds and update architecture and progress. Review the resulting module lengths, not an arbitrary project-wide line quota.
