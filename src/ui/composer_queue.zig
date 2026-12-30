const std = @import("std");
const runtime = @import("../runtime.zig");
const skills = @import("../core/skills.zig");
const search = @import("../core/search.zig");
const workspace = @import("../core/workspace.zig");
const ui = @import("nanoui").ui;
const i18n = @import("../i18n.zig");
const Palette = @import("theme.zig").Palette;
const Allocator = std.mem.Allocator;

// The worker owns copies of its inputs; changing threads never rebinds a read.
pub const Load = struct {
    arena: std.heap.ArenaAllocator,
    io: std.Io,
    roots: skills.Roots,
    path: []const u8,
    done: std.Io.Event = .unset,
    task: std.Io.Future(void) = undefined,
    files: []const []const u8 = &.{},
    sources: []const skills.Source = &.{},
    partial: bool = false,
    content: ?[]const u8 = null,

    pub fn start(chat: *runtime.Chat, ctrl: *runtime.Controller, path: []const u8) !*Load {
        const l = try chat.allocator.create(Load);
        errdefer chat.allocator.destroy(l);
        l.* = .{ .arena = .init(chat.allocator), .io = chat.io, .path = undefined, .roots = undefined };
        errdefer l.arena.deinit();
        const a = l.arena.allocator();
        l.roots = .{ .project = try a.dupe(u8, chat.project), .home = if (ctrl.skills.roots.home) |h| try a.dupe(u8, h) else null };
        l.path = try a.dupe(u8, path);
        l.task = try l.io.concurrent(run, .{l});
        return l;
    }

    fn run(l: *Load) void {
        defer l.done.set(l.io);
        const a = l.arena.allocator();
        if (l.path.len != 0) {
            l.content = workspace.read(l.io, a, l.roots.project, l.path) catch null;
            return;
        }
        if (l.roots.project.len != 0) {
            l.discoverFiles(a) catch {
                l.partial = true;
            };
        }
        if (l.roots.discover(l.io, a)) |catalog| {
            l.sources = catalog.sources;
            l.partial = l.partial or catalog.partial;
        } else |_| l.partial = true;
    }

    // Reuse the bounded filename traversal for visible subtrees. Never load
    // file contents merely because the menu opened.
    fn discoverFiles(l: *Load, a: Allocator) !void {
        const listing = try workspace.list(l.io, a, l.roots.project, "");
        l.partial = listing.limited;
        var paths: std.ArrayList([]const u8) = .empty;
        for (listing.items) |entry| {
            if (!entry.directory and entry.name[0] != '.') try paths.append(a, entry.name);
        }
        var remaining: usize = 100;
        for (listing.items) |entry| {
            if (!entry.directory) continue;
            if (remaining == 0 or paths.items.len >= 256) {
                l.partial = true;
                break;
            }
            const results = search.run(l.io, a, l.roots.project, .{ .mode = .filename, .query = "", .directory = entry.name }, null) catch |err| switch (err) {
                error.InvalidQuery => continue,
                error.Canceled => return err,
                else => {
                    l.partial = true;
                    continue;
                },
            };
            remaining -|= @max(1, results.scanned);
            l.partial = l.partial or results.limited;
            for (results.matches) |hit| try paths.append(a, hit.path);
        }
        l.files = paths.items;
    }

    pub fn destroy(l: *Load) void {
        l.task.cancel(l.io);
        const a = l.arena.child_allocator;
        l.arena.deinit();
        a.destroy(l);
    }
};

pub const Extras = struct {
    attachments: std.ArrayList(*Load) = .empty,
    notice: ?i18n.Key = null,
    expanded: bool = false,
    preview: ?usize = null,

    pub fn deinit(e: *Extras, a: Allocator) void {
        for (e.attachments.items) |l| l.destroy();
        e.attachments.deinit(a);
        e.* = .{};
    }

    pub fn attach(e: *Extras, chat: *runtime.Chat, ctrl: *runtime.Controller, path: []const u8) !void {
        for (e.attachments.items) |l| if (std.mem.eql(u8, l.path, path)) return;
        try e.attachments.ensureUnusedCapacity(chat.allocator, 1);
        e.preview = null;
        e.attachments.appendAssumeCapacity(try Load.start(chat, ctrl, path));
        e.notice = null;
    }

    pub fn message(e: *Extras, a: Allocator, draft: []const u8, chat: *runtime.Chat) ![]const u8 {
        if (e.attachments.items.len == 0) return draft;
        var out: std.ArrayList(u8) = .empty;
        try out.appendSlice(a, draft);
        for (e.attachments.items) |l| {
            if (!l.done.isSet() or !std.mem.eql(u8, l.roots.project, chat.project)) return error.NotReady;
            const text = l.content orelse return error.NotReady;
            if (out.items.len + text.len > chat.config.budget()) return error.ContextTooLarge;
            try out.print(a, "\n\n@{s}\n{s}", .{ l.path, text });
        }
        return out.items;
    }

    pub fn chips(e: *Extras, c: *ui.Context, p: Palette, chat: *runtime.Chat, ctrl: *runtime.Controller, width: f32) void {
        const queue = &ctrl.skills.queue;
        if (e.notice) |key| @import("controls.zig").banner(c, p, i18n.tr(key), .danger);
        const running = ctrl.isRunning(chat);
        if (e.attachments.items.len == 0 and (queue.items.len == 0 or running)) return;
        const preview = e.preview;
        if (preview) |index| {
            const file = index < e.attachments.items.len;
            const skill = index -| e.attachments.items.len;
            if (!file and (running or skill >= queue.items.len)) {
                e.preview = null;
            } else {
                const path = if (file) e.attachments.items[index].path else queue.items[skill].path;
                const data = if (file) blk: {
                    const l = e.attachments.items[index];
                    break :blk if (l.done.isSet()) l.content orelse i18n.tr(.draft_failed) else i18n.tr(.loading);
                } else queue.items[skill].text;
                const box = ui.div(c).column().wFull().maxH(@min(160, c.size.h * 0.23)).gap(5).p(8).rounded(7).bg(p.inset).scrollY();
                defer box.end();
                c.node(box.index).style.selectable = true;
                ui.text(c, c.print("{s}", .{path}), .{ .size = 11, .mono = true, .wrap = true, .color = p.hint });
                ui.text(c, c.print("{s}", .{data}), .{ .size = 12, .wrap = true });
                if (@import("controls.zig").escape(c)) e.preview = null;
            }
        }
        const row = ui.div(c).row().wFull().gap(5).wrapRows(5).maxH(73).scrollY();
        defer row.end();
        for (e.attachments.items, 0..) |l, i| {
            const ready = l.done.isSet();
            if (!ready) c.frameIn(0.033);
            const suffix = if (!ready) i18n.tr(.loading) else if (l.content == null or !std.mem.eql(u8, l.roots.project, chat.project)) i18n.tr(.draft_failed) else "";
            if (chip(c, p, c.print("@{s} {s}", .{ l.path, suffix }), false, width, &e.preview, i)) {
                e.preview = null;
                e.attachments.orderedRemove(i).destroy();
                return;
            }
        }
        if (running) return;
        for (queue.items, 0..) |entry, i| {
            const dir = workspace.parent(entry.path);
            if (chip(c, p, c.print("/{s}", .{std.fs.path.basename(dir)}), true, width, &e.preview, e.attachments.items.len + i)) {
                e.preview = null;
                const removed = queue.orderedRemove(i);
                ctrl.skills.a.free(removed.path);
                ctrl.skills.a.free(removed.text);
                return;
            }
        }
    }
};

fn chip(c: *ui.Context, p: Palette, label: []const u8, skill: bool, width: f32, active: *?usize, index: usize) bool {
    ui.keyInt(c, index);
    const box = ui.div(c).row().itemsCenter().gap(4).h(21).maxW(width - 24).pl(7).pr(6).rounded(6).bg(if (skill) p.ring.alpha(0.1) else p.inset).tooltip(label, .{});
    defer box.end();
    if (!skill) _ = box.border(p.divider);
    const color = if (skill) p.ring else c.theme.muted;
    const trigger = ui.div(c).row().control().itemsCenter().h(20).maxW(width - 65).rounded(4);
    const hit = c.interact(trigger.index, .{ .focusable = true });
    c.addA11y(trigger.index, .button, label, i18n.tr(.preview), active.* == index, true);
    if (hit.focus_visible) _ = trigger.border(p.ring);
    if (hit.clicked) {
        active.* = if (active.* == index) null else index;
        c.changed = true;
    }
    ui.text(c, label, .{ .mono = true, .size = 11, .color = color, .truncate = .middle });
    trigger.end();
    return remove(c, p, label, color);
}

pub fn remove(c: *ui.Context, p: Palette, label: []const u8, color: ui.Color) bool {
    const x = ui.div(c).control().size(15, 15).center().rounded(4);
    defer x.end();
    const it = c.interact(x.index, .{ .focusable = true });
    c.addA11y(x.index, .button, i18n.fmt(c, .composer_remove, .{label}), "", false, true);
    if (it.hovered or it.focus_visible) _ = x.bg(p.hover);
    @import("composer_icons.zig").Icon.x.draw(c, 11, color);
    if (it.clicked) c.changed = true;
    return it.clicked;
}
