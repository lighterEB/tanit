//! User role definitions only. Management never resolves skills or starts services.
const std = @import("std");
const profiles = @import("../core/profiles.zig");
const workspace = @import("../core/workspace.zig");
const Action = enum { create, update, copy, enable, disable, show };

fn input(io: std.Io, a: std.mem.Allocator) ![]const u8 {
    var buf: [4096]u8 = undefined;
    var reader = std.Io.File.stdin().readerStreaming(io, &buf);
    const bytes = reader.interface.allocRemaining(a, .limited(65537)) catch |err| switch (err) {
        error.StreamTooLong => return error.FileTooBig,
        else => return err,
    };
    if (bytes.len > 65536) return error.FileTooBig;
    _ = try profiles.parse(a, bytes);
    return bytes;
}

pub fn manage(io: std.Io, a: std.mem.Allocator, home: ?[]const u8, args: []const [:0]const u8) !void {
    if (args.len < 2) return error.InvalidArguments;
    const action = std.meta.stringToEnum(Action, args[0]) orelse return error.InvalidArguments;
    if (args.len != @as(usize, if (action == .copy) 3 else 2)) return error.InvalidArguments;
    const root = home orelse return error.UnknownProfile;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const alloc = arena.allocator();
    const path = try profiles.pathFor(alloc, args[1]);
    if (action == .create) {
        const bytes = try input(io, alloc);
        try profiles.ensureDirectory(io, root);
        return workspace.save(io, alloc, root, path, null, bytes);
    }
    // Snapshot before waiting for stdin so concurrent edits fail the save check.
    const before = workspace.read(io, alloc, root, path) catch |err| switch (err) {
        error.FileNotFound => return error.UnknownProfile,
        else => return err,
    };
    if (action == .update) return workspace.save(io, alloc, root, path, before, try input(io, alloc));
    var def = try profiles.parse(alloc, before);
    switch (action) {
        .copy => try workspace.save(io, alloc, root, try profiles.pathFor(alloc, args[2]), null, before),
        .show => {
            const stdout = std.Io.File.stdout();
            const json = try std.json.Stringify.valueAlloc(alloc, def.json, .{ .escape_unicode = stdout.isTty(io) catch true });
            try stdout.writeStreamingAll(io, json);
            try stdout.writeStreamingAll(io, "\n");
        },
        .enable, .disable => {
            try def.json.object.put(alloc, "enabled", .{ .bool = action == .enable });
            const bytes = try std.json.Stringify.valueAlloc(alloc, def.json, .{});
            try workspace.save(io, alloc, root, path, before, bytes);
        },
        .create, .update => unreachable,
    }
}
