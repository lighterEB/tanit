const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Call = struct {
    id: []const u8,
    type: enum { function } = .function,
    function: struct { name: []const u8, arguments: []const u8 },
};

pub const Delta = struct {
    index: usize,
    id: ?[]const u8 = null,
    type: ?[]const u8 = null,
    function: ?struct {
        name: ?[]const u8 = null,
        arguments: ?[]const u8 = null,
    } = null,
};

// One call per round. Keep fragments independent of the per-event parser arena.
pub const Builder = struct {
    seen: bool = false,
    id: std.ArrayList(u8) = .empty,
    name: std.ArrayList(u8) = .empty,
    args: std.ArrayList(u8) = .empty,

    pub fn deinit(b: *Builder, a: Allocator) void {
        b.id.deinit(a);
        b.name.deinit(a);
        b.args.deinit(a);
    }

    pub fn append(b: *Builder, a: Allocator, delta: Delta) !void {
        if (delta.index != 0) return error.ParallelCalls;
        if (delta.type) |kind| if (!std.mem.eql(u8, kind, "function")) return error.InvalidToolCall;
        b.seen = true;
        if (delta.id) |id| {
            if (b.id.items.len != 0 and id.len != 0) return error.InvalidToolCall;
            if (id.len > 256 or std.mem.findAny(u8, id, "\r\n\x00") != null) return error.InvalidToolCall;
            try b.id.appendSlice(a, id);
        }
        if (delta.function) |f| {
            if (f.name) |name| {
                if (b.name.items.len + name.len > 64) return error.InvalidToolCall;
                try b.name.appendSlice(a, name);
            }
            if (f.arguments) |args| {
                if (b.args.items.len + args.len > 128 * 1024) return error.InvalidToolCall;
                try b.args.appendSlice(a, args);
            }
        }
    }

    pub fn finish(b: *const Builder, a: Allocator) !Call {
        if (b.id.items.len == 0 or b.name.items.len == 0) return error.IncompleteToolCall;
        for (b.name.items) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '_' and ch != '-') return error.InvalidToolCall;
        const parsed = std.json.parseFromSlice(std.json.Value, a, b.args.items, .{}) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return error.InvalidToolCall,
        };
        defer parsed.deinit();
        if (parsed.value != .object) return error.InvalidToolCall;
        return .{ .id = b.id.items, .function = .{ .name = b.name.items, .arguments = b.args.items } };
    }
};
