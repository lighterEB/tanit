const std = @import("std");
const i18n = @import("../i18n.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Chat = @import("../core/chat.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");

pub fn pick(chat: *Chat) ?[]u8 {
    const paths = nanoui.dialog.open(chat.allocator, .{ .title = i18n.tr(.choose_folder), .files = false, .directories = true }) catch {
        chat.failure = error.ProjectSelection;
        return null;
    } orelse return null;
    defer nanoui.dialog.freePaths(chat.allocator, paths);
    if (paths.len == 0) return null;
    return chat.allocator.dupe(u8, paths[0]) catch {
        chat.failure = error.OutOfMemory;
        return null;
    };
}

// The caller owns the selected path. Never mutate a bound chat from the menu.
pub fn select(c: *ui.Context, p: Palette, chat: *Chat, threads: anytype, id: usize, max_width: f32, projects: *const @import("../runtime/projects.zig"), form: *@import("new_project.zig")) ?[]u8 {
    ui.key(c, c.print("project-{d}", .{id}));
    const state = c.state(struct { open: bool = false }, "open");
    const bound = chat.project.len > 0;
    const project = projects.findLocal(chat.project);
    const label = if (project) |entry| (if (entry.roots.len > 1) c.print("{s} / {s}", .{ entry.name, std.fs.path.basename(chat.project) }) else entry.name) else if (bound) std.fs.path.basename(chat.project) else i18n.tr(if (max_width < 165) .attach_short else .bind_project);
    const trigger = ui.div(c).row().control().itemsCenter().gap(5).px(8).h(26).maxW(max_width).rounded(7).bg(p.inset).border(c.theme.border);
    const it = c.interact(trigger.index, .{ .focusable = true });
    c.addA11y(trigger.index, .button, label, chat.project, state.open, true);
    if (bound) _ = trigger.tooltip(chat.project, .{});
    if (it.hovered or state.open or it.focus_visible) _ = trigger.border(p.outline);
    @import("composer_icons.zig").Icon.folder.draw(c, 13, c.theme.muted);
    if (max_width >= 82) ui.text(c, label, .{ .size = 11.5, .weight = .medium, .color = c.theme.muted, .truncate = .middle });
    if (project) |entry| if (entry.roots.len > 1 and max_width >= 140) {
        ui.text(c, i18n.fmt(c, .project_count, .{entry.roots.len}), .{ .size = 10, .color = p.hint });
    };
    ui.icon(c, "chevron.down", .{ .size = 9, .color = p.hint });
    trigger.end();
    if (it.clicked) {
        state.open = !state.open;
        c.changed = true;
    }
    if (!state.open) return null;
    const shield = ui.div(c).fixed().sizeFull().layer(19).occlude();
    const dismiss = shield.clicked() or controls.escape(c);
    shield.end();
    if (dismiss) {
        state.open = false;
        c.changed = true;
        return null;
    }
    const popup = nanoui.kit.popover(c, "project-selector", &state.open, c.rects.get(trigger.id()), .{ .width = @min(300, c.size.w - 32) }) orelse return null;
    defer popup.end();
    _ = popup.div.bg(p.elevated).border(p.outline).gap(4);
    if (bound and ui.button(c, i18n.tr(.unbound_chat), .{ .variant = .ghost, .size = 12 }).clicked) {
        state.open = false;
        return &.{};
    }
    if (ui.button(c, i18n.tr(.project_create), .{ .variant = .ghost, .size = 12 }).clicked) {
        state.open = false;
        form.show();
        c.changed = true;
        return null;
    }
    const list = ui.div(c).column().wFull().maxH(@min(360, c.size.h - 180)).gap(3).clip();
    defer list.end();
    c.node(list.index).style.scroll = true;
    for (projects.items.items) |entry| {
        controls.divider(c, p);
        ui.text(c, entry.name, .{ .size = 11.5, .weight = .semibold, .color = p.hint });
        if (entry.source == .remote) {
            ui.text(c, c.print("{s} · {s}", .{ entry.remote_host, i18n.tr(.remote_offline) }), .{ .size = 12, .wrap = true, .color = p.warning });
            for (entry.roots) |root| ui.text(c, root, .{ .size = 11, .mono = true, .wrap = true, .color = p.hint });
            continue;
        }
        for (entry.roots) |root| {
            ui.key(c, root);
            const item = ui.div(c).column().wFull().control().p(6).gap(2).rounded(6);
            defer item.end();
            const chosen = std.mem.eql(u8, root, chat.project);
            const hit = c.interact(item.index, .{ .focusable = true });
            c.addA11y(item.index, .button, std.fs.path.basename(root), root, chosen, true);
            if (hit.hovered or hit.focus_visible or chosen) _ = item.bg(p.hover);
            ui.text(c, std.fs.path.basename(root), .{ .size = 12.5, .truncate = .middle });
            ui.text(c, root, .{ .size = 11, .mono = true, .wrap = true, .color = p.hint });
            if (hit.clicked) {
                state.open = false;
                c.changed = true;
                if (chosen) return null;
                return chat.allocator.dupe(u8, root) catch {
                    chat.failure = error.OutOfMemory;
                    return null;
                };
            }
        }
    }
    var shown: [6][]const u8 = undefined;
    for (0..shown.len) |i| {
        var latest: ?usize = null;
        outer: for (threads, 0..) |t, index| {
            if (t.chat.project.len == 0 or projects.findLocal(t.chat.project) != null) continue;
            for (shown[0..i]) |path| if (std.mem.eql(u8, path, t.chat.project)) continue :outer;
            if (latest == null or t.visited >= threads[latest.?].visited) latest = index;
        }
        const path = threads[latest orelse break].chat.project;
        if (i == 0) {
            controls.divider(c, p);
            ui.text(c, i18n.tr(.recent_projects), .{ .size = 11.5, .color = p.hint });
        }
        shown[i] = path;
        const base = std.fs.path.basename(path);
        ui.key(c, path);
        const row = ui.div(c).column().control().wFull().px(8).py(6).gap(2).rounded(7);
        defer row.end();
        const active = std.mem.eql(u8, path, chat.project);
        c.addA11y(row.index, .button, base, path, active, true);
        const rit = c.interact(row.index, .{ .focusable = true });
        if (rit.hovered or rit.focus_visible or active) _ = row.bg(p.hover);
        ui.text(c, base, .{ .size = 13, .weight = .medium, .truncate = .ellipsis });
        ui.text(c, path, .{ .size = 11, .mono = true, .color = p.hint, .truncate = .middle });
        if (rit.clicked) {
            state.open = false;
            c.changed = true;
            if (active) return null;
            return chat.allocator.dupe(u8, path) catch {
                chat.failure = error.OutOfMemory;
                return null;
            };
        }
    }
    return null;
}

pub fn approval(
    c: *ui.Context,
    p: Palette,
    chat: *Chat,
    controller: *@import("../runtime.zig").Controller,
) void {
    const request = controller.pendingApproval() orelse return;
    if (chat.stopping()) return;
    ui.keyInt(c, request.round);
    const op = request.request;
    const is_mcp = op.external != null;
    const is_process = op.process != null;
    const risky = op.kind == .command;
    const card = ui.div(c).column().wFull().px(if (c.size.h < 560) 10 else 12).py(if (c.size.h < 560) 8 else 10).gap(if (c.size.h < 560) 6 else 8).rounded(20).border(p.outline.mix(p.divider, 0.75)).bg(p.elevated).shadowSm();
    defer card.end();

    {
        const header = ui.div(c).row().wFull().itemsCenter().justifyBetween().gap(8);
        defer header.end();
        const left = ui.div(c).row().grow().itemsCenter().gap(7);
        const icon_name: []const u8 = if (is_mcp) "puzzlepiece.extension" else switch (op.kind) {
            .web => "globe",
            .js => "terminal",
            .clock => "clock",
            .read => "doc.text",
            .edit => "pencil",
            .create => "plus.square",
            .search => "magnifyingglass",
            .command => "terminal",
        };
        ui.icon(c, icon_name, .{ .size = 14, .color = if (risky) p.warning else c.theme.text });
        const title: []const u8 = if (is_mcp)
            i18n.tr(.approve_mcp)
        else if (is_process)
            switch (op.process.?) {
                .start => i18n.tr(.approve_start),
                .output => i18n.tr(.approve_output),
                .stop => i18n.tr(.approve_stop),
                .wait => i18n.tr(.approve_wait),
                .status => i18n.tr(.approve_status),
            }
        else switch (op.kind) {
            .web => i18n.tr(if (op.web.?.native) .native_approval else if (op.web.?.fallback) .fallback_approval else if (op.web.?.search) .approve_web_search else .approve_web_fetch),
            .js => i18n.tr(.approve_js),
            .clock => i18n.tr(.approve_clock),
            .read => if (op.directory) i18n.tr(.approve_list) else if (op.batch != null)
                i18n.tr(.approve_batch)
            else if (op.range != null)
                i18n.tr(.approve_range)
            else
                i18n.tr(.approve_read),
            .edit => if (op.edits != null) i18n.tr(.approve_many) else i18n.tr(.approve_edit),
            .create => i18n.tr(.approve_create),
            .search => if (op.lookup.?.mode == .filename) i18n.tr(.approve_names) else i18n.tr(.approve_search),
            .command => if (op.program != null) i18n.tr(.approve_program) else if (@import("builtin").target.os.tag == .windows) i18n.tr(.approve_cmd) else i18n.tr(.approve_shell),
        };
        ui.text(c, title, .{ .weight = .semibold, .size = 12.5, .wrap = true });
        left.end();
        if (risky) {
            controls.badge(c, if (is_mcp) i18n.tr(.external_service) else i18n.tr(.no_sandbox), p.warning_bg, c.theme.text, null);
        } else {
            controls.badge(c, i18n.tr(.needs_approval), p.inset, c.theme.muted, p.divider);
        }
    }

    {
        const body = ui.div(c).column().wFull().px(6).py(4).rounded(9).bg(p.inset);
        defer body.end();
        _ = ui.scrollBox(c, .{ .width = .fill, .height = .{ .px = if (c.size.h < 560) 68 else if (op.kind == .web or op.kind == .clock or (op.kind == .read and op.batch == null)) 80 else 136 }, .gap = 5 }, c.print("approval-{d}", .{request.round}));
        defer ui.end(c);
        const details = ui.div(c).column().wFull().gap(5);
        defer details.end();
        c.node(details.index).style.selectable = true;
        if (op.web) |action| {
            ui.text(c, if (action.native) i18n.fmt(c, .native_details, .{ action.text, action.destination }) else i18n.fmt(c, .web_details, .{ action.text, action.destination, chat.config.endpoint }), .{ .size = 12.5, .wrap = true, .color = c.theme.muted });
        } else if (op.js) |script| {
            ui.text(c, i18n.fmt(c, .js_details, .{chat.config.endpoint}), .{ .size = 12, .wrap = true, .color = c.theme.muted });
            for (script.read_files) |path| ui.text(c, path, .{ .mono = true, .wrap = true, .size = 12 });
            ui.text(c, script.code, .{ .mono = true, .size = 12, .wrap = true });
        } else if (op.kind == .clock) {
            ui.text(c, i18n.fmt(c, .clock_details, .{chat.config.endpoint}), .{ .size = 12.5, .wrap = true, .color = c.theme.muted });
        } else if (op.external) |ext| {
            ui.text(c, i18n.fmt(c, .mcp_details, .{ ext.name, ext.arguments, chat.config.endpoint }), .{ .mono = true, .wrap = true, .size = 12, .leading = 1.4, .color = c.theme.muted });
        } else if (op.process) |action| {
            if (action == .start) {
                ui.text(c, op.script, .{ .mono = true, .wrap = true, .size = 13.5, .color = c.theme.text });
                ui.text(c, i18n.fmt(c, .background_details, .{chat.toolRoot()}), .{ .size = 12, .wrap = true, .leading = 1.4, .color = c.theme.danger });
            } else {
                const verb: []const u8 = switch (action) {
                    .output => i18n.tr(.view_output),
                    .stop => i18n.tr(.stop),
                    .wait => i18n.tr(.wait),
                    .status => i18n.tr(.view_status),
                    .start => unreachable,
                };
                ui.text(c, i18n.fmt(c, .job_details, .{ op.process_id orelse 0, verb, chat.config.endpoint }), .{ .size = 12.5, .wrap = true, .leading = 1.4, .color = c.theme.muted });
            }
        } else if (op.lookup) |q| {
            const filter_dir = q.directory orelse i18n.tr(.all_project);
            const filter_ext = q.extension orelse i18n.tr(.all_items);
            ui.text(c, i18n.fmt(c, .search_details, .{ q.query, filter_dir, filter_ext, chat.toolRoot(), chat.config.endpoint }), .{ .wrap = true, .size = 12.5, .leading = 1.4, .color = c.theme.muted });
        } else if (op.kind == .command) {
            ui.text(c, op.script, .{ .mono = true, .wrap = true, .size = 13.5, .color = c.theme.text });
            ui.text(c, i18n.fmt(c, .command_details, .{ chat.toolRoot(), chat.config.endpoint }), .{ .size = 12, .wrap = true, .leading = 1.4, .color = c.theme.danger });
        } else if (op.batch) |batch| {
            ui.text(c, i18n.fmt(c, .batch_details, .{ chat.toolRoot(), chat.config.endpoint, batch.count }), .{ .size = 12.5, .wrap = true, .leading = 1.4, .color = c.theme.muted });
            for (batch.paths[0..batch.count]) |path| {
                ui.text(c, c.print("• {s}", .{path}), .{ .mono = true, .wrap = true, .size = 12, .color = c.theme.text });
            }
        } else if (op.range) |range| {
            ui.text(c, i18n.fmt(c, .range_details, .{ chat.toolRoot(), op.path, range.start_line, range.end_line, chat.config.endpoint }), .{ .size = 12.5, .wrap = true, .leading = 1.4, .color = c.theme.muted });
        } else {
            ui.text(c, i18n.fmt(c, .file_details, .{ chat.toolRoot(), op.path, chat.config.endpoint }), .{ .size = 12.5, .wrap = true, .leading = 1.4, .color = c.theme.muted });
        }
        if (op.edits) |edits| {
            for (edits, 1..) |item, i| {
                ui.text(c, i18n.fmt(c, .change_number, .{ i, item.old_text }), .{ .mono = true, .wrap = true, .size = 12, .color = c.theme.danger });
                ui.text(c, i18n.fmt(c, .new_text, .{ item.new_text.len, item.new_text }), .{ .mono = true, .wrap = true, .size = 12, .color = c.theme.success });
            }
        } else {
            if (op.kind == .edit) ui.text(c, i18n.fmt(c, .old_text, .{op.before}), .{ .mono = true, .wrap = true, .size = 12.5, .color = c.theme.danger });
            if (op.kind == .edit or op.kind == .create) ui.text(c, i18n.fmt(c, .new_text, .{ op.after.len, op.after }), .{ .mono = true, .wrap = true, .size = 12.5, .color = c.theme.success });
        }
    }

    const actions = ui.div(c).row().wFull().wrapRows(4).itemsCenter().gap(6);
    defer actions.end();
    ui.div(c).grow().end();
    if (ui.button(c, i18n.tr(.deny), .{ .variant = .secondary, .size = 12, .focusable = true }).clicked) {
        controller.decide(chat, request.round, false) catch |err| {
            chat.failure = err;
        };
        return;
    }
    const label: []const u8 = if (is_mcp)
        i18n.tr(.confirm_call)
    else if (is_process)
        i18n.tr(.confirm_job)
    else switch (op.kind) {
        .web, .clock, .read, .js => i18n.tr(.allow_once),
        .edit => i18n.tr(.confirm_edit),
        .create => i18n.tr(.confirm_create),
        .search => i18n.tr(.confirm_search),
        .command => i18n.tr(.confirm_run),
    };
    if (ui.button(c, label, .{ .variant = .primary, .size = 12.5, .focusable = true }).clicked) {
        controller.decide(chat, request.round, true) catch |err| {
            chat.failure = err;
        };
    }
}

pub fn activity(c: *ui.Context, p: Palette, message: @import("../core/provider.zig").Message) void {
    const block = ui.div(c).column().wFull().px(12).py(9).gap(6).rounded(9).bg(p.inset).border(p.divider);
    defer block.end();
    if (message.tool_calls) |calls| {
        const call = calls[0];
        const head = ui.div(c).row().wFull().itemsCenter().gap(6);
        ui.icon(c, "wrench.and.screwdriver", .{ .size = 12, .color = c.theme.muted });
        ui.text(c, i18n.fmt(c, .tool_request, .{ call.function.name, call.id }), .{ .size = 12.5, .weight = .medium, .color = c.theme.text, .truncate = .ellipsis });
        head.end();
        ui.text(c, call.function.arguments, .{ .size = 12, .mono = true, .color = c.theme.muted, .wrap = true });
    } else {
        const details = c.state(struct { expanded: bool = false, status: ?i18n.Key = null, ok: bool = false, failed: bool = false }, "tool-details");
        const Result = @import("../core/tools.zig").Result;
        if (details.status == null) {
            const parsed = std.json.parseFromSliceLeaky(Result, c.alloc(), message.content, .{}) catch {
                ui.text(c, i18n.tr(.invalid_record), .{ .color = c.theme.danger });
                return;
            };
            details.ok = parsed.status == .success;
            details.failed = parsed.status == .failed;
            details.status = switch (parsed.status) {
                .success => i18n.Key.success,
                .failed => i18n.Key.failure,
                .denied => i18n.Key.denied,
                .canceled => i18n.Key.interrupted,
            };
        }
        const label = c.print("{s} · {s} · {s}", .{ i18n.tr(details.status.?), message.tool_call_id.?, if (details.expanded) i18n.tr(.hide_result) else i18n.tr(.show_result) });
        {
            const row = ui.div(c).row().control().wFull().itemsCenter().gap(7).py(2).rounded(6);
            defer row.end();
            c.addA11y(row.index, .button, label, "", details.expanded, true);
            const it = c.interact(row.index, .{ .focusable = true });
            if (it.hovered or it.focus_visible) _ = row.bg(p.hover);
            ui.div(c).size(6, 6).roundedFull().bg(if (details.ok) c.theme.success else if (details.failed) c.theme.danger else p.hint).end();
            ui.text(c, label, .{ .size = 12.5, .weight = .medium, .color = if (it.hovered) c.theme.text else c.theme.muted, .truncate = .ellipsis });
            ui.div(c).grow().end();
            ui.icon(c, if (details.expanded) "chevron.down" else "chevron.right", .{ .size = 10, .color = p.hint });
            if (it.clicked) {
                details.expanded = !details.expanded;
                c.changed = true;
            }
        }
        if (details.expanded) {
            const result = std.json.parseFromSliceLeaky(@import("../core/tools.zig").Result, c.alloc(), message.content, .{}) catch {
                ui.text(c, i18n.tr(.invalid_record), .{ .color = c.theme.danger });
                return;
            };
            controls.divider(c, p);
            const body = ui.div(c).column().wFull().pt(4);
            c.node(body.index).style.selectable = true;
            defer body.end();
            ui.text(c, result.text, .{ .size = 12, .mono = true, .wrap = true, .leading = 1.45 });
        }
    }
}
