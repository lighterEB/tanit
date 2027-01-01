# Native workbench component checklist

Scope covers the session list, composer, tool timeline, workspace tabs and a vertical per-conversation board. Keep one harness, the existing NanoUI editor, Moonstone and Obsidian roles, and the current authority for approval, jobs and review. The board has its own workspace tab alongside Workflow so opening it does not load roles or change tool permissions.

## Implementation order

- [x] Inspect the current thread and workspace ownership, draft and approval paths, background task snapshots and review actions. Preserve existing local edits.
- [x] Session rows. Distinguish unread, running, failed and waiting states in compact rows and accessible labels. Keep keyboard menu focus visible.
- [x] Composer. Let users inspect queued follow-ups and remove a specific entry without losing the current draft or resuming a paused queue. Preserve IME and send handling.
- [x] Tool timeline. Surface unsuccessful calls on the collapsed turn and keep individual tool details expandable with visible keyboard focus.
- [x] Workspace. Add a localized Board entry to the launcher and tab chooser, keep narrow layouts usable and reveal the adjacent tab on close. Preserve the existing workspace launcher and per-thread tab state.
- [x] Board. Compose collapsible sections for attention, project, latest turn, background jobs and recorded writes. Hide absent data, distinguish uncertain outcomes, and route to existing conversation, output and review controls. Keep folding local to each thread. Do not infer a plan or generated artifact from arbitrary message text.
- [x] Document the actual interactions and update existing relevant playback in place. Exercise board navigation, folding and draft retention. No new test files.

## Acceptance

- [x] Check changed Zig formatting, diff hygiene and Zig 0.17.1 desktop build.
- [x] Run the existing Zig suite including layout playback. Investigate failures and rerun affected paths.
- [x] Cross-build Windows x64. Record native and cross-build evidence separately.
- [x] Run automated macOS ARM64 window playback using an isolated session. Check the Chinese board, unknown outcome, folder collapse, compact layout and return to the unsent draft.
- [x] Check the macOS bundle with tests/package.py and Windows x64 resources statically.
- [ ] Complete hands-on macOS checks for both languages, both themes, wide and compact layouts, keyboard focus, Chinese IME, queue edits, tab switching and approval without accidental execution.
- [ ] Complete the same hands-on Windows checks on a Windows host.

## Evidence and outstanding checks

The first launcher playback exposed an immediate panel close. Returning after launcher selection prevents the file and workflow ownership check from closing a newly selected board. The existing playback now covers this path and the tab chooser. It also checks removal of the middle queued message while paused, with the remaining order and draft preserved. No test file was added.

The English light macOS window replay used a disposable Git repository. In a compact window, selecting a recorded write opened Review with the actual removed and added lines. Returning through Board restored the draft and editor focus. The English dark layout was also rendered offscreen with one successful write and one failed read. The board now separates reply completion from the number of calls needing attention.

Two English dark macOS window runs used a local scripted HTTP service and real desktop controls. The first returned from Board to the pending file creation request. Denying it left the project empty, recorded a denied outcome and produced no second HTTP request. Removing the second queued message preserved the first, the pause and the unsent draft. The other run approved one harmless echo command. Board showed exit code zero and View output opened the corresponding standard output. These runs verify UI and local tool behavior with scripted responses. They do not establish live model behavior or hands-on acceptance.

A separate English light macOS replay switched between two project chats. Each retained its own draft and Recorded writes disclosure state. Returning to the first chat preserved its folded section and selected Board tab. Returning to chat returned focus to that chat's draft.

The compact English playback in `src/ui_playback.zig` opened Browser, resized to 600 × 480, opened Board and Background jobs, selected Board again and pressed its accessible Close control. The Board tab disappeared and Background jobs remained visible. The desktop suite passed with two skips. Windows x64 cross-compilation and static package inspection passed. Neither demonstrates hands-on Windows behavior.

## Remaining manual acceptance matrix

Repeat on macOS ARM64 and Windows x64 in English and Simplified Chinese, alternating light and dark appearances. Record OS, build, locale, theme, observed behavior and any failure for each run.

1. Start a draft in a project chat. Use the Chinese IME to accept a candidate with Return and dismiss another with Escape. Verify that nothing sends, the draft remains editable and the workspace stays open.
2. Navigate with Tab and Shift-Tab through the conversation menu, queue disclosure, Board sections and tab controls. Confirm visible focus and readable labels. Close a middle tab and verify the adjacent tab becomes visible.
3. Switch between two chats with different folded sections. Resize between split and compact layouts. Confirm that draft text, selection of the workspace tab and folded sections belong to the correct chat.
4. During a reply, queue two messages and leave a third draft. Open Board at a pending write, return to the request and deny it. Verify the target is unchanged. Remove one queued message and confirm that nothing resumes or sends without a separate action.
