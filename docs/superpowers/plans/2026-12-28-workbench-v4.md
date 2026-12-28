# Tanit interaction prototype Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Freeze a clickable review baseline without changing the native app.

**Architecture:** One offline HTML document with in-memory fixtures. Preserve v3 as a separate reference.

**Tech Stack:** HTML, CSS, plain JavaScript.

**Spec:** [Desktop design](../../design.md)

## Global Constraints

Simplified Chinese interface. No network, real credentials, file operations or commits.

## Review Focus

Repeated New preserves drafts; history cannot change destinations; dirty edits survive cancellation; saving does not activate; narrow screens keep actions reachable.

---

### Task 1: Launcher and history
**Files:** `docs/design/workbench-prototype.html`, `docs/design/workbench-v3.html`
- [x] Confirm v3 always adds a thread. Archive it unchanged.
- [x] Build a single launcher, project groups and per-thread model choices. Check draft retention and history destination locking.

### Task 2: Provider management
**Files:** `docs/design/workbench-prototype.html`, `docs/design.md`
- [x] Verify v3 lacks independent activation. Add a supplier list, editable model list, simulated credentials and explicit activation.
- [x] Cancel a dirty navigation and save an inactive provider. Check selection, narrow layout and theme in browser preview; link both references.
