const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const workspace = @import("../core/workspace.zig");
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

pub fn view(e: *Editor, c: *ui.Context, doc: anytype) void {
    ui.key(c, c.print("editor-{d}", .{e.generation}));
    const root = ui.div(c).column().sizeFull().p(16).gap(12).bg(c.theme.surface);
    defer root.end();
    if (e.saving) |*save| {
        if (!e.done.isSet()) {
            c.frameIn(0.033);
            ui.text(c, "正在保存文件…", .{ .color = c.theme.muted });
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
    {
        const title = ui.div(c).row().wFull().h(32).itemsCenter().pl(if (@import("builtin").os.tag == .macos) 70 else 0).windowDrag();
        defer title.end();
        ui.text(c, c.print("编辑 · {s}/{s}", .{ std.fs.path.basename(doc.root), doc.path }), .{ .weight = .semibold, .truncate = .middle });
    }
    {
        const actions = ui.div(c).row().wFull().itemsCenter().gap(8);
        defer actions.end();
        if (e.confirm) {
            if (ui.button(c, "继续编辑", .{}).clicked) e.confirm = false;
            if (ui.button(c, "放弃修改", .{}).clicked) {
                e.active = false;
                c.changed = true;
                return;
            }
        } else if (ui.button(c, "返回文件", .{ .variant = .ghost }).clicked or c.shortcut(.{ .key = ui.Shortcut.escape })) {
            if (e.dirty()) e.confirm = true else e.active = false;
            c.changed = true;
            return;
        }
        ui.div(c).grow().end();
        ui.text(c, if (e.dirty()) "未保存" else "未修改", .{ .size = 12, .color = c.theme.muted });
        if (ui.button(c, "保存文件", .{ .variant = .primary, .disabled = !e.dirty(), .focusable = true }).clicked or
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
    if (e.notice.len != 0) ui.text(c, e.notice, .{ .size = 13, .color = c.theme.danger, .wrap = true });
    const lines: u8 = @intFromFloat(std.math.clamp((c.size.h - 200) / 20, 4, 100));
    _ = ui.textArea(c, &e.buffer, .{ .bare = false, .placeholder = "输入文件内容", .size = 14, .min_lines = lines, .max_lines = lines, .submit_on_return = false, .accepts_tab = true });
    ui.text(c, c.print("UTF-8 · {d} 字节 · 仅在本地保存", .{e.buffer.text().len}), .{ .size = 12, .color = c.theme.muted });
}
