---
name: tanit-ui
description: Design, implement or review Tanit's native NanoUI workbench. Use for layout, themes, Chinese UI copy, keyboard and IME behavior, settings, conversation controls, tool approvals and recovery, including UI regressions.
---

# Tanit desktop UI

Start with the task the user must finish and what must survive a cancellation, resize or interruption. For a defect, reproduce the failing sequence before changing anything. For a review, report findings rather than editing files.

## Choose the right reference

Use `docs/design.md` for shared rules and the affected surface. For settings, also check `docs/design/settings.md`. The v4 prototype covers launcher and settings flows; v3 illustrates the larger workspace. Neither proves native support. Inspect the current implementation and existing tests when available. If only this skill is attached, state which evidence is missing rather than assuming linked files were loaded. The skill grants no file or execution permissions.

## Make the smallest consistent change

- Reuse NanoUI controls and Moonstone/Obsidian roles. Keep conversation text spacious and lists compact. Prefer alignment to nested cards. Reserve emphasis for the primary action, focus and meaningful status. Do not import a website's palette or layout.
- Provide concise English and Simplified Chinese labels and errors through the paired desktop catalog. Check both locales at narrow widths, including keyboard focus and accessible names. Say what happened and what the user can do. Keep commands, paths and model IDs exact. Let users distinguish long names before acting, without relying on hover or color alone.
- Trace the affected control from entry to exit, including keyboard focus, pending work, dismissal and failure where relevant. Keep drafts intact. Do not invent actions the host cannot perform.

## Check the affected path

Choose relevant cases, not a full product audit:

- **Settings:** At compact and wide widths, distinguish two profiles with the same model ID. Probe, save and activate separately. Confirm which connection is active and that existing conversations keep theirs. Dismiss the top overlay without click-through and check where focus returns.
- **Composer:** Confirm a Chinese IME candidate with Enter without sending. Use Escape during composition without closing a surrounding overlay. After composition, check the configured send gesture and that one action sends only once.
- **Agent:** Review the action, target and grant scope before approval. Verify refusal does not look like execution. Stop after a confirmed change, then reopen the conversation: retain known effects, distinguish unknown outcomes from failure and never replay automatically.

Check changed surfaces in both themes, including visible keyboard focus and readable status text. Use existing tests where possible. Report observed behavior, expected behavior and the smallest correction for each finding. Separate automated checks, cross-builds and hands-on macOS and Windows results. Mark untested paths explicitly; a prototype or screenshot cannot verify native input.
