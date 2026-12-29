//! CLI adapter for user role definitions.
const std = @import("std");
const agents = @import("../runtime/agents.zig");
const Action = enum { create, update, copy, enable, disable, show };

fn input(io: std.Io, a: std.mem.Allocator) ![]const u8 {
    var buf: [4096]u8 = undefined;
    var reader = std.Io.File.stdin().readerStreaming(io, &buf);
    const bytes = reader.interface.allocRemaining(a, .limited(agents.max_bytes + 1)) catch |err| switch (err) {
        error.StreamTooLong => return error.FileTooBig,
        else => return err,
    };
    if (bytes.len > agents.max_bytes) return error.FileTooBig;
    return bytes;
}

pub fn manage(io: std.Io, a: std.mem.Allocator, home: ?[]const u8, args: []const [:0]const u8) !void {
    if (args.len < 2) return error.InvalidArguments;
    const action = std.meta.stringToEnum(Action, args[0]) orelse return error.InvalidArguments;
    if (args.len != @as(usize, if (action == .copy) 3 else 2)) return error.InvalidArguments;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const alloc = arena.allocator();
    switch (action) {
        .create => return agents.create(io, alloc, home, args[1], try input(io, alloc)),
        .update => {
            // Snapshot before waiting for stdin so concurrent edits fail the save check.
            const before = try agents.readRaw(io, alloc, home, args[1]);
            return agents.update(io, alloc, home, args[1], before, try input(io, alloc));
        },
        .copy => return agents.copy(io, alloc, home, args[1], args[2]),
        .enable => return agents.setEnabled(io, alloc, home, args[1], true),
        .disable => return agents.setEnabled(io, alloc, home, args[1], false),
        .show => {
            const stdout = std.Io.File.stdout();
            const json = try agents.showJson(io, alloc, home, args[1], stdout.isTty(io) catch true);
            try stdout.writeStreamingAll(io, json);
            try stdout.writeStreamingAll(io, "\n");
        },
    }
}
