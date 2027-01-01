//! Read-only view of one conversation. Actions return to the owning workbench.
const std = @import("std");
const ui = @import("nanoui").ui;
const i18n = @import("../i18n.zig");
const runtime = @import("../runtime.zig");
const Chat = runtime.Chat;
const controls = @import("controls.zig");
const Palette = @import("theme.zig").Palette;
const Message = @import("../core/provider.zig").Message;
const Board = @This();

const Section = enum { board_project, board_turn, jobs, board_writes };
folded: std.EnumSet(Section) = .{},
checked_end: ?usize = null,
issues: usize = 0,

pub const Action = union(enum) { back, files, review, path: []const u8, output: usize };

pub fn toolStatus(result: ?@import("../core/tools.zig").Result) i18n.Key {
    const value = result orelse return .invalid_record;
    if (value.invalidArguments()) return .tool_not_run;
    if (value.uncertain == true) return .result_unknown;
    return switch (value.status) {
        .success => .success,
        .failed => .failure,
        .denied => .denied,
        .canceled => .interrupted,
    };
}

pub fn toolIssues(c: *ui.Context, records: []const Message) usize {
    var count: usize = 0;
    for (records) |record| {
        if (record.role != .tool) continue;
        const result = std.json.parseFromSliceLeaky(@import("../core/tools.zig").Result, c.alloc(), record.content, .{}) catch null;
        if (toolStatus(result) != .success) count += 1;
    }
    return count;
}

pub fn turnReason(c: *ui.Context, outcome: Chat.Outcome) ?[]const u8 {
    return switch (outcome.kind) {
        .complete => null,
        .stopped => if (outcome.pause) |reason_key| switch (reason_key) {
            .no_progress => i18n.tr(.no_progress),
            .uncertain => i18n.tr(.verify_operation),
            .invalid_call => i18n.tr(.unexecuted_call),
            .connection => i18n.tr(.model_idle),
            .timeout => i18n.tr(.err_timeout),
            .task_timeout => i18n.tr(.err_task_time),
            .requests => i18n.tr(.err_request_limit),
            .output => i18n.tr(.err_task_output),
        } else i18n.tr(.turn_stopped),
        .truncated => i18n.tr(.turn_truncated),
        .denied => i18n.tr(.turn_denied),
        .tool_limit => i18n.tr(.turn_limit),
        .context_limit => i18n.tr(.context_limit),
        .failed => switch (outcome.http_status) {
            0 => if (outcome.failure_kind) |failure| i18n.tr(switch (failure) {
                .empty => .empty_reply,
                .stream => .invalid_stream,
                .provider => .incomplete_response,
                .tool => .bad_tool,
            }) else i18n.tr(.turn_failed),
            401, 403 => i18n.tr(.auth_failed),
            else => i18n.fmt(c, .turn_http, .{outcome.http_status}),
        },
    };
}

fn section(s: *Board, c: *ui.Context, p: Palette, id: Section, count: ?usize) bool {
    const key: i18n.Key = switch (id) {
        inline else => |tag| @field(i18n.Key, @tagName(tag)),
    };
    ui.key(c, @tagName(id));
    const head = ui.div(c).row().wFull().itemsCenter().gap(6).pt(5);
    defer head.end();
    if (controls.disclosure(c, p, i18n.tr(key), !s.folded.contains(id))) s.folded.toggle(id);
    if (count) |n| ui.text(c, c.print("{d}", .{n}), .{ .size = 12, .color = p.hint });
    ui.div(c).grow().h(1).bg(p.divider).end();
    return !s.folded.contains(id);
}

pub const Writes = std.StringArrayHashMapUnmanaged(usize);

pub fn recordedWrites(c: *ui.Context, records: []const Message) Writes {
    var paths: std.StringArrayHashMapUnmanaged(usize) = .empty;
    var i: usize = 0;
    while (i + 1 < records.len) : (i += 1) {
        const write = @import("../runtime/recovery.zig").recordedWrite(c.alloc(), records[i], records[i + 1]) catch continue;
        if (write) |req| {
            const entry = paths.getOrPut(c.alloc(), req.path) catch break;
            if (!entry.found_existing) entry.value_ptr.* = 0;
            entry.value_ptr.* += 1;
        }
    }
    return paths;
}

pub fn draw(s: *Board, c: *ui.Context, p: Palette, chat: *Chat, controller: *runtime.Controller, status: []const u8, loading: bool) ?Action {
    const body = ui.div(c).column().wFull().grow().p(12).gap(6);
    defer body.end();
    const pending = controller.pendingApproval() != null;
    const running = controller.isRunning(chat);
    if (pending) {
        controls.badge(c, i18n.tr(.pending_approval), p.warning_bg, p.warning, null);
        if (ui.button(c, i18n.tr(.board_check), .{ .variant = .secondary, .focusable = true, .size = 12 }).clicked) return .back;
    }
    _ = ui.scrollBox(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 6 }, "session-board");
    defer ui.end(c);
    if (chat.project.len != 0 and s.section(c, p, .board_project, null)) {
        ui.text(c, chat.project, .{ .size = 12, .mono = true, .wrap = true });
        if (ui.button(c, i18n.tr(.files), .{ .variant = .ghost, .focusable = true, .size = 12 }).clicked) return .files;
    }
    const history = chat.history.items;
    var start = history.len;
    while (start != 0) {
        start -= 1;
        if (history[start].role == .user) break;
    }
    const last = chat.outcomes.last();
    const finished = if (last) |outcome| !running and outcome.end == history.len else false;
    if (history.len != 0 or running or chat.failure != null) {
        if (s.section(c, p, .board_turn, null)) {
            if (!pending) {
                if (running or chat.failure != null) {
                    ui.text(c, status, .{ .size = 12, .wrap = true, .color = if (running) c.theme.text else p.warning });
                } else if (finished) {
                    if (s.checked_end != history.len) {
                        s.issues = toolIssues(c, history[start..]);
                        s.checked_end = history.len;
                    }
                    if (turnReason(c, last.?)) |reason| {
                        ui.text(c, reason, .{ .size = 12, .wrap = true, .color = p.warning });
                    } else {
                        ui.text(c, i18n.tr(.board_replied), .{ .size = 12, .color = c.theme.muted });
                    }
                    if (s.issues != 0) ui.text(c, i18n.fmt(c, .tool_issues, .{s.issues}), .{ .size = 12, .color = p.warning });
                }
            }
            if (start < history.len) {
                const title = std.mem.sliceTo(history[start].content, '\n');
                if (title.len != 0) ui.text(c, title, .{ .size = 13, .truncate = .middle });
            }
            if (finished) if (last.?.task) |task| {
                controls.hint(c, i18n.fmt(c, .task_activity, .{ task.requests, task.operations }));
            };
            if (!pending and ui.button(c, i18n.tr(.board_back), .{ .variant = .ghost, .focusable = true, .size = 12 }).clicked) return .back;
        }
    } else controls.hint(c, i18n.tr(.board_empty));

    if (controller.manager) |manager| jobs: {
        const items = manager.snapshot(c.alloc()) catch {
            controls.hint(c, i18n.tr(.job_status_failed));
            break :jobs;
        };
        if (items.len != 0 and s.section(c, p, .jobs, items.len)) {
            for (items) |item| {
                ui.keyInt(c, item.id);
                const job = ui.div(c).column().wFull().gap(3);
                defer job.end();
                if (item.running) c.frameIn(0.5);
                const label = @import("runtime_panel.zig").jobLabel(c, item.state);
                ui.text(c, c.print("#{d} · {s}", .{ item.id, label }), .{ .size = 12, .weight = .medium, .wrap = true });
                ui.text(c, item.script, .{ .mono = true, .size = 12, .truncate = .middle, .color = c.theme.muted });
                if (ui.button(c, i18n.tr(.view_output), .{ .variant = .ghost, .focusable = true, .size = 12, .disabled = loading }).clicked) return .{ .output = item.id };
            }
        }
    }
    const paths = recordedWrites(c, history[start..]);
    if (paths.count() != 0 and s.section(c, p, .board_writes, paths.count())) {
        for (paths.keys(), paths.values()) |path, count| {
            ui.key(c, path);
            const row = ui.div(c).row().wFull().itemsCenter().gap(6).px(5).py(5).rounded(6);
            defer row.end();
            const label = i18n.fmt(c, .writes, .{count});
            if (chat.project.len != 0 and !loading) {
                _ = row.control();
                const hit = c.interact(row.index, .{ .focusable = true });
                c.addA11y(row.index, .button, path, label, false, true);
                if (hit.hovered) _ = row.bg(p.hover);
                if (hit.focus_visible) _ = row.border(p.ring);
                if (hit.clicked) return .{ .path = path };
            }
            const name = ui.div(c).column().grow().clip();
            ui.text(c, path, .{ .size = 12, .mono = true, .wrap = true });
            name.end();
            ui.text(c, label, .{ .size = 11, .color = c.theme.muted });
        }
        if (chat.project.len != 0 and ui.button(c, i18n.tr(.workspace_review), .{ .variant = .ghost, .focusable = true, .size = 12, .disabled = loading }).clicked) return .review;
    }
    return null;
}
