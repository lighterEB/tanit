const std = @import("std");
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
notice: []const u8 = "",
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
    e.notice = "";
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
    const answer = nanoui.dialog.message(.{ .title = "文件尚未保存", .kind = .warning, .detail = "退出会丢失本次编辑。", .buttons = &.{ "继续编辑", "放弃并退出" } });
    if (answer.button != 1) return false;
    e.active = false;
    return true;
}

fn write(io: std.Io, a: std.mem.Allocator, root: []const u8, path: []const u8, before: []const u8, after: []const u8, done: *std.Io.Event) anyerror!void {
    defer done.set(io);
    try workspace.save(io, a, root, path, before, after);
}

pub fn view(e: *Editor, c: *ui.Context, p: Palette, doc: anytype) void {
    ui.key(c, c.print("editor-{d}", .{e.generation}));
    const shell = ui.div(c).column().sizeFull().p(8).bg(c.theme.background);
    defer shell.end();
    const paper = ui.div(c).column().sizeFull().grow().rounded(12).bg(c.theme.surface).border(c.theme.border).clip();
    defer paper.end();

    if (e.saving) |*save| {
        if (!e.done.isSet()) {
            c.frameIn(0.033);
            const center = ui.div(c).column().sizeFull().center().p(24);
            defer center.end();
            ui.text(c, "正在保存文件…", .{ .size = 13.5, .color = c.theme.muted });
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
                error.FileChanged => "文件已被其他程序修改，未覆盖。请复制你的修改，再返回并刷新文件。",
                error.FileTooBig => "文件超过 64 KiB，未保存。",
                error.UnsafeTarget, error.InvalidPath => "目标为受保护的文件或路径，未保存。",
                else => "保存失败，请检查文件是否存在以及目录权限。",
            };
        }
    }

    const mac = @import("builtin").os.tag == .macos;
    {
        const header = ui.div(c).row().wFull().h(46).pl(if (mac) 76 else 14).pr(if (mac) 14 else 144).itemsCenter().gap(8).windowDrag();
        defer header.end();
        if (e.confirm) {
            if (ui.button(c, "继续编辑", .{ .variant = .secondary, .size = 12 }).clicked) e.confirm = false;
            if (ui.button(c, "放弃修改", .{ .variant = .danger, .size = 12 }).clicked) {
                e.active = false;
                c.changed = true;
                return;
            }
        } else {
            const back = ui.div(c).row().control().itemsCenter().gap(5).h(28).px(8).rounded(7);
            defer back.end();
            c.addA11y(back.index, .button, "返回文件", "", false, true);
            const it = c.interact(back.index, .{ .focusable = true });
            if (it.hovered or it.focus_visible) _ = back.bg(p.hover);
            const fg = if (it.hovered) c.theme.text else c.theme.muted;
            ui.icon(c, "chevron.left", .{ .size = 11.5, .weight = .semibold, .color = fg });
            ui.text(c, "返回文件", .{ .size = 12.5, .weight = .medium, .color = fg });
            if (it.clicked or c.shortcut(.{ .key = ui.Shortcut.escape })) {
                if (e.dirty()) e.confirm = true else e.active = false;
                c.changed = true;
                return;
            }
        }
        controls.vDivider(c, p, 16);
        const title_wrap = ui.div(c).row().grow().itemsCenter().clip();
        ui.text(c, c.print("编辑 · {s}/{s}", .{ std.fs.path.basename(doc.root), doc.path }), .{ .size = 13.5, .weight = .semibold, .truncate = .middle });
        title_wrap.end();
        if (e.dirty()) {
            controls.badge(c, "未保存", p.warning_bg, p.warning, null);
        } else {
            controls.badge(c, "未修改", p.inset, p.hint, p.divider);
        }
        if (ui.button(c, "保存文件", .{ .variant = .primary, .size = 12.5, .disabled = !e.dirty(), .focusable = true }).clicked or
            (e.dirty() and (c.shortcut(.{ .key = 's', .cmd = true }) or c.shortcut(.{ .key = 's', .ctrl = true }))))
        {
            e.done.reset();
            if (e.buffer.text().len > 65536) {
                e.notice = "文件超过 64 KiB，未保存。";
                return;
            }
            const a = doc.arena.child_allocator;
            e.pending = a.dupe(u8, e.buffer.text()) catch {
                e.notice = "内存不足，未保存。";
                return;
            };
            const task = doc.io.concurrent(write, .{ doc.io, a, doc.root, doc.path, e.baseline, e.pending, &e.done }) catch {
                a.free(e.pending);
                e.notice = "无法启动文件保存任务。";
                return;
            };
            e.saving = .{ .task = task, .io = doc.io, .allocator = a };
            c.frameIn(0.033);
            return;
        }
    }
    controls.divider(c, p);

    const body = ui.div(c).column().sizeFull().grow().p(14).gap(10);
    if (e.notice.len != 0) controls.banner(c, p, e.notice, .danger);
    const lines: u8 = @intFromFloat(std.math.clamp((c.size.h - 170) / 20, 4, 100));
    const frame = ui.div(c).column().sizeFull().grow().p(10).rounded(9).bg(p.inset).border(c.theme.border);
    _ = ui.textArea(c, &e.buffer, .{ .bare = true, .placeholder = "输入文件内容", .size = 13.5, .min_lines = lines, .max_lines = lines, .submit_on_return = false, .accepts_tab = true, .caret_color = p.ring });
    frame.end();
    body.end();

    controls.divider(c, p);
    const foot = ui.div(c).row().wFull().h(30).px(14).itemsCenter().justifyBetween().bg(p.inset);
    defer foot.end();
    ui.text(c, c.print("UTF-8 · {d} 字节 · 仅在本地保存", .{e.buffer.text().len}), .{ .size = 11.5, .color = p.hint });
    ui.text(c, if (mac) "⌘S 保存 · Esc 返回" else "Ctrl+S 保存 · Esc 返回", .{ .size = 11.5, .color = p.hint });
}
