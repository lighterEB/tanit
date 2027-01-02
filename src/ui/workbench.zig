const std = @import("std");
const i18n = @import("../i18n.zig");
const ui = @import("nanoui").ui;
const Chat = @import("../core/chat.zig");
const runtime = @import("../runtime.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");
const Workbench = @This();
const Notifications = @import("notifications.zig");
const message_actions = @import("message_actions.zig");
const Fork = struct { id: usize, handoff: bool = false, end: ?usize = null, action: message_actions.Action = .branch };
const Workspace = @import("workspace_panel.zig");
const Board = @import("session_board.zig");

window: ?*@import("nanoui").Window = null,
browser_dock: @import("browser.zig") = .{},
wake_pending: bool = false,
workspace: Workspace = .{},
workspace_thread: ?usize = null,
projects: @import("../runtime/projects.zig") = .{},
project_form: @import("new_project.zig") = .{},

allocator: std.mem.Allocator,
threads: std.ArrayList(*Thread) = .empty,
active: usize = 0,
composer: @import("composer.zig") = .{},
palette: Palette = undefined,
notifications: Notifications = .{},
search: ui.TextBuffer = .{},
search_visible: bool = false,
collapsed: bool = false,
compact_menu: bool = false,
left_slide: Slide = .{},
right_slide: Slide = .{},
last_wide: ?bool = null,
appearance: ?bool = null,
language: i18n.Language = .auto,
system_locale: i18n.Locale = if (@import("builtin").is_test) .zh_cn else .en,
reading_size: u8 = 15,
send_modified: bool = false,
settings: @import("settings.zig"),
store: ?@import("../runtime/store.zig") = null,
storage_warning: ?i18n.Key = null,
next_id: usize = 0,
thread_menu_id: ?usize = null,
thread_menu_anchor: ?ui.Rect = null,
thread_menu_confirm_delete: bool = false,
show_archived: bool = false,
workspaces_collapsed: bool = false,
finder: @import("search_panel.zig") = .{},
pending_thread_op: ?union(enum) { fork: Fork, archive: usize, delete: usize } = null,
files: @import("files.zig") = .{},
runtime_panel: @import("runtime_panel.zig") = .{},
environ: ?*const std.process.Environ.Map = null,
command_env: @import("../core/command.zig").Environment = .{},

const Thread = struct {
    chat: Chat,
    message_minutes: std.ArrayList(?u16) = .empty,
    copied: ?message_actions.Feedback = null,
    runtime: runtime.Controller,
    launch_query: ui.TextBuffer = .{},
    console: @import("console.zig") = .{},
    saved_workspace: Workspace = .{},
    board: Board = .{},
    saved_files: @import("files.zig") = .{},
    saved_panel: @import("runtime_panel.zig") = .{},
    draft: ui.TextBuffer = .{},
    selected_model: ui.TextBuffer = .{},
    provider_endpoint: ui.TextBuffer = .{},
    provider_protocol: @import("../config.zig").Protocol = .chat,
    pending_provider: ?[32]u8 = null,
    transfer_target: ?[32]u8 = null,
    transfer_model: ui.TextBuffer = .{},
    fast: bool = false,
    extras: @import("composer.zig").Extras = .{},
    unread: bool = false,
    id: usize,
    visited: i64 = 0,
    archived: bool = false,
    page_end: ?usize = null,
    match_index: ?usize = null,
    highlight_until: f64 = 0,
    locate: ?usize = null,
    turns: std.ArrayList(usize) = .empty,
    indexed: usize = 0,
    picked_turn: ?usize = null,
    jump_to_latest: bool = false,
    descent: ?struct { id: u64, offset: f32, speed: f32, last_time: f64 } = null,
    show_requests: bool = false,
    launch_motion: ?struct { elapsed: f32 = 0, origin: ui.Rect, height: f32 = 111 } = null,

    fn hasDraft(t: *Thread) bool {
        return t.draft.text().len != 0 or t.extras.image_url != null or t.extras.attachments.items.len != 0 or t.runtime.skills.queue.items.len != 0;
    }

    pub fn title(t: *Thread) []const u8 {
        if (t.chat.history.items.len == 0) {
            var lines = std.mem.tokenizeAny(u8, t.draft.text(), "\r\n");
            return lines.next() orelse i18n.tr(.untitled);
        }
        var lines = std.mem.tokenizeAny(u8, t.chat.history.items[0].content, "\r\n");
        return std.mem.trim(u8, lines.next() orelse i18n.tr(.untitled), " \t");
    }

    pub fn preview(c: *ui.Context, line: []const u8) []const u8 {
        // Bound shaping cost for pasted single-line messages, keeping identifying suffixes.
        if (line.len <= 128) return line;
        var end: usize = 96;
        while (line[end] & 0xc0 == 0x80) end -= 1;
        var suffix_start = line.len - 28;
        while (line[suffix_start] & 0xc0 == 0x80) suffix_start += 1;
        return c.print("{s}…{s}", .{ line[0..end], line[suffix_start..] });
    }
};

pub fn start(s: *Workbench, chat: Chat) !void {
    const t = try s.allocator.create(Thread);
    errdefer s.allocator.destroy(t);
    t.* = .{
        .chat = chat,
        .runtime = runtime.Controller.init(s.allocator, chat.io, chat.project, s.command_env.home, s.command_env),
        .id = s.next_id,
        .saved_files = .{ .system_root = s.command_env.system_root },
    };
    if (chat.project.len == 0) {
        if (std.fs.path.dirname(s.settings.path)) |base| {
            var id: [16]u8 = undefined;
            if (chat.chat_dir_id) |saved| id = saved else chat.io.random(&id);
            t.chat.chat_dir_id = id;
            t.chat.chat_dir = try std.fs.path.join(s.allocator, &.{ base, "Chats", &std.fmt.bytesToHex(id, .lower) });
            t.runtime.permissions.root = t.chat.chat_dir;
        }
    }
    errdefer s.allocator.free(t.chat.chat_dir);
    if (chat.config.endpoint.len != 0) {
        t.provider_endpoint.set(chat.config.endpoint);
        t.provider_protocol = chat.config.protocol;
    }
    t.chat.command_env = s.command_env;
    t.chat.max_tool_calls = null;
    t.chat.search_endpoint = if (s.environ) |env| env.get("TANIT_SEARCH_URL") else null;
    s.next_id += 1;
    s.thread_menu_id = null;
    try s.threads.append(s.allocator, t);
    s.active = s.threads.items.len - 1;
    s.search.clear();
}

pub fn restore(s: *Workbench, io: std.Io) !void {
    const Store = @import("../runtime/store.zig");
    s.store = try Store.open(s.allocator, io, s.settings.path);
    errdefer {
        s.store.?.close();
        s.store = null;
    }
    try s.store.?.restore(s);
}

pub fn shutdown(s: *Workbench) !void {
    for (s.threads.items) |t| t.runtime.cancel(&t.chat);
    for (s.threads.items) |t| try t.runtime.shutdown(&t.chat);
    if (s.store) |*store| try store.flush(s);
}

fn findThreadById(s: *Workbench, id: usize) ?usize {
    for (s.threads.items, 0..) |t, i| if (t.id == id) return i;
    return null;
}

fn destroyThread(s: *Workbench, t: *Thread) void {
    if (s.workspace_thread == t.id) {
        s.swapWorkspace(t);
        s.workspace_thread = null;
    }
    t.launch_query.deinit();
    t.console.deinit();
    t.saved_files.deinit();
    t.saved_panel.deinit();
    t.turns.deinit(s.allocator);
    t.provider_endpoint.deinit();
    t.transfer_model.deinit();
    t.selected_model.deinit();
    t.extras.deinit(s.allocator);
    t.runtime.deinit(&t.chat);
    t.message_minutes.deinit(s.allocator);
    t.chat.deinit();
    t.draft.deinit();
    s.allocator.destroy(t);
}

fn deleteThreadById(s: *Workbench, id: usize) !void {
    const index = s.findThreadById(id) orelse return;
    const t = s.threads.items[index];
    if (t.runtime.isRunning(&t.chat)) return;
    if (s.threads.items.len == 1) try s.start(.{ .allocator = s.allocator, .io = t.chat.io, .config = t.chat.config });
    _ = s.threads.orderedRemove(index);
    if (s.active == index) {
        s.active = @min(index, s.threads.items.len - 1);
    } else if (index < s.active) {
        s.active -= 1;
    }
    s.thread_menu_id = null;
    s.thread_menu_confirm_delete = false;
    s.search.clear();
    s.destroyThread(t);
    s.restoreModel();
    s.notify(i18n.tr(.chat_deleted), .{});
}

fn forkThreadById(s: *Workbench, fork: Fork) !void {
    const index = s.findThreadById(fork.id) orelse return;
    const src = s.threads.items[index];
    var end = fork.end orelse src.chat.history.items.len;
    const replay = fork.action == .edit or fork.action == .regenerate;
    if (replay) {
        while (end > 0 and src.chat.history.items[end - 1].role != .user) end -= 1;
        if (end == 0) return;
        end -= 1;
    }
    const a = s.allocator;
    const project_copy = try a.dupe(u8, src.chat.project);
    s.start(.{
        .allocator = a,
        .io = src.chat.io,
        .config = src.chat.config,
        .project = project_copy,
        .origin = src.chat.origin,
    }) catch |err| {
        a.free(project_copy);
        return err;
    };
    const dst = s.threads.items[s.active];
    errdefer {
        _ = s.threads.pop();
        s.active = @min(index, s.threads.items.len - 1);
        s.destroyThread(dst);
    }
    dst.visited = std.Io.Timestamp.now(src.chat.io, .real).toMilliseconds();
    dst.selected_model.set(src.selected_model.text());
    dst.provider_endpoint.set(src.provider_endpoint.text());
    dst.provider_protocol = src.provider_protocol;
    dst.fast = src.fast;
    dst.chat.compact_history = src.chat.compact_history;
    dst.pending_provider = src.pending_provider;
    if (src.runtime.role) |role| dst.runtime.role = try a.dupe(u8, role);
    for (src.runtime.brief.entries.items) |entry| try dst.runtime.brief.add(a, entry, false);
    try dst.chat.history.ensureTotalCapacity(a, end);
    for (src.chat.history.items[0..end]) |m| dst.chat.history.appendAssumeCapacity(try m.clone(a));
    try dst.message_minutes.appendSlice(a, src.message_minutes.items[0..@min(end, src.message_minutes.items.len)]);
    for (src.chat.sent_requests.items) |r| {
        if (r.end > end) break;
        try dst.chat.sent_requests.ensureUnusedCapacity(a, 1);
        dst.chat.sent_requests.appendAssumeCapacity(try r.clone(a));
    }
    for (src.chat.outcomes.items) |outcome| {
        if (outcome.end > end) break;
        try dst.chat.outcomes.append(a, outcome);
    }
    if (fork.handoff) {
        var scratch = std.heap.ArenaAllocator.init(a);
        defer scratch.deinit();
        const draft = try runtime.Handoff.draft(scratch.allocator(), &src.chat);
        dst.draft.set(draft);
        if (dst.draft.text().len != draft.len) return error.OutOfMemory;
    } else if (replay) {
        const original = src.chat.history.items[end];
        dst.draft.set(original.content);
        if (original.image) |url| try dst.extras.restoreImage(a, url);
    }
    dst.jump_to_latest = true;
    dst.draft.focus();
    dst.runtime.syncProject(&dst.chat);
    s.thread_menu_id = null;
    s.thread_menu_confirm_delete = false;
    s.restoreModel();
    if (fork.action == .regenerate) {
        dst.chat.pending_image = dst.extras.image_url;
        defer dst.chat.pending_image = null;
        dst.runtime.startTurn(&dst.chat, s.composer.model.text(), dst.draft.text(), .normal) catch |err| {
            dst.chat.failure = err;
            return;
        };
        dst.draft.clear();
        dst.extras.deinit(a);
    }
}

fn toggleArchiveById(s: *Workbench, id: usize) void {
    const index = s.findThreadById(id) orelse return;
    const t = s.threads.items[index];
    t.archived = !t.archived;
    s.notify(i18n.tr(if (t.archived) .chat_archived else .chat_restored), .{ .kind = .success });
    s.thread_menu_id = null;
    s.thread_menu_confirm_delete = false;
}

fn applyPendingThreadOp(s: *Workbench) void {
    const op = s.pending_thread_op orelse return;
    s.pending_thread_op = null;
    switch (op) {
        .fork => |fork| s.forkThreadById(fork) catch |err| {
            s.threads.items[s.active].chat.failure = err;
        },
        .archive => |id| s.toggleArchiveById(id),
        .delete => |id| s.deleteThreadById(id) catch |err| {
            s.threads.items[s.active].chat.failure = err;
        },
    }
}

// Display-linked timers pause when macOS occludes a window. A window-owned
// callback keeps runtime polling and atomic checkpoints moving between paints.
fn wake(context: ?*anyopaque) callconv(.c) void {
    const s: *Workbench = @ptrCast(@alignCast(context.?));
    s.wake_pending = false;
    if (s.window) |window| window.redraw();
}

fn scheduleWork(s: *Workbench, c: *ui.Context) void {
    if (@import("builtin").os.tag != .macos or s.wake_pending) return;
    const window = s.window orelse return;
    if (window.app.flags.hidden) return;
    const saving = if (s.store) |store| store.writer != null or store.dirty_since != null else false;
    const reading = s.files.mutation != null or (if (s.files.job) |job| !job.done.isSet() or s.files.previous != null else false);
    const transition = s.workspace.menu and c.animating;
    if (!saving and !reading and !transition and !s.runtime_panel.busy() and s.project_form.job == null) {
        for (s.threads.items) |t| {
            if (t.runtime.isRunning(&t.chat) and (t.runtime.pendingApproval() == null or t.chat.stopping())) break;
        } else return;
    }
    _ = window.after(100, s, wake) catch |err| {
        std.log.err("Could not schedule workbench update: {t}", .{err});
        c.frameIn(0.1);
        return;
    };
    s.wake_pending = true;
}

fn checkpoint(s: *Workbench, c: *ui.Context) void {
    defer s.scheduleWork(c);
    for (s.threads.items) |t| {
        message_actions.record(&t.message_minutes, s.allocator, t.chat.history.items.len) catch |err| {
            t.chat.failure = err;
        };
    }
    const store = if (s.store) |*store| store else return;
    const pending = store.tick(s) catch {
        store.failed = true;
        c.changed = true;
        return;
    };
    if (pending) c.frameIn(0.1);
}

pub fn notify(s: *Workbench, text: []const u8, options: Notifications.Options) void {
    s.notifications.show(s.allocator, text, options) catch |err| {
        std.log.warn("Unable to display notification: {t}", .{err});
    };
}

pub fn deinit(s: *Workbench) void {
    s.notifications.deinit(s.allocator);
    if (s.threads.items.len > 0) s.project_form.deinit(s.threads.items[0].chat.io, s.allocator);
    s.projects.deinit(s.allocator);

    if (s.store) |*store| store.close();
    for (s.threads.items) |t| s.destroyThread(t);
    s.runtime_panel.deinit();
    s.files.deinit();
    s.threads.deinit(s.allocator);
    s.finder.deinit();
    s.search.deinit();
    s.composer.deinit();
    s.settings.deinit(s.allocator);
}

fn dot(c: *ui.Context, color: ui.Color) void {
    ui.div(c).size(6, 6).roundedFull().bg(color).end();
}

fn createThread(s: *Workbench) void {
    s.newInProject("");
}

fn newInProject(s: *Workbench, project: []const u8) void {
    const current = s.threads.items[s.active];
    s.compact_menu = false;
    s.thread_menu_id = null;
    s.search.clear();
    for (s.threads.items, 0..) |t, index| {
        if (t.archived or t.chat.history.items.len != 0 or !std.mem.eql(u8, project, t.chat.project)) continue;
        if (project.len == 0 and t.hasDraft()) continue;
        if (index == s.active and project.len == 0) s.notify(i18n.tr(.chat_ready), .{ .duration = 1.4 });
        s.active = index;
        break;
    } else {
        const owned = s.allocator.dupe(u8, project) catch |err| {
            current.chat.failure = err;
            return;
        };
        const prof = if (s.settings.catalog.firstReady()) |idx| s.settings.catalog.get(idx) else s.settings.catalog.active;
        s.start(.{ .allocator = s.allocator, .io = current.chat.io, .config = prof.provider(), .project = owned }) catch |err| {
            s.allocator.free(owned);
            current.chat.failure = err;
            return;
        };
    }
    s.restoreModel();
    s.threads.items[s.active].draft.focus();
}

fn sidebar(s: *Workbench, c: *ui.Context, width: f32) void {
    const p = s.palette;
    const mac = @import("builtin").os.tag == .macos;
    const rail = ui.div(c).column().w(width).hFull().pt(6).pb(9).px(9).gap(5);
    defer rail.end();
    {
        const top = ui.div(c).row().wFull().h(32).itemsCenter().windowDrag();
        top.end();
    }
    {
        ui.key(c, "new-chat-button");
        const btn = ui.div(c).row().control().wFull().h(32).px(9).gap(9).itemsCenter().rounded(8);
        defer btn.end();
        c.addA11y(btn.index, .button, i18n.tr(.new_chat), "", false, true);
        const it = c.interact(btn.index, .{ .focusable = true });
        if (it.hovered or it.focus_visible) _ = btn.bg(p.hover);
        if (it.focus_visible) _ = btn.border(p.ring);
        @import("composer_icons.zig").Icon.newChat.draw(c, 15, c.theme.muted);
        ui.text(c, i18n.tr(.new_chat), .{ .size = 12.5, .weight = .medium });
        ui.div(c).grow().end();
        ui.text(c, if (mac) "⌘N" else "Ctrl+N", .{ .size = 10.5, .mono = true, .color = p.hint });
        if (it.clicked) {
            c.changed = true;
            s.createThread();
        }
    }
    {
        const search = ui.div(c).row().control().wFull().h(32).px(9).gap(9).itemsCenter().rounded(8);
        defer search.end();
        c.addA11y(search.index, .button, i18n.tr(.search_chats), "", s.search_visible, true);
        const hit = c.interact(search.index, .{ .focusable = true });
        if (hit.hovered or hit.focus_visible or s.search_visible) _ = search.bg(p.hover);
        if (hit.focus_visible) _ = search.border(p.ring);
        @import("composer_icons.zig").Icon.search.draw(c, 15, p.hint);
        ui.text(c, i18n.tr(.search_chats), .{ .size = 12.5, .weight = .medium, .color = p.hint });
        ui.div(c).grow().end();
        ui.text(c, if (mac) "⌘K" else "Ctrl+K", .{ .size = 10.5, .mono = true, .color = p.hint });
        if (hit.clicked) s.openSearch(c);
    }
    {
        ui.scroll(c, .{ .width = .fill, .height = .fill, .grow = 1, .gap = 1 });
        defer ui.end(c);
        s.groups(c) catch controls.report(i18n.tr(.no_memory), .{ .kind = .danger });
    }
    const footer = ui.div(c).row().wFull().itemsCenter().gap(8).px(7).h(34);
    defer footer.end();
    controls.logo(c, 20);
    ui.text(c, "Tanit", .{ .size = 12.5, .weight = .semibold });
    ui.div(c).grow().end();
    if (controls.iconButton(c, p, "gearshape", i18n.tr(.settings), false)) {
        s.compact_menu = false;
        s.settings.show(.appearance);
    }
}

fn groups(s: *Workbench, c: *ui.Context) !void {
    const p = s.palette;
    const arena = c.alloc();
    var projects: std.array_hash_map.String(std.ArrayList(usize)) = .empty;
    var chats: std.ArrayList(usize) = .empty;
    var archived: std.ArrayList(usize) = .empty;
    for (s.projects.items.items) |entry| {
        if (entry.source != .remote) try projects.put(arena, entry.roots[0], .empty);
    }
    var i = s.threads.items.len;
    while (i > 0) {
        i -= 1;
        const t = s.threads.items[i];
        const path = t.chat.project;
        const sent = t.chat.history.items.len > 0;
        if (t.archived) {
            if (sent) try archived.append(arena, i);
            continue;
        }
        if (path.len == 0) {
            if (sent or (i != s.active and t.hasDraft())) try chats.append(arena, i);
        } else {
            const primary = if (s.projects.findLocal(path)) |project| project.roots[0] else path;
            const entry = try projects.getOrPut(arena, primary);
            if (!entry.found_existing) entry.value_ptr.* = .empty;
            if (sent) try entry.value_ptr.append(arena, i);
        }
    }
    const folded = &s.workspaces_collapsed;
    {
        const Icon = @import("composer_icons.zig").Icon;
        const head = ui.div(c).row().wFull().itemsCenter().pt(10).pb(3);
        defer head.end();
        const toggle = ui.div(c).row().control().grow().h(28).px(9).gap(6).itemsCenter().rounded(7);
        const hit = c.interact(toggle.index, .{ .focusable = true });
        if (hit.clicked) {
            folded.* = !folded.*;
            c.changed = true;
        }
        c.addA11y(toggle.index, .button, i18n.tr(.workspaces), "", !folded.*, true);
        if (hit.focus_visible) _ = toggle.border(p.ring);
        ui.text(c, i18n.tr(.workspaces), .{ .size = 12, .weight = .medium, .color = p.hint });
        (if (folded.*) Icon.chevRight else Icon.chevDown).draw(c, 10, p.hint);
        toggle.end();

        const add = ui.div(c).control().size(28, 28).center().rounded(7).tooltip(i18n.tr(.project_create), .{});
        defer add.end();
        c.addA11y(add.index, .button, i18n.tr(.project_create), "", false, true);
        const create = c.interact(add.index, .{ .focusable = true });
        if (create.focus_visible) _ = add.border(p.ring);
        if (hit.hovered or hit.focus_visible or create.hovered or create.focus_visible)
            Icon.plus.draw(c, 14, if (create.hovered) c.theme.text else c.theme.muted);
        if (create.clicked) {
            s.compact_menu = false;
            s.project_form.show();
            c.changed = true;
        }
    }
    if (!folded.*) {
        for (s.projects.items.items) |entry| {
            if (entry.source != .remote) continue;
            const remote = ui.div(c).column().wFull().px(6).py(4).gap(2);
            defer remote.end();
            ui.text(c, c.print("{s} · {s}", .{ entry.name, i18n.tr(.remote_offline) }), .{ .size = 12, .weight = .semibold, .wrap = true });
            ui.text(c, entry.remote_host, .{ .size = 11, .mono = true, .wrap = true, .color = p.hint });
        }
        for (projects.keys(), projects.values()) |path, group| {
            ui.key(c, path);
            const collapsed = c.state(struct { value: bool = false }, "collapsed");
            const project = s.projects.findLocal(path);
            const name = if (project) |entry| entry.name else std.fs.path.basename(path);
            const tip = path;
            const row = ui.div(c).row().wFull().itemsCenter().h(32).gap(2);
            const btn = ui.div(c).row().control().grow().itemsCenter().h(30).gap(9).px(9).rounded(7).tooltip(tip, .{});
            c.addA11y(btn.index, .button, name, tip, !collapsed.value, true);
            const it = c.interact(btn.index, .{ .focusable = true });
            if (it.hovered or it.focus_visible) _ = btn.bg(p.hover);
            if (it.focus_visible) _ = btn.border(p.ring);
            if (it.clicked) {
                collapsed.value = !collapsed.value;
                c.changed = true;
            }
            const Icon = @import("composer_icons.zig").Icon;
            const glyph: Icon = if (it.hovered or it.focus_visible or collapsed.value) (if (collapsed.value) .chevRight else .chevDown) else .folder;
            glyph.draw(c, 15, c.theme.muted);
            const title = ui.div(c).row().grow().clip();
            ui.text(c, name, .{ .size = 13, .weight = .medium, .truncate = .middle });
            title.end();
            if (project) |entry| if (entry.roots.len > 1) {
                const count = ui.div(c).row().center().h(15).px(5).roundedFull().bg(p.subtle);
                ui.text(c, c.print("{d}", .{entry.roots.len}), .{ .size = 10, .color = c.theme.muted });
                count.end();
            };
            btn.end();
            const add = controls.iconButton(c, p, "plus", i18n.tr(.new_in_workspace), false);
            row.end();
            if (add) {
                collapsed.value = false;
                s.newInProject(path);
                return;
            }
            if (!collapsed.value) {
                const children = ui.div(c).column().wFull().gap(1);
                defer children.end();
                for (group.items) |index| s.threadButton(c, index);
            }
        }
    }
    if (chats.items.len != 0) {
        const section = ui.div(c).row().wFull().px(9).pt(18).pb(7).itemsCenter();
        ui.text(c, i18n.tr(.chats), .{ .size = 12, .weight = .medium, .color = p.hint });
        section.end();
        for (chats.items) |index| s.threadButton(c, index);
    }
    if (archived.items.len != 0) {
        const header = ui.div(c).row().control().wFull().px(6).pt(10).pb(3).gap(5).itemsCenter().rounded(6);
        const hit = c.interact(header.index, .{ .focusable = true });
        c.addA11y(header.index, .button, i18n.tr(.archived_chats), "", s.show_archived, true);
        if (hit.hovered or hit.focus_visible) _ = header.bg(p.hover);
        const Icon = @import("composer_icons.zig").Icon;
        (if (s.show_archived) Icon.chevDown else Icon.chevRight).draw(c, 10, p.hint);
        ui.text(c, i18n.tr(.archived_chats), .{ .size = 11, .weight = .semibold, .color = p.hint });
        ui.text(c, c.print("{d}", .{archived.items.len}), .{ .size = 11, .color = p.hint });
        header.end();
        if (hit.clicked) {
            s.show_archived = !s.show_archived;
            c.changed = true;
        }
        if (s.show_archived) {
            for (archived.items) |index| s.threadButton(c, index);
        }
    }
}

fn selectThread(s: *Workbench, c: *ui.Context, index: usize, match: ?usize) void {
    const t = s.threads.items[index];
    const selected = index == s.active;
    t.match_index = match;
    t.highlight_until = c.time + 1.6;
    s.active = index;
    t.unread = false;
    if (!selected) s.restoreModel();
    if (t.match_index) |hit_index| {
        const history = t.chat.history.items;
        var last = history.len;
        while (pageStart(history, last) > hit_index) last = pageStart(history, last);
        t.page_end = if (last < history.len) last else null;
        t.jump_to_latest = false;
        t.descent = null;
        t.locate = hit_index;
        t.picked_turn = null;
    }
    t.visited = std.Io.Timestamp.now(t.chat.io, .real).toMilliseconds();
    s.thread_menu_id = null;
    s.thread_menu_confirm_delete = false;
    s.compact_menu = false;
    c.changed = true;
}

fn openSearch(s: *Workbench, c: *ui.Context) void {
    s.compact_menu = false;
    s.workspace.menu = false;
    s.thread_menu_id = null;
    s.composer.open = false;
    s.search_visible = true;
    s.finder.reset();
    s.search.clear();
    s.search.focus();
    c.changed = true;
}

fn openFolder(s: *Workbench, c: *ui.Context) void {
    const path = @import("project.zig").pick(&s.threads.items[s.active].chat) orelse return;
    defer s.allocator.free(path);
    s.newInProject(path);
    c.changed = true;
}

fn searchOverlay(s: *Workbench, c: *ui.Context) void {
    const current = s.threads.items[s.active];
    s.switchWorkspace(current);
    s.files.update(c, current.id, current.chat.project);
    ui.key(c, "global-search");
    const action = s.finder.draw(c, s.palette, &s.search, s.threads.items, s.active, &s.projects, &s.files) catch {
        controls.report(i18n.tr(.no_memory), .{ .kind = .danger });
        return;
    } orelse return;
    switch (action) {
        .cancel => {},
        .new => s.createThread(),
        .folder => s.openFolder(c),
        .chat => |hit| {
            s.selectThread(c, hit.index, hit.message);
            const t = s.threads.items[s.active];
            s.switchWorkspace(t);
            if (c.size.w < 820 or c.size.w - s.workspace.width - @as(f32, if (s.collapsed) 0 else 242) < 365) s.workspace.hidden = true;
        },
        .file => |hit| {
            if (!s.files.openPath(c, current.id, &current.chat, hit.path, hit.filter)) return;
            s.runtime_panel.owner = null;
            s.workspace.activate(current.id, .files);
        },
    }
    s.search_visible = false;
    s.finder.stop();
    s.search.clear();
    s.threads.items[s.active].draft.focus();
    c.changed = true;
}

fn threadButton(s: *Workbench, c: *ui.Context, index: usize) void {
    const t = s.threads.items[index];
    const title = Thread.preview(c, t.title());
    const selected = index == s.active;
    const menu_open = s.thread_menu_id == t.id;
    ui.keyInt(c, t.id);
    const wrap = ui.div(c).row().wFull().h(31).px(7).gap(2).itemsCenter().rounded(8).clip();
    defer wrap.end();
    const wrap_hovered = if (c.rects.get(wrap.id())) |r| r.contains(c.input.mouse) else false;
    const row = ui.div(c).row().control().grow().h(31).px(2).gap(9).itemsCenter().clip();
    const running = t.runtime.isRunning(&t.chat);
    const failed = if (t.chat.failure) |err| err != error.Canceled else false;
    const detail = if (running or failed or t.runtime.pendingApproval() != null) status(&t.chat, &t.runtime, c) else if (t.unread) i18n.tr(.unread_reply) else "";
    c.addA11y(row.index, .button, title, detail, selected, true);
    const it = c.interact(row.index, .{ .focusable = true });
    const show_more = menu_open or wrap_hovered or it.hovered or it.focus_visible;
    if (selected) _ = wrap.bg(s.palette.selection) else if (show_more) _ = wrap.bg(s.palette.hover);
    if (it.focus_visible) _ = wrap.border(s.palette.ring);
    if (it.clicked) s.selectThread(c, index, null);
    const draft = t.chat.history.items.len == 0;
    if (draft) controls.badge(c, i18n.tr(.draft_label), s.palette.inset, c.theme.muted, null);
    const name = ui.div(c).row().grow().clip();
    ui.text(c, title, .{ .size = 13, .weight = if (selected or t.unread) .medium else .regular, .color = if (selected or t.unread or show_more) c.theme.text else c.theme.muted, .truncate = .middle });
    name.end();
    if (detail.len != 0) {
        const mark = ui.div(c).row().itemsCenter().tooltip(detail, .{});
        defer mark.end();
        if (t.runtime.pendingApproval() != null) {
            controls.badge(c, i18n.tr(.pending_approval), s.palette.warning_bg, s.palette.warning, null);
        } else if (running) {
            controls.badge(c, i18n.tr(if (t.chat.stopping()) .stopping else .running), s.palette.inset, c.theme.text, null);
        } else if (failed) {
            ui.icon(c, "exclamationmark.triangle", .{ .size = 12, .color = c.theme.danger });
        } else if (t.unread) {
            dot(c, s.palette.ring);
        }
    }
    row.end();
    if (draft) {
        if (it.clicked) t.draft.focus();
        return;
    }
    const more = ui.div(c).size(22, 22).center().control().rounded(5).opacity(if (show_more) 1 else 0).tooltip(i18n.tr(.thread_actions), .{});
    const mit = c.interact(more.index, .{ .focusable = true });
    c.addA11y(more.index, .button, i18n.tr(.thread_actions), title, menu_open, true);
    if (mit.focus_visible) _ = more.opacity(1).border(s.palette.ring);
    if (mit.hovered or mit.focus_visible or menu_open) _ = more.bg(s.palette.active);
    @import("composer_icons.zig").Icon.ellipsis.draw(c, 13, if (mit.hovered or menu_open) c.theme.text else c.theme.muted);
    more.end();
    if (menu_open) s.thread_menu_anchor = c.rects.get(more.id());
    if (mit.clicked) {
        if (menu_open) {
            s.thread_menu_id = null;
            s.thread_menu_confirm_delete = false;
        } else {
            s.thread_menu_id = t.id;
            s.thread_menu_confirm_delete = false;
            s.thread_menu_anchor = c.rects.get(more.id());
        }
        c.changed = true;
    }
}

fn threadMenu(s: *Workbench, c: *ui.Context) void {
    const id = s.thread_menu_id orelse return;
    const index = s.findThreadById(id) orelse {
        s.thread_menu_id = null;
        return;
    };
    const t = s.threads.items[index];
    const p = s.palette;
    const shield = ui.div(c).fixed().sizeFull().layer(19).occlude();
    const dismiss = shield.clicked() or controls.escape(c);
    shield.end();
    if (dismiss) {
        s.thread_menu_id = null;
        s.thread_menu_confirm_delete = false;
        c.changed = true;
        return;
    }
    var open = true;
    const popup = @import("nanoui").kit.popover(c, "thread-actions-menu", &open, s.thread_menu_anchor, .{ .width = 168, .placement = .bottom_start, .padding = 5, .gap = 2 }) orelse return;
    defer popup.end();
    _ = popup.div.bg(p.elevated).border(p.outline).shadowMd();
    const Icon = @import("composer_icons.zig").Icon;
    const running = t.runtime.isRunning(&t.chat);
    {
        const fork = ui.div(c).row().control().wFull().h(30).px(8).gap(8).itemsCenter().rounded(6);
        const fit = c.interact(fork.index, .{ .focusable = true });
        c.addA11y(fork.index, .button, i18n.tr(.fork_chat), "", false, true);
        if (fit.hovered or fit.focus_visible) _ = fork.bg(p.hover);
        Icon.fork.draw(c, 13, c.theme.muted);
        ui.text(c, i18n.tr(.fork_chat), .{ .size = 12.5 });
        fork.end();
        if (fit.clicked) {
            s.pending_thread_op = .{ .fork = .{ .id = id } };
            s.thread_menu_id = null;
            c.changed = true;
            return;
        }
    }
    {
        const label = i18n.tr(if (t.archived) .unarchive_chat else .archive_chat);
        const arch = ui.div(c).row().control().wFull().h(30).px(8).gap(8).itemsCenter().rounded(6);
        const ait = c.interact(arch.index, .{ .focusable = true });
        c.addA11y(arch.index, .button, label, "", false, true);
        if (ait.hovered or ait.focus_visible) _ = arch.bg(p.hover);
        Icon.archive.draw(c, 13, c.theme.muted);
        ui.text(c, label, .{ .size = 12.5 });
        arch.end();
        if (ait.clicked) {
            s.pending_thread_op = .{ .archive = id };
            s.thread_menu_id = null;
            c.changed = true;
            return;
        }
    }
    if (t.chat.sent_requests.items.len > 0) {
        const label = i18n.tr(if (t.show_requests) .hide_requests else .show_requests);
        const row = ui.div(c).row().control().wFull().h(30).px(8).gap(8).itemsCenter().rounded(6);
        const hit = c.interact(row.index, .{ .focusable = true });
        c.addA11y(row.index, .button, label, "", t.show_requests, true);
        if (hit.hovered or hit.focus_visible) _ = row.bg(p.hover);
        ui.icon(c, "info.circle", .{ .size = 13, .color = c.theme.muted });
        ui.text(c, label, .{ .size = 12.5 });
        row.end();
        if (hit.clicked) {
            t.show_requests = !t.show_requests;
            s.thread_menu_id = null;
            c.changed = true;
            return;
        }
    }
    controls.divider(c, p);
    if (s.thread_menu_confirm_delete) {
        const confirm = ui.div(c).row().wFull().itemsCenter().justifyBetween().px(4).py(2).gap(6);
        defer confirm.end();
        if (ui.button(c, i18n.tr(.cancel), .{ .variant = .ghost, .size = 11.5 }).clicked) {
            s.thread_menu_confirm_delete = false;
            c.changed = true;
        }
        if (ui.button(c, i18n.tr(.confirm_delete), .{ .variant = .danger, .size = 11.5, .disabled = running }).clicked) {
            s.pending_thread_op = .{ .delete = id };
            s.thread_menu_id = null;
            s.thread_menu_confirm_delete = false;
            c.changed = true;
        }
    } else {
        const del = ui.div(c).row().control().wFull().h(30).px(8).gap(8).itemsCenter().rounded(6).opacity(if (running) 0.45 else 1);
        const dit = c.interact(del.index, .{ .focusable = !running });
        c.addA11y(del.index, .button, i18n.tr(.delete_chat), "", false, !running);
        if (!running and (dit.hovered or dit.focus_visible)) _ = del.bg(p.danger_bg);
        ui.icon(c, "trash", .{ .size = 13, .color = c.theme.danger });
        ui.text(c, i18n.tr(.delete_chat), .{ .size = 12.5, .color = c.theme.danger });
        del.end();
        if (!running and dit.clicked) {
            s.thread_menu_confirm_delete = true;
            c.changed = true;
        }
    }
}

fn advanceDescent(c: *ui.Context, t: *Thread, scroll: u64) void {
    const motion = t.descent orelse return;
    const offset = ui.scrollOffset(c, scroll, .y);
    // Wheel and scrollbar input update the offset before the view is built.
    if (motion.id != scroll or offset != motion.offset or c.input.scroll.y != 0 or c.scrollbar_drag != null) {
        t.descent = null;
        return;
    }
    // NanoUI can rebuild the view several times at the same frame timestamp.
    const elapsed: f32 = @floatCast(@max(0, c.time - motion.last_time));
    const next = offset + motion.speed * elapsed;
    if (c.reduce_motion or c.reduced_motion or next >= ui.scrollMax(c, scroll) - 1) {
        ui.scrollToEnd(c, scroll);
        t.descent = null;
    } else {
        ui.setScrollOffset(c, scroll, .y, next);
        t.descent.?.offset = next;
        t.descent.?.last_time = c.time;
        c.animating = true;
    }
}

fn timelineCursor(c: *ui.Context, t: *Thread, scroll: u64, gutter: f32, overlap: f32, current: usize) void {
    const turns = t.turns.items;
    const viewport = c.rects.get(scroll) orelse {
        c.frameIn(0);
        return;
    };
    const visible_height = viewport.h - overlap;
    const available = visible_height - 40;
    if (turns.len == 0 or available < 24 or gutter < 18) return;

    const width = @min(gutter - 2, 42);
    const last = turns.len - 1;
    const spacing = std.math.clamp((available - 12) / @as(f32, @floatFromInt(@max(last, 1))), 4, 10);
    const extent = 12 + spacing * @as(f32, @floatFromInt(last));
    const height = @min(available, extent);
    ui.key(c, c.print("timeline-cursor-{d}", .{t.id}));
    const top = (visible_height - height) / 2;
    const rail = ui.div(c).absolute().offset(0, top).size(width, height).control().rounded(6);
    defer rail.end();
    const it = c.interact(rail.index, .{ .focusable = true });
    if (it.focus_visible) _ = rail.border(c.theme.text.alpha(0.35));
    if (it.hovered or it.pressed) c.wants_moves = true;

    const overflow = extent > height;
    if (overflow) {
        _ = rail.scrollY();
        c.node(rail.index).style.scroll_bar = false;
        ui.div(c).size(1, extent).end();
    }
    const offset = if (overflow) ui.scrollOffset(c, rail.id(), .y) else 0;
    const pointer = c.input.mouse.y - viewport.y - top - 6 + offset;
    var target: ?usize = null;
    if (it.pressed or (it.clicked and c.input.released)) {
        target = @min(last, @as(usize, @intFromFloat(@round(@max(0, pointer) / spacing))));
    } else if (it.a11y_step > 0 or (it.focused and c.input.key == .down)) {
        target = @min(last, current + 1);
    } else if (it.a11y_step < 0 or (it.focused and c.input.key == .up)) {
        target = current -| 1;
    }
    if (target) |ordinal| {
        if (t.picked_turn != ordinal or c.input.pressed) {
            // Pages are grouped backwards from the newest turn.
            const newer = (last - ordinal) / turns_per_page * turns_per_page;
            t.page_end = if (newer == 0) null else turns[turns.len - newer];
            t.locate = turns[ordinal];
            t.picked_turn = ordinal;
            t.jump_to_latest = false;
            t.descent = null;
            c.changed = true;
        }
    }
    const active = target orelse current;
    c.adjustable(rail.index, .{ .label = i18n.tr(.reading_position), .value = c.print("{d} / {d}", .{ active + 1, turns.len }) });
    if (overflow and !it.hovered and !it.pressed) {
        const y = spacing * @as(f32, @floatFromInt(active));
        if (y < offset or y + 12 > offset + height) {
            ui.setScrollOffset(c, rail.id(), .y, std.math.clamp(y - height / 2, 0, extent - height));
            c.changed = true;
        }
    }
    const x = @min(18, width * 0.30);
    const first_tick = @min(last, @as(usize, @intFromFloat(offset / spacing)));
    const stop = @min(turns.len, first_tick + @as(usize, @intFromFloat(height / spacing)) + 2);
    for (first_tick..stop) |i| {
        const y = spacing * @as(f32, @floatFromInt(i));
        const distance = (pointer - y) / (spacing * 2.3);
        const weight = if (it.hovered or it.pressed) @exp(-distance * distance) else 0;
        const wave = c.animate(rail.id(), @intCast(i), weight, 25);
        const length = @min(width - x - 1, (if (i == active) @as(f32, 10) else 6) + 15 * wave);
        const alpha = @max(if (i == active) @as(f32, 0.72) else 0.20, 0.20 + wave * 0.62);
        ui.div(c).absolute().offset(x, 5 + y).size(length, 2).roundedFull().bg(c.theme.text.alpha(alpha)).end();
    }
}

fn timelineFade(c: *ui.Context, width: f32, height: f32, overlap: f32) void {
    const fade = ui.div(c).absolute().offset(0, -height).size(width, height + overlap);
    defer fade.end();
    // Frost has a uniform radius. Blend low-opacity layers under a continuous fade.
    for ([_]f32{ 0.2, 0.44, 0.68 }, 0..) |fraction, index| {
        const y = height * fraction;
        const level: f32 = @floatFromInt(index + 1);
        ui.div(c).absolute().offset(0, y).size(width, height + overlap - y)
            .glass(.{ .style = .frost, .blur = level * 1.5 }).opacity(level * 0.12).end();
    }
    const surface = c.theme.surface;
    const stops = c.alloc().dupe(ui.GradientStop, &.{
        .{ .at = 0, .color = surface.alpha(0) },
        .{ .at = 0.18, .color = surface.alpha(0.09) },
        .{ .at = 0.5, .color = surface.alpha(0.62) },
        .{ .at = 0.8, .color = surface.alpha(0.96) },
        .{ .at = 1, .color = surface },
    }) catch return;
    ui.div(c).absolute().size(width, height + overlap).bg(surface).gradientStops(stops, null).end();
}

fn message(s: *Workbench, c: *ui.Context, t: *Thread, index: usize, width: f32, model: ?[]const u8) void {
    const m = t.chat.history.items[index];
    const user = m.role == .user;
    const block = ui.div(c).column().wFull().gap(3);
    defer block.end();
    if (t.match_index == index) {
        if (c.time < t.highlight_until) {
            _ = block.bg(s.palette.ring.alpha(0.07)).rounded(8);
            c.frameIn(@floatCast(t.highlight_until - c.time));
        } else t.match_index = null;
    }
    if (user) {
        _ = block.itemsEnd();
        const bubble = ui.div(c).column().maxW(width * 0.84).rounded(14).px(14).py(9).bg(s.palette.bubble);
        c.node(bubble.index).style.selectable = true;
        defer bubble.end();
        if (m.image) |url| @import("composer_queue.zig").previewImage(c, url, width * 0.7);
        ui.text(c, m.content, .{ .wrap = true, .size = s.palette.reading_size, .line_height = s.palette.reading_size * 1.54 });
    } else {
        // Older sessions could record a text-only tool attempt as a completed reply.
        if (index > 0 and t.chat.history.items[index - 1].role == .tool and
            std.mem.startsWith(u8, std.mem.trimStart(u8, m.content, " \t\r\n"), @import("../core/provider.zig").dsml_calls))
        {
            ui.text(c, i18n.tr(.unexecuted_call), .{ .size = 13, .color = c.theme.muted, .wrap = true });
            return;
        }
        replyBody(c, s.palette, m.content);
    }
    const minute = if (index < t.message_minutes.items.len) t.message_minutes.items[index] else null;
    const action = message_actions.draw(c, s.palette, block, &t.copied, m.content, user, minute, model, !user and m.tool_calls == null);
    if (action != .none) {
        s.pending_thread_op = .{ .fork = .{ .id = t.id, .end = index + 1, .action = action } };
        c.changed = true;
    }
}

fn shimmer(c: *ui.Context, label: []const u8) void {
    const style: ui.TextStyle = .{ .size = 14, .color = c.theme.muted, .truncate = .ellipsis };
    if (c.reduce_motion or c.reduced_motion) return ui.text(c, label, style);
    // Only localized status text participates in the sweep, never tool payloads.
    var spans: std.ArrayList(ui.Span) = .empty;
    const phase: f32 = @floatCast(@mod(c.time, 1.8) / 1.8);
    const center = phase * 1.8 - 0.4;
    var it = std.unicode.Utf8View.initUnchecked(label).iterator();
    while (it.nextCodepointSlice()) |glyph| {
        const glyph_start = it.i - glyph.len;
        const x = @as(f32, @floatFromInt(glyph_start)) / @as(f32, @floatFromInt(label.len));
        const distance = (x - center) / 0.20;
        spans.append(c.alloc(), .{
            .start = @intCast(glyph_start),
            .end = @intCast(it.i),
            .color = c.theme.muted.mix(c.theme.text, @exp(-distance * distance)),
        }) catch return ui.text(c, label, style);
    }
    ui.richText(c, label, spans.items, style);
    c.frameIn(1.0 / 30.0);
}

fn toolActivity(c: *ui.Context, p: Palette, records: []const Message, index: usize) void {
    const m = records[index];
    if (m.tool_calls) |calls| {
        if (index + 1 < records.len and records[index + 1].role == .tool) {
            const result = records[index + 1];
            if (calls.len == 1 and std.mem.eql(u8, calls[0].id, result.tool_call_id orelse "")) {
                ui.key(c, c.print("step-{d}", .{index}));
                step(c, p, m, result);
                return;
            }
        }
    } else if (m.role == .tool) {
        if (index > 0) {
            if (records[index - 1].tool_calls) |calls| {
                if (calls.len == 1 and std.mem.eql(u8, calls[0].id, m.tool_call_id orelse "")) return;
            }
        }
    } else return;
    ui.keyInt(c, index);
    @import("project.zig").activity(c, p, m);
}

fn elapsedRow(c: *ui.Context, p: Palette, outcome: Chat.Outcome, records: []const Message) void {
    const task = outcome.task orelse return;
    const ms = task.elapsed_ms orelse return;
    const seconds = ms / 1000;
    const label = if (seconds == 0) i18n.tr(.task_under_second) else if (seconds < 60)
        i18n.fmt(c, .task_time, .{seconds})
    else
        i18n.fmt(c, .task_minutes, .{ seconds / 60, seconds % 60 });
    ui.key(c, c.print("elapsed-{d}", .{outcome.end}));
    const group = ui.div(c).column().wFull().gap(5);
    defer group.end();
    const row = ui.div(c).row().h(26).itemsCenter().gap(7).control().rounded(4);
    const state = c.state(struct { open: bool = false, issues: ?usize = null }, "elapsed");
    if (state.issues == null) state.issues = Board.toolIssues(c, records);
    const warning = if (state.issues.? > 0) i18n.fmt(c, .tool_issues, .{state.issues.?}) else "";
    c.addA11y(row.index, .button, label, warning, state.open, true);
    const hit = c.interact(row.index, .{ .focusable = true });
    if (hit.clicked) {
        state.open = !state.open;
        c.changed = true;
    }
    if (hit.focus_visible) _ = row.border(p.ring);
    const color = if (hit.hovered or state.open) c.theme.muted else p.hint;
    ui.text(c, label, .{ .size = 14, .color = color });
    if (warning.len > 0) ui.text(c, warning, .{ .size = 12, .color = p.warning });
    ui.icon(c, if (state.open) "chevron.down" else "chevron.right", .{ .size = 10, .color = color });
    row.end();
    if (state.open) {
        ui.text(c, i18n.fmt(c, .task_activity, .{ task.requests, task.operations }), .{ .size = 12.5, .color = c.theme.muted, .wrap = true });
        activityDetails(c, p, records);
    }
}

fn activityDetails(c: *ui.Context, p: Palette, records: []const Message) void {
    for (records, 0..) |record, i| {
        if (record.summary) |text| summaryText(c, text);
        toolActivity(c, p, records, i);
    }
}

fn activityRow(c: *ui.Context, p: Palette, icon: []const u8, title: []const u8, detail: []const u8, outcome: ?i18n.Key, busy: bool) bool {
    const row = ui.div(c).row().control().wFull().px(4).h(26).itemsCenter().gap(7).rounded(6);
    defer row.end();
    const state = c.state(struct { open: bool = false }, "disclosure");
    const label = if (detail.len == 0) title else c.print("{s} {s}", .{ title, detail });
    c.addA11y(row.index, .button, label, if (outcome) |key| i18n.tr(key) else "", state.open, true);
    const hit = c.interact(row.index, .{ .focusable = true });
    if (hit.clicked) {
        state.open = !state.open;
        c.changed = true;
    }
    if (hit.hovered or hit.focus_visible) _ = row.bg(p.hover);
    if (hit.focus_visible) _ = row.border(p.ring);
    if (!busy) ui.icon(c, icon, .{ .size = 13, .color = c.theme.muted });
    if (busy) shimmer(c, title) else ui.text(c, title, .{ .size = 13, .color = if (hit.hovered or state.open) c.theme.text else c.theme.muted, .truncate = .middle });
    const subject = ui.div(c).row().w(0).grow().clip();
    if (detail.len != 0) ui.text(c, Thread.preview(c, std.mem.sliceTo(detail, '\n')), .{ .size = 12.5, .color = p.hint, .truncate = .middle });
    subject.end();
    if (outcome) |key| {
        if (key != .success) ui.text(c, i18n.tr(key), .{ .size = 12, .color = if (key == .denied or key == .interrupted or key == .tool_not_run) p.warning else c.theme.danger });
    }
    ui.icon(c, if (state.open) "chevron.down" else "chevron.right", .{ .size = 10, .color = p.hint });
    return state.open;
}

fn activeBlock(c: *ui.Context, p: Palette, t: *Thread, first: usize) void {
    const chat = &t.chat;
    const records = chat.history.items[first..];
    const summary = chat.summary.items;
    const pending = t.runtime.pendingApproval() != null or chat.stopping();
    const busy = !pending and (chat.reply.items.len == 0 or chat.running_web != null or chat.running_command);
    const label = if (!busy)
        i18n.tr(if (summary.len != 0) .summary_label else .turn_activity)
    else if (chat.running_web) |action|
        i18n.tr(if (action.native) .native_search else if (action.search) .feed_web_search else .feed_web_fetch)
    else if (chat.running_command)
        i18n.tr(.running_command)
    else
        i18n.tr(if (summary.len != 0) .thinking_now else .preparing_reply);
    const details = summary.len != 0 or for (records) |record| {
        if (record.role == .tool or record.tool_calls != null or record.summary != null) break true;
    } else false;
    if (!details) {
        if (busy) shimmer(c, label);
        return;
    }
    ui.key(c, c.print("active-{d}", .{first}));
    const group = ui.div(c).column().wFull().gap(5);
    defer group.end();
    if (!activityRow(c, p, "cpu", label, "", null, busy)) return;
    activityDetails(c, p, records);
    if (summary.len != 0) summaryText(c, summary);
}

fn summaryBlock(c: *ui.Context, p: Palette, turn: usize, summary: []const u8) void {
    if (summary.len == 0) return;
    ui.key(c, c.print("summary-{d}", .{turn}));
    const group = ui.div(c).column().wFull().gap(4);
    defer group.end();
    if (activityRow(c, p, "cpu", i18n.tr(.summary_label), "", null, false)) summaryText(c, summary);
}

fn summaryText(c: *ui.Context, summary: []const u8) void {
    const body = ui.div(c).column().wFull().pl(12).pr(8).pb(5);
    defer body.end();
    c.node(body.index).style.selectable = true;
    ui.text(c, summary, .{ .wrap = true, .size = 13, .leading = 1.55, .color = c.theme.muted });
}

fn replyBody(c: *ui.Context, p: Palette, content: []const u8) void {
    const body = ui.div(c).column().wFull().gap(11);
    defer body.end();
    c.node(body.index).style.selectable = true;
    @import("reply.zig").draw(c, p, content);
}

fn status(chat: *Chat, controller: *runtime.Controller, c: *ui.Context) []const u8 {
    if (chat.stopping()) return i18n.tr(.stopping);
    if (controller.pendingApproval() != null) return i18n.tr(.awaiting_approval);
    if (chat.running_web) |action| return c.print("{s} · {s}", .{ i18n.tr(if (action.native) .native_search else if (action.search) .feed_web_search else .feed_web_fetch), Thread.preview(c, action.text) });
    if (chat.running_command) return i18n.tr(.running_command);
    if (chat.history.items.len != 0 and chat.config.tool_model.len == 0 and !chat.config.web_search and chat.failure == null and !controller.isRunning(chat)) return i18n.tr(.tools_off);
    if (controller.isRunning(chat)) return i18n.tr(if (chat.reply.items.len == 0) .waiting_reply else .generating);
    const err = chat.failure orelse return "";
    if (@import("network_form.zig").failure(err)) |key| return i18n.tr(key);
    if (runtime.Workflow.errorKey(err)) |key| {
        return switch (err) {
            error.ToolDenied => i18n.tr(.tool_refused),
            error.ToolLimit => i18n.tr(.turn_tool_limit),
            error.InvalidPath => i18n.tr(.tool_path),
            error.InvalidToolCall, error.IncompleteToolCall, error.UnknownTool, error.DuplicateCall => i18n.tr(.bad_tool),
            error.Truncated => i18n.tr(.model_length),
            error.ContextTooLarge => i18n.tr(.turn_too_large),
            error.StreamTooLong => i18n.tr(.invalid_stream),
            error.TlsInitializationFailed => i18n.tr(.secure_connection),
            else => i18n.tr(key),
        };
    }
    return switch (err) {
        error.MissingEndpoint => i18n.tr(.configure_provider),
        error.InvalidConfig => i18n.tr(.invalid_endpoint),
        error.QueryNotAllowed => i18n.tr(.remove_query),
        error.InsecureEndpoint => i18n.tr(.https_required),
        error.MissingModel => i18n.tr(.enter_model),
        error.MissingKey => i18n.tr(.reenter_key),
        error.EndpointChanged => i18n.tr(.endpoint_changed),
        error.ProjectSelection => i18n.tr(.picker_failed),
        error.Canceled => i18n.tr(.stopped),
        error.HttpStatus => if (@import("../core/provider.zig").httpFailure(chat.http_status) == .auth) i18n.tr(.auth_failed) else i18n.fmt(c, .http_error, .{chat.http_status}),
        error.InvalidStream => i18n.tr(.invalid_stream),
        error.CertificateBundleLoadFailure => i18n.tr(.secure_connection),
        error.ProviderError, error.UnsupportedFinish => i18n.tr(.incomplete_response),
        error.EmptyResponse => i18n.tr(.empty_reply),
        error.EndOfStream, error.ReadFailed => i18n.tr(.disconnected_reply),
        error.OutOfMemory, error.ConcurrencyUnavailable => i18n.tr(.resources),
        else => i18n.tr(.request_failed),
    };
}

fn launch(s: *Workbench, c: *ui.Context, t: *Thread, width: f32, inert: bool) void {
    const zh = s.language.resolve(s.system_locale) == .zh_cn;
    const group = ui.div(c).column().sizeFull().grow().center().pt(if (c.size.h < 560) 3 else 14).pb(c.size.h * 0.14);
    defer group.end();
    if (c.size.h >= 440) {
        const title = ui.div(c).row().center().h(if (zh) 38 else 32);
        ui.text(c, i18n.tr(.welcome), .{ .size = if (width < 400) 23 else if (zh) 26.5 else 25.5, .weight = .semibold });
        title.end();
        ui.div(c).h(6).end();
        const sub = ui.div(c).row().center().h(if (zh) 18 else 16);
        ui.text(c, i18n.tr(.launch_subtitle), .{ .size = 13, .color = c.theme.muted });
        sub.end();
        ui.div(c).h(if (c.size.h < 560) 27 else 31).end();
    }
    const shell_width = @min(width - @as(f32, if (c.size.h < 560) 24 else 0), 688);
    if (inert) return s.composer.underlay(c, s.palette, shell_width);
    ui.key(c, c.print("composer-{d}", .{t.id}));
    const origin = ui.div(c).column().w(shell_width);
    defer origin.end();
    s.composer.draw(c, s.palette, &t.chat, &t.runtime, &t.draft, shell_width);
    if (t.chat.history.items.len != 0 and !c.reduce_motion and !c.reduced_motion) {
        if (c.rects.get(origin.id())) |rect| {
            t.launch_motion = .{ .origin = rect };
            c.animating = true;
        }
    }
}

pub fn syncThreadConfig(s: *Workbench, t: *Thread) void {
    const cat = &s.settings.catalog;
    if (t.chat.history.items.len != 0 and t.chat.origin == null) {
        t.chat.config = .{ .endpoint = "", .key = "" };
        return;
    }
    const selected = if (t.chat.history.items.len != 0) t.chat.origin else t.pending_provider orelse
        if (t.provider_endpoint.text().len > 0) t.provider_protocol.destination(t.provider_endpoint.text()) else null;
    const idx = if (selected) |origin| cat.resolveConnection(origin) orelse {
        // A missing or ambiguous connection must never redirect a draft or history.
        t.pending_provider = origin;
        t.provider_endpoint.clear();
        t.chat.config = .{ .endpoint = "", .key = "" };
        t.fast = false;
        return;
    } else cat.firstReady() orelse {
        t.chat.config = cat.active.providerForModel(t.selected_model.text(), t.chat.config.reasoning, t.fast);
        return;
    };
    t.pending_provider = null;
    const prof = cat.get(idx);
    if (t.chat.history.items.len != 0) t.chat.origin = prof.protocol.destination(prof.endpoint);
    if (!std.mem.eql(u8, t.provider_endpoint.text(), prof.endpoint) or t.provider_protocol != prof.protocol) {
        t.runtime.permissions.clear();
        t.runtime.disconnectMcp(&t.chat);
        t.provider_endpoint.set(prof.endpoint);
        t.provider_protocol = prof.protocol;
    }
    if (t.selected_model.text().len == 0) {
        const next_id = if (prof.model_specs.len > 0) prof.model_specs[0].id else prof.model;
        if (next_id.len != 0) {
            t.selected_model.set(next_id);
            t.fast = false;
            t.chat.config.reasoning = null;
        }
    }
    if (prof.findModel(t.selected_model.text())) |spec| {
        if (!spec.fast or !prof.protocol.metadata().priority) t.fast = false;
        if (!spec.thinking) {
            t.chat.config.reasoning = null;
        } else if (spec.think_map.hasAny() and t.chat.config.reasoning != null and spec.think_map.valueFor(t.chat.config.reasoning).len == 0) {
            t.chat.config.reasoning = null;
        }
    }
    const prev_tool = t.chat.config.tool_model;
    t.chat.config = prof.providerForModel(t.selected_model.text(), t.chat.config.reasoning, t.fast);
    if (t.runtime.mcp_owns_tool_model) t.chat.config.tool_model = prev_tool;
}

pub fn clearHistory(s: *Workbench) void {
    for (s.threads.items) |t| if (t.runtime.isRunning(&t.chat)) return;
    if (s.threads.items.len == 0) return;
    const io = s.threads.items[0].chat.io;
    const prof = if (s.settings.catalog.firstReady()) |idx| s.settings.catalog.get(idx) else s.settings.catalog.active;
    s.closeWorkspace();
    s.thread_menu_id = null;
    s.thread_menu_confirm_delete = false;
    s.pending_thread_op = null;
    s.search.clear();
    for (s.threads.items) |t| s.destroyThread(t);
    s.threads.clearRetainingCapacity();
    s.active = 0;
    s.start(.{ .allocator = s.allocator, .io = io, .config = prof.provider() }) catch return;
    s.restoreModel();
}

fn selectModel(s: *Workbench, t: *Thread, idx: ?usize, model: []const u8) void {
    if (idx) |i| {
        const prof = s.settings.catalog.get(i);
        if (t.provider_protocol != prof.protocol or !std.mem.eql(u8, t.provider_endpoint.text(), prof.endpoint)) {
            t.fast = false;
            t.chat.config.reasoning = null;
            t.runtime.permissions.clear();
            t.runtime.disconnectMcp(&t.chat);
        }
        t.pending_provider = null;
        t.provider_endpoint.set(prof.endpoint);
        t.provider_protocol = prof.protocol;
        if (t.chat.history.items.len > 0) t.chat.origin = prof.protocol.destination(prof.endpoint);
    }
    if (!std.mem.eql(u8, t.selected_model.text(), model)) {
        t.chat.config.reasoning = null;
        t.fast = false;
        if (t.runtime.mcp_owns_tool_model) t.runtime.disconnectMcp(&t.chat);
    }
    t.selected_model.set(model);
    s.composer.model.set(model);
    if (t.chat.failure) |err| switch (err) {
        error.EndpointChanged, error.MissingKey, error.ImageUnsupported => t.chat.failure = null,
        else => {},
    };
    s.syncThreadConfig(t);
}

fn applyModelChoice(s: *Workbench, c: *ui.Context, current: *Thread) void {
    if (s.composer.selected_choice) |choice| {
        s.composer.selected_choice = null;
        if (current.runtime.isRunning(&current.chat) or current.runtime.mcpConnecting()) return;
        if (choice.provider_idx) |idx| {
            if (idx >= s.settings.catalog.slotCount()) return;
            const prof = s.settings.catalog.get(idx);
            if (!prof.isReady()) return;
            if (current.chat.history.items.len != 0 and (current.chat.origin == null or
                !prof.protocol.matchesService(prof.endpoint, current.chat.origin.?)))
            {
                current.transfer_target = prof.protocol.destination(prof.endpoint);
                current.transfer_model.set(choice.model);
                c.changed = true;
                return;
            }
        }
        s.selectModel(current, choice.provider_idx, choice.model);
        c.changed = true;
    }
    if (s.composer.model_params_dirty) {
        s.composer.model_params_dirty = false;
        s.syncThreadConfig(current);
        c.changed = true;
    }
}

pub fn restoreModel(s: *Workbench) void {
    const thread = s.threads.items[s.active];
    s.switchWorkspace(thread);
    s.syncThreadConfig(thread);
    const requests = thread.chat.sent_requests.items;
    const selected = thread.selected_model.text();
    s.composer.model.set(if (selected.len != 0) selected else if (requests.len > 0) requests[requests.len - 1].model else s.settings.catalog.active.model);
    s.composer.fast = &thread.fast;
    s.composer.open = false;
}

// A hidden panel keeps its hosts alive. On a chat switch, move the entire
// host state with its owning thread, including file jobs and editor buffers.
fn swapWorkspace(s: *Workbench, t: *Thread) void {
    std.mem.swap(Workspace, &s.workspace, &t.saved_workspace);
    std.mem.swap(@TypeOf(s.files), &s.files, &t.saved_files);
    std.mem.swap(@TypeOf(s.runtime_panel), &s.runtime_panel, &t.saved_panel);
}

fn switchWorkspace(s: *Workbench, t: *Thread) void {
    if (s.workspace_thread == t.id) return;
    if (s.workspace_thread) |id| {
        s.workspace.menu = false;
        s.swapWorkspace(s.threads.items[s.findThreadById(id).?]);
    }
    s.swapWorkspace(t);
    s.workspace_thread = t.id;
    s.right_slide.initialized = false;
}

const Slide = struct {
    initialized: bool = false,
    target: f32 = 0,
    value: f32 = 0,
    velocity: f32 = 0,
    last_time: f64 = 0,

    fn jump(s: *Slide, open: bool, now: f64) void {
        const dst: f32 = if (open) 1 else 0;
        s.* = .{
            .initialized = true,
            .target = dst,
            .value = dst,
            .velocity = 0,
            .last_time = now,
        };
    }

    fn step(s: *Slide, c: *ui.Context, open: bool) f32 {
        const dst: f32 = if (open) 1 else 0;
        if (!s.initialized or c.reduce_motion or c.reduced_motion) {
            s.jump(open, c.time);
            return dst;
        }
        if (s.target != dst) {
            s.target = dst;
            // Anchor on the transition frame so an idle c.dt spike never
            // skips the opening frames or snaps straight to the end.
            s.last_time = c.time;
            c.animating = true;
            return s.value;
        }
        const dt: f32 = @floatCast(std.math.clamp(c.time - s.last_time, 0, 1.0 / 30.0));
        s.last_time = c.time;
        if (dt > 0 and (s.value != dst or s.velocity != 0)) {
            // Exact critically damped spring (zeta = 1, omega = 34 rad/s):
            // ~0.25s settle, zero overshoot, velocity-continuous reversal.
            const omega: f32 = 34.0;
            const x0 = s.value - dst;
            const v0 = s.velocity;
            const decay = @exp(-omega * dt);
            const c2 = v0 + omega * x0;
            const x = (x0 + c2 * dt) * decay;
            const v = (v0 - c2 * omega * dt) * decay;
            s.value = std.math.clamp(dst + x, 0, 1);
            s.velocity = v;
        }
        if (@abs(s.value - dst) < 0.002 and @abs(s.velocity) < 0.03) {
            s.value = dst;
            s.velocity = 0;
            return dst;
        }
        c.animating = true;
        return s.value;
    }
};

fn toggleWorkspace(s: *Workbench, t: *Thread) void {
    s.workspace.menu = false;
    s.workspace.hidden = s.workspace.owner == t.id and !s.workspace.hidden;
    s.workspace.owner = t.id;
    if (s.workspace.hidden) t.draft.focus() else s.workspace.reveal = true;
}

fn closeWorkspace(s: *Workbench) void {
    s.workspace.close();
    s.files.owner = null;
    s.runtime_panel.owner = null;
}

fn openTab(s: *Workbench, c: *ui.Context, t: *Thread, tab: Workspace.Tab, subtab: ?@import("runtime_panel.zig").Tab) void {
    c.changed = true;
    switch (tab) {
        .files, .git => {
            if (t.chat.project.len == 0) return;
            if (!s.files.openRoot(c, t.id, &t.chat, tab == .git)) return;
            s.runtime_panel.owner = null;
        },
        .browser => {
            s.files.owner = null;
            s.runtime_panel.owner = t.id;
        },
        .board => {
            if (s.runtime_panel.busy()) {
                controls.report(i18n.tr(.read_pending), .{ .kind = .warning });
                return;
            }
            s.files.owner = null;
            s.runtime_panel.owner = null;
        },
        .jobs, .review => {
            if (s.runtime_panel.busy()) return;
            s.files.owner = null;
            s.runtime_panel.owner = t.id;
            s.runtime_panel.selectTab(c, subtab orelse switch (tab) {
                .jobs => .jobs,
                .review => .changes,
                else => unreachable,
            }, &t.chat, &t.runtime);
        },
    }
    s.workspace.activate(t.id, tab);
}

fn workspaceView(s: *Workbench, c: *ui.Context, t: *Thread, width: f32, full: bool) void {
    ui.key(c, c.print("workspace-{d}", .{t.id}));
    const p = s.palette;
    const panel = ui.div(c).column().w(width).hFull().bg(p.inset).clip();
    defer panel.end();
    const bound = t.chat.project.len > 0;
    if (s.workspace.bar(c, p, width, full, bound)) |action| {
        c.changed = true;
        switch (action) {
            .select => |tab| s.openTab(c, t, tab, null),
            .empty => {
                s.closeWorkspace();
                s.workspace.owner = t.id;
            },
        }
        return;
    }
    controls.divider(c, p);
    if (s.workspace.active == null) {
        if (Workspace.launcher(c, p, bound, width, &t.launch_query)) |action| {
            const query = std.mem.trim(u8, t.launch_query.text(), " \t\r\n");
            switch (action) {
                .select => |tab| s.openTab(c, t, tab, null),
                .url => {
                    s.browser_dock.open(s.window, t.id, query) catch {
                        controls.notify(i18n.tr(.ws_url_failed), .danger);
                        return;
                    };
                    s.openTab(c, t, .browser, null);
                    s.runtime_panel.url_owner = t.id;
                    s.runtime_panel.url.set(query);
                },
                .find => {
                    if (!s.files.findNames(c, t.id, &t.chat, query)) return;
                    s.runtime_panel.owner = null;
                    s.workspace.activate(t.id, .files);
                },
            }
            if (s.workspace.active != null) t.launch_query.clear();
            c.changed = true;
        }
        return;
    } else if (s.workspace.active == .board) {
        const action = t.board.draw(c, p, &t.chat, &t.runtime, status(&t.chat, &t.runtime, c), s.runtime_panel.busy()) orelse return;
        c.changed = true;
        switch (action) {
            .back => s.toggleWorkspace(t),
            .files => s.openTab(c, t, .files, null),
            .review => s.openTab(c, t, .review, null),
            .path => |path| {
                s.workspace.activate(t.id, .review);
                s.runtime_panel.inspectPath(c, t.id, &t.chat, &t.runtime, path);
            },
            .output => |id| {
                t.console.local = false;
                s.openTab(c, t, .jobs, null);
                s.runtime_panel.showOutput(c, &t.chat, &t.runtime, id);
            },
        }
        return;
    } else if (s.workspace.active == .browser) {
        s.runtime_panel.browser(c, p, &s.browser_dock, s.window);
    } else if (s.runtime_panel.owner == t.id) {
        if (s.workspace.active == .jobs and bound) {
            const switcher = ui.div(c).row().wFull().px(12).pt(10);
            const track = controls.segmentTrack(c, p);
            if (controls.segmentItemCompact(c, p, i18n.tr(.jobs), !t.console.local, false, 9, 12)) t.console.local = false;
            if (controls.segmentItemCompact(c, p, i18n.tr(.local_command), t.console.local, false, 9, 12)) t.console.local = true;
            track.end();
            switcher.end();
            if (t.console.local) {
                const shell = ui.div(c).column().wFull().grow().p(12).gap(8);
                defer shell.end();
                return t.console.draw(c, p, &t.chat);
            }
        }
        s.runtime_panel.review_draft = &t.draft;
        s.runtime_panel.view(c, p, &t.chat, &t.runtime, s.composer.model.text(), s.environ);
    } else if (s.files.owner == t.id and bound) {
        s.files.view(c, p, &t.chat, &t.draft, width);
    }
    if (s.workspace.active != null and s.runtime_panel.owner == null and s.files.owner == null) {
        s.workspace.close();
        c.changed = true;
    }
}

fn webFailure(result: @import("../core/tools.zig").Result) i18n.Key {
    return switch (@import("../core/web.zig").Failure.fromResult(result)) {
        .dns => .web_dns,
        .address => .web_address,
        .proxy => .proxy_failed,
        .timeout => .web_timeout,
        .access => .web_access,
        .limited => .web_limited,
        .redirect => .web_redirect,
        .empty => .web_empty,
        .unsupported => .web_format,
        .connection, .other => .web_failed,
    };
}

fn webDetails(c: *ui.Context, p: Palette, record: Message) void {
    const data = std.json.parseFromSliceLeaky(@import("../core/tools.zig").Result, c.alloc(), record.content, .{}) catch return;
    const prefix = @import("../core/web.zig").result_prefix;
    const text = switch (data.status) {
        .failed => i18n.tr(webFailure(data)),
        .denied => i18n.tr(.denied),
        .canceled => i18n.tr(.interrupted),
        .success => if (std.mem.startsWith(u8, data.text, prefix)) data.text[prefix.len..] else if (std.mem.startsWith(u8, data.text, "Built-in web search authorized")) i18n.tr(.web_authorized) else data.text,
    };
    const box = ui.div(c).column().wFull().px(12).py(7).gap(4).rounded(7).bg(p.inset);
    defer box.end();
    c.node(box.index).style.selectable = true;
    ui.text(c, text, .{ .size = 12.5, .color = c.theme.muted, .wrap = true, .leading = 1.45 });
}

fn step(c: *ui.Context, p: Palette, request: Message, result: Message) void {
    const tools = @import("../core/tools.zig");
    const call = request.tool_calls.?[0];
    const web_call = std.mem.eql(u8, call.function.name, "web_search") or std.mem.eql(u8, call.function.name, "web_fetch");
    const group = ui.div(c).column().wFull().gap(4);
    defer group.end();
    const state = c.state(struct { status: ?i18n.Key = null, reason: ?i18n.Key = null }, "step");
    if (state.status == null) {
        const parsed = std.json.parseFromSliceLeaky(tools.Result, c.alloc(), result.content, .{}) catch null;
        if (web_call) if (parsed) |value| {
            if (value.status == .failed) state.reason = webFailure(value);
        };
        state.status = Board.toolStatus(parsed);
    }
    // activityRow can grow NanoUI's state map and invalidate the entry pointer.
    const outcome = state.*;
    const req = tools.Request.parse(c.alloc(), call) catch null;
    const action = if (req) |item| i18n.tr(switch (item.kind) {
        .web => if (item.web.?.search) .feed_web_search else .feed_web_fetch,
        .js => .feed_js,
        .clock => .feed_clock,
        .read => if (item.directory) .feed_list else .feed_read,
        .search => .feed_search,
        .edit => .feed_edit,
        .create => .feed_create,
        .command => .feed_run,
    }) else call.function.name;
    const detail = if (req) |item| blk: {
        if (item.web) |web| break :blk web.text;
        if (item.kind == .clock) break :blk "";
        if (item.batch) |batch| break :blk std.mem.join(c.alloc(), ", ", batch.paths[0..batch.count]) catch call.function.name;
        if (item.lookup) |lookup| break :blk lookup.query;
        if (item.external) |external| break :blk external.name;
        if (item.script.len != 0) break :blk item.script;
        if (item.path.len != 0) break :blk item.path;
        break :blk call.function.name;
    } else "";
    const icon: []const u8 = if (req) |item| switch (item.kind) {
        .web => "globe",
        .search => "magnifyingglass",
        .read, .edit, .create => "doc.text",
        .command, .clock, .js => "wrench.and.screwdriver",
    } else "wrench.and.screwdriver";
    if (!activityRow(c, p, icon, action, detail, outcome.status, false)) {
        if (outcome.reason) |reason| {
            const line = ui.div(c).wFull().pl(24);
            ui.text(c, i18n.tr(reason), .{ .size = 12, .color = c.theme.muted, .wrap = true });
            line.end();
        }
        return;
    }
    if (web_call and outcome.status != .tool_not_run) {
        webDetails(c, p, result);
        return;
    }
    const body = ui.div(c).column().wFull().px(12).py(9).gap(6).rounded(7).bg(p.inset);
    defer body.end();
    c.node(body.index).style.selectable = true;
    const data = std.json.parseFromSliceLeaky(tools.Result, c.alloc(), result.content, .{}) catch {
        ui.text(c, i18n.tr(.invalid_record), .{ .color = c.theme.danger });
        return;
    };
    ui.text(c, if (data.invalidArguments()) i18n.tr(.tool_invalid_input) else if (data.text.len > 0) data.text else i18n.tr(outcome.status.?), .{ .size = 12.5, .mono = true, .wrap = true, .leading = 1.45 });
    if (activityRow(c, p, "slider.horizontal.3", i18n.tr(.tool_arguments), call.function.name, null, false)) {
        ui.text(c, call.function.arguments, .{ .size = 12, .mono = true, .color = c.theme.muted, .wrap = true });
    }
}

fn writtenFiles(s: *Workbench, c: *ui.Context, t: *Thread, turn_start: usize, records: []const Message) void {
    const p = s.palette;
    const paths = Board.recordedWrites(c, records);
    if (paths.count() > 0) {
        ui.key(c, c.print("files-{d}", .{turn_start}));
        const files = ui.div(c).column().wFull().p(10).gap(3).rounded(9).bg(p.bubble).border(p.divider);
        defer files.end();
        const header = ui.div(c).row().wFull().itemsCenter().justifyBetween().pl(5);
        ui.text(c, i18n.fmt(c, .feed_changes, .{paths.count()}), .{ .size = 12.5, .weight = .medium, .color = c.theme.muted });
        if (ui.button(c, i18n.tr(.workspace_review), .{ .variant = .ghost, .size = 12, .disabled = t.chat.project.len == 0 or s.runtime_panel.busy() }).clicked) s.openTab(c, t, .review, null);
        header.end();
        for (paths.keys(), paths.values()) |path, count| {
            ui.key(c, path);
            const row = ui.div(c).row().control().wFull().h(27).px(5).gap(8).itemsCenter().rounded(6);
            defer row.end();
            const enabled = t.chat.project.len != 0 and !s.runtime_panel.busy();
            c.addA11y(row.index, .button, path, i18n.tr(.ws_changes), false, enabled);
            if (enabled) {
                const it = c.interact(row.index, .{ .focusable = true });
                if (it.hovered or it.focus_visible) _ = row.bg(p.hover).border(if (it.focus_visible) p.ring else p.outline);
                if (it.clicked) {
                    s.workspace.activate(t.id, .review);
                    s.files.owner = null;
                    s.runtime_panel.inspectPath(c, t.id, &t.chat, &t.runtime, path);
                }
            }
            ui.icon(c, "doc", .{ .size = 12, .color = p.ring });
            ui.text(c, path, .{ .size = 12, .mono = true, .weight = .semibold, .truncate = .middle });
            ui.div(c).grow().end();
            ui.text(c, i18n.fmt(c, .writes, .{count}), .{ .size = 11, .color = c.theme.success });
        }
    }
}

// Only draw the exposed chrome behind a modal. No second composer, tool
// controls or underlying shortcuts can take focus or consume input.
fn settingsUnderlay(s: *Workbench, c: *ui.Context) void {
    const p = s.palette;
    const current = s.threads.items[s.active];
    const layer = ui.div(c).fixed().sizeFull().row();
    defer layer.end();
    if (!s.collapsed and c.size.w >= 820) {
        const input = c.input;
        const focus = c.focus;
        const focusables = c.focusable_ids.items.len;
        const accessible = c.a11y_items.items.len;
        c.input = .{};
        c.focus = 0;
        s.sidebar(c, 241);
        c.focusable_ids.shrinkRetainingCapacity(focusables);
        c.a11y_items.shrinkRetainingCapacity(accessible);
        c.input = input;
        c.focus = focus;
        ui.div(c).w(1).hFull().bg(c.theme.border).end();
    }
    const hidden = s.collapsed or c.size.w < 820;
    const available = c.size.w - @as(f32, if (hidden) 0 else 242);
    const panel_open = s.workspace.owner == current.id and !s.workspace.hidden;
    const panel_width: f32 = if (!panel_open) 0 else if (available - s.workspace.width < 365) available else s.workspace.width;
    defer if (panel_open) {
        const pane = ui.div(c).column().w(panel_width).hFull().bg(p.inset).clip();
        defer pane.end();
        const tabs = ui.div(c).row().wFull().h(44).px(10).itemsCenter().gap(8);
        for (s.workspace.order[0..s.workspace.tabs.count()]) |tab| {
            ui.text(c, Workspace.titleFor(tab), .{ .size = 12, .color = if (tab == s.workspace.active) c.theme.text else p.hint });
        }
        tabs.end();
        controls.divider(c, p);
    };
    if (panel_width == available) return;
    const paper = ui.div(c).column().sizeFull().grow().itemsCenter().bg(c.theme.surface).clip();
    defer paper.end();
    const header = ui.div(c).row().wFull().h(c.title_bar_height).pl(if (hidden and @import("builtin").os.tag == .macos) 76 else 12).itemsCenter().gap(8);
    if (hidden) {
        const icon = ui.div(c).size(26, 26).center();
        ui.icon(c, "sidebar.left", .{ .size = 14, .color = c.theme.muted });
        icon.end();
    }
    if (current.chat.history.items.len != 0) {
        ui.text(c, Thread.preview(c, current.title()), .{ .size = 13, .weight = .semibold, .truncate = .middle });
    } else if (current.chat.project.len != 0) {
        const project = ui.div(c).row().itemsCenter().gap(5).px(8).h(26).rounded(7).bg(p.inset).border(c.theme.border);
        @import("composer_icons.zig").Icon.folder.draw(c, 13, c.theme.muted);
        ui.text(c, std.fs.path.basename(current.chat.project), .{ .size = 11.5, .weight = .medium, .color = c.theme.muted });
        ui.icon(c, "chevron.down", .{ .size = 9, .color = p.hint });
        project.end();
    }
    header.end();
    controls.divider(c, p);
    const width = @min(720, available - panel_width - 44);
    if (current.chat.history.items.len == 0) {
        s.launch(c, current, width, true);
    } else {
        const timeline = ui.div(c).column().w(width).grow().gap(16).py(16).clip();
        const history = current.chat.history.items;
        const end = current.page_end orelse history.len;
        for (history[end -| 6..end]) |msg| {
            if (msg.role != .user and msg.role != .assistant) continue;
            ui.text(c, msg.content, .{ .size = p.reading_size, .wrap = true, .line_height = p.reading_size * 1.54 });
        }
        timeline.end();
        s.composer.underlay(c, p, width);
    }
}

pub fn afterFrame(ptr: *anyopaque, c: *ui.Context) void {
    const s: *Workbench = @ptrCast(@alignCast(ptr));
    const window = s.window orelse return;
    const dock = &s.browser_dock;
    if (dock.page == null) return;
    if (dock.owner != s.threads.items[s.active].id or !s.workspace.tabs.contains(.browser)) {
        dock.close(window);
        return;
    }
    const obscured = s.search_visible or s.settings.visible or s.project_form.visible or s.workspace.menu or s.composer.open or s.compact_menu or s.thread_menu_id != null or s.workspace.hidden or s.workspace.active != .browser;
    dock.place(if (!obscured and dock.slot != null) c.rects.get(dock.slot.?) else null);
}

pub fn view(s: *Workbench, c: *ui.Context) void {
    s.browser_dock.slot = null;
    i18n.select(s.language.resolve(s.system_locale));
    // Keep native caption controls and workbench content on the same center.
    c.title_bar_height = 44;
    const previous_scope = s.notifications.bind(s.allocator);
    defer Notifications.restore(previous_scope);
    s.applyPendingThreadOp();
    defer s.checkpoint(c);
    // NanoUI 0.16.3 on macOS recomputes cursor_text from selectable lines
    // between frames, excluding editors. An explicit cursor lasts until the next frame.
    defer if (@import("builtin").os.tag == .macos and c.cursor == null and c.cursor_text and c.hot_index < c.nodes.items.len) {
        const hit = c.nodes.items[c.hot_index];
        if (hit.id == c.hot and hit.text_input) c.cursor = .text;
    };
    for (s.threads.items) |t| {
        const running = t.runtime.isRunning(&t.chat);
        const active = t.runtime.poll(&t.chat) catch |err| blk: {
            t.runtime.cancel(&t.chat);
            t.chat.failure = err;
            break :blk false;
        };
        if (running and !t.runtime.isRunning(&t.chat)) {
            if (t != s.threads.items[s.active]) t.unread = true;
            if (t.extras.pending.items.len > 0) {
                if (t.chat.failure != null or t.chat.sent_requests.items.len == 0) {
                    t.extras.paused = true;
                } else {
                    const model = if (t == s.threads.items[s.active]) s.composer.model.text() else t.selected_model.text();
                    t.extras.sendNext(&t.chat, &t.runtime, if (model.len != 0) model else t.chat.sent_requests.last().?.model);
                }
                c.changed = true;
            }
        }
        if (active) c.frameIn(0.033);
    }
    c.theme_chosen = if (s.appearance) |dark| if (dark) .dark_theme else .light else null;
    s.palette = @import("theme.zig").apply(c, s.appearance orelse c.theme.dark);
    s.palette.reading_size = @floatFromInt(s.reading_size);
    const p = s.palette;
    defer s.notifications.draw(s.allocator, c, p);
    if (s.store != null and s.store.?.failed) {
        controls.report(i18n.tr(.session_failed), .{ .kind = .danger, .duration = 0 });
    } else if (s.storage_warning) |key| {
        controls.report(i18n.tr(key), .{ .kind = .warning, .duration = 0 });
    }
    s.finder.reap(c);
    s.settings.poll(s, c);
    defer controls.deliver(&s.settings.notice, if (s.settings.failed) .danger else .success);
    s.composer.catalog = &s.settings.catalog;
    s.composer.models = s.settings.catalog.active.models;
    s.composer.send_modified = s.send_modified;
    if (s.files.editor.active) {
        const rail: f32 = if (s.collapsed or c.size.w < 820) 0 else 242;
        const split = c.size.w >= 820 and c.size.w - rail - s.workspace.width >= 365;
        if (!split) return s.files.editor.view(c, p, s.files.job.?);
        defer s.settingsUnderlay(c);
        const host = ui.div(c).fixed().layer(1).sizeFull().row().justifyEnd().occlude();
        defer host.end();
        const editor = ui.div(c).column().w(s.workspace.width).hFull().bg(p.inset);
        defer editor.end();
        return s.files.editor.draw(c, p, s.files.job.?, true);
    }
    if (s.project_form.visible) {
        const target = s.threads.items[s.active];
        defer s.settingsUnderlay(c);
        ui.key(c, "new-project");
        const before = s.projects.items.items.len;
        if (s.project_form.draw(c, p, &target.chat, &s.projects)) |root| {
            s.workspaces_collapsed = false;
            s.newInProject(root);
        }
        if (s.projects.items.items.len > before) s.notify(i18n.tr(.project_created), .{ .kind = .success });
        if (!s.project_form.visible) s.threads.items[s.active].draft.focus();
        return;
    }
    if (s.composer.request_new) {
        s.composer.request_new = false;
        s.createThread();
    }
    if (s.composer.request_settings) {
        s.composer.request_settings = false;
        s.settings.show(.appearance);
    }
    if (!s.search_visible and !s.settings.visible and (s.composer.configure or c.shortcut(.{ .key = ',', .cmd = true }) or c.shortcut(.{ .key = ',', .ctrl = true }))) {
        const configure = s.composer.configure;
        s.composer.configure = false;
        s.composer.open = false;
        s.compact_menu = false;
        s.settings.show(if (configure) .endpoint else .appearance);
        if (configure) {
            const cfg = s.threads.items[s.active].chat.config;
            if (cfg.requires_key and cfg.key.len == 0) {
                if (s.settings.catalog.findByEndpoint(cfg.protocol, cfg.endpoint)) |idx| {
                    s.settings.navigate(c, .{ .profile = idx });
                    s.settings.key.focus();
                }
            }
        }
        c.changed = true;
    }
    if (s.settings.visible) {
        defer if (c.size.w >= 820 and c.size.h >= 560) s.settingsUnderlay(c);
        ui.key(c, "settings");
        return s.settings.view(c, s);
    }
    if (!s.composer.open and s.thread_menu_id == null) {
        if (!s.search_visible and c.shortcut((ui.Shortcut{ .cmd = true, .key = 'k' }).native())) s.openSearch(c);
        if (s.search_visible) {
            defer s.settingsUnderlay(c);
            return s.searchOverlay(c);
        }
        if (c.shortcut((ui.Shortcut{ .cmd = true, .key = 'o' }).native())) s.openFolder(c);
    }
    if (!s.composer.open and (c.shortcut(.{ .key = 'n', .cmd = true }) or c.shortcut(.{ .key = 'n', .ctrl = true }))) {
        s.createThread();
        c.changed = true;
    }
    const wide = c.size.w >= 820;
    const mac = @import("builtin").os.tag == .macos;
    const root = ui.div(c).row().sizeFull();
    defer root.end();
    defer if (s.thread_menu_id != null) s.threadMenu(c);
    if (wide) s.compact_menu = false;
    const right_full_cover = !wide and s.workspace.owner == s.threads.items[s.active].id and !s.workspace.hidden;
    if (wide or !right_full_cover) {
        const left_was_open = if (wide) !s.collapsed else s.compact_menu;
        const left_layer: u8 = if (!wide and (s.compact_menu or s.left_slide.value > 0)) 7 else 4;
        ui.key(c, "sidebar-toggle");
        const left_toggle = ui.div(c).fixed().layer(left_layer).offset(if (mac) 76 else 12, (c.title_bar_height - 28) / 2).size(28, 28).center();
        if (controls.iconButton(c, p, "sidebar.left", i18n.tr(if (left_was_open) .collapse_sidebar else .expand_sidebar), false)) {
            if (wide) {
                s.collapsed = !s.collapsed;
            } else {
                s.compact_menu = !s.compact_menu;
            }
            c.changed = true;
        }
        left_toggle.end();
    }
    const left_open = if (wide) !s.collapsed else s.compact_menu;
    if (s.last_wide != null and s.last_wide.? != wide) s.left_slide.jump(left_open, c.time);
    s.last_wide = wide;
    const left_progress = s.left_slide.step(c, left_open);
    const rail: f32 = if (wide) @round(242 * left_progress) else 0;
    if (!wide and left_progress > 0) {
        const shade = ui.div(c).fixed().sizeFull().layer(5).bg(ui.Color.black.alpha((if (c.theme.dark) @as(f32, 0.5) else 0.28) * left_progress)).occlude();
        if (shade.clicked() or controls.escape(c)) {
            s.compact_menu = false;
            c.changed = true;
        }
        shade.end();
        const drawer = ui.div(c).fixed().offset(@round(256 * (left_progress - 1)), 0).w(256).hFull().layer(6).bg(c.theme.background.alpha(0.97)).occlude().shadowLg();
        defer drawer.end();
        s.sidebar(c, 256);
    }
    if (rail > 0) {
        const clip = ui.div(c).row().w(rail).hFull().clip();
        const slide = ui.div(c).row().w(242).hFull().offset(rail - 242, 0);
        s.sidebar(c, 241);
        ui.div(c).w(1).hFull().bg(c.theme.border).end();
        slide.end();
        clip.end();
    }
    const current = s.threads.items[s.active];
    defer s.applyModelChoice(c, current);
    s.composer.extras = &current.extras;
    s.composer.fast = &current.fast;
    s.composer.needs_choice = current.pending_provider != null;
    s.composer.provider_endpoint = current.provider_endpoint.text();
    s.composer.provider_protocol = current.provider_protocol;
    s.switchWorkspace(current);
    s.files.update(c, current.id, current.chat.project);
    s.runtime_panel.update(c, current.id);
    if (s.workspace.owner != current.id) s.closeWorkspace();
    if (s.composer.requested_tab) |tab| {
        s.composer.requested_tab = null;
        switch (tab) {
            .roles, .skills, .mcp => {
                s.settings.show(switch (tab) {
                    .roles => .agents,
                    .skills => .skills,
                    .mcp => .mcp,
                    else => unreachable,
                });
                c.changed = true;
                return;
            },
            .jobs => {
                current.console.local = s.composer.local_command;
                s.openTab(c, current, .jobs, tab);
            },
            .changes => s.openTab(c, current, .review, tab),
        }
    }
    s.composer.local_command = false;
    if (s.composer.request_git) {
        s.composer.request_git = false;
        s.openTab(c, current, .git, null);
    }
    if (s.composer.request_files) {
        s.composer.request_files = false;
        s.openTab(c, current, .files, null);
    }
    if (!s.composer.open and c.shortcut((ui.Shortcut{ .cmd = true, .shift = true, .key = 'e' }).native())) {
        s.toggleWorkspace(current);
        c.changed = true;
    }
    const available = c.size.w - rail;
    const inset: f32 = if (mac) 12 else 144;
    const was_open = s.workspace.owner == current.id and !s.workspace.hidden;
    ui.key(c, "workspace-toggle");
    const toggle = ui.div(c).fixed().layer(4).offset(c.size.w - inset - 28, (c.title_bar_height - 28) / 2).size(28, 28).center();
    if (controls.iconButton(c, p, if (was_open) "sidebar.right.open" else "sidebar.right", i18n.tr(if (was_open) .collapse_workspace else .open_workspace), false)) {
        s.toggleWorkspace(current);
        c.changed = true;
    }
    toggle.end();
    const panel_open = s.workspace.owner == current.id and !s.workspace.hidden;
    const progress = s.right_slide.step(c, panel_open);
    const target_rail: f32 = if (wide and !s.collapsed) 242 else 0;
    const target_available = c.size.w - target_rail;
    const full = !wide or target_available - s.workspace.width < 365;
    const panel_target_width = @round(if (full) target_available else s.workspace.width);
    const target_file_width: f32 = if (!panel_open or full) 0 else panel_target_width + 5;
    const file_width: f32 = if (full) 0 else @round((panel_target_width + 5) * progress);
    if (full and progress == 1) return s.workspaceView(c, current, panel_target_width, true);
    defer if (progress > 0 and s.workspace.owner == current.id) {
        // Slide the whole host so the tab strip and file editor keep their width.
        const slide = if (full)
            ui.div(c).fixed().layer(3).offset(@round(c.size.w - panel_target_width * progress), 0).w(panel_target_width).hFull().occlude()
        else
            ui.div(c).row().w(file_width).hFull().clip();
        defer slide.end();
        const inner = ui.div(c).row().w(if (full) panel_target_width else panel_target_width + 5).hFull();
        defer inner.end();
        if (!full) s.workspace.divider(c, p, available);
        s.workspaceView(c, current, panel_target_width, full);
    };
    ui.key(c, "stage");
    const bottom: f32 = if (current.chat.history.items.len == 0) 0 else if (c.size.h < 560) 10 else 14;
    const panel = ui.div(c).column().sizeFull().grow().bg(c.theme.surface).clip().itemsCenter().pb(bottom);
    defer panel.end();
    const pane_width = available - file_width;
    const target_pane_width = @max(260, c.size.w - target_rail - target_file_width);
    const left_toggle_clear: f32 = if (mac) 112 else 48;
    const left: f32 = @max(12, left_toggle_clear - rail);
    const right = @max(12, inset + 36 - file_width);
    const target_left: f32 = @max(12, left_toggle_clear - target_rail);
    const target_right: f32 = @max(12, inset + 36 - target_file_width);
    const room = target_pane_width - target_left - target_right;
    const inline_status = current.page_end == null and current.chat.job != null and !current.chat.stopping() and current.runtime.pendingApproval() == null;
    const header_status = !inline_status and room >= 510 and current.runtime.isRunning(&current.chat) and current.chat.failure == null and !current.chat.changedEndpoint();
    {
        const header = ui.div(c).row().wFull().h(c.title_bar_height).pl(left).pr(right).itemsCenter().gap(8).windowDrag();
        defer header.end();
        const selected = current;
        const show_title = room >= 230 and selected.chat.history.items.len != 0;
        const title_max: f32 = if (show_title) @min(300, room * 0.32) else 0;
        if (show_title) {
            const title_wrap = ui.div(c).row().maxW(title_max).h(27).itemsCenter().clip();
            ui.text(c, Thread.preview(c, selected.title()), .{ .size = 13, .weight = .semibold, .truncate = .middle });
            title_wrap.end();
        }
        const workspace_width = @max(42, @min(248, room - title_max - @as(f32, if (show_title) 10 else 0) - @as(f32, if (header_status) 180 else 0)));
        if (selected.chat.history.items.len != 0 or selected.chat.project.len != 0) {
            if (@import("project.zig").select(c, p, &selected.chat, s.threads.items, selected.id, workspace_width, &s.projects, &s.project_form)) |path| {
                defer s.allocator.free(path);
                c.changed = true;
                s.newInProject(path);
                return;
            }
        }
        ui.div(c).grow().end();
        if (header_status) {
            const pending = current.runtime.pendingApproval() != null;
            controls.badge(c, status(&current.chat, &current.runtime, c), if (pending) p.warning_bg else p.inset, c.theme.text, null);
        }
    }
    const t = current;
    const timeline_width = pane_width;
    const width = @round(@max(260, @min(740, target_pane_width - 44)));
    if (t.pending_provider != null or t.chat.changedEndpoint()) {
        if (t.transfer_target == null) controls.report(i18n.tr(if (t.pending_provider != null) .choose_again else .endpoint_changed), .{ .kind = .warning });
    } else if (!t.runtime.isRunning(&t.chat)) {
        const notice = status(&t.chat, &t.runtime, c);
        if (notice.len != 0) {
            const kind: @import("nanoui").kit.Status = if (t.chat.failure) |err| switch (err) {
                error.Canceled => .info,
                error.ToolDenied, error.ToolLimit, error.NoProgress, error.UnconfirmedOperation, error.TextToolCall, error.ModelIdleTimeout => .warning,
                else => .danger,
            } else .info;
            controls.report(notice, .{ .kind = kind });
        }
    } else if (!header_status and !inline_status) {
        const strip = ui.div(c).row().maxW(width).itemsCenter().gap(6).pt(8);
        defer strip.end();
        dot(c, if (t.runtime.pendingApproval() != null) p.warning else p.ring);
        ui.text(c, status(&t.chat, &t.runtime, c), .{ .size = 12, .color = c.theme.muted, .wrap = true });
    }
    if (t.chat.history.items.len == 0) return s.launch(c, t, width, false);
    if (!s.compact_menu and !s.composer.open and (c.shortcut(.{ .key = 'j', .cmd = true, .shift = true }) or c.shortcut(.{ .key = 'j', .ctrl = true, .shift = true }))) {
        t.page_end = null;
        t.jump_to_latest = true;
    }
    const history = t.chat.history.items;
    const end = t.page_end orelse history.len;
    const first_visible = pageStart(history, end);
    // Chat history is append-only. Keep message indices, never borrowed message pointers.
    while (t.indexed < history.len) : (t.indexed += 1) {
        if (history[t.indexed].role == .user) t.turns.append(s.allocator, t.indexed) catch {
            controls.report(i18n.tr(.resources), .{ .kind = .danger });
            return;
        };
    }
    const turns = t.turns.items;
    var reading = std.sort.lowerBound(usize, turns, first_visible, struct {
        fn compare(index: usize, turn: usize) std.math.Order {
            return std.math.order(index, turn);
        }
    }.compare);
    var ordinal = reading;
    if (first_visible > 0 or t.page_end != null) {
        const nav = ui.div(c).row().w(width).pt(10).pb(2).itemsCenter().justifyBetween().gap(8);
        defer nav.end();
        const btns = ui.div(c).row().itemsCenter().gap(6);
        if (ui.button(c, i18n.tr(.earlier), .{ .variant = .secondary, .size = 12, .disabled = first_visible == 0, .focusable = true }).clicked) t.page_end = first_visible;
        if (t.page_end != null) {
            if (ui.button(c, i18n.tr(.newer), .{ .variant = .secondary, .size = 12, .focusable = true }).clicked) t.page_end = nextPage(history, end);
            if (ui.button(c, i18n.tr(.latest), .{ .size = 12, .variant = .ghost, .focusable = true }).clicked) {
                t.page_end = null;
                t.jump_to_latest = true;
            }
        }
        btns.end();
        if (width > 460) ui.text(c, i18n.fmt(c, .page_range, .{ first_visible + 1, end, history.len }), .{ .size = 11.5, .color = p.hint });
    }
    const follow = s.settings.follow and end == history.len and t.locate == null;
    const gutter = @round(@max(0, (timeline_width - width) / 2));
    const pad_left: f32 = if (timeline_width >= width + 44) gutter else 22;
    const pad_right: f32 = if (timeline_width >= width + 44) gutter else 0;
    const fade_height: f32 = if (c.size.h < 560) 48 else 64;
    const overlap = 12;
    const conversation = ui.div(c).column().wFull().grow().itemsCenter().gap(-overlap);
    defer conversation.end();
    const scroll = ui.scrollBox(c, .{
        .width = .fill,
        .height = .fill,
        .grow = 1,
        .gap = 0,
        .follow_end = follow,
        .padding = .{ .left = pad_left, .right = pad_right, .top = 18, .bottom = fade_height + overlap },
    }, c.print("timeline-{d}-{d}", .{ t.id, if (end == history.len) 0 else end }));
    const content_col = ui.div(c).column().w(width).gap(if (c.size.h < 560) 9 else 14);
    if (c.input.scroll.y != 0 or c.scrollbar_drag != null or t.jump_to_latest or t.descent != null) t.picked_turn = null;
    const following = follow and (c.scroll_follow.get(scroll) orelse false);
    // Navigation changes the scroll box ID. Target the new page, not the one being left.
    if (t.jump_to_latest and end == history.len) {
        ui.scrollToEnd(c, scroll);
        t.jump_to_latest = false;
        t.descent = null;
    } else if (t.descent != null) {
        advanceDescent(c, t, scroll);
    } else if (following and !c.reduce_motion and !c.reduced_motion) {
        // Cap only automatic movement. NanoUI still owns wheel input and detaches on scroll-up.
        const offset = ui.scrollOffset(c, scroll, .y);
        const remaining = ui.scrollMax(c, scroll) - offset;
        if (t.chat.reply.items.len != 0 or remaining > 0) {
            // Layout discovers new lines after this frame's view. Allow a small first step
            // so the new offset schedules another frame, then ease toward the measured end.
            const scroll_step = @max(1, remaining * (1 - @exp(-22 * c.dt)));
            c.capScroll(scroll, offset + scroll_step);
        }
    }
    var request_index: usize = 0;
    while (request_index < t.chat.sent_requests.items.len and t.chat.sent_requests.items[request_index].end <= first_visible) request_index += 1;
    var outcome_index: usize = 0;
    while (outcome_index < t.chat.outcomes.items.len and t.chat.outcomes.items[outcome_index].end <= first_visible) outcome_index += 1;
    var turn_start = first_visible;
    const live = end == history.len and (t.chat.job != null or t.chat.reply.items.len != 0);
    const live_start = @max(if (turns.len > 0) turns[turns.len - 1] else first_visible, if (t.chat.outcomes.last()) |o| o.end else 0);
    var activity_start = first_visible;
    for (history[first_visible..end], first_visible..) |m, index| {
        if (m.role == .user and index > turn_start) {
            s.writtenFiles(c, t, turn_start, history[turn_start..index]);
            turn_start = index;
        }
        if (m.role == .user) activity_start = index;
        const next_outcome = if (outcome_index < t.chat.outcomes.items.len) t.chat.outcomes.items[outcome_index] else null;
        const grouped = if (next_outcome) |o| o.end <= end and o.task != null and o.task.?.elapsed_ms != null else live and index >= live_start;
        const finishes = next_outcome != null and next_outcome.?.end == index + 1;
        const final_reply = finishes and m.role == .assistant and m.tool_calls == null;
        if (final_reply) elapsedRow(c, p, next_outcome.?, history[activity_start .. index + 1]);
        if (m.role != .tool) {
            if (!grouped) {
                if (m.summary) |summary| summaryBlock(c, p, turn_start, summary);
            }
            if (m.content.len != 0 or m.role == .user) {
                ui.key(c, c.print("message-{d}", .{index}));
                // A sent request ends immediately before its assistant record.
                const request = if (request_index > 0) t.chat.sent_requests.items[request_index - 1] else null;
                const model = if (m.role == .assistant and request != null and request.?.end == index) request.?.model else null;
                const anchor = ui.div(c).column().wFull();
                s.message(c, t, index, width, model);
                if (m.role == .user) {
                    if (c.rects.get(anchor.id())) |bounds| {
                        if (c.rects.get(scroll)) |viewport| {
                            if (bounds.y <= viewport.y + 19) reading = ordinal;
                        }
                    }
                    ordinal += 1;
                }
                if (t.locate == index) {
                    if (c.rects.get(anchor.id())) |bounds| {
                        if (c.rects.get(scroll)) |viewport| {
                            ui.setScrollOffset(c, scroll, .y, @max(0, ui.scrollOffset(c, scroll, .y) + bounds.y - viewport.y - 18));
                            t.locate = null;
                        }
                    }
                    c.changed = true;
                }
                anchor.end();
            }
            if (m.role == .assistant and m.tool_calls == null and m.content.len != 0 and std.mem.find(u8, m.content, "https://") == null) {
                var links: usize = 0;
                for (history[turn_start..index]) |record| {
                    if (record.role != .tool or std.mem.find(u8, record.content, "Untrusted web data.") == null) continue;
                    const data = std.json.parseFromSliceLeaky(@import("../core/tools.zig").Result, c.alloc(), record.content, .{}) catch continue;
                    var lines = std.mem.splitScalar(u8, data.text, '\n');
                    while (lines.next()) |url| {
                        if (!std.mem.startsWith(u8, url, "https://")) continue;
                        @import("reply.zig").source(c, p, url);
                        links += 1;
                        if (links >= 5) break;
                    }
                    if (links >= 5) break;
                }
            }
        }
        if (!grouped) toolActivity(c, p, history[0..end], index);
        if (request_index < t.chat.sent_requests.items.len and t.chat.sent_requests.items[request_index].end == index + 1) {
            if (t.show_requests) sentDetails(c, p, &t.chat, request_index);
            request_index += 1;
        }
        if (finishes) {
            const outcome = t.chat.outcomes.items[outcome_index];
            outcome_index += 1;
            if (!final_reply) elapsedRow(c, p, outcome, history[activity_start..outcome.end]);
            activity_start = outcome.end;
            const reason = Board.turnReason(c, outcome) orelse continue;
            const row = ui.div(c).row().itemsCenter().gap(6);
            defer row.end();
            ui.icon(c, if (outcome.kind == .failed) "xmark.octagon" else "info.circle", .{
                .size = 12,
                .color = if (outcome.kind == .failed) c.theme.danger else p.hint,
            });
            ui.text(c, reason, .{ .size = 12, .color = if (outcome.kind == .failed) c.theme.danger else c.theme.muted, .wrap = true });
        }
    }
    if (live) activeBlock(c, p, t, live_start);
    if (end == history.len and t.chat.reply.items.len > 0) replyBody(c, p, t.chat.reply.items);
    if (end != history.len or !t.runtime.isRunning(&t.chat)) {
        s.writtenFiles(c, t, turn_start, history[turn_start..end]);
    }
    content_col.end();
    ui.end(c);
    if (ui.scrollAtEnd(c, scroll) and ordinal > 0) reading = ordinal - 1;
    if (t.picked_turn) |picked| {
        if (picked < turns.len and turns[picked] >= first_visible and turns[picked] < end) reading = picked else t.picked_turn = null;
    }
    timelineCursor(c, t, scroll, gutter, overlap, reading);
    ui.key(c, c.print("composer-{d}", .{t.id}));
    var dock_width = width;
    var lift: f32 = 0;
    if (t.launch_motion) |*motion| {
        if (motion.elapsed >= 0.32 or c.reduce_motion or c.reduced_motion or t.runtime.pendingApproval() != null) {
            t.launch_motion = null;
        } else {
            // Start at the last painted position, even after a slow send frame.
            const x = motion.elapsed / 0.32;
            const remaining = 1 - x * x * (3 - 2 * x);
            dock_width += (motion.origin.w - width) * remaining;
            lift = @max(0, c.size.h - bottom - motion.height - motion.origin.y) * remaining;
            motion.elapsed += @min(c.dt, 1.0 / 30.0);
            c.animating = true;
        }
    }
    const dock_x: f32 = if (timeline_width < dock_width + 44) @round(22 - (timeline_width - dock_width) / 2) else 0;
    const dock = ui.div(c).column().w(dock_width).gap(8).offset(dock_x, -lift);
    if (t.launch_motion) |*motion| {
        if (c.rects.get(dock.id())) |rect| motion.height = rect.h;
    }
    defer dock.end();
    const above_end = !ui.scrollAtEnd(c, scroll);
    if (above_end) timelineFade(c, width, fade_height, overlap);
    if (!following and above_end and t.descent == null) {
        const jump = ui.div(c).absolute().offset(0, -38).w(width).row().justifyCenter().layer(2);
        defer jump.end();
        const pill = ui.div(c).control().size(30, 30).center().roundedFull().bg(p.elevated).border(p.outline).shadowMd().tooltip(i18n.tr(.to_bottom), .{});
        defer pill.end();
        c.addA11y(pill.index, .button, i18n.tr(.to_bottom), "", false, true);
        const it = c.interact(pill.index, .{ .focusable = true });
        if (it.hovered or it.focus_visible) _ = pill.bg(p.inset);
        ui.icon(c, "chevron.down", .{ .size = 11, .weight = .semibold, .color = c.theme.text });
        if (it.clicked) {
            const offset = ui.scrollOffset(c, scroll, .y);
            const distance = ui.scrollMax(c, scroll) - offset;
            const duration = std.math.clamp(distance / 3200, 0.18, 0.55);
            t.descent = .{ .id = scroll, .offset = offset, .speed = distance / duration, .last_time = c.time };
            c.changed = true;
            c.animating = true;
        }
    }
    if (t.transfer_target) |target| {
        const cat = s.settings.catalog;
        const idx = cat.findByOrigin(target) orelse {
            t.transfer_target = null;
            c.changed = true;
            return;
        };
        const profile = cat.get(idx);
        const model = t.transfer_model.text();
        const card = ui.div(c).column().wFull().gap(10).p(14).rounded(16).bg(p.elevated).border(p.outline);
        defer card.end();
        ui.text(c, i18n.fmt(c, .share_history, .{ model, profile.endpoint }), .{ .size = 13, .wrap = true });
        const row = ui.div(c).row().wFull().justifyEnd().gap(8);
        defer row.end();
        const busy = t.runtime.isRunning(&t.chat) or t.runtime.mcpConnecting();
        if (ui.button(c, i18n.tr(.cancel), .{ .variant = .ghost }).clicked or controls.escape(c)) {
            t.transfer_target = null;
            c.changed = true;
        } else if (ui.button(c, i18n.tr(.switch_connection), .{ .variant = .primary, .disabled = busy or !profile.isReady() }).clicked) {
            s.selectModel(t, idx, model);
            t.transfer_target = null;
            c.changed = true;
        }
        return;
    }
    if (t.runtime.canResume(&t.chat)) {
        recoveryBar(s, c, p, t);
    }
    ui.key(c, "input");
    s.composer.draw(c, p, &t.chat, &t.runtime, &t.draft, dock_width);
    if (t.chat.history.items.len != history.len) {
        t.page_end = null;
        t.jump_to_latest = true;
    }
}

fn recoveryBar(s: *Workbench, c: *ui.Context, p: Palette, t: *Thread) void {
    const bar = ui.div(c).row().wFull().wrapRows(2).itemsCenter().justifyBetween().gap(8).px(11).py(8).rounded(10).bg(p.inset).border(p.divider);
    defer bar.end();
    const summary = runtime.Recovery.inspect(c.alloc(), &t.chat, null) catch runtime.Recovery.Summary{};
    const label = if (summary.writes.len > 0)
        i18n.fmt(c, .paused_writes, .{summary.writes.len})
    else if (summary.incomplete)
        i18n.tr(.paused_unknown)
    else
        i18n.tr(.paused);
    ui.text(c, label, .{ .size = 12, .color = c.theme.muted, .wrap = true });
    if (summary.incomplete and summary.writes.len > 0) controls.report(i18n.tr(.writes_unknown), .{ .kind = .warning });
    const actions = ui.div(c).row().wFull().wrapRows(4).itemsCenter().gap(6);
    defer actions.end();
    if (t.chat.project.len != 0 and ui.button(c, i18n.tr(.check_files), .{ .variant = .ghost, .size = 12 }).clicked) {
        s.files.owner = null;
        s.workspace.activate(t.id, .review);
        s.runtime_panel.requestRecoveryCheck(c, t.id, &t.chat, &t.runtime);
    }
    if (t.chat.outcomes.last().?.kind == .context_limit or (t.chat.failure != null and (t.chat.failure.? == error.ResumeContextMissing or t.chat.failure.? == error.ContextTooLarge))) {
        if (ui.button(c, i18n.tr(.resume_new), .{ .variant = .primary, .size = 12 }).clicked) {
            s.pending_thread_op = .{ .fork = .{ .id = t.id, .end = 0, .handoff = true } };
            c.changed = true;
        }
        return;
    }
    if (ui.button(c, i18n.tr(.resume_task), .{ .variant = .primary, .size = 12 }).clicked) {
        t.runtime.startTurn(&t.chat, s.composer.model.text(), i18n.tr(.handoff_continue), .continuation) catch |err| {
            t.chat.failure = err;
        };
        c.frameIn(0.033);
    }
}

fn sentDetails(c: *ui.Context, p: Palette, chat: *Chat, index: usize) void {
    const record = chat.sent_requests.items[index];
    ui.key(c, c.print("sent-{d}", .{index}));
    const box = ui.div(c).column().wFull().gap(6);
    defer box.end();
    const state = c.state(struct { open: bool = false }, "sent");
    const label = if (record.first == 0) i18n.fmt(c, .request_details, .{ record.model, record.end }) else i18n.fmt(c, .request_omitted, .{record.first});
    {
        const trigger = ui.div(c).row().control().itemsCenter().gap(5).h(24).px(7).rounded(6);
        defer trigger.end();
        c.addA11y(trigger.index, .button, label, "", state.open, true);
        const it = c.interact(trigger.index, .{ .focusable = true });
        if (it.hovered or it.focus_visible) _ = trigger.bg(p.hover);
        const fg = if (state.open or it.hovered) c.theme.text else p.hint;
        ui.icon(c, if (state.open) "chevron.down" else "chevron.right", .{ .size = 9, .color = fg });
        ui.text(c, label, .{ .size = 11.5, .color = fg });
        if (it.clicked) {
            state.open = !state.open;
            c.changed = true;
        }
    }
    if (!state.open) return;
    const card = ui.div(c).column().wFull().p(11).gap(7).rounded(9).bg(p.inset).border(c.theme.border);
    defer card.end();
    const usage = if (record.usage) |u| i18n.fmt(c, .usage, .{
        if (u.prompt_tokens) |n| c.print("{d}", .{n}) else "—",
        if (u.completion_tokens) |n| c.print("{d}", .{n}) else "—",
        if (u.total_tokens) |n| c.print("{d}", .{n}) else "—",
    }) else i18n.tr(.no_usage);
    ui.text(c, usage, .{ .size = 12, .weight = .medium, .wrap = true, .color = c.theme.muted });
    ui.text(c, if (record.estimatedCost()) |cost| i18n.fmt(c, .price_estimate, .{cost}) else i18n.tr(.price_missing), .{ .size = 11.5, .color = c.theme.muted });
    if (record.native_search orelse false) ui.text(c, i18n.tr(.native_search), .{ .size = 11.5, .color = p.ring });
    if (record.history_excerpts orelse false) ui.text(c, i18n.tr(.compact_enabled), .{ .size = 11.5, .color = p.ring });
    const target = record.destination;
    ui.text(c, i18n.fmt(c, .request_metadata, .{ record.model, target, record.body_bytes, if (record.tools) i18n.tr(.tools_enabled) else i18n.tr(.tools_disabled), record.first + 1, record.end }), .{ .size = 12, .wrap = true, .leading = 1.4, .color = c.theme.muted });
    controls.divider(c, p);
    _ = ui.scrollBox(c, .{ .width = .fill, .height = .{ .px = 155 }, .gap = 6 }, c.print("sent-body-{d}", .{index}));
    defer ui.end(c);
    for (chat.history.items[record.first..record.end], record.first + 1..) |message_item, n| {
        const role: []const u8 = switch (message_item.role) {
            .user => i18n.tr(.user),
            .assistant => i18n.tr(.assistant),
            .tool => i18n.tr(.tool),
        };
        ui.text(c, c.print("{d} · {s}", .{ n, role }), .{ .size = 11.5, .weight = .semibold, .color = c.theme.muted });
        if (message_item.tool_calls) |calls| ui.text(c, c.print("{s} · {s}\n{s}", .{ calls[0].id, calls[0].function.name, calls[0].function.arguments }), .{ .size = 12, .wrap = true, .mono = true });
        if (message_item.tool_call_id) |id| ui.text(c, id, .{ .size = 11.5, .color = p.hint });
        if (message_item.content.len != 0) ui.text(c, message_item.content, .{ .size = 12, .wrap = true, .mono = true });
    }
}

const turns_per_page = 24;
const Message = @import("../core/provider.zig").Message;

fn pageStart(history: []const Message, end: usize) usize {
    var remaining: usize = turns_per_page;
    var i = end;
    while (i > 0) {
        i -= 1;
        if (history[i].role != .user) continue;
        remaining -= 1;
        if (remaining == 0) return i;
    }
    return 0;
}

fn nextPage(history: []const Message, end: usize) ?usize {
    var count: usize = 0;
    for (history[end..], end..) |m, i| {
        if (m.role != .user) continue;
        if (count == turns_per_page) return i;
        count += 1;
    }
    return null;
}

test "sidebar slide spring avoids idle-dt jump, settles without overshoot and reverses smoothly" {
    var c: ui.Context = undefined;
    c.time = 10.0;
    c.dt = 0.5;
    c.reduce_motion = false;
    c.reduced_motion = false;
    c.animating = false;

    var slide: Slide = .{};
    try std.testing.expectEqual(@as(f32, 0), slide.step(&c, false));
    try std.testing.expect(!c.animating);

    // Idle frame with huge dt must not jump on the opening frame.
    c.time += 0.5;
    c.dt = 0.5;
    const open_start = slide.step(&c, true);
    try std.testing.expectEqual(@as(f32, 0), open_start);
    try std.testing.expect(c.animating);

    var prev = open_start;
    var mid: f32 = 0;
    for (0..6) |i| {
        c.time += 1.0 / 60.0;
        c.dt = 1.0 / 60.0;
        c.animating = false;
        const v = slide.step(&c, true);
        try std.testing.expect(v > prev and v <= 1.0);
        prev = v;
        if (i == 5) mid = v;
    }
    try std.testing.expect(mid > 0.2 and mid < 0.99);

    // Reverse mid-flight without snapping back to 0 or 1.
    c.time += 1.0 / 60.0;
    c.animating = false;
    const rev_start = slide.step(&c, false);
    try std.testing.expectEqual(mid, rev_start);
    try std.testing.expect(c.animating);

    var frames: usize = 0;
    var cur = rev_start;
    while (c.animating and frames < 24) : (frames += 1) {
        c.time += 1.0 / 60.0;
        c.dt = 1.0 / 60.0;
        c.animating = false;
        cur = slide.step(&c, false);
        try std.testing.expect(cur >= 0 and cur <= 1.0);
    }
    try std.testing.expectEqual(@as(f32, 0), cur);
    try std.testing.expect(!c.animating);
    try std.testing.expect(frames <= 20);

    // Reduced motion jumps straight to target.
    c.reduced_motion = true;
    try std.testing.expectEqual(@as(f32, 1), slide.step(&c, true));
    try std.testing.expect(!c.animating);
}
