//! Local workbench search. File queries share the file browser's bounded worker.
const std = @import("std");
const ui = @import("nanoui").ui;
const i18n = @import("../i18n.zig");
const tr = i18n.tr;
const controls = @import("controls.zig");
const Palette = @import("theme.zig").Palette;
const Icon = @import("composer_icons.zig").Icon;
const Files = @import("files.zig");
const Panel = @This();
const Text = []const u8;
const Tab = enum { all, chats, actions, files, text };
const tabs = [_]i18n.Key{ .search_all, .chats, .search_actions, .files, .search_text };
const Action = union(enum) {
    cancel,
    new,
    folder,
    chat: struct { index: usize, message: ?usize },
    file: struct { path: Text, filter: Text = "" },
};
const Row = struct {
    section: i18n.Key,
    title: Text,
    detail: Text = "",
    action: Action,
};
tab: Tab = .all,
cursor: usize = 0,
query_hash: ?u64 = null,
due: f64 = 0,
worker: ?*Files.Load = null,

pub fn stop(self: *Panel) void {
    if (self.worker) |job| job.stop.set(job.io);
}

pub fn reap(self: *Panel, c: *ui.Context) void {
    const job = self.worker orelse return;
    if (!job.stop.isSet()) return;
    if (!job.done.isSet()) return c.frameIn(0.05);
    job.destroy();
    self.worker = null;
}

pub fn deinit(self: *Panel) void {
    if (self.worker) |job| job.destroy();
}

pub fn reset(self: *Panel) void {
    self.tab = .all;
    self.cursor = 0;
    self.query_hash = null;
}

fn matches(value: Text, q: Text) bool {
    return q.len == 0 or std.ascii.findIgnoreCase(value, q) != null;
}

fn collect(self: *Panel, c: *ui.Context, q: Text, threads: anytype, active: usize, projects: anytype, files: *Files, rows: *std.ArrayList(Row)) !?i18n.Key {
    const alloc = c.alloc();
    const mac = @import("builtin").os.tag == .macos;
    const chat = &threads[active].chat;
    if (self.tab == .all or self.tab == .actions) {
        if (matches(tr(.new_chat), q)) try rows.append(alloc, .{ .section = .search_quick, .title = tr(.new_chat), .detail = if (mac) "⌘N" else "Ctrl+N", .action = .new });
        if (matches(tr(.search_folder), q)) try rows.append(alloc, .{ .section = .search_quick, .title = tr(.search_folder), .detail = if (mac) "⌘O" else "Ctrl+O", .action = .folder });
    }
    if (self.tab == .all or self.tab == .chats) {
        const order = try alloc.alloc(usize, threads.len);
        for (order, 0..) |*index, i| index.* = i;
        std.mem.sort(usize, order, threads, struct {
            fn recentFirst(items: @TypeOf(threads), a: usize, b: usize) bool {
                const left = items[a].visited;
                const right = items[b].visited;
                return if (left == right) a > b else left > right;
            }
        }.recentFirst);
        var count: usize = 0;
        for (order) |index| {
            const t = threads[index];
            const history = t.chat.history.items;
            if (history.len == 0 or (t.archived and q.len == 0 and self.tab == .all)) continue;
            const project = if (projects.findLocal(t.chat.project)) |entry| entry.name else std.fs.path.basename(t.chat.project);
            var found: ?usize = null;
            if (q.len != 0) {
                var pos = history.len;
                while (pos > 0) {
                    pos -= 1;
                    const msg = history[pos];
                    if (msg.role != .tool and matches(msg.content, q)) {
                        found = pos;
                        break;
                    }
                }
                if (found == null and !matches(project, q)) continue;
            }
            try rows.append(alloc, .{ .section = .chats, .title = @TypeOf(t.*).preview(c, t.title()), .detail = if (t.archived) tr(.archived_chats) else project, .action = .{ .chat = .{ .index = index, .message = found } } });
            count += 1;
            if (self.tab == .all and q.len == 0 and count == 5) break;
        }
    }
    if (self.tab == .actions or self.tab == .chats) return null;
    if (chat.project.len == 0) return if (self.tab == .all) null else .search_project_needed;
    if (q.len == 0) {
        if (self.tab == .text) return .search_in_file;
        for (&files.recent) |*path| {
            if (path.text().len == 0) break;
            try rows.append(alloc, .{ .section = .search_recent, .title = c.print("{s}/{s}", .{ std.fs.path.basename(chat.project), path.text() }), .action = .{ .file = .{ .path = path.text() } } });
        }
        return null;
    }
    if (q.len > 256) return .search_query;
    if (c.time < self.due) {
        c.frameIn(0.04);
        return .loading;
    }
    if (self.worker) |job| {
        if (!job.done.isSet()) {
            c.frameIn(0.035);
            return .loading;
        }
        self.reap(c);
    }
    if (self.worker == null) {
        self.worker = Files.load(chat, q, if (self.tab == .text) .content else .filename) catch return .read_start;
        c.frameIn(0.035);
        return .loading;
    }
    const job = self.worker.?;
    if (job.failure != null) return .read_start;
    for (job.results.matches) |hit| {
        try rows.append(alloc, .{
            .section = if (hit.line == 0) .files else .search_text,
            .title = if (hit.line == 0) hit.path else hit.excerpt,
            .detail = if (hit.line == 0) "" else c.print("{s}:{d}", .{ hit.path, hit.line }),
            .action = .{ .file = .{ .path = hit.path, .filter = if (hit.line == 0) "" else q } },
        });
    }
    return null;
}

pub fn draw(self: *Panel, c: *ui.Context, p: Palette, input: *ui.TextBuffer, threads: anytype, active: usize, projects: anytype, files: *Files) !?Action {
    const shade = ui.div(c).fixed().sizeFull().layer(20).bg(ui.Color.black.alpha(if (c.theme.dark) 0.35 else 0.16)).occlude();
    const dismiss = shade.clicked() or controls.escape(c);
    shade.end();
    if (dismiss) return .cancel;
    if (c.shortcut((ui.Shortcut{ .cmd = true, .key = 'n' }).native())) return .new;
    if (c.shortcut((ui.Shortcut{ .cmd = true, .key = 'o' }).native())) return .folder;
    const width = @min(768, c.size.w - 32);
    const height = @min(504, c.size.h - 96);
    const card = ui.div(c).fixed().layer(21).offset(@round((c.size.w - width) / 2), @round((c.size.h - height) / 2)).size(width, height).column().rounded(16).glass(.{ .style = .frost, .blur = 12, .tint = p.elevated.alpha(0.86) }).border(p.outline).occlude().clip();
    defer card.end();
    const id = input.last_id;
    var marked = if (c.edits.getPtr(id)) |edit| edit.marked != null else false;
    var down = c.input.key == .down;
    var up = c.input.key == .up;
    for (c.input.opsFor(id)) |op| switch (op) {
        .set_marked, .unmark => marked = true,
        .command => |cmd| switch (cmd) {
            .move_up => up = true,
            .move_down => down = true,
            else => {},
        },
        else => {},
    };
    const header = ui.div(c).row().wFull().h(50).px(15).itemsCenter().gap(6);
    const enter = !marked and c.focus == id and id != 0 and c.shortcut(.{ .key = ui.Shortcut.enter });
    const field = ui.textField(c, input, .{ .bare = true, .width = .fill, .size = 16, .placeholder = tr(.search_tanit), .placeholder_color = p.hint });
    if (input.text().len > 0 and controls.iconButton(c, p, "xmark", tr(.clear_search), false)) {
        input.clear();
        input.focus();
        c.changed = true;
    }
    header.end();
    controls.divider(c, p);
    const q = std.mem.trim(u8, input.text(), " \t");
    const hash = std.hash.Wyhash.hash(@backingInt(self.tab), q);
    const changed = self.query_hash != hash;
    if (changed) {
        self.stop();
        self.query_hash = hash;
        self.due = c.time + 0.18;
        self.cursor = 0;
    }
    var rows: std.ArrayList(Row) = .empty;
    const hint = try self.collect(c, q, threads, active, projects, files, &rows);
    const count = rows.items.len;
    const move = !marked and field.focused and (up or down) and count > 0;
    if (move) {
        self.cursor = (self.cursor + if (down) @as(usize, 1) else count - 1) % count;
        c.changed = true;
    }
    if (self.cursor >= count) self.cursor = 0;
    if (!marked and (field.submitted or enter) and count > 0) return rows.items[self.cursor].action;
    const scroll = ui.scrollBox(c, .{ .width = .fill, .height = .fill, .grow = 1, .padding = .{ .left = 5, .right = 5 } }, "search-results");
    if (changed) ui.setScrollOffset(c, scroll, .y, 0);
    var section: ?i18n.Key = null;
    var y: f32 = 0;
    for (rows.items, 0..) |item, i| {
        if (item.section != section) {
            section = item.section;
            const caption = ui.div(c).row().wFull().h(31).px(10).itemsCenter();
            ui.text(c, tr(item.section), .{ .size = 12, .color = p.hint, .weight = .medium });
            caption.end();
            y += 31;
        }
        if (move and i == self.cursor) {
            const offset = ui.scrollOffset(c, scroll, .y);
            if (y < offset or y + 35 > offset + height - 94) ui.setScrollOffset(c, scroll, .y, @max(0, y - (height - 94) / 2));
        }
        y += 35;
        ui.keyInt(c, i);
        if (row(c, p, item, i == self.cursor, width)) {
            ui.end(c);
            return item.action;
        }
    }
    if (hint != null or count == 0) {
        const empty = ui.div(c).row().wFull().h(44).center();
        ui.text(c, tr(hint orelse if (self.tab == .chats or (self.tab == .all and threads[active].chat.project.len == 0)) .no_chats else .no_matches), .{ .size = 13, .color = p.hint });
        empty.end();
    }
    ui.end(c);
    controls.divider(c, p);
    const footer = ui.div(c).row().h(42).wFull().px(5).gap(2).itemsCenter();
    defer footer.end();
    for (tabs, std.meta.tags(Tab)) |key, tab| {
        const btn = ui.div(c).row().control().h(32).px(if (width < 430) 7 else 12).center().rounded(9);
        defer btn.end();
        const hit = c.interact(btn.index, .{ .focusable = true });
        c.addA11y(btn.index, .button, tr(key), "", tab == self.tab, true);
        if (tab == self.tab) _ = btn.bg(p.selection) else if (hit.hovered) _ = btn.bg(p.hover);
        if (hit.focus_visible) _ = btn.border(p.ring);
        ui.text(c, tr(key), .{ .size = 13, .weight = .medium, .color = if (tab == self.tab) c.theme.text else c.theme.muted });
        if (hit.clicked) {
            self.tab = tab;
            input.focus();
            c.changed = true;
        }
    }
    return null;
}

fn row(c: *ui.Context, p: Palette, item: Row, selected: bool, width: f32) bool {
    const line = ui.div(c).row().control().wFull().h(35).px(10).gap(9).itemsCenter().rounded(9);
    defer line.end();
    const hit = c.interact(line.index, .{ .focusable = true });
    c.addA11y(line.index, .button, item.title, item.detail, selected, true);
    if (hit.hovered or hit.focus_visible) _ = line.bg(p.hover) else if (selected) _ = line.bg(p.selection);
    if (hit.focus_visible) _ = line.border(p.ring);
    switch (item.action) {
        .chat => ui.icon(c, "bubble.left", .{ .size = 14, .color = c.theme.muted }),
        .new => Icon.newChat.draw(c, 15, c.theme.muted),
        .folder => Icon.folder.draw(c, 15, c.theme.muted),
        .file => Icon.file.draw(c, 15, c.theme.muted),
        .cancel => unreachable,
    }
    const name = ui.div(c).row().grow().w(0).clip();
    ui.text(c, item.title, .{ .size = 13.5, .color = c.theme.text, .truncate = .middle });
    name.end();
    if (item.detail.len != 0) {
        const tag = ui.div(c).row().maxW(width * 0.34).px(5).h(18).itemsCenter().roundedFull().clip();
        defer tag.end();
        if (item.section == .search_quick) _ = tag.bg(p.subtle);
        ui.text(c, item.detail, .{ .size = 12, .color = p.hint, .truncate = .middle });
    }
    return hit.clicked;
}
