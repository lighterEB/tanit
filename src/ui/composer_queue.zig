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
    picked: bool = false,
    image: bool = false,

    pub fn start(chat: *runtime.Chat, ctrl: *runtime.Controller, path: []const u8) !*Load {
        return load(chat, ctrl, path, false);
    }
    fn load(chat: *runtime.Chat, ctrl: *runtime.Controller, path: []const u8, picked: bool) !*Load {
        const l = try chat.allocator.create(Load);
        errdefer chat.allocator.destroy(l);
        l.* = .{ .arena = .init(chat.allocator), .io = chat.io, .path = undefined, .roots = undefined };
        errdefer l.arena.deinit();
        const a = l.arena.allocator();
        l.roots = .{ .project = try a.dupe(u8, chat.project), .home = if (ctrl.skills.roots.home) |h| try a.dupe(u8, h) else null };
        l.picked = picked;
        l.path = try a.dupe(u8, path);
        l.task = try l.io.concurrent(run, .{l});
        return l;
    }

    fn run(l: *Load) void {
        defer l.done.set(l.io);
        const a = l.arena.allocator();
        if (l.picked) {
            const file = std.Io.Dir.openFileAbsolute(l.io, l.path, .{ .follow_symlinks = false, .allow_directory = false }) catch return;
            defer file.close(l.io);
            const stat = file.stat(l.io) catch return;
            if (stat.kind != .file or stat.size > max_image_bytes) return;
            var reader = file.reader(l.io, &.{});
            const bytes = reader.interface.allocRemaining(a, .limited(max_image_bytes)) catch return;
            l.image = imagePrefix(bytes) != null;
            if (l.image or (bytes.len <= 65536 and std.unicode.utf8ValidateSlice(bytes) and std.mem.findScalar(u8, bytes, 0) == null)) l.content = bytes;
            return;
        }
        if (l.path.len != 0) {
            if (l.path[l.path.len - 1] == '/') {
                const listing = workspace.list(l.io, a, l.roots.project, l.path[0 .. l.path.len - 1]) catch return;
                var names: std.ArrayList(u8) = .empty;
                for (listing.items) |entry| {
                    if (names.items.len > 64000) break;
                    tryName(&names, a, entry.name, entry.directory) catch return;
                }
                l.content = names.items;
                return;
            }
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
            if (entry.name[0] != '.') try paths.append(a, if (entry.directory) try a.print("{s}/", .{entry.name}) else entry.name);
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

fn tryName(names: *std.ArrayList(u8), a: Allocator, name: []const u8, directory: bool) !void {
    try names.print(a, "{s}{s}\n", .{ name, if (directory) "/" else "" });
}

const max_image_bytes = 4 * 1024 * 1024;
fn imagePrefix(bytes: []const u8) ?[]const u8 {
    if (std.mem.startsWith(u8, bytes, "\x89PNG\r\n\x1a\n")) return "data:image/png;base64,";
    if (std.mem.startsWith(u8, bytes, "\xff\xd8\xff")) return "data:image/jpeg;base64,";
    return null;
}
pub fn previewImage(c: *ui.Context, url: []const u8, width: f32) void {
    const data = url[(std.mem.findScalar(u8, url, ',') orelse return) + 1 ..];
    const decoder = std.base64.standard.Decoder;
    const n = decoder.calcSizeForSlice(data) catch return;
    if (n > max_image_bytes) return;
    const bytes = c.alloc().alloc(u8, n) catch return;
    decoder.decode(bytes, data) catch return;
    _ = ui.image(c, .{ .key = c.print("image-{x}", .{std.hash.Wyhash.hash(0, bytes)}), .bytes = bytes, .max_width = width, .max_height = 160 });
}
pub const Extras = struct {
    pending: std.ArrayList([]const u8) = .empty,
    paused: bool = false,
    expanded: bool = false,
    queue_settings: u64 = 0,

    history_cursor: ?usize = null,

    attachments: std.ArrayList(*Load) = .empty,
    notice: ?i18n.Key = null,
    preview: ?usize = null,

    image_url: ?[]const u8 = null,
    fn settings(chat: *runtime.Chat, ctrl: *runtime.Controller, model: []const u8) u64 {
        const hash = std.hash.Wyhash.hash(@backingInt(ctrl.permissions.mode), &chat.destination());
        return std.hash.Wyhash.hash(hash, model);
    }

    pub fn enqueue(e: *Extras, chat: *runtime.Chat, ctrl: *runtime.Controller, model: []const u8, text: []const u8) !void {
        const a = chat.allocator;
        if (e.pending.items.len == 0) {
            e.expanded = false;
            e.queue_settings = settings(chat, ctrl, model);
            e.paused = false;
        } else if (e.queue_settings != settings(chat, ctrl, model)) e.paused = true;
        try e.pending.ensureUnusedCapacity(a, 1);
        e.pending.appendAssumeCapacity(try a.dupe(u8, text));
    }
    pub fn sendNext(e: *Extras, chat: *runtime.Chat, ctrl: *runtime.Controller, model: []const u8) void {
        if (e.pending.items.len == 0 or e.paused or ctrl.isRunning(chat)) return;
        if (e.queue_settings != settings(chat, ctrl, model)) {
            e.paused = true;
            return;
        }
        ctrl.startTurn(chat, model, e.pending.items[0], .normal) catch |err| {
            chat.failure = err;
            e.paused = true;
            return;
        };
        chat.allocator.free(e.pending.orderedRemove(0));
    }
    pub fn resetDraft(e: *Extras, a: Allocator) void {
        const pending = e.pending;
        const paused = e.paused;
        const binding = e.queue_settings;
        e.pending = .empty;
        e.deinit(a);
        e.pending = pending;
        e.paused = paused;
        e.queue_settings = binding;
    }
    pub fn history(e: *Extras, c: *ui.Context, chat: *runtime.Chat, draft: *ui.TextBuffer) void {
        const up = c.shortcut(.{ .key = ui.Shortcut.up, .alt = true });
        const down = c.shortcut(.{ .key = ui.Shortcut.down, .alt = true });
        if (!up and !down) return;
        if (e.history_cursor == null and draft.text().len != 0) return;
        const messages = chat.history.items;
        var i = e.history_cursor orelse messages.len;
        while (true) {
            if (up) {
                if (i == 0) return;
                i -= 1;
            } else {
                if (i + 1 >= messages.len) {
                    e.history_cursor = null;
                    draft.clear();
                    c.changed = true;
                    return;
                }
                i += 1;
            }
            if (messages[i].role == .user) break;
        }
        e.history_cursor = i;
        draft.set(messages[i].content);
        draft.want_caret = draft.text().len;
        c.changed = true;
    }
    pub fn restoreImage(e: *Extras, a: Allocator, url: []const u8) !void {
        const copy = try a.dupe(u8, url);
        if (e.image_url) |old| a.free(old);
        e.image_url = copy;
    }
    fn setImage(e: *Extras, a: Allocator, bytes: []const u8) !void {
        if (e.image_url != null) return error.ImageAlreadyAttached;
        const prefix = imagePrefix(bytes) orelse return error.InvalidImage;
        if (bytes.len > max_image_bytes) return error.FileTooBig;
        const encoder = std.base64.standard.Encoder;
        const next = try a.alloc(u8, prefix.len + encoder.calcSize(bytes.len));
        @memcpy(next[0..prefix.len], prefix);
        _ = encoder.encode(next[prefix.len..], bytes);
        e.image_url = next;
        e.notice = null;
    }
    fn pick(e: *Extras, chat: *runtime.Chat, ctrl: *runtime.Controller, path: []const u8) !void {
        if (!std.fs.path.isAbsolute(path) or e.attachments.items.len >= 12 or std.mem.startsWith(u8, path, "\\\\")) return error.InvalidPath;
        try e.attachments.ensureUnusedCapacity(chat.allocator, 1);
        e.attachments.appendAssumeCapacity(try Load.load(chat, ctrl, path, true));
        e.notice = null;
    }
    pub fn input(e: *Extras, c: *ui.Context, idx: u32, chat: *runtime.Chat, ctrl: *runtime.Controller, focused: bool) void {
        const nano = @import("nanoui");
        c.acceptDrop(idx);
        if (c.dropAt(idx)) |drop| for (drop.urls) |url| {
            if (!std.mem.startsWith(u8, url, "file:///")) continue;
            const offset: usize = if (@import("builtin").os.tag == .windows) 8 else 7;
            const path = std.Uri.percentDecodeInPlace(c.alloc().dupe(u8, url[offset..]) catch continue);
            e.pick(chat, ctrl, path) catch {
                e.notice = .file_attach_failed;
            };
        };
        if (focused and (c.shortcut(.{ .key = 'v', .cmd = true }) or c.shortcut(.{ .key = 'v', .ctrl = true }))) {
            if (nano.clipboard.readFiles(c.alloc()) catch null) |paths| {
                for (paths) |path| e.pick(chat, ctrl, path) catch {
                    e.notice = .file_attach_failed;
                };
            } else if (nano.clipboard.readImage(c.alloc()) catch null) |bytes| {
                e.setImage(chat.allocator, bytes) catch |err| {
                    e.notice = if (err == error.ImageAlreadyAttached) .image_limit else .image_too_large;
                };
            }
        }
        for (e.attachments.items, 0..) |l, i| {
            if (l.done.isSet() and l.image) {
                e.setImage(chat.allocator, l.content.?) catch |err| {
                    e.notice = if (err == error.ImageAlreadyAttached) .image_limit else .image_too_large;
                };
                e.attachments.orderedRemove(i).destroy();
                e.preview = null;
                c.changed = true;
                break;
            }
        }
    }

    pub fn deinit(e: *Extras, a: Allocator) void {
        for (e.pending.items) |text| a.free(text);
        e.pending.deinit(a);
        if (e.image_url) |img| a.free(img);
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
            if (l.image) return error.NotReady;
            const text = l.content orelse return error.NotReady;
            if (out.items.len + text.len > chat.config.budget()) return error.ContextTooLarge;
            try out.print(a, "\n\n@{s}\n{s}", .{ if (l.picked) std.fs.path.basename(l.path) else l.path, text });
        }
        return out.items;
    }

    fn followUps(e: *Extras, c: *ui.Context, p: Palette, chat: *runtime.Chat, ctrl: *runtime.Controller, model: []const u8) void {
        const controls = @import("controls.zig");
        const items = e.pending.items;
        const head = ui.div(c).row().wFull().itemsCenter().gap(6);
        const count = i18n.fmt(c, .queue_count, .{items.len});
        if (controls.disclosure(c, p, count, e.expanded)) e.expanded = !e.expanded;
        const preview = ui.div(c).row().grow().clip();
        if (!e.expanded) ui.text(c, c.print("{s}", .{items[0]}), .{ .size = 12, .truncate = .middle });
        preview.end();
        const resume_queue = e.paused and !ctrl.isRunning(chat) and ui.button(c, i18n.tr(.queue_resume), .{ .size = 12, .variant = .ghost }).clicked;
        var cancel: ?usize = if (!e.expanded and controls.iconButton(c, p, "xmark", i18n.tr(.queue_remove), false)) 0 else null;
        head.end();
        if (e.expanded) {
            _ = ui.scrollBox(c, .{ .width = .fill, .height = .{ .px = if (c.size.h < 560) 62 else 104 }, .gap = 4 }, "follow-ups");
            defer ui.end(c);
            for (items, 0..) |item, i| {
                ui.keyInt(c, @intFromPtr(item.ptr));
                const line = ui.div(c).row().wFull().itemsCenter().gap(6).pr(8);
                defer line.end();
                const body = ui.div(c).column().grow().clip();
                ui.text(c, c.print("{s}", .{item}), .{ .size = 12, .wrap = true });
                body.end();
                if (controls.iconButton(c, p, "xmark", i18n.fmt(c, .queue_remove_at, .{i + 1}), false)) cancel = i;
            }
        }
        if (cancel) |i| {
            chat.allocator.free(e.pending.orderedRemove(i));
        } else if (resume_queue) {
            e.paused = false;
            e.queue_settings = settings(chat, ctrl, model);
            e.sendNext(chat, ctrl, model);
            c.changed = true;
        }
    }

    pub fn chips(e: *Extras, c: *ui.Context, p: Palette, chat: *runtime.Chat, ctrl: *runtime.Controller, model: []const u8, width: f32) void {
        if (e.image_url) |url| {
            const row = ui.div(c).row().wFull().itemsCenter().gap(6);
            defer row.end();
            previewImage(c, url, 80);
            if (!chat.config.vision) @import("controls.zig").report(i18n.tr(.image_disabled), .{ .kind = .warning });
            if (@import("controls.zig").iconButton(c, p, "xmark", i18n.tr(.image_remove), false)) {
                chat.allocator.free(url);
                e.image_url = null;
                c.changed = true;
            }
        }
        if (e.pending.items.len != 0) e.followUps(c, p, chat, ctrl, model);
        const queue = &ctrl.skills.queue;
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
