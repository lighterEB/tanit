//! User commands have a separate job manager. Neither their output nor their
//! process IDs enter the model's job history or change its permissions.
const std = @import("std");
const ui = @import("nanoui").ui;
const Manager = @import("../core/command/manager.zig");
const Chat = @import("../core/chat.zig");
const i18n = @import("../i18n.zig");
const controls = @import("controls.zig");
const Palette = @import("theme.zig").Palette;
const Console = @This();

local: bool = false,
draft: ui.TextBuffer = .{},
manager: ?Manager = null,
starting: ?std.Io.Future(anyerror!usize) = null,
done: std.Io.Event = .unset,
failed: bool = false,
stopping: ?usize = null,
opening: ?std.Io.Future(anyerror!void) = null,
opened: std.Io.Event = .unset,
terminal_error: bool = false,
terminal_io: std.Io = undefined,

pub fn deinit(self: *Console) void {
    if (self.opening) |*task| task.await(self.terminal_io) catch {};
    if (self.starting) |*task| _ = task.await(self.manager.?.io) catch 0;
    if (self.manager) |*manager| manager.deinit();
    self.draft.deinit();
}

const Windows = struct {
    extern "shell32" fn ShellExecuteW(hwnd: ?*anyopaque, op: ?[*:0]const u16, file: [*:0]const u16, params: ?[*:0]const u16, dir: ?[*:0]const u16, show: i32) callconv(.winapi) ?*anyopaque;
};

fn openTerminal(self: *Console, root: []const u8, system: ?[]const u8) anyerror!void {
    defer self.opened.set(self.terminal_io);
    if (!std.fs.path.isAbsolute(root)) return error.InvalidProject;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const folder = try std.Io.Dir.openDirAbsolute(self.terminal_io, root, .{ .follow_symlinks = false });
    defer folder.close(self.terminal_io);
    if (@import("builtin").os.tag == .windows) {
        const exe = try std.fs.path.join(a, &.{ system orelse return error.MissingSystemRoot, "System32", "cmd.exe" });
        const file = try std.unicode.wtf8ToWtf16LeAllocZ(a, exe);
        const cwd = try std.unicode.wtf8ToWtf16LeAllocZ(a, root);
        const result = Windows.ShellExecuteW(null, null, file, std.unicode.utf8ToUtf16LeStringLiteral("/d"), cwd, 1);
        if (@intFromPtr(result) <= 32) return error.OpenFailed;
    } else {
        const result = try std.process.run(a, self.terminal_io, .{
            .argv = &.{ "/usr/bin/open", "-b", "com.apple.Terminal", root },
            .timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(10) } },
        });
        if (!result.term.success()) return error.OpenFailed;
    }
}

fn start(self: *Console, script: []const u8) anyerror!usize {
    const manager = &self.manager.?;
    defer self.done.set(manager.io);
    defer manager.allocator.free(script);
    return manager.start(0, script, 300);
}

fn launch(self: *Console, chat: *Chat) !void {
    if (self.manager == null) self.manager = .init(chat.allocator, chat.io, chat.project, chat.command_env);
    const script = try chat.allocator.dupe(u8, self.draft.text());
    errdefer chat.allocator.free(script);
    self.done.reset();
    self.starting = try chat.io.concurrent(start, .{ self, script });
    self.failed = false;
    self.stopping = null;
}

pub fn draw(self: *Console, c: *ui.Context, p: Palette, chat: *Chat) void {
    if (chat.project.len == 0) return controls.banner(c, p, i18n.tr(.project_required), .neutral);
    ui.text(c, chat.project, .{ .size = 12, .mono = true, .wrap = true });
    if (self.opening) |*task| {
        if (self.opened.isSet()) {
            task.await(self.terminal_io) catch {
                self.terminal_error = true;
            };
            self.opening = null;
        } else c.frameIn(0.05);
    }
    if (ui.button(c, i18n.tr(.open_system_terminal), .{ .variant = .secondary, .size = 12, .disabled = self.opening != null, .focusable = true }).clicked) {
        self.terminal_io = chat.io;
        self.opened.reset();
        self.terminal_error = false;
        self.opening = chat.io.concurrent(openTerminal, .{ self, chat.project, chat.command_env.system_root }) catch {
            self.terminal_error = true;
            return;
        };
        c.changed = true;
    }
    if (self.terminal_error) controls.banner(c, p, i18n.tr(.terminal_open_failed), .danger);
    ui.text(c, i18n.tr(.console_scope), .{ .size = 11.5, .color = c.theme.muted, .wrap = true });
    if (self.starting) |*task| {
        if (!self.done.isSet()) {
            c.frameIn(0.05);
            return controls.banner(c, p, i18n.tr(.loading), .neutral);
        }
        const result = task.await(chat.io);
        self.starting = null;
        if (result) |_| {
            self.draft.clear();
        } else |_| {
            self.failed = true;
        }
    }
    if (self.failed) controls.banner(c, p, i18n.tr(.jobs_failed), .danger);
    const items: []const Manager.Summary = if (self.manager) |*manager| manager.snapshot(c.alloc()) catch return controls.banner(c, p, i18n.tr(.job_status_failed), .danger) else &[_]Manager.Summary{};
    const last: ?Manager.Summary = if (items.len > 0) items[items.len - 1] else null;
    const active = if (last) |item| item.running else false;
    {
        const output = ui.div(c).column().wFull().grow().p(9).gap(6).rounded(7).bg(c.theme.surface).clip();
        defer output.end();
        c.node(output.index).style.scroll = true;
        c.node(output.index).style.selectable = true;
        if (last) |item| {
            ui.text(c, item.script, .{ .size = 12, .mono = true, .wrap = true });
            const pipes = self.manager.?.localOutput(item.id, c.alloc()) catch return controls.banner(c, p, i18n.tr(.jobs_failed), .danger);
            for (pipes, 0..) |data, i| {
                if (data.len > 0) ui.text(c, data, .{ .size = 12, .mono = true, .wrap = true, .color = if (i == 0) c.theme.text else c.theme.danger });
            }
            const label = switch (item.state) {
                .exited => |code| i18n.fmt(c, .job_exit, .{code}),
                .running => i18n.tr(if (self.stopping == item.id) .stopping else .running),
                .timeout => i18n.tr(.job_timeout),
                .stopped => i18n.tr(.stopped),
                .uncertain, .unknown => i18n.tr(.job_unverified),
                .signal, .abnormal, .failure => i18n.tr(.job_abnormal),
            };
            ui.text(c, label, .{ .size = 12, .wrap = true, .color = c.theme.muted });
        }
    }
    if (active) {
        c.frameIn(0.15);
        const id = last.?.id;
        if (ui.button(c, i18n.tr(.stop), .{ .variant = .danger, .size = 12, .disabled = self.stopping == id }).clicked) {
            self.manager.?.requestStop(id) catch {
                self.failed = true;
                return;
            };
            self.stopping = id;
        }
        return;
    }
    _ = ui.textArea(c, &self.draft, .{ .min_lines = 2, .max_lines = 4, .size = 12, .submit_on_return = false, .caret_color = p.ring });
    const blank = std.mem.trim(u8, self.draft.text(), " \t\r\n").len == 0;
    if (ui.button(c, i18n.tr(.confirm_run), .{ .size = 12, .variant = .primary, .disabled = blank, .focusable = true }).clicked) {
        self.launch(chat) catch {
            self.failed = true;
        };
        c.changed = true;
    }
}
