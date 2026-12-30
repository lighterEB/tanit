const std = @import("std");
const i18n = @import("../i18n.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const workspace = @import("../core/workspace.zig");
const Palette = @import("theme.zig").Palette;
const controls = @import("controls.zig");
const Editor = @This();

active: bool = false,
buffer: ui.TextBuffer = .{},
baseline: []const u8 = "",
pending: []const u8 = "",
confirm: bool = false,
notice: ?i18n.Key = null,
saving: ?struct { task: std.Io.Future(anyerror!void), io: std.Io, allocator: std.mem.Allocator } = null,
done: std.Io.Event = .unset,
generation: usize = 0,

// The file panel retains the loaded document until editing ends. No editor
// buffer is serialized to a conversation or included in a model request.
pub fn begin(e: *Editor, text: []const u8) !void {
    e.buffer.deinit();
    e.buffer.set(text);
    if (e.buffer.text().len != text.len) return error.OutOfMemory;
    e.baseline = text;
    e.active = true;
    e.confirm = false;
    e.notice = null;
    e.generation += 1;
    e.buffer.focus();
}

pub fn deinit(e: *Editor) void {
    if (e.saving) |*save| {
        save.task.await(save.io) catch |err| std.log.err("Editor save failed: {t}", .{err});
        save.allocator.free(e.pending);
    }
    e.buffer.deinit();
}

fn dirty(e: *const Editor) bool {
    return e.active and !std.mem.eql(u8, e.baseline, e.buffer.text());
}

pub fn canClose(e: *Editor) bool {
    if (e.saving != null) return false;
    if (!e.dirty()) return true;
    const answer = nanoui.dialog.message(.{ .title = i18n.tr(.unsaved_file), .kind = .warning, .detail = i18n.tr(.quit_edit), .buttons = &.{ i18n.tr(.keep_editing), i18n.tr(.discard_quit) } });
    if (answer.button != 1) return false;
    e.active = false;
    return true;
}

fn write(io: std.Io, a: std.mem.Allocator, root: []const u8, path: []const u8, before: []const u8, after: []const u8, done: *std.Io.Event) anyerror!void {
    defer done.set(io);
    try workspace.save(io, a, root, path, before, after);
}

pub fn view(e: *Editor, c: *ui.Context, p: Palette, doc: anytype) void {
    e.draw(c, p, doc, false);
}

pub fn draw(e: *Editor, c: *ui.Context, p: Palette, doc: anytype, split: bool) void {
    ui.key(c, c.print("editor-{d}", .{e.generation}));
    const paper = ui.div(c).column().sizeFull().bg(p.inset).clip();
    defer paper.end();

    if (e.saving) |*save| {
        if (!e.done.isSet()) {
            c.frameIn(0.033);
            const center = ui.div(c).column().sizeFull().center().p(24);
            defer center.end();
            ui.text(c, i18n.tr(.saving_file), .{ .size = 13.5, .color = c.theme.muted });
            return;
        }
        const result = save.task.await(doc.io);
        e.saving = null;
        if (result) |_| {
            doc.arena.child_allocator.free(doc.text);
            doc.text = e.pending;
            e.active = false;
            c.changed = true;
            return;
        } else |err| {
            doc.arena.child_allocator.free(e.pending);
            e.notice = switch (err) {
                error.FileChanged => i18n.Key.file_conflict,
                error.FileTooBig => i18n.Key.save_too_large,
                error.UnsafeTarget, error.InvalidPath => i18n.Key.save_protected,
                else => i18n.Key.save_failed,
            };
        }
    }

    const mac = @import("builtin").os.tag == .macos;
    {
        const header = ui.div(c).row().wFull().h(44).pl(if (mac and !split) 76 else 14).pr(if (mac) 14 else 144).itemsCenter().gap(8).windowDrag();
        defer header.end();
        if (e.confirm) {
            if (ui.button(c, i18n.tr(.keep_editing), .{ .variant = .secondary, .size = 12 }).clicked) e.confirm = false;
            if (ui.button(c, i18n.tr(.discard_edits), .{ .variant = .danger, .size = 12 }).clicked) {
                e.active = false;
                c.changed = true;
                return;
            }
        } else {
            const back = ui.div(c).row().control().itemsCenter().gap(5).h(28).px(8).rounded(7);
            defer back.end();
            c.addA11y(back.index, .button, i18n.tr(.back_files), "", false, true);
            const it = c.interact(back.index, .{ .focusable = true });
            if (it.hovered or it.focus_visible) _ = back.bg(p.hover);
            const fg = if (it.hovered) c.theme.text else c.theme.muted;
            ui.icon(c, "chevron.left", .{ .size = 11.5, .weight = .semibold, .color = fg });
            ui.text(c, i18n.tr(.back_files), .{ .size = 12.5, .weight = .medium, .color = fg });
            if (it.clicked or controls.escape(c)) {
                if (e.dirty()) e.confirm = true else e.active = false;
                c.changed = true;
                return;
            }
        }
        controls.vDivider(c, p, 16);
        const title_wrap = ui.div(c).row().grow().itemsCenter().clip();
        ui.text(c, i18n.fmt(c, .edit_title, .{ std.fs.path.basename(doc.root), doc.path }), .{ .size = 13.5, .weight = .semibold, .truncate = .middle });
        title_wrap.end();
        if (c.size.w < 560 or split) {
            if (e.dirty()) ui.text(c, "●", .{ .size = 11, .color = p.warning });
        } else if (e.dirty()) {
            controls.badge(c, i18n.tr(.unsaved), p.warning_bg, p.warning, null);
        } else {
            controls.badge(c, i18n.tr(.unchanged), p.inset, p.hint, p.divider);
        }
        if (ui.button(c, i18n.tr(.save_file), .{ .variant = .primary, .size = 12.5, .disabled = !e.dirty(), .focusable = true }).clicked or
            (e.dirty() and (c.shortcut(.{ .key = 's', .cmd = true }) or c.shortcut(.{ .key = 's', .ctrl = true }))))
        {
            e.done.reset();
            if (e.buffer.text().len > 65536) {
                e.notice = i18n.Key.save_too_large;
                return;
            }
            const a = doc.arena.child_allocator;
            e.pending = a.dupe(u8, e.buffer.text()) catch {
                e.notice = i18n.Key.save_memory;
                return;
            };
            const task = doc.io.concurrent(write, .{ doc.io, a, doc.root, doc.path, e.baseline, e.pending, &e.done }) catch {
                a.free(e.pending);
                e.notice = i18n.Key.save_start;
                return;
            };
            e.saving = .{ .task = task, .io = doc.io, .allocator = a };
            c.frameIn(0.033);
            return;
        }
    }
    controls.divider(c, p);

    const body = ui.div(c).column().sizeFull().grow().p(12).gap(10);
    if (e.notice != null) controls.banner(c, p, i18n.tr(e.notice.?), if (e.notice == .undo_pending) .warning else .danger);
    const lines: u8 = @intFromFloat(std.math.clamp((c.size.h - 170) / 20, 4, 100));
    const frame = ui.div(c).column().sizeFull().grow().p(10).rounded(9).bg(c.theme.surface).border(c.theme.border);
    _ = ui.textArea(c, &e.buffer, .{ .bare = true, .placeholder = i18n.tr(.file_placeholder), .size = 12, .min_lines = lines, .max_lines = lines, .submit_on_return = false, .accepts_tab = true, .caret_color = p.ring });
    frame.end();
    body.end();

    controls.divider(c, p);
    const foot = ui.div(c).row().wFull().h(30).px(14).itemsCenter().justifyBetween().bg(p.inset);
    defer foot.end();
    ui.text(c, i18n.fmt(c, .file_size, .{e.buffer.text().len}), .{ .size = 11.5, .color = p.hint });
    ui.text(c, if (mac) i18n.tr(.mac_save) else i18n.tr(.win_save), .{ .size = 11.5, .color = p.hint });
}
