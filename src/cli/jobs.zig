//! Local job controls. Render only at the terminal's input boundaries.
const std = @import("std");
const Manager = @import("../core/command.zig").Manager;

pub fn notify(manager: *Manager) !void {
    const terminal = std.Io.File.stderr();
    const text = try manager.list(true, manager.allocator);
    defer manager.allocator.free(text);
    if (text.len != 0) try terminal.writeStreamingAll(manager.io, text);
}

pub fn show(manager: *Manager, args: []const u8) !void {
    const terminal = std.Io.File.stderr();
    const io = manager.io;
    const a = manager.allocator;
    var words = std.mem.tokenizeAny(u8, args, " \t");
    const name = words.next() orelse {
        const text = try manager.list(false, a);
        defer a.free(text);
        return render(manager, if (text.len == 0) "暂无后台进程。\n" else text);
    };
    const usage = "用法：/jobs 或 /jobs status|output|wait|stop 编号\n";
    const action = std.meta.stringToEnum(Manager.Action, name) orelse return terminal.writeStreamingAll(io, usage);
    const number = words.next() orelse return terminal.writeStreamingAll(io, usage);
    if (words.next() != null or std.mem.findNone(u8, number, "0123456789") != null) return terminal.writeStreamingAll(io, usage);
    const id = std.fmt.parseInt(usize, number, 10) catch return terminal.writeStreamingAll(io, usage);
    const text = manager.access(null, id, action, a) catch |err| switch (err) {
        error.JobNotFound => return terminal.writeStreamingAll(io, "找不到该后台进程。输入 /jobs 查看编号。\n"),
        else => return err,
    };
    defer a.free(text);
    try render(manager, text);
    try terminal.writeStreamingAll(io, "\n");
}

fn render(manager: *Manager, text: []const u8) !void {
    const terminal = std.Io.File.stderr();
    const a = manager.allocator;
    var safe: std.ArrayList(u8) = .empty;
    defer safe.deinit(a);
    var iter = (try std.unicode.Utf8View.init(text)).iterator();
    while (iter.nextCodepointSlice()) |bytes| {
        const cp = try std.unicode.utf8Decode(bytes);
        switch (cp) {
            '\n', '\t' => try safe.appendSlice(a, bytes),
            0...8, 11...31, 127...159, 0x061c, 0x200b...0x200f, 0x2028...0x202e, 0x2066...0x2069, 0xfeff => try safe.print(a, "\\u{{{x}}}", .{cp}),
            else => try safe.appendSlice(a, bytes),
        }
    }
    try terminal.writeStreamingAll(manager.io, safe.items);
}
