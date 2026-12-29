//! Explicit local Git review. Never append diffs to chat history.
const std = @import("std");
const git = @import("../core/git.zig");
const Turn = @import("turn.zig");

pub fn show(turn: Turn, args: []const u8) !void {
    const view = std.mem.trim(u8, args, " \t");
    const mode = if (view.len == 0) git.View.status else std.meta.stringToEnum(git.View, view) orelse
        return error.InvalidGitView;
    const chat = turn.runtime.chat;
    const root = turn.runtime.project;
    if (root.len == 0) return error.MissingProject;
    var arena = std.heap.ArenaAllocator.init(chat.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = try git.review(chat.io, a, root, mode, chat.command_env.system_root);
    const terminal = std.Io.File.stderr();
    if (text.len == 0) return terminal.writeStreamingAll(chat.io, "没有变更。\n");
    // Escape terminal and direction controls even inside tracked source text.
    var safe: std.ArrayList(u8) = .empty;
    var iter = (try std.unicode.Utf8View.init(text)).iterator();
    while (iter.nextCodepointSlice()) |bytes| {
        const cp = try std.unicode.utf8Decode(bytes);
        switch (cp) {
            '\n', '\t' => try safe.appendSlice(a, bytes),
            0...8, 11...31, 127...159, 0x061c, 0x200b...0x200f, 0x2028...0x202e, 0x2066...0x2069, 0xfeff => try safe.print(a, "\\u{{{x}}}", .{cp}),
            else => try safe.appendSlice(a, bytes),
        }
    }
    try terminal.writeStreamingAll(chat.io, safe.items);
}
